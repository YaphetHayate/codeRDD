// DEV self-test for the #3 comparison mode gallery contract
// (archive 2026-12-07-ux-design-skill-injection, requirement skill-comparison-mode).
//
// 覆盖 rdd-ux/templates/mockup-gallery.html 的对照模式契约（设计要求三组断言）：
//   A 对照 manifest：配对容器存在且恰含 2 张 .variant / 对照卡不可选（无 data-action="pick"）
//     且带「对照 · 无 skill」徽标 / 配对卡带「受 <during_generation> 工艺规则约束」/
//     悬空 pair 不丢卡；
//   B off 态 manifest（无 pair、无 skill）：渲染输出与改模板前的模板逐字节一致
//     —— 基线在测试内冻结（OFF_BASELINE 由改模板前的同一 harness 生成，勿手改）；
//   C 静态锚：真值守卫逐字 `v.skill && v.skill.during_generation`、禁 `v.skill ||` 与
//     `!v.skill`、模板含 `pair` 分组标记；
//   D 模型徽标契约（#4）：多模型批次逐稿徽标 / 对照稿与配对稿一致 / 未知与派生与跟随会话口径；
//   E 批次对比类型横幅契约（#5）：方向对比批「方向对比 · 同模型 <baseline>」/ 模型对比批
//     「模型对比 · 同方向 <baseline>」/ 字段驱动（两批文本不同）/ 无 comparison 时横幅 hidden
//     且 #gallery 与冻结基线逐字节一致 / 混合批次与不可解析形态零残留。
//
// 仅用 Node 内置模块（node:vm / node:fs / node:path / node:url / node:assert），零 npm。
// 运行：node rdd-engine/tests/test-ux-mockup-gallery.mjs
// 退出码：0 = 全部通过；1 = 存在失败。

import { readFileSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { dirname, join } from 'node:path'
import vm from 'node:vm'

const HERE = dirname(fileURLToPath(import.meta.url))
const TEMPLATE_PATH = join(HERE, '..', '..', 'rdd-ux', 'templates', 'mockup-gallery.html')

const results = []
function assertTrue(cond, name, detail = '') {
  const ok = Boolean(cond)
  results.push({ name, ok })
  console.log(`${ok ? 'PASS' : 'FAIL'}  ${name}${ok ? '' : `   ${detail}`}`)
}

// ---------------------------------------------------------------------------
// 最小 DOM 桩（只需 getElementById / createElement / querySelectorAll /
// addEventListener / readyState；init() 同步执行、readManifest 走内嵌 script、
// 微任务后读 gallery.innerHTML）
// ---------------------------------------------------------------------------
function makeElement(id) {
  const el = {
    id,
    textContent: '',
    innerHTML: '',
    className: '',
    style: {},
    classList: {
      add() {},
      remove() {},
      toggle() {},
      contains() {
        return false
      },
    },
    addEventListener() {},
    getAttribute() {
      return null
    },
    setAttribute() {},
    querySelector() {
      return null
    },
    querySelectorAll() {
      return []
    },
    closest() {
      return null
    },
    appendChild() {},
    replaceWith() {},
  }
  return el
}

function makeDocument(manifestJson) {
  const nodes = new Map()
  const get = (id) => {
    if (!nodes.has(id)) nodes.set(id, makeElement(id))
    return nodes.get(id)
  }
  const manifestNode = get('rdd-manifest')
  manifestNode.textContent = manifestJson
  return {
    readyState: 'complete',
    getElementById: (id) => get(id),
    createElement: (tag) => {
      const el = makeElement(tag)
      Object.defineProperty(el, 'firstElementChild', { get: () => makeElement('child') })
      return el
    },
    querySelector: () => null,
    querySelectorAll: () => [],
    addEventListener() {},
    documentElement: makeElement('html'),
    body: makeElement('body'),
  }
}

function extractInlineScript(html) {
  const m = html.match(/^<script>\r?\n([\s\S]*?)\r?\n<\/script>/m)
  if (!m) throw new Error('模板中未找到内联 <script> 主脚本块')
  return m[1]
}

// 用模板渲染一个 manifest，返回 gallery 的 innerHTML（模板的唯一可观测渲染面）
async function renderGallery(manifest) {
  return (await renderManifest(manifest)).galleryHtml
}

// 完整观测面：gallery 渲染 + 顶部批次对比类型横幅（#5 契约的独立元素）
async function renderManifest(manifest) {
  const template = readFileSync(TEMPLATE_PATH, 'utf8')
  const script = extractInlineScript(template)
  const document = makeDocument(JSON.stringify(manifest))
  const sandbox = {
    console,
    document,
    location: { protocol: 'file:' },
    fetch: () => Promise.reject(new Error('test harness: fetch 不可用（应走内嵌 manifest）')),
    CSS: { escape: (s) => String(s) },
  }
  sandbox.window = { CSS: sandbox.CSS, document, location: sandbox.location }
  sandbox.globalThis = sandbox
  vm.createContext(sandbox)
  vm.runInContext(script, sandbox, { filename: 'mockup-gallery-inline.js' })
  await new Promise((resolve) => setImmediate(resolve))
  const banner = document.getElementById('comparison-banner')
  return {
    galleryHtml: document.getElementById('gallery').innerHTML,
    bannerText: String(banner.textContent || ''),
    bannerHidden: banner.hidden === true,
    bannerHtml: String(banner.innerHTML || ''),
  }
}

// ---------------------------------------------------------------------------
// HTML 切片助手（结构断言不引第三方解析器）
// ---------------------------------------------------------------------------
function indexOfCard(html, id) {
  const marker = `data-id="${id}"`
  const at = html.indexOf(marker)
  if (at < 0) return -1
  const start = html.lastIndexOf('<section', at)
  return start < 0 ? -1 : start
}

function cardSlice(html, id) {
  const start = indexOfCard(html, id)
  if (start < 0) return ''
  const end = html.indexOf('</section>', start)
  return end < 0 ? '' : html.slice(start, end + '</section>'.length)
}

function countCards(text) {
  return (text.match(/<section class="variant/g) || []).length
}

// ---------------------------------------------------------------------------
// 夹具 manifest
// ---------------------------------------------------------------------------
// off 态（未初始化 / off / 对照关闭）：无 skill、无 pair —— 渲染须与改模板前逐字节一致
const OFF_MANIFEST = {
  title: '登录页改版 方案对比',
  hint: '选择最满意的方案后，在会话中告知 UX（如"选 B"）',
  variants: [
    {
      id: 'a',
      name: 'A · 信息优先',
      desc: '密集网格、蓝灰工具感',
      type: 'html',
      src: 'direction-a.html',
      focus: 'info-density',
      base: 'base/shop-16x9.png',
    },
    { id: 'b', name: 'B · 任务优先', desc: '聚焦主操作区', type: 'html', src: 'direction-b.html', focus: 'task-focus' },
    {
      id: 'c',
      name: 'C · 体验优先',
      desc: '大留白、渐变质感',
      type: 'image',
      src: 'images/direction-c.png',
      focus: 'expressive',
    },
  ],
}

const SKILL_A = {
  during_generation: 'frontend-design',
  pre_brief: 'ui-ux-pro-max',
  rulesets: {
    'frontend-design': '1.0.0@c82f95bc9d46711013adb11f692bcd915f559ce0',
    'ui-ux-pro-max': '1.0.0@ad81b313fe9708039bde40a286605540bab736e9',
  },
  source: 'policy',
}

// 对照态：a 与 a-control 成对；b-control 的 pair 悬空（指向不存在的 id）
const COMPARISON_MANIFEST = {
  title: '登录页改版 方案对比（对照验证）',
  hint: '对照稿（无 skill）仅作参照，不参与选择',
  variants: [
    {
      id: 'a',
      name: 'A · 信息优先',
      desc: '密集网格、蓝灰工具感',
      type: 'html',
      src: 'direction-a.html',
      focus: 'info-density',
      skill: SKILL_A,
    },
    {
      id: 'a-control',
      name: 'A · 对照（无 skill）',
      desc: '留白更松、模板味更重',
      type: 'html',
      src: 'control-a.html',
      focus: '对照',
      pair: 'a',
      skill: { during_generation: '', pre_brief: '', rulesets: {}, source: 'control' },
    },
    {
      id: 'b',
      name: 'B · 任务优先',
      desc: '聚焦主操作区',
      type: 'html',
      src: 'direction-b.html',
      focus: 'task-focus',
      skill: { ...SKILL_A, during_generation: 'frontend-design' },
    },
    {
      id: 'b-control',
      name: 'B · 对照（无 skill）',
      desc: '悬空 pair 的对照稿',
      type: 'html',
      src: 'control-b.html',
      focus: '对照',
      pair: 'ghost',
      skill: { during_generation: '', pre_brief: '', rulesets: {}, source: 'control' },
    },
  ],
}

// 冻结基线：OFF_MANIFEST 在**改模板前**的模板上的 gallery.innerHTML（逐字节）
const OFF_BASELINE = [
  "<section class=\"variant\" data-id=\"a\"><div class=\"variant-head\"><h2 class=\"variant-name\">A · 信息优先",
  " <span class=\"badge\">info-density</span></h2><p class=\"variant-desc\">密集网格、蓝灰工具感</p></div><div cl",
  "ass=\"variant-media\"><span class=\"media-tag\">方案 · after</span><iframe src=\"direction-a.html\" titl",
  "e=\"A · 信息优先\" loading=\"lazy\" referrerpolicy=\"no-referrer\"></iframe></div><div class=\"variant-foot",
  "\"><span class=\"meta\">素材：html · 有基底</span><span class=\"tools\"><button class=\"base-toggle\" data-ac",
  "tion=\"base\" title=\"切换 基底(before) / 方案(after)\">对比基底</button><a class=\"open\" href=\"direction-a.htm",
  "l\" target=\"_blank\" rel=\"noopener\" title=\"新窗口全屏查看本稿\">独立打开 ↗</a><button class=\"pick\" data-action=\"",
  "pick\">选择此方案</button></span></div></section><section class=\"variant\" data-id=\"b\"><div class=\"vari",
  "ant-head\"><h2 class=\"variant-name\">B · 任务优先 <span class=\"badge\">task-focus</span></h2><p class=\"",
  "variant-desc\">聚焦主操作区</p></div><div class=\"variant-media\"><iframe src=\"direction-b.html\" title=\"B",
  " · 任务优先\" loading=\"lazy\" referrerpolicy=\"no-referrer\"></iframe></div><div class=\"variant-foot\"><s",
  "pan class=\"meta\">素材：html</span><span class=\"tools\"><a class=\"open\" href=\"direction-b.html\" targe",
  "t=\"_blank\" rel=\"noopener\" title=\"新窗口全屏查看本稿\">独立打开 ↗</a><button class=\"pick\" data-action=\"pick\">选择",
  "此方案</button></span></div></section><section class=\"variant\" data-id=\"c\"><div class=\"variant-head",
  "\"><h2 class=\"variant-name\">C · 体验优先 <span class=\"badge\">expressive</span></h2><p class=\"variant-",
  "desc\">大留白、渐变质感</p></div><div class=\"variant-media is-image\"><img src=\"images/direction-c.png\" al",
  "t=\"C · 体验优先\"></div><div class=\"variant-foot\"><span class=\"meta\">素材：image</span><span class=\"tool",
  "s\"><a class=\"open\" href=\"images/direction-c.png\" target=\"_blank\" rel=\"noopener\" title=\"新窗口全屏查看本稿",
  "\">独立打开 ↗</a><button class=\"pick\" data-action=\"pick\">选择此方案</button></span></div></section>",
].join('')

// ---------------------------------------------------------------------------
// A 组 · 对照 manifest 渲染
// ---------------------------------------------------------------------------
async function runComparisonGroup() {
  const html = await renderGallery(COMPARISON_MANIFEST)

  const groupAt = html.indexOf('pair-group" data-pair="a"')
  assertTrue(groupAt >= 0, 'A1 存在配对容器（pair-group，data-pair 指向配对方向稿 id）', html.slice(0, 200))

  const aAt = indexOfCard(html, 'a')
  const ctlAt = indexOfCard(html, 'a-control')
  assertTrue(
    groupAt >= 0 && aAt > groupAt && ctlAt > aAt,
    'A2 配对容器内方向稿在前、对照稿紧随其后（同容器并排）',
    `group=${groupAt} a=${aAt} control=${ctlAt}`,
  )

  const controlCard = cardSlice(html, 'a-control')
  const pairCard = cardSlice(html, 'a')
  const groupCardCount = countCards(html.slice(groupAt, ctlAt + controlCard.length))
  assertTrue(groupCardCount === 2, 'A3 配对容器恰含 2 张完整 .variant 卡', `count=${groupCardCount}`)
  assertTrue(
    controlCard.length > 0 && !controlCard.includes('data-action="pick"'),
    'A4 对照卡不渲染「选择此方案」（不进入定稿候选、不可选）',
    controlCard.slice(0, 200),
  )
  assertTrue(controlCard.includes('对照 · 无 skill'), 'A5 对照卡徽标「对照 · 无 skill」', controlCard.slice(0, 300))
  assertTrue(/class="variant[^"]*is-control/.test(controlCard), 'A6 对照卡带 is-control 类（虚线中性边框区分）', controlCard.slice(0, 120))
  assertTrue(controlCard.includes('独立打开'), 'A7 对照卡保留「独立打开 ↗」', '')
  assertTrue(
    pairCard.includes('受 frontend-design 工艺规则约束'),
    'A8 配对（带 skill）卡徽标「受 frontend-design 工艺规则约束」',
    pairCard.slice(0, 300),
  )
  assertTrue(
    pairCard.includes('data-action="pick"') && !/is-control/.test(pairCard.slice(0, 120)),
    'A9 配对稿仍可「选择此方案」且非对照卡样式',
    pairCard.slice(0, 160),
  )

  const headEnd = html.indexOf('<section', groupAt)
  const groupHead = headEnd > groupAt ? html.slice(groupAt, headEnd) : ''
  assertTrue(
    groupHead.includes('同一方向简报') && groupHead.includes('并排'),
    'A10 配对容器顶部说明带「同一方向简报 · 同一模型」+ 并排 / 叠放切换',
    groupHead.slice(0, 300),
  )

  assertTrue(countCards(html) === COMPARISON_MANIFEST.variants.length, 'A11 悬空 pair 的对照稿不丢卡（卡片总数 = variants 总数）', `count=${countCards(html)}`)
  assertTrue(indexOfCard(html, 'b-control') >= 0, 'A12 悬空 pair（指向不存在 id）按独立对照卡渲染', '')
}

// ---------------------------------------------------------------------------
// B 组 · off 态零残留（逐字节）
// ---------------------------------------------------------------------------
async function runOffBaselineGroup() {
  const html = await renderGallery(OFF_MANIFEST)
  assertTrue(
    html === OFF_BASELINE,
    'B1 off 态 manifest（无 pair / 无 skill）渲染与改模板前逐字节一致（判据 1 零残留）',
    `expected ${OFF_BASELINE.length} bytes / actual ${html.length} bytes; first diff at ${firstDiff(
      OFF_BASELINE,
      html,
    )}`,
  )
  assertTrue(!html.includes('pair-group') && !html.includes('is-control'), 'B2 off 态无配对容器、无对照卡', '')
  assertTrue(!html.includes('工艺规则约束') && !html.includes('对照 · 无 skill'), 'B3 off 态无 skill / 对照徽标', '')
}

function firstDiff(a, b) {
  const n = Math.min(a.length, b.length)
  for (let i = 0; i < n; i += 1) if (a[i] !== b[i]) return i
  return n
}

// ---------------------------------------------------------------------------
// C 组 · 静态锚
// ---------------------------------------------------------------------------
function runStaticGroup() {
  const src = readFileSync(TEMPLATE_PATH, 'utf8')
  assertTrue(
    src.includes('v.skill && v.skill.during_generation'),
    'C1 模板含真值守卫逐字 `v.skill && v.skill.during_generation`（QA TC-002c 锚）',
    '',
  )
  assertTrue(!src.includes('v.skill ||'), 'C2 模板不含 `v.skill ||`（禁用的非真值守卫写法）', '')
  assertTrue(!src.includes('!v.skill'), 'C3 模板不含 `!v.skill`（禁用的否定守卫写法）', '')
  assertTrue(src.toLowerCase().includes('pair'), 'C4 模板含 pair 分组标记（QA TC-013b 锚）', '')
  assertTrue(src.includes('v.skill.source === \'control\''), 'C5 对照判定 `v.skill && v.skill.source === \'control\'`', '')
}

// ---------------------------------------------------------------------------
// D 组 · 模型徽标契约（#4 视觉稿模型标注）
// ---------------------------------------------------------------------------
function modelVariant(id, provider, model, extra = {}) {
  return {
    id,
    name: `方向 ${id.toUpperCase()}`,
    desc: '模型留痕夹具',
    type: 'html',
    src: `${id}.html`,
    model: { provider, model },
    ...extra,
  }
}

function badgeTexts(html, id) {
  const slice = cardSlice(html, id)
  const re = /<span\b[^>]*class="[^"]*\bbadge\b[^"]*"[^>]*>([\s\S]*?)<\/span>/gi
  return [...slice.matchAll(re)].map((m) => m[1].trim())
}

function hasModelBadge(html, id, provider, model) {
  const want = `${provider}/${model}`
  return badgeTexts(html, id).some((text) => text.includes(want))
}

function hasExactBadge(html, id, want) {
  return badgeTexts(html, id).some((text) => text === want)
}

async function runModelBadgeDistinctGroup() {
  const manifest = {
    title: '多模型批次',
    variants: [
      modelVariant('a', 'deepseek-official', 'deepseek-v4-pro'),
      modelVariant('b', 'moonshot', 'kimi-k2'),
      modelVariant('c', 'openrouter', 'qwen3-max'),
    ],
  }
  const html = await renderGallery(manifest)
  const expect = [
    ['a', 'deepseek-official', 'deepseek-v4-pro'],
    ['b', 'moonshot', 'kimi-k2'],
    ['c', 'openrouter', 'qwen3-max'],
  ]
  const missing = expect.filter(([id, provider, model]) => !hasModelBadge(html, id, provider, model))
  assertTrue(missing.length === 0, 'D1 多模型批次每卡显示自己的 provider/model-id（不编造、不张冠李戴）', `缺标注：${missing.map((x) => x[0]).join(',')}`)
  const crossed = expect.filter(([id, provider, model]) =>
    expect.some(([otherId, otherProvider, otherModel]) => otherId !== id && hasModelBadge(html, id, otherProvider, otherModel)),
  )
  assertTrue(crossed.length === 0, 'D2 多稿混合各卡不出现其他稿的模型（无跨稿串号）', `串号：${crossed.map((x) => x[0]).join(',')}`)
}

async function runModelBadgeBoundaryGroup() {
  const same = await renderGallery({
    variants: [
      modelVariant('a', 'deepseek-official', 'deepseek-v4-pro'),
      modelVariant('b', 'deepseek-official', 'deepseek-v4-pro'),
      modelVariant('c', 'deepseek-official', 'deepseek-v4-pro'),
    ],
  })
  const sameMissing = ['a', 'b', 'c'].filter((id) => !hasModelBadge(same, id, 'deepseek-official', 'deepseek-v4-pro'))
  assertTrue(sameMissing.length === 0, 'D3 同批全同模型每卡仍显示模型（不因相同而省略/折叠）', `缺标注：${sameMissing.join(',')}`)

  const pair = await renderGallery({
    variants: [
      modelVariant('a', 'deepseek-official', 'deepseek-v4-pro'),
      modelVariant('a-control', 'deepseek-official', 'deepseek-v4-pro', {
        pair: 'a',
        skill: { during_generation: '', pre_brief: '', rulesets: {}, source: 'control' },
      }),
    ],
  })
  const mainBadge = badgeTexts(pair, 'a').filter((text) => text.includes('deepseek-official'))
  const ctrlBadge = badgeTexts(pair, 'a-control').filter((text) => text.includes('deepseek-official'))
  assertTrue(mainBadge.join('|') === ctrlBadge.join('|') && mainBadge.length > 0, 'D4 对照稿与配对稿模型徽标逐字一致（差异只归因 skill）', `main=${mainBadge.join(',')} control=${ctrlBadge.join(',')}`)

  const unknownText = '未知（运行时未暴露）'
  const mixed = await renderGallery({
    variants: [
      modelVariant('a', 'deepseek-official', 'deepseek-v4-pro'),
      modelVariant('b', '', '', { model: { provider: '', model: unknownText, unknown: true } }),
    ],
  })
  const knownOk = hasModelBadge(mixed, 'a', 'deepseek-official', 'deepseek-v4-pro') && !badgeTexts(mixed, 'a').some((t) => t.includes('未知'))
  const unknownOk = hasExactBadge(mixed, 'b', unknownText) && !hasModelBadge(mixed, 'b', 'deepseek-official', 'deepseek-v4-pro')
  assertTrue(knownOk && unknownOk, 'D5 混合批次逐稿如实：可解析稿标自己模型、不可解析稿显式「未知（运行时未暴露）」', `knownOk=${knownOk} unknownOk=${unknownOk}`)

  const derived = await renderGallery({
    variants: [modelVariant('a', '', '', { model: { source: 'derived', derived_from: ['openrouter/qwen3-max', 'moonshot/kimi-k2'] } })],
  })
  assertTrue(hasExactBadge(derived, 'a', 'UX 整合（源稿模型 openrouter/qwen3-max、moonshot/kimi-k2）'), 'D6 UX 整合派生稿标注「UX 整合（源稿模型 X）」并列出全部源稿模型', JSON.stringify(badgeTexts(derived, 'a')))

  const inherit = await renderGallery({ variants: [modelVariant('a', '', '', { model: { source: 'inherit' } })] })
  assertTrue(hasExactBadge(inherit, 'a', '跟随会话模型'), 'D7 inherit 且运行时未暴露具体路由时显示「跟随会话模型」', JSON.stringify(badgeTexts(inherit, 'a')))

  const shorthand = await renderGallery({ variants: [modelVariant('a', '', '', { model: 'openrouter/qwen3-max' })] })
  assertTrue(hasExactBadge(shorthand, 'a', 'openrouter/qwen3-max'), 'D8 支持「provider/model-id」字符串简写形态', JSON.stringify(badgeTexts(shorthand, 'a')))

  const noModel = await renderGallery({ variants: [modelVariant('a', '', '', { model: undefined })] })
  const modelCount = badgeTexts(noModel, 'a').filter((text) => /^[A-Za-z0-9._-]+\/[A-Za-z0-9._-]+$/.test(text)).length
  assertTrue(modelCount === 0, 'D9 无 model 的旧 manifest 不渲染模型徽标（零残留）', JSON.stringify(badgeTexts(noModel, 'a')))
}

function runModelBadgeStaticGroup() {
  const src = readFileSync(TEMPLATE_PATH, 'utf8')
  assertTrue(/v\.model\b/.test(src) && !src.includes('v.model ||'), 'D10 模型徽标用真值守卫读取 v.model（禁 `v.model ||` 写法）', '')
  assertTrue(!/deepseek|kimi|qwen|gpt-|claude|gemini/i.test(src), 'D11 模板不含硬编码模型字面量（模型值只能来自每稿留痕）', '')
  assertTrue(src.includes('未知（运行时未暴露）') && src.includes('跟随会话模型') && src.includes('UX 整合（源稿模型'), 'D12 模板含未知 / 跟随会话 / 派生稿三类展示口径', '')
}

// ---------------------------------------------------------------------------
// E 组 · 批次对比类型横幅契约（#5 派遣对比口径：方向对比同模型 / 模型对比同方向）
// ---------------------------------------------------------------------------
function batchManifest(comparison) {
  return {
    title: '批次对比类型夹具',
    comparison,
    variants: [
      modelVariant('a', 'deepseek-official', 'deepseek-v4-pro'),
      modelVariant('b', 'deepseek-official', 'deepseek-v4-pro'),
      modelVariant('c', 'moonshot', 'kimi-k2'),
    ],
  }
}

async function runComparisonBannerGroup() {
  const dir = await renderManifest(batchManifest({ type: 'direction', baseline: 'deepseek-official/deepseek-v4-pro' }))
  assertTrue(
    !dir.bannerHidden && dir.bannerText === '方向对比 · 同模型 deepseek-official/deepseek-v4-pro',
    'E1 方向对比批顶部横幅「方向对比 · 同模型 <baseline>」，baseline 取自 manifest 字段',
    `text="${dir.bannerText}" hidden=${dir.bannerHidden}`,
  )

  const model = await renderManifest(batchManifest({ type: 'model', baseline: 'B · 任务优先' }))
  assertTrue(
    !model.bannerHidden && model.bannerText === '模型对比 · 同方向 B · 任务优先',
    'E2 模型对比批顶部横幅「模型对比 · 同方向 <baseline>」',
    `text="${model.bannerText}" hidden=${model.bannerHidden}`,
  )

  assertTrue(
    dir.bannerText !== model.bannerText,
    'E3 两批横幅文本不同（横幅由 manifest 字段驱动，非固定文案）',
    `${dir.bannerText} / ${model.bannerText}`,
  )

  const legacy = await renderManifest(OFF_MANIFEST)
  assertTrue(
    legacy.bannerText === '' && legacy.bannerHidden === true && legacy.galleryHtml === OFF_BASELINE,
    'E4 无 comparison 字段：横幅不渲染（空文本 + hidden）且 #gallery 与冻结基线逐字节一致',
    `text="${legacy.bannerText}" hidden=${legacy.bannerHidden} gallerySame=${legacy.galleryHtml === OFF_BASELINE}`,
  )

  const mixed = await renderManifest(batchManifest({ type: 'mixed', note: 'A 用模型 X、B 用模型 Y（用户指定）' }))
  assertTrue(
    !mixed.bannerHidden && mixed.bannerText === '混合批次 · A 用模型 X、B 用模型 Y（用户指定）',
    'E5 混合批次横幅「混合批次 · <note>」（用户显式指定的组合如实标注）',
    `text="${mixed.bannerText}"`,
  )

  const mixedBaseline = await renderManifest(batchManifest({ type: 'mixed', baseline: '自定义组合' }))
  assertTrue(
    mixedBaseline.bannerText === '混合批次 · 自定义组合',
    'E5b 混合批次缺 note 时回落到 baseline（不渲染 null / undefined）',
    `text="${mixedBaseline.bannerText}"`,
  )

  const malformed = await renderManifest({ ...OFF_MANIFEST, comparison: 'direction' })
  assertTrue(
    malformed.bannerText === '' && malformed.bannerHidden === true,
    'E6 comparison 形态不可解析（非对象）时不渲染横幅、不泄漏 null / undefined',
    `text="${malformed.bannerText}" hidden=${malformed.bannerHidden}`,
  )

  const unknownType = await renderManifest(batchManifest({ type: 'unknown', baseline: 'x/y' }))
  assertTrue(
    unknownType.bannerText === '' && unknownType.bannerHidden === true,
    'E6b 未知 type 取值不渲染横幅（旧 / 未来取值零残留）',
    `text="${unknownType.bannerText}" hidden=${unknownType.bannerHidden}`,
  )

  const allText = dir.bannerText + model.bannerText + mixed.bannerText + malformed.bannerText
  assertTrue(
    !/undefined|null|\[object Object\]|NaN/.test(allText),
    'E7 横幅文本不泄漏 undefined / null / [object Object]',
    allText,
  )
}

function runComparisonBannerStaticGroup() {
  const src = readFileSync(TEMPLATE_PATH, 'utf8')
  assertTrue(
    src.includes('id="comparison-banner"') && src.includes('class="comparison-banner"'),
    'E8 模板含独立横幅元素 #comparison-banner（#gallery 之外，默认 hidden）',
    '',
  )
  assertTrue(src.includes('function comparisonBannerText'), 'E9 模板含真值守卫 comparisonBannerText(m)', '')
  assertTrue(!src.includes('m.comparison ||'), 'E10 模板不含 `m.comparison ||`（禁用的非真值守卫写法）', '')
  assertTrue(!/deepseek|kimi|qwen|gpt-|claude|gemini/i.test(src), 'E11 模板（含横幅注释）不含硬编码厂商模型字面量', '')
}

// ---------------------------------------------------------------------------
// 执行
// ---------------------------------------------------------------------------
await runComparisonGroup()
await runOffBaselineGroup()
runStaticGroup()
await runModelBadgeDistinctGroup()
await runModelBadgeBoundaryGroup()
runModelBadgeStaticGroup()
await runComparisonBannerGroup()
runComparisonBannerStaticGroup()

const failed = results.filter((r) => !r.ok).length
console.log('')
console.log(`RESULT: pass=${results.length - failed} fail=${failed} total=${results.length}`)
if (failed > 0) {
  for (const r of results.filter((x) => !x.ok)) console.log(`  FAILED  ${r.name}`)
  process.exit(1)
}
console.log('OK')