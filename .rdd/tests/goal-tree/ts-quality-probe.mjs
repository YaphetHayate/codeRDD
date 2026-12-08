#!/usr/bin/env node
/**
 * TS/TSX 代码质量探针 — 验证模式下对「本次变更触及的函数」量 #4 函数行数 / #5 嵌套深度
 *
 * 为什么需要它（tips 20261207T190604Z-QA-49ad）：引擎的 code-metrics 只度量 PowerShell，
 * 现成的 .rdd/tests/ops-dashboard/js-quality-metrics.mjs 只收 .mjs/.js；DSH 插件是
 * .ts/.tsx —— 于是「函数 ≤50 净行 / 嵌套 ≤5 层」这两条硬性规则在 TS 变更上没有机械执行者。
 * 本探针用 TypeScript compiler API 补这一格，口径与 docs/code-quality.md §1 对齐：
 *   - 净代码行 = 函数体行中扣除空行与纯注释行（// 与 /* *\/ 块内行）
 *   - 嵌套深度 = if / for / for-of / for-in / while / do / switch 控制流祖先链计数，
 *     函数体顶层语句记第 1 层（与 code-metrics 的 PowerShell 口径同义）
 *   - 只报「本次触及」：函数体文本在 base 版本里找不到同形文本，或 base 里没有该函数
 *
 * 用法：
 *   node ts-quality-probe.mjs --file <工作区文件> [--base <基线同文件副本>] [--max-lines 50] [--max-nesting 5]
 *   node ts-quality-probe.mjs --changed <repoRelPath> [--base-dir <目录>]   # 便捷形态，见 §「便捷形态」
 *   （可重复 --file/--base 成对出现处理多个文件）
 *
 * 基线副本的取法（避免在探针里 spawn 进程：受限沙箱会 EPERM）：
 *   git show HEAD:<path> > %TEMP%/base/<basename>
 *
 * 退出码：0 = 无违规；1 = 存在硬性违规；2 = 运行错误（缺文件/解析失败/缺 typescript）
 */

import { existsSync, readFileSync } from 'node:fs'
import { basename, dirname, isAbsolute, join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const REPO_ROOT = resolve(here, '..', '..', '..')

const CONTROL_NODES = new Set([
  'IfStatement',
  'ForStatement',
  'ForOfStatement',
  'ForInStatement',
  'WhileStatement',
  'DoStatement',
])

// ── 参数 ─────────────────────────────────────────────────────────────────────

const args = process.argv.slice(2)
const pairs = []
let maxLines = 50
let maxNesting = 5
for (let index = 0; index < args.length; index += 1) {
  const flag = args[index]
  const next = args[index + 1]
  if (flag === '--file') { pairs.push({ work: next }); index += 1 }
  else if (flag === '--base') { if (pairs.length === 0) throw new Error('--base 必须跟在一个 --file 之后'); pairs[pairs.length - 1].base = next; index += 1 }
  else if (flag === '--max-lines') { maxLines = Number(next); index += 1 }
  else if (flag === '--max-nesting') { maxNesting = Number(next); index += 1 }
  else if (flag === '--changed') { pairs.push({ work: join(REPO_ROOT, next) }); index += 1 }
  else if (flag === '--base-dir') {
    const dir = next
    for (const pair of pairs) if (pair.base === undefined) pair.base = join(dir, basename(pair.work))
    index += 1
  } else {
    console.error(`未知参数：${flag}`)
    process.exit(2)
  }
}
if (pairs.length === 0) {
  console.error('用法：node ts-quality-probe.mjs --file <路径> [--base <基线副本>] [--max-lines 50] [--max-nesting 5]')
  process.exit(2)
}

// ── TypeScript 定位（构建期依赖，不引入新包） ────────────────────────────────

const TS_CANDIDATES = [
  join(REPO_ROOT, 'dsh/rdd-goal-tree/node_modules/typescript/lib/typescript.js'),
  join(REPO_ROOT, 'node_modules/typescript/lib/typescript.js'),
  join(REPO_ROOT, 'dsh/dsh-rdd-explore/node_modules/typescript/lib/typescript.js'),
]
const tsPath = TS_CANDIDATES.find((candidate) => existsSync(candidate))
if (tsPath === undefined) {
  console.error(`找不到 typescript（候选：${TS_CANDIDATES.join('; ')}）`)
  process.exit(2)
}
const ts = (await import(pathToFileURL(tsPath).href)).default ?? (await import(pathToFileURL(tsPath).href))

// ── 度量 ─────────────────────────────────────────────────────────────────────

function parseFile(path) {
  if (!existsSync(path)) throw new Error(`文件不存在：${path}`)
  const text = readFileSync(path, 'utf8')
  const scriptKind = path.endsWith('.tsx') ? ts.ScriptKind.TSX : ts.ScriptKind.TS
  return { text, source: ts.createSourceFile(path, text, ts.ScriptTarget.ESNext, true, scriptKind) }
}

function functionName(node) {
  if (node.name !== undefined && node.name !== null) return node.name.getText()
  const parent = node.parent
  if (parent !== undefined) {
    if (ts.isVariableDeclaration(parent) && parent.name !== undefined) return `${parent.name.getText()} (arrow)`
    if (ts.isPropertyAssignment(parent)) return `${parent.name.getText()} (prop)`
  }
  return `<anonymous@L${lineOf(node)}>`
}

function lineOf(node) {
  return node.getSourceFile().getLineAndCharacterOfPosition(node.getStart()).line + 1
}

/**
 * 净代码行：函数体（body）范围的行中扣除空行与纯注释行。
 * 口径刻意镜像 code-metrics.ps1 的 Get-CodeLineMap 与既有
 * .rdd/tests/ops-dashboard/js-quality-metrics.mjs（同项目先例，勿单独漂移）。
 */
function netLinesOf(node, text) {
  const body = node.body ?? node
  const start = body.getStart()
  const end = body.getEnd()
  const slice = text.slice(start, end)
  const startLine = node.getSourceFile().getLineAndCharacterOfPosition(node.getStart()).line
  let counted = 0
  for (const rawLine of slice.split(/\r?\n/)) {
    const line = rawLine.trim()
    if (line === '') continue
    if (line.startsWith('//') || line.startsWith('/*') || line.startsWith('*') || line.endsWith('*/')) continue
    counted += 1
  }
  return { counted, startLine: startLine + 1 }
}

/** 最深控制流嵌套（函数体内顶层语句记第 1 层）。 */
function maxNestingOf(node) {
  let deepest = 0
  const walk = (current, depth) => {
    const kind = ts.SyntaxKind[current.kind]
    const nextDepth = CONTROL_NODES.has(kind) ? depth + 1 : depth
    if (nextDepth > deepest) deepest = nextDepth
    current.forEachChild((child) => {
      // 嵌套函数各自独立计量，不下传外层深度
      if (ts.isFunctionLike(child) && child !== node) return
      walk(child, nextDepth)
    })
  }
  const body = node.body
  if (body === undefined) return 0
  if (ts.isBlock(body)) for (const statement of body.statements) walk(statement, 0)
  else walk(body, 0)
  return deepest
}

function collectFunctions(source, text) {
  const functions = []
  const visit = (node) => {
    if (ts.isFunctionDeclaration(node) || ts.isMethodDeclaration(node) || ts.isArrowFunction(node) || ts.isFunctionExpression(node) || ts.isGetAccessor(node) || ts.isSetAccessor(node)) {
      const { counted, startLine } = netLinesOf(node, text)
      functions.push({
        name: functionName(node),
        key: `${functionName(node)}@${startLine}`,
        line: startLine,
        netLines: counted,
        nesting: maxNestingOf(node),
        bodyKey: normalize(node.getText()),
      })
    }
    node.forEachChild(visit)
  }
  visit(source)
  return functions
}

function normalize(text) {
  return text.replace(/\s+/g, ' ').trim()
}

// ── 主流程 ───────────────────────────────────────────────────────────────────

let violations = 0
let touchedTotal = 0
const notes = []

for (const pair of pairs) {
  const work = isAbsolute(pair.work) ? pair.work : resolve(REPO_ROOT, pair.work)
  const workParsed = parseFile(work)
  const workFunctions = collectFunctions(workParsed.source, workParsed.text)
  const baseBodies = new Set()
  if (pair.base !== undefined) {
    const base = isAbsolute(pair.base) ? pair.base : resolve(REPO_ROOT, pair.base)
    if (existsSync(base)) {
      const baseParsed = parseFile(base)
      for (const fn of collectFunctions(baseParsed.source, baseParsed.text)) baseBodies.add(fn.bodyKey)
    } else {
      notes.push(`${pair.work}: 基线副本缺 ${base}（全部函数按「本次新增/改动」计量）`)
    }
  } else {
    notes.push(`${pair.work}: 未给 --base（全部函数按「本次新增/改动」计量）`)
  }

  const touched = workFunctions.filter((fn) => !baseBodies.has(fn.bodyKey))
  touchedTotal += touched.length
  const offenders = touched.filter((fn) => fn.netLines > maxLines || fn.nesting > maxNesting)
  violations += offenders.length

  console.log(`\n== ${pair.work.replace(`${REPO_ROOT}\\`, '').replace(`${REPO_ROOT}/`, '')} ==`)
  console.log(`   函数总数=${workFunctions.length}  本次触及=${touched.length}  违规=${offenders.length}`)
  const worstLines = [...touched].sort((a, b) => b.netLines - a.netLines).slice(0, 5)
  console.log(`   最长的触及函数：${worstLines.map((fn) => `${fn.name}=${fn.netLines}行`).join(' | ') || '（无）'}`)
  const worstNesting = [...touched].sort((a, b) => b.nesting - a.nesting).slice(0, 5)
  console.log(`   嵌套最深：${worstNesting.map((fn) => `${fn.name}=${fn.nesting}层`).join(' | ') || '（无）'}`)
  for (const fn of offenders) {
    const clauses = []
    if (fn.netLines > maxLines) clauses.push(`#4 函数 ${fn.netLines} 行 > ${maxLines}（净代码行）`)
    if (fn.nesting > maxNesting) clauses.push(`#5 嵌套 ${fn.nesting} 层 > ${maxNesting}`)
    console.log(`   VIOLATION ${pair.work.replace(`${REPO_ROOT}\\`, '')}:L${fn.line} | ${fn.name} | ${clauses.join(' + ')}`)
  }
}

for (const note of notes) console.log(`   备忘：${note}`)
console.log(`\n合计：触及函数 ${touchedTotal} 个，硬性违规 ${violations} 个（阈值 函数≤${maxLines} 净行 / 嵌套≤${maxNesting} 层）`)
process.exit(violations === 0 ? 0 : 1)