#!/usr/bin/env node
/**
 * 构建 RDD 角色体系分发包（role-skills-global-install 需求 2）。
 *
 * 管线：
 *   1. 先跑 build-dsh-presets.mjs 保证 preset 与技能源新鲜（生成物零漂移）
 *   2. 组装 dist/skills-staging/（gitignored）：
 *        package.json   @coderrdd/rdd-skills（files: skills/ + presets/）
 *        skills/        9 个角色技能目录（rdd-engine 仅 SKILL.md——协议文档经
 *                       引擎三级定位链解析到引擎侧，与脚本同版本，不随包重复；
 *                       流程角色 = 源目录整目录搬 − 排除集，不再白名单列举，
 *                       根目录新增的模板/配置/templates/ 默认随包）
 *        presets/       8 组 dsh 生成物（7 角色 + rdd-planner 引导 preset；从单源
 *                       dsh/presets/dsh-agent-presets.patch.yml 还原旧版 per-role 目录）
 *   3. npm pack → 双产物：
 *        dist/skills/rdd-skills.tgz               # 固定名（Release latest 直链）
 *        dist/skills/rdd-skills-<version>.tgz     # 带版本名归档
 *
 * 安装边界 = 子树边界：skills/ 与 presets/ 两个子树分别落
 * $DSH_HOME/skills/ 与 $DSH_HOME/.agent-presets/（install-rdd-skills.ps1）。
 *
 * 校验：
 *   S1 技能源 junction fail-loud（codeRDD v1 junction 布局携带链接目录 = 拷贝失真）
 *   S2 rdd-engine 子树仅 SKILL.md（references/ 泄漏 = 与引擎脚本版本脱钩）
 *   S3 tarball 文件名与 package.json name/version 推导一致
 *   S4 包内条目全部位于 package/ 前缀下；staging 携带的每个文件（skills/ 与
 *      presets/ 全量，含根目录模板、templates/ 等）都在 tarball 内
 *   S5 源 → staging 完整性：源码仓技能目录的每个文件在 staging 有名有实且逐字节
 *      一致（防"拷贝规则再被收窄成白名单"回归——漏了立刻点名文件）
 *
 * --check（CI）：S1 + S2 + preset 新鲜度（委托 build-dsh-presets.mjs --check）+
 *   staging 结构完整性 + S5 源 → staging 完整性，不 pack、不落盘。
 *
 * 环境约束（DSH 沙箱）：node 子进程禁止管道 stdio（EPERM），子 node/npm 进程经
 * shell 以 stdio:inherit 运行。
 *
 * 用法:
 *   node scripts/build-skills-package.mjs            # 全管线 → dist/skills/
 *   node scripts/build-skills-package.mjs --check    # CI 一致性校验
 * 零依赖：node:fs / node:path / node:child_process / node:os / node:zlib。
 * @module coderrdd/build-skills-package
 */

import { execFileSync } from 'node:child_process'
import { copyFileSync, cpSync, existsSync, lstatSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { basename, dirname, join } from 'node:path'
import { gunzipSync } from 'node:zlib'
import { fileURLToPath } from 'node:url'

const repoRoot = join(dirname(fileURLToPath(import.meta.url)), '..')
const checkMode = process.argv.includes('--check')

const fail = msg => { console.error(`✗ ${msg}`); process.exit(1) }

/** 9 个角色技能目录（8 流程角色 + rdd-engine）。 */
const SKILL_ROLES = ['rdd-pm', 'rdd-cto', 'rdd-ux', 'rdd-dev', 'rdd-qa', 'rdd-eval', 'rdd-pse', 'rdd-auditor', 'rdd-engine']

/** 8 组 preset 生成物（7 流程角色 + rdd-planner 引导 preset；engine 职能由 rdd-explore 插件 + CLI 承接，无 preset）。rdd-auditor 退出默认产品面（auditor-subagent-review 设计 #8：评审内生于规划者会话），强形态独立会话 preset 按需经 build-dsh-presets.mjs --with-auditor 重建（不入包）。 */
const PRESET_ROLES = ['rdd-pm', 'rdd-cto', 'rdd-ux', 'rdd-dev', 'rdd-qa', 'rdd-eval', 'rdd-pse', 'rdd-planner']

const SKILLS_VERSION = '1.1.0'
const PKG_NAME = '@coderrdd/rdd-skills'

/**
 * 技能目录排除集（唯一的不进包清单）：版本库 / 依赖 / OS 噪声。
 * 规则本身是「整目录搬 − 排除集」——新增文件默认随包，漏包只可能来自这里，
 * 不再需要每加一个文件回来改白名单（那正是 rdd-skills 漏 design-template.md /
 * ux_subagent.json / templates/ 的成因）。新增排除项要在这里显式登记。
 */
const SKILL_ENTRY_EXCLUDES = new Set(['.git', 'node_modules', '.DS_Store', 'Thumbs.db', 'desktop.ini'])

/** 目录遍历：返回 root 下全部文件（仓库根相对 POSIX 路径，已剔除排除集条目，排序稳定）。 */
const listEntries = root => {
  const out = []
  const walk = (dir, rel) => {
    for (const ent of readdirSync(dir, { withFileTypes: true })) {
      if (SKILL_ENTRY_EXCLUDES.has(ent.name)) continue
      const childRel = rel ? `${rel}/${ent.name}` : ent.name
      if (ent.isDirectory()) walk(join(dir, ent.name), childRel)
      else out.push(childRel)
    }
  }
  walk(root, '')
  return out.sort()
}

/** 技能包条目规则（单一真源，拷贝与校验共用）：rdd-engine 特例仅 SKILL.md，流程角色整目录。 */
const expectedSkillEntries = role => (role === 'rdd-engine' ? ['SKILL.md'] : listEntries(join(repoRoot, role)))

/** 角色 preset 的当前单源：dsh home patch 层（build-dsh-presets.mjs 生成）。 */
const PRESET_PATCH = join(repoRoot, 'dsh', 'presets', 'dsh-agent-presets.patch.yml')

/** 错误汇总里的名称列举：前 `limit` 个 + 总数尾注（S5 / S4 三处共用同一格式）。 */
const summarizeNames = (names, limit) =>
  `${names.slice(0, limit).join(' | ')}${names.length > limit ? ` ... (共 ${names.length})` : ''}`

/** 行内去缩进：仅当行以足够空格开头时剥离，正文自身的相对缩进原样保留。 */
const dedent = (line, spaces) => (line.startsWith(' '.repeat(spaces)) ? line.slice(spaces) : line)

/** 旧版 preset 产物文本的 provenance 头（agent.cordis.yml / preset.yml 同款）。 */
const LEGACY_PRESET_HEADER = [
  '# Derived from dsh/presets/dsh-agent-presets.patch.yml by scripts/build-skills-package.mjs.',
  '# 旧版用户级 preset 目录形态（$DSH_HOME/.agent-presets/<id>/）；DSH 0.2+ 改读 home patch 层。',
]

/** 把 patch 文本按 4 空格 `- id: preset-<role>` 行切成 role → 行数组（文件头丢弃）。 */
const splitPresetRows = text => {
  const rows = new Map()
  let current = null
  for (const line of text.replace(/\r\n/g, '\n').split('\n')) {
    const head = line.match(/^ {4}- id: preset-([a-z0-9-]+)$/)
    if (head !== null) {
      current = { id: head[1], lines: [] }
      rows.set(current.id, current)
      continue
    }
    if (current !== null) current.lines.push(line)
  }
  return rows
}

/** 定位一条 insert 行内的四个锚点（8 空格 config 字段 / plugins 行），缺失或乱序即 fail loud。 */
const presetFieldPositions = (id, lines) => {
  const positions = {}
  lines.forEach((line, index) => {
    if (positions.displayName === undefined && /^ {8}name: /.test(line)) positions.displayName = index
    if (positions.description === undefined && line === '        description: >-') positions.description = index
    if (positions.order === undefined && /^ {8}order: \d+$/.test(line)) positions.order = index
    if (positions.plugins === undefined && line === '        plugins:') positions.plugins = index
  })
  const shape = `preset-${id} 行（name/description/order/plugins 顺序或缩进变了？）`
  const readable = ['displayName', 'description', 'order', 'plugins'].every(key => positions[key] !== undefined)
  if (!readable) fail(`dsh/presets/dsh-agent-presets.patch.yml 的 ${shape} 无法机读——与 build-dsh-presets.mjs 的 renderPresetRow 布局脱钩`)
  if (!(positions.description < positions.order && positions.order < positions.plugins)) {
    fail(`dsh/presets/dsh-agent-presets.patch.yml 的 ${shape} 字段顺序异常`)
  }
  return positions
}

/** config.plugins 行树（10 空格）→ 旧版 agent.cordis.yml 文本（行树回到列 0）。 */
const renderLegacyAgentCordis = (id, lines, positions) => {
  const pluginLines = lines.slice(positions.plugins + 1).map(line => dedent(line, 10))
  while (pluginLines.length > 0 && pluginLines[pluginLines.length - 1].trim() === '') pluginLines.pop()
  if (pluginLines.length === 0) fail(`dsh/presets/dsh-agent-presets.patch.yml 的 preset-${id} 没有 plugins 行树`)
  return [...LEGACY_PRESET_HEADER, ...pluginLines, ''].join('\n')
}

/** name / description / order → 旧版 preset.yml 文本。 */
const renderLegacyPresetYml = (lines, positions) => {
  const displayName = lines[positions.displayName].slice('        name: '.length).trim()
  const descriptionLines = lines.slice(positions.description + 1, positions.order).map(line => dedent(line, 10))
  const order = lines[positions.order].match(/^ {8}order: (\d+)$/)[1]
  return [
    ...LEGACY_PRESET_HEADER,
    `name: ${displayName}`,
    'description: >-',
    ...descriptionLines.map(line => (line === '' ? '' : `  ${line}`)),
    `order: ${order}`,
    '',
  ].join('\n')
}

/**
 * 从 home patch 单文件还原「旧版用户级 preset 目录形态」。
 *
 * 背景：DSH 0.2.x 起 preset 走 home 级 patch 层（`<DSH_HOME>/cordis.patch.yml`），
 * 旧布局 `$DSH_HOME/.agent-presets/<id>/{agent.cordis.yml,preset.yml}` 已无读取方，
 * 仓内 `dsh/presets/<role>/` 也随之删除。但 install-rdd-skills.ps1 的分发契约
 * （clean-then-copy + 交接指引门 + 版本账本）仍以该目录形态为准，故打包时从 patch
 * 的 insert 行机械还原两份文件——单一真源仍是 patch，不落盘回 git、不另立第二源。
 *
 * 行树位置由 dsh-preset-generator 的 renderPresetRow 固定：4 空格 `- id: preset-<role>`、
 * 6 空格插件名、8 空格 config 字段、10 空格 plugins 子行。结构漂移即 fail loud。
 * @param {string} text - patch 文件原文。
 * @returns {Map<string, {meta: string, agent: string}>} role → 两份旧版产物文本。
 */
const parsePresetPatch = text => {
  const presets = new Map()
  for (const [id, row] of splitPresetRows(text)) {
    const positions = presetFieldPositions(id, row.lines)
    presets.set(id, {
      meta: renderLegacyPresetYml(row.lines, positions),
      agent: renderLegacyAgentCordis(id, row.lines, positions),
    })
  }
  return presets
}

// ---------------------------------------------------------------------------
// 1. preset 新鲜度（两种模式都需要；--check 委托给生成器的 --check）
// ---------------------------------------------------------------------------
try {
  execFileSync(`node ${checkMode ? 'scripts/build-dsh-presets.mjs --check' : 'scripts/build-dsh-presets.mjs'}`, {
    cwd: repoRoot,
    stdio: 'inherit',
    shell: true,
  })
} catch (err) {
  fail(`build-dsh-presets.mjs ${checkMode ? '--check' : ''} 失败: ${err.message}（preset 生成物与技能源不一致，先再生成）`)
}

// ---------------------------------------------------------------------------
// S1 技能源 junction fail-loud + S2 rdd-engine 子树约束
// ---------------------------------------------------------------------------
for (const role of SKILL_ROLES) {
  const dir = join(repoRoot, role)
  if (!existsSync(join(dir, 'SKILL.md'))) fail(`技能源缺少 SKILL.md: ${role}/`)
  let st
  try { st = lstatSync(dir) } catch { fail(`技能源目录不存在: ${role}/`) }
  if (st.isSymbolicLink()) fail(`技能源是 junction/符号链接: ${role}/（v1 junction 布局不支持打包——先落成真实目录）`)
  const nm = join(dir, 'node_modules')
  if (existsSync(nm)) fail(`技能源含 node_modules: ${role}/（不应存在，检查误装）`)
}
{
  const engineExtras = readdirSync(join(repoRoot, 'rdd-engine'), { withFileTypes: true })
    .filter(ent => ent.name !== 'SKILL.md' && ent.name !== 'references' && ent.name !== 'scripts' && ent.name !== 'package.json')
    .map(ent => ent.name)
  // 仓内 rdd-engine/ 同时是引擎包源（package.json/scripts/references 属引擎 tarball）；
  // 技能包只取 SKILL.md。这里只检查技能包将携带的部分，不约束引擎自身布局。
  if (engineExtras.length > 0) console.log(`note - rdd-engine 仓内额外内容不进技能包: ${engineExtras.join(', ')}`)
}

// ---------------------------------------------------------------------------
// 2. 组装 staging
// ---------------------------------------------------------------------------
const stagingRoot = checkMode ? mkdtempSync(join(tmpdir(), 'rdd-skills-check-')) : join(repoRoot, 'dist', 'skills-staging')
rmSync(stagingRoot, { recursive: true, force: true })
mkdirSync(join(stagingRoot, 'skills'), { recursive: true })
mkdirSync(join(stagingRoot, 'presets'), { recursive: true })

writeFileSync(join(stagingRoot, 'package.json'), JSON.stringify({
  name: PKG_NAME,
  version: SKILLS_VERSION,
  description: 'codeRDD skills and eight DSH presets. Requires the codeRDD engine and exploration bundle.',
  engines: { node: '>=22.19', dsh: '>=0.2.3-alpha.2' },
  dsh: { bundle: { patch: './presets/cordis.patch.yml' } },
  files: ['skills/', 'presets/'],
  repository: { type: 'git', url: 'git+https://github.com/YaphetHayate/codeRDD.git' },
  license: 'MIT',
}, null, 2) + '\n', 'utf8')

const copied = []
for (const role of SKILL_ROLES) {
  const dst = join(stagingRoot, 'skills', role)
  mkdirSync(dst, { recursive: true })
  if (role === 'rdd-engine') {
    // rdd-engine 特例（S2）：技能包只取 SKILL.md——协议文档经引擎定位链解析到
    // 引擎侧，与脚本同版本，不随包重复。
    copyFileSync(join(repoRoot, role, 'SKILL.md'), join(dst, 'SKILL.md'))
  } else {
    // 流程角色：源目录整目录搬 − 排除集。不再按 SKILL.md + references/ 白名单列举，
    // 这样技能根目录的模板（rdd-cto/*.md）、配置（rdd-ux/ux_subagent.json）、
    // 资产（rdd-ux/templates/）等默认随包，新增文件不需要回来改这个脚本。
    cpSync(join(repoRoot, role), dst, { recursive: true, filter: src => !SKILL_ENTRY_EXCLUDES.has(basename(src)) })
  }
  for (const rel of listEntries(dst)) copied.push(`skills/${role}/${rel}`)
}
if (!existsSync(PRESET_PATCH)) fail('preset 单源缺失: dsh/presets/dsh-agent-presets.patch.yml（先 node scripts/build-dsh-presets.mjs 生成）')
const presetEntries = parsePresetPatch(readFileSync(PRESET_PATCH, 'utf8'))
// DSH 0.2 loads this layer from the selected profile. Keep the old directories
// below for standalone consumers, without rewriting the user's home patch.
copyFileSync(PRESET_PATCH, join(stagingRoot, 'presets', 'cordis.patch.yml'))
for (const role of PRESET_ROLES) {
  const entry = presetEntries.get(role)
  if (entry === undefined) fail(`dsh/presets/dsh-agent-presets.patch.yml 缺少 preset-${role} 行——preset 生成物的角色集与本次打包不一致`)
  const dst = join(stagingRoot, 'presets', role)
  mkdirSync(dst, { recursive: true })
  writeFileSync(join(dst, 'agent.cordis.yml'), entry.agent, 'utf8')
  writeFileSync(join(dst, 'preset.yml'), entry.meta, 'utf8')
  copied.push(`presets/${role}/agent.cordis.yml`, `presets/${role}/preset.yml`)
}

// S5 源 → staging 完整性（两种模式共用）。方向：源码仓有 → 包里必须有，且逐字节
// 相同。这是防"拷贝规则再被收窄成白名单"的机械闸：若哪天 copy 又被改成挑文件，
// 这里立刻点名缺失文件，而不是等用户装完才发现 CTO 模板断链 / UX 模板缺席。
{
  let checked = 0
  const missing = []
  const differing = []
  for (const role of SKILL_ROLES) {
    const dstRoot = join(stagingRoot, 'skills', role)
    const actual = new Set(listEntries(dstRoot))
    for (const rel of expectedSkillEntries(role)) {
      if (!actual.has(rel)) { missing.push(`${role}/${rel}`); continue }
      if (!readFileSync(join(repoRoot, role, rel)).equals(readFileSync(join(dstRoot, rel)))) differing.push(`${role}/${rel}`)
      checked++
    }
  }
  const problems = [
    ...(missing.length > 0 ? [`${missing.length} 个源文件未进技能包: ${summarizeNames(missing, 10)}`] : []),
    ...(differing.length > 0 ? [`${differing.length} 个文件 staging 与源码仓不逐字节相同: ${summarizeNames(differing, 10)}`] : []),
  ]
  if (problems.length > 0) {
    fail(`S5 源 → staging 完整性失败——${problems.join('；')}。拷贝规则=整目录搬 − 排除集（${[...SKILL_ENTRY_EXCLUDES].join(', ')}），漏包只会来自规则被收窄或排除集扩大`)
  }
  console.log(`ok - S5 源 → staging 完整性: ${checked} 个技能文件逐字节一致`)
}

// staging 结构完整性（两种模式共用）
{
  const skillsDirs = readdirSync(join(stagingRoot, 'skills'))
  const presetDirs = readdirSync(join(stagingRoot, 'presets'), { withFileTypes: true }).filter(e => e.isDirectory()).map(e => e.name)
  if (skillsDirs.length !== 9 || !SKILL_ROLES.every(r => skillsDirs.includes(r))) fail(`staging skills/ 子树不完整: ${skillsDirs.join(', ')}`)
  if (presetDirs.length !== 8 || !PRESET_ROLES.every(r => presetDirs.includes(r))) fail(`staging presets/ 子树不完整: ${presetDirs.join(', ')}`)
  const engineSubtree = readdirSync(join(stagingRoot, 'skills', 'rdd-engine'))
  if (engineSubtree.length !== 1 || engineSubtree[0] !== 'SKILL.md') {
    fail(`skills/rdd-engine 子树必须仅含 SKILL.md（实际: ${engineSubtree.join(', ')}）——协议文档经引擎定位链解析，不随技能包重复`)
  }
  console.log(`ok - staging assembled: 9 skills + 8 presets (${copied.length} files)`)
}

if (checkMode) {
  rmSync(stagingRoot, { recursive: true, force: true })
  console.log('CHECK OK: rdd-skills staging structure + 源 → staging 完整性 + preset freshness verified')
  process.exit(0)
}

// ---------------------------------------------------------------------------
// 3. npm pack → 双产物 + 包内校验
// ---------------------------------------------------------------------------
const tmp = mkdtempSync(join(tmpdir(), 'rdd-skills-pack-'))
const npmCache = join(tmp, 'npm-cache')
mkdirSync(npmCache, { recursive: true })
try {
  const q = p => (/\s/.test(p) ? `"${p}"` : p)
  const expectedTarName = PKG_NAME.replace(/^@/, '').replace('/', '-') + `-${SKILLS_VERSION}.tgz`
  try {
    execFileSync(`npm.cmd pack --pack-destination ${q(tmp)}`, {
      cwd: stagingRoot,
      stdio: 'inherit',
      shell: true,
      env: { ...process.env, npm_config_cache: npmCache, npm_config_update_notifier: 'false' },
    })
  } catch (err) {
    fail(`npm pack 失败: ${err.message}`)
  }
  const produced = readdirSync(tmp).filter(f => f.endsWith('.tgz'))
  if (produced.length !== 1) fail(`npm pack 产物数量异常（${produced.length} 个 .tgz）: ${produced.join(', ')}`)
  if (produced[0] !== expectedTarName) fail(`tarball 文件名 '${produced[0]}' 与清单推导不符（预期 '${expectedTarName}'）`)
  const tarPath = join(tmp, produced[0])

  // 纯 node 解析 tar 成员（ustar 512 字节头遍历）
  const buf = gunzipSync(readFileSync(tarPath))
  const members = []
  {
    let off = 0
    while (off + 512 <= buf.length) {
      const header = buf.subarray(off, off + 512)
      if (header.every(b => b === 0)) break
      const name = header.subarray(0, 100).toString('utf8').replace(/\0.*/, '')
      const sizeField = header.subarray(124, 136).toString('utf8').replace(/[\0 ]/g, '')
      const size = parseInt(sizeField, 8) || 0
      const typeflag = String.fromCharCode(header[156] || 0x30)
      if (typeflag === '0' || typeflag === '\0') members.push(name)
      off += 512 + Math.ceil(size / 512) * 512
    }
  }
  for (const line of members) {
    if (!line.startsWith('package/')) fail(`包内出现非 package/ 前缀条目: ${line}`)
  }
  const files = members.map(l => l.replace(/^package\//, '')).filter(l => l !== '' && !l.endsWith('/'))
  // 契约成员 = staging 实际携带的每一个文件（不再只挑 9×SKILL.md + 9×agent.cordis.yml）
  // ——技能根目录的模板 / 配置 / templates/ 资产都算契约：staging 有而 tarball 缺
  // 就是这一次漏包事故的复发。
  const packaged = ['package.json']
  for (const sub of ['skills', 'presets']) {
    for (const rel of listEntries(join(stagingRoot, sub))) packaged.push(`${sub}/${rel}`)
  }
  const missingMembers = packaged.filter(rel => !files.includes(rel))
  if (missingMembers.length > 0) {
    fail(`tarball 缺少 ${missingMembers.length} 个 staging 成员: ${summarizeNames(missingMembers, 8)}`)
  }
  if (files.some(f => f.startsWith('skills/rdd-engine/references/'))) {
    fail('tarball 泄漏 skills/rdd-engine/references/——协议文档必须经引擎定位链解析（与脚本同版本）')
  }

  const outDir = join(repoRoot, 'dist', 'skills')
  mkdirSync(outDir, { recursive: true })
  copyFileSync(tarPath, join(outDir, 'rdd-skills.tgz'))
  copyFileSync(tarPath, join(outDir, `rdd-skills-${SKILLS_VERSION}.tgz`))
  const kb = Math.round(statSync(tarPath).size / 1024)
  console.log(`built: dist/skills/rdd-skills.tgz + rdd-skills-${SKILLS_VERSION}.tgz (${kb} kB, ${files.length} files)`)
}
finally {
  rmSync(tmp, { recursive: true, force: true })
}
