// DEV self-test for the interaction-prototype default contract
// (archive 2026-12-11-ux-flow-sequencing-gates, requirement ux-interaction-prototype-default).
//
// 覆盖 rdd-ux/templates/interaction-prototype.html 与产出方法文档的静态契约
// （设计要求：零外部网络 / 含 viewport / 状态切换 ≥2 / 加载·失败·恢复三类语义 /
//   反馈与返回路径 / 灰阶约束）——与 QA TC-012 同源判据、不同层级：
// 本测试只做静态断言、给 DEV 毫秒级快速反馈，不产验收结论（验收以 QA 套件为准）。
//
// 仅用 Node 内置模块（node:fs / node:path / node:url / node:assert 的替代断言），零 npm。
// 运行：node rdd-engine/tests/test-ux-interaction-prototype.mjs
// 退出码：0 = 全部通过；1 = 存在失败。

import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { dirname, join } from 'node:path'

const HERE = dirname(fileURLToPath(import.meta.url))
const TEMPLATE_PATH = join(HERE, '..', '..', 'rdd-ux', 'templates', 'interaction-prototype.html')
const METHOD_PATH = join(HERE, '..', '..', 'rdd-ux', 'references', 'interaction-prototype.md')

const results = []
function check(cond, name, detail = '') {
  const ok = Boolean(cond)
  results.push({ name, ok })
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${ok ? '' : `   ${detail}`}`)
}

const html = readFileSync(TEMPLATE_PATH, 'utf8')
const method = readFileSync(METHOD_PATH, 'utf8')

// ---------------------------------------------------------------------------
// A 组 · 打开即用（零外部网络 / 零构建 / 零本地服务 / 可直接打开）
// ---------------------------------------------------------------------------
const externalDependency = /(?:src|href)\s*=\s*["']https?:\/\/|url\(\s*["']?https?:\/\/|@import[^;]{0,80}https?:\/\/|fetch\(\s*["']https?:\/\//i
const buildDependency = /(?:npm\s+(?:install|run)|webpack|vite\s+build|yarn\s+(?:dev|build)|localhost:\d+|启动本地服务)/i

check(!externalDependency.test(html), 'A1 模板零外部网络依赖（无 http(s) 的 src / href / url() / @import / fetch 外链）', (html.match(externalDependency) || [''])[0])
check(!buildDependency.test(html), 'A2 模板零构建 / 零本地服务字样（不依赖 npm / webpack / vite / yarn / localhost）', (html.match(buildDependency) || [''])[0])
check(/<meta[^>]+name=["']viewport["']/i.test(html), 'A3 模板含 viewport meta（浏览器可直接打开）', '')
check(/^<!DOCTYPE html>/i.test(html.trim()), 'A4 模板是独立 HTML 单文件（内联样式与脚本）', '')
check(!/<link\b[^>]*rel=["']stylesheet["']/i.test(html), 'A5 模板无外链样式表引用（样式全部内联）', '')
check(!/<script\b[^>]*\bsrc\s*=/i.test(html), 'A6 模板无外链脚本（脚本全部内联）', '')

// ---------------------------------------------------------------------------
// B 组 · 主流程可点通（交互控制可点）
// ---------------------------------------------------------------------------
const interactiveCount = (html.match(/onclick\s*=|addEventListener\s*\(|<a\s[^>]*href\s*=\s*["']#/gi) || []).length
check(interactiveCount >= 2, 'B1 模板含 ≥2 个交互控制（onclick / addEventListener / 锚点跳转）', `count=${interactiveCount}`)
check(/function\s+showState\s*\(/.test(html), 'B2 模板含状态切换函数 showState（状态由脚本驱动、非静态说明页）', '')
check(/onclick="submitTask\(\)"/.test(html), 'B3 模板主操作按钮可点（主流程可前进）', '')

// ---------------------------------------------------------------------------
// C 组 · 关键状态可触发或切换（≥2 状态取值 + 加载 / 失败 / 恢复三类语义）
// ---------------------------------------------------------------------------
const stateValues = [
  ...new Set(
    [...html.matchAll(/data-(?:state|step|view|screen|panel|scene)\s*=\s*["']([^"']+)["']/gi)].map((m) => m[1]),
  ),
]
check(stateValues.length >= 2, 'C1 模板状态取值 ≥2（data-state 可切换，不是单屏静态页）', `values=${stateValues.join('/')}`)
check(stateValues.includes('loading'), 'C2 模板含「加载中」状态区块（data-state="loading"）', `values=${stateValues.join('/')}`)
check(/加载中|处理中|正在(?:处理|支付|提交)|loading/i.test(html), 'C3 模板含「加载中 / 处理中」语义', '')
check(/失败|错误|异常|校验|error|invalid/i.test(html), 'C4 模板含「失败 / 错误 / 校验」语义', '')
check(/重试|恢复|retry/i.test(html), 'C5 模板含「重试 / 恢复」语义', '')
check(/data-state="failure"/.test(html) && /data-state="retrying"/.test(html) && /data-state="success"/.test(html), 'C6 模板含「失败 → 恢复中 → 成功」可走通路径', `values=${stateValues.join('/')}`)

// ---------------------------------------------------------------------------
// D 组 · 反馈元素与返回路径
// ---------------------------------------------------------------------------
check(/role=["'](?:alert|status)["']|aria-live/i.test(html), 'D1 模板含反馈元素（role=alert / role=status / aria-live）', '')
check(/返回|重试|更换方式|关闭|取消/.test(html), 'D2 模板每态都有返回 / 重试 / 更换方式等返回路径词', '')
const stateBlocks = [...html.matchAll(/<section\s+data-state="[^"]+"[\s\S]*?<\/section>/gi)].map((m) => m[0])
check(stateBlocks.length >= 4, 'D3 模板状态区块 ≥4 个（可覆盖默认 / 加载 / 失败 / 恢复）', `blocks=${stateBlocks.length}`)
const blocksWithoutReturn = stateBlocks.filter((b) => !/返回|重试|更换方式|返回起点|关闭|取消/.test(b))
check(blocksWithoutReturn.length === 0, 'D4 每个状态区块都带返回路径（无死胡同状态）', `missing=${blocksWithoutReturn.length}`)

// ---------------------------------------------------------------------------
// E 组 · 灰阶约束（去风格化，不表达品牌配色 / 质感 / 插画）
// ---------------------------------------------------------------------------
const hexColors = [...new Set((html.match(/#[0-9a-fA-F]{6}\b|#[0-9a-fA-F]{3}\b/g) || []).map((c) => c.toLowerCase()))]
const nonNeutral = hexColors.filter((hex) => {
  const raw = hex.slice(1)
  const full = raw.length === 3 ? raw.split('').map((c) => c + c).join('') : raw
  const r = parseInt(full.slice(0, 2), 16)
  const g = parseInt(full.slice(2, 4), 16)
  const b = parseInt(full.slice(4, 6), 16)
  return !(r === g && g === b)
})
check(nonNeutral.length === 0, 'E1 模板全部色值为中性灰阶（R=G=B，无品牌彩色）', `nonNeutral=${nonNeutral.join(',')}`)
check(!/\b(?:rgb|rgba|hsl|hsla)\s*\(/i.test(html), 'E2 模板不使用 rgb / hsl 彩色声明（只用中性灰阶 Token）', '')
check(!/<img\b/i.test(html), 'E3 模板不含图片 / 插画元素（去风格化线框）', '')
check(!/font-family[^;]*(?:https?:|\.woff|\.ttf)/i.test(html), 'E4 模板不依赖外部字体文件（系统字体栈）', '')

// ---------------------------------------------------------------------------
// F 组 · 产出方法文档与落点契约（静态锚，供 DEV 快速反馈）
// ---------------------------------------------------------------------------
const methodKeys = [
  ['默认必交', 'F1 方法文档写明交互方案默认必交可点低模'],
  ['白名单', 'F3 方法文档写明退回白名单'],
  ['打开即用', 'F4 方法文档写明门槛①打开即用'],
  ['主流程可点通', 'F5 方法文档写明门槛②主流程可点通'],
  ['可触发或切换', 'F6 方法文档写明门槛③关键状态可触发或切换'],
  ['精简文本补充', 'F7 方法文档写明门槛④精简文本补充'],
  ['注明原因', 'F8 方法文档写明未演示项逐条注明原因'],
  ['不得静默省略', 'F9 方法文档写明不得静默省略'],
  ['design/prototypes/', 'F10 方法文档写明运行期产物落 design/prototypes/'],
  ['实质结构分歧', 'F11 方法文档写明实质结构分歧才出 2 份'],
  ['1 份', 'F12 方法文档写明路径明确默认 1 份'],
  ['不写入', 'F13 方法文档写明低模不写入视觉稿体系'],
]
for (const [key, name] of methodKeys) check(method.includes(key), name, `missing="${key}"`)

// 文本清单仅作补充（允许 Markdown 强调标记穿插，按近距离共现判定）
check(/文本清单[^\n]{0,24}仅作补充/.test(method), 'F2 方法文档写明文本清单仅作补充', '')

// 模板顶部定位声明：过程产物 / 不是视觉稿（防止模板被当成视觉稿）
check(/过程产物/.test(html) && /不是视觉稿|非视觉稿/.test(html), 'F14 模板顶部声明「过程产物 / 不是视觉稿」定位', '')

// ---------------------------------------------------------------------------
// 执行
// ---------------------------------------------------------------------------
const failed = results.filter((r) => !r.ok).length
console.log('')
console.log(`RESULT: pass=${results.length - failed} fail=${failed} total=${results.length}`)
if (failed > 0) {
  for (const r of results.filter((x) => !x.ok)) console.log(`  FAILED  ${r.name}`)
  process.exit(1)
}
console.log('OK')
