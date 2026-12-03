/**
 * 测试先行适配层 —「预设默认模型编辑交互改造」（R8 / 任务 #4 / 节点 n22）。
 *
 * 职责边界（测试先行形态，见 rdd-qa/references/qa-workflow.md「测试先行形态」）：
 *   - 本文件是先行会话里**唯一**触达实现侧形态的地方：原文应用端点/载荷字段名、
 *     候选数据岛形状、三个 agent 静态配置文件的夹具形状；
 *   - 套件主体（preset-models-interaction-qa-verify.mjs）只调用本文件导出的
 *     归一化视图与绑定结果，断言锚定需求可观测面（页面文本、文件字节、单源解析器）；
 *   - DEV 交付后若端点/载荷/数据岛形状与探测不一致，**验证会话只需在本文件补候选**
 *     ，套件主体零改动。
 *
 * 安全边界：只读写调用方给出的临时 HOME / 临时数据根，绝不触碰真实 ~/.rdd 或真实
 * 三源文件（套件在 import server 前把 HOME/USERPROFILE 指向临时目录）。
 *
 * 三个来源夹具（需求验收 2 规定首批三类）：
 *   - DSH         ~/.dsh/profiles/web/cordis.patch.yml  （顶层 loader patch 数组，llm-pi-ai providers）
 *   - OpenCode    ~/.config/opencode/opencode.jsonc     （provider.<id>.models.<modelId>，含 JSONC 注释）
 *   - Claude Code ~/.claude/settings.json               （env.ANTHROPIC_DEFAULT_*_MODEL）
 * 夹具形状集中在本文件，验证期按 CTO 适配器形状调整即可，不动断言。
 */
import { createHash } from 'node:crypto'
import { mkdirSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'

// ── 三源路径（需求验收 2 的绝对路径口径） ────────────────────────────────────
export function sourcePaths(home) {
  return {
    dsh: join(home, '.dsh', 'profiles', 'web', 'cordis.patch.yml'),
    opencode: join(home, '.config', 'opencode', 'opencode.jsonc'),
    claude: join(home, '.claude', 'settings.json'),
  }
}

// ── 夹具构造器（形状可变，验证会话按实现调整） ───────────────────────────────
/**
 * DSH profile patch 夹具：顶层 loader patch 数组 + `- id: llm-pi-ai` 的 providers 字典。
 * @param {{providers: {id: string, models: string[], secret?: string}[], emptyPatch?: boolean}} options
 */
export function dshPatchFixture({ providers = [], emptyPatch = false } = {}) {
  if (emptyPatch) return '# QA fixture — DSH patch layer is empty (本机现状)\n[]\n'
  const lines = [
    '# QA fixture — DSH profile patch layer (top-level loader patch array).',
    '- id: llm-pi-ai',
    "  name: '@deepseek-ai/dsh-llm-pi-ai'",
    '  config:',
    '    providers:',
  ]
  for (const provider of providers) {
    lines.push(`      ${provider.id}:`)
    lines.push(`        displayName: ${provider.id} (fixture)`)
    lines.push('        api: openai-completions')
    lines.push('        baseURL: https://fixture.invalid/v1')
    if (typeof provider.secret === 'string') lines.push(`        apiKey: ${provider.secret}`)
    lines.push('        models:')
    for (const model of provider.models) {
      lines.push(`          - id: ${model}`)
      lines.push(`            name: ${model} (fixture)`)
    }
  }
  return `${lines.join('\n')}\n`
}

/**
 * OpenCode 夹具（JSONC：允许注释与尾逗号）。
 * @param {{providers: {id: string, models: string[], secret?: string}[], mcpSecret?: string, invalidModelProvider?: boolean}} options
 */
export function opencodeFixture({ providers = [], mcpSecret, invalidModelProvider = false } = {}) {
  const providerObject = {}
  for (const provider of providers) {
    providerObject[provider.id] = {
      name: `${provider.id} (fixture)`,
      options: {
        baseURL: 'https://fixture.invalid/v1',
        ...typeof provider.secret === 'string' ? { apiKey: provider.secret } : {},
      },
      models: Object.fromEntries(provider.models.map((model) => [model, { name: `${model} (fixture)` }])),
    }
  }
  if (invalidModelProvider) {
    providerObject['empty-model-holder'] = { name: 'Empty Model Holder', models: { '': { name: 'invalid empty id' } } }
  }
  const document = {
    $schema: 'https://opencode.ai/config.json',
    model: providers.length > 0 ? `${providers[0].id}/${providers[0].models[0]}` : '',
    provider: providerObject,
    ...mcpSecret === undefined
      ? {}
      : { mcp: { fixture: { type: 'remote', url: 'https://fixture.invalid/mcp', headers: { Authorization: `Bearer ${mcpSecret}` } } } },
  }
  // JSONC：注释（真实 OpenCode 配置允许）
  return `// QA fixture — OpenCode config (JSONC with comments)\n${JSON.stringify(document, null, 2)}\n`
}

/**
 * Claude Code 夹具：仅 env 白名单模型字段 + 一个非白名单密钥字段。
 * @param {{models: {haiku: string, sonnet: string, opus: string}, token?: string}} options
 */
export function claudeFixture({ models, token } = {}) {
  const env = {
    ANTHROPIC_BASE_URL: 'https://fixture.invalid/anthropic',
    ...typeof token === 'string' ? { ANTHROPIC_AUTH_TOKEN: token } : {},
    ANTHROPIC_DEFAULT_HAIKU_MODEL: models.haiku,
    ANTHROPIC_DEFAULT_SONNET_MODEL: models.sonnet,
    ANTHROPIC_DEFAULT_OPUS_MODEL: models.opus,
  }
  return `${JSON.stringify({ modelType: 'anthropic', env }, null, 2)}\n`
}

/** 写一个夹具文件（父目录 mkdir -p）。 */
export function writeFixture(path, text) {
  mkdirSync(dirname(path), { recursive: true })
  writeFileSync(path, text, 'utf8')
  return path
}

// ── JSON 数据岛与候选面归一化 ────────────────────────────────────────────────
/** 从 SSR HTML 读出全部 `<script type="application/json">` 数据岛（解析失败的丢弃）。 */
export function readJsonIslands(html) {
  const islands = []
  const scanner = /<script\b[^>]*type=["']application\/json["'][^>]*>([\s\S]*?)<\/script>/gi
  let match
  while ((match = scanner.exec(html)) !== null) {
    try {
      islands.push(JSON.parse(match[1]))
    } catch {
      /* 非 JSON 数据岛忽略 */
    }
  }
  return islands
}

/** 一个候选 model 值是否是「可提交的非空字符串」。 */
function modelIdOf(value) {
  if (typeof value === 'string') return value
  if (value !== null && typeof value === 'object') {
    for (const key of ['id', 'model', 'modelId', 'value']) {
      if (typeof value[key] === 'string') return value[key]
    }
  }
  return null
}

/** 一个来源标注值归一化成 DSH / OpenCode / Claude Code（其它原样保留）。 */
function sourceNameOf(value) {
  if (typeof value !== 'string') return null
  if (/claude/i.test(value)) return 'Claude Code'
  if (/opencode/i.test(value)) return 'OpenCode'
  if (/dsh/i.test(value)) return 'DSH'
  return value
}

const PROVIDER_MAP_KEYS = new Set(['providers', 'provider'])
const NON_PROVIDER_KEYS = new Set([
  'models', 'model', 'sources', 'source', 'data', 'items', 'options', 'env', 'name', 'id', 'role',
  'path', 'status', 'state', 'error', 'reason', 'value', 'values', 'entries', 'files', 'count',
])

/**
 * 把数据岛里的候选数据归一化为 { providers: Map<providerId, {models:Set, sources:Set}>, entries: [] }。
 * 兼容形状（验证会话可按实现扩展）：
 *   A. 扁平数组 [{provider, model, source}]
 *   B. `providers: [{id|provider, models: [...]}]`
 *   C. 字典 {providerId: {models: [...]}}
 *   D. 来源分组 {sources: [{source|id, providers: [...]}]}
 */
export function normalizeCandidateSurface(html) {
  const providers = new Map()
  const entries = []
  const record = (providerId, modelId, source) => {
    if (typeof providerId !== 'string' || providerId === '') return
    const id = providerId
    const model = modelIdOf(modelId)
    if (model === null || model === '') return
    entries.push({ provider: id, model, source: sourceNameOf(source) })
    const slot = providers.get(id) ?? { models: new Set(), sources: new Set() }
    slot.models.add(model)
    if (sourceNameOf(source) !== null) slot.sources.add(sourceNameOf(source))
    providers.set(id, slot)
  }
  const walk = (value, inheritedSource, depth) => {
    if (depth > 8 || value === null || value === undefined) return
    if (Array.isArray(value)) {
      for (const item of value) walk(item, inheritedSource, depth + 1)
      return
    }
    if (typeof value !== 'object') return
    const declaredSources = Array.isArray(value.sources)
      ? value.sources.filter((source) => typeof source === 'string')
      : []
    const ownSource = value.source ?? value.origin ?? value.from ??
      (declaredSources.length > 0 ? declaredSources[0] : undefined) ?? inheritedSource
    if (typeof value.provider === 'string') {
      if (Array.isArray(value.models)) {
        for (const model of value.models) record(value.provider, model, ownSource)
      } else if (typeof value.model === 'string') {
        record(value.provider, value.model, ownSource)
      }
    } else if (Array.isArray(value.models) && typeof value.id === 'string') {
      for (const model of value.models) record(value.id, model, ownSource)
    }
    for (const [key, child] of Object.entries(value)) {
      if (key === 'models' || key === 'model') continue
      if (key === 'sources' && Array.isArray(child)) {
        for (const group of child) {
          if (group === null || typeof group !== 'object') continue
          const source = sourceNameOf(group.source) ?? sourceNameOf(group.origin) ?? sourceNameOf(group.id) ??
            sourceNameOf(group.label) ?? sourceNameOf(group.key) ?? ownSource
          walk(group, source, depth + 1)
        }
        continue
      }
      if (PROVIDER_MAP_KEYS.has(key) && Array.isArray(child)) {
        for (const providerValue of child) {
          if (providerValue === null || typeof providerValue !== 'object') continue
          walk(providerValue, ownSource, depth + 1)
        }
        continue
      }
      if (PROVIDER_MAP_KEYS.has(key) && child !== null && typeof child === 'object') {
        for (const [providerId, providerValue] of Object.entries(child)) {
          if (providerValue === null || typeof providerValue !== 'object') continue
          const source = providerValue.source ?? providerValue.origin ?? ownSource
          if (Array.isArray(providerValue.models)) {
            for (const model of providerValue.models) record(providerId, model, source)
          } else {
            walk(providerValue, source, depth + 1)
          }
        }
        continue
      }
      if (NON_PROVIDER_KEYS.has(key)) {
        walk(child, ownSource, depth + 1)
        continue
      }
      if (child !== null && typeof child === 'object' && Array.isArray(child.models)) {
        for (const model of child.models) record(key, model, child.source ?? child.origin ?? ownSource)
        continue
      }
      walk(child, ownSource, depth + 1)
    }
  }
  // 只从「候选数据岛」取候选：优先 island.candidates；或顶层 providers/sources；
  // 或扁平候选数组。**不能**遍历整个数据岛——预设条目的现值（user/project/value）
  // 形状与候选相同，会把「现值」误认成候选（TC-204 的假阳/假阴来源）。
  for (const island of readJsonIslands(html)) {
    if (Array.isArray(island)) {
      walk(island, null, 0)
      continue
    }
    if (island === null || typeof island !== 'object') continue
    if (island.candidates !== null && typeof island.candidates === 'object') walk(island.candidates, null, 0)
    else if (Array.isArray(island.providers) || Array.isArray(island.sources) ||
      (island.providers !== null && typeof island.providers === 'object')) walk(island, null, 0)
  }
  return { providers, entries }
}

/** 某 model id 出现在哪些 provider 下（用于「模型来自哪个来源」的断言）。 */
export function providersOfModel(candidates, modelId) {
  return [...candidates.providers.entries()].filter(([, slot]) => slot.models.has(modelId)).map(([provider]) => provider)
}

// ── 原文编辑器的预填读取（数据岛内联 或 只读端点） ──────────────────────────
/** 数据岛中是否内联了逐字节等于 text 的字符串（原文预填的数据契约）。 */
export function islandsContainText(html, text) {
  if (typeof text !== 'string' || text === '') return false
  return readJsonIslands(html).some((island) => JSON.stringify(island).includes(JSON.stringify(text).slice(1, -1)))
}

/** 从 HTML/app.js 文本抽取含 preset 的端点（写/读一并收集，绑定阶段再筛选）。 */
export function discoverPresetEndpoints({ html = '', appJs = '' } = {}) {
  const found = new Set()
  const patterns = [
    /\/api\/[A-Za-z0-9/_.?=&%~-]*preset[A-Za-z0-9/_.?=&%~-]*/gi,
    /['"](\/api\/[A-Za-z0-9/_.?=&%~-]*preset[A-Za-z0-9/_.?=&%~-]*)['"]/gi,
  ]
  for (const text of [html, appJs]) {
    for (const pattern of patterns) {
      pattern.lastIndex = 0
      let match
      while ((match = pattern.exec(text)) !== null) {
        const endpoint = (match[1] ?? match[0]).replace(/[.'",)]+$/, '').split('?')[0]
        if (endpoint.startsWith('/api/')) found.add(endpoint)
      }
    }
  }
  return [...found]
}

/** 原文预填端点候选：端点名含 raw/text/content/source 的 GET 探测。 */
export async function probeRawPrefill(origin, endpoints, level, expectedText) {
  const queryKeys = ['layer', 'level']
  for (const endpoint of endpoints) {
    if (!/(raw|text|content|source|editor)/i.test(endpoint)) continue
    const urls = [endpoint]
    for (const key of queryKeys) urls.push(`${endpoint}?${key}=${level}`)
    for (const url of urls) {
      try {
        const response = await fetch(origin + url, { signal: AbortSignal.timeout(3000) })
        if (!response.ok) continue
        const text = await response.text()
        if (text === expectedText) return { endpoint: url, text }
        try {
          const parsed = JSON.parse(text)
          for (const key of ['text', 'content', 'raw', 'body']) {
            if (typeof parsed?.[key] === 'string' && parsed[key] === expectedText) return { endpoint: url, text: parsed[key] }
          }
        } catch {
          /* 非 JSON */
        }
      } catch {
        /* 端点不存在/超时：继续 */
      }
    }
  }
  return null
}

// ── 原文「应用」写端点绑定（端点 × 载荷 × 基线形态全隔离在此） ───────────────
function sha256(text) {
  return createHash('sha256').update(text).digest('hex')
}
function sameJson(left, right) {
  if (left === right) return true
  if (typeof left !== 'object' || typeof right !== 'object' || left === null || right === null) return false
  if (Array.isArray(left) !== Array.isArray(right)) return false
  const leftKeys = Object.keys(left).sort()
  const rightKeys = Object.keys(right).sort()
  if (leftKeys.join('\u0000') !== rightKeys.join('\u0000')) return false
  return leftKeys.every((key) => sameJson(left[key], right[key]))
}
async function postJson(origin, endpoint, payload) {
  try {
    const response = await fetch(origin + endpoint, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload),
      signal: AbortSignal.timeout(5000),
    })
    return { status: response.status, text: await response.text() }
  } catch (error) {
    return { status: 0, text: error instanceof Error ? error.message : String(error) }
  }
}
function parseOrNull(text) {
  try {
    return JSON.parse(text)
  } catch {
    return null
  }
}

const LEVEL_KEYS = ['layer', 'level']
const TEXT_KEYS = ['text', 'content', 'raw', 'body']
const BASELINE_KEYS = ['baseline', 'base', 'expected', 'baselineHash', 'expectedHash', 'baseHash', 'hash', 'revision']

/**
 * 从端点候选里绑定「原文应用」契约：以「文件真的落到目标内容」为唯一命中判据
 * （响应 2xx 不算数）。同时探测基线一致性字段（apply 后同一基线再 apply 必须被拒）。
 *
 * @param {{
 *   origin: string,
 *   endpoints: string[],
 *   level: 'user'|'project',
 *   reset: (text: string) => void,
 *   readText: () => string,
 *   parseTarget: (text: string) => unknown,
 * }} options
 * @returns {Promise<null | {endpoint:string, describe:()=>string}>}
 */
export async function bindRawApplyContract({ origin, endpoints, level, reset, readText, parseTarget }) {
  const seedText = `${JSON.stringify({ 'rdd-dev': { provider: 'seed-provider', model: 'seed-model' } }, null, 2)}\n`
  const probeText = JSON.stringify({ 'rdd-auditor': { provider: 'raw-probe-provider', model: 'raw-probe-model' } })
  const staleText = JSON.stringify({ 'rdd-dev': { provider: 'stale-probe-provider', model: 'stale-probe-model' } })
  for (const endpoint of endpoints) {
    for (const levelKey of LEVEL_KEYS) {
      for (const textKey of TEXT_KEYS) {
        const build = (text, baseline) => {
          const payload = { [levelKey]: level, [textKey]: text }
          if (baseline !== null && baseline !== undefined) Object.assign(payload, baseline)
          return payload
        }
        const attempt = async (baselineSpec) => {
          reset(seedText)
          const baselinePayload = baselineSpec === null
            ? null
            : { [baselineSpec.key]: baselineSpec.kind === 'hash' ? sha256(seedText) : seedText }
          const result = await postJson(origin, endpoint, build(probeText, baselinePayload))
          if (result.status < 200 || result.status >= 300) return null
          if (!sameJson(parseOrNull(readText()), parseTarget(probeText))) return null
          return baselineSpec
        }
        // 优先按「带基线字段」绑定（apply 端点强制基线）；hash 形态优先，全文形态兜底。
        for (const key of BASELINE_KEYS) {
          for (const kind of ['hash', 'text']) {
            const spec = await attempt({ key, kind, valueFor: (text) => kind === 'hash' ? sha256(text) : text })
            if (spec === null) continue
            // 基线语义校验：同一基线二次应用必须被拒且文件不变，否则视为“带字段但未校验”。
            const before = readText()
            const stale = await postJson(origin, endpoint, build(staleText, { [key]: spec.valueFor(seedText) }))
            const staleRejected = (stale.status >= 400 && stale.status < 500) || parseOrNull(stale.text)?.ok === false
            if (staleRejected && readText() === before) {
              return {
                endpoint,
                buildText: (text, baselineValue) => build(text, baselineValue),
                baseline: spec,
                describe: () => `raw-apply bound ${levelKey}+${textKey} → ${endpoint} + baseline.${key}(${kind})`,
              }
            }
          }
        }
        // 无基线字段的端点（若设计允许）——带基线/无基线都落盘才算命中。
        const plain = await attempt(null)
        if (plain !== null) {
          return {
            endpoint,
            buildText: (text, baselineValue) => build(text, baselineValue),
            baseline: null,
            describe: () => `raw-apply bound ${levelKey}+${textKey} → ${endpoint}（未探测到基线字段）`,
          }
        }
      }
    }
  }
  return null
}

/** 以绑定结果提交一次原文应用；diskText = 编辑器加载时的磁盘基线原文，null ⇔ 文件不存在（基线显式 null）。 */
export async function applyRawText(origin, contract, text, diskText) {
  let baseline = null
  if (contract.baseline !== null && contract.baseline !== undefined) {
    baseline = diskText === null || diskText === undefined
      ? { [contract.baseline.key]: null }
      : { [contract.baseline.key]: contract.baseline.valueFor(diskText) }
  }
  const result = await postJson(origin, contract.endpoint, contract.buildText(text, baseline))
  return { ...result, json: parseOrNull(result.text) }
}

// ── 日志捕获（密钥零暴露：服务端日志也不得含来源密钥） ──────────────────────
/** 拦截 stdout/stderr 写入，返回 {text(), restore()}；restore 幂等。 */
export function captureProcessLogs() {
  const chunks = []
  const originalOut = process.stdout.write.bind(process.stdout)
  const originalErr = process.stderr.write.bind(process.stderr)
  let restored = false
  const tap = (original) => (chunk, encoding, callback) => {
    chunks.push(typeof chunk === 'string' ? chunk : Buffer.from(chunk).toString('utf8'))
    return original(chunk, encoding, callback)
  }
  process.stdout.write = tap(originalOut)
  process.stderr.write = tap(originalErr)
  return {
    text: () => chunks.join(''),
    restore: () => {
      if (restored) return
      restored = true
      process.stdout.write = originalOut
      process.stderr.write = originalErr
    },
  }
}

// ── 无 JS 假入口判定 ─────────────────────────────────────────────────────────
/**
 * 标记附近是否出现「需要 JS 却不该是可用入口」的形态：命中 disabled 属性，
 * 或位于未闭合的 `<template>` 内（客户端克隆后才接线）。
 */
export function isClientGated(html, marker) {
  let at = html.indexOf(marker)
  while (at >= 0) {
    const tagStart = html.lastIndexOf('<', at)
    const tagEnd = html.indexOf('>', at)
    const around = html.slice(Math.max(0, tagStart), Math.min(html.length, tagEnd + 1))
    if (/\bdisabled\b/i.test(around)) return true
    const templateAt = html.lastIndexOf('<template', at)
    const closeAt = html.lastIndexOf('</template>', at)
    if (templateAt > closeAt) return true
    at = html.indexOf(marker, at + marker.length)
  }
  return false
}

/** 读取文件文本（缺失返回 ''）。 */
export function readTextFile(path) {
  try {
    return readFileSync(path, 'utf8')
  } catch {
    return ''
  }
}