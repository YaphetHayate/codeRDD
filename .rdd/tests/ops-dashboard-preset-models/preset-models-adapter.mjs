/**
 * 测试先行适配层 — 配置中心「预设默认模型」写端点绑定（task #3 / n11）。
 *
 * 职责边界（测试先行形态，见 rdd-qa/references/qa-workflow.md「测试先行形态」）：
 *   - 本文件是先行会话里**唯一**触达实现侧入口（写端点路径 / 提交载荷形态）的地方；
 *   - 套件主体（preset-models-config-qa-verify.mjs）只调用 save()/bindSaveContract()，
 *     断言锚定需求可观测面（文件字节、单源解析器可解析、字段级拒绝），不预设实现形态；
 *   - DEV 交付后若路径/载荷与探测候选不一致，**验证会话只需在本文件补/改候选或直接
 *     传入显式契约**，套件主体零改动。
 *
 * 绑定策略（auto，仅用临时数据根，绝不碰真实 ~/.rdd）：
 *   1. 从 /config 的 SSR HTML 与 /static/app.js 中抽取所有含 "preset" 的
 *      /api/config/* 端点（同一字符串去重；含 user/project 词的登记为层专属端点）；
 *   2. 以已知预设 id + 合法路由做探针，逐个「端点 × 载荷候选」POST，再回读项目级
 *      文件：只有文件里真的出现该探针条目才算绑定成功（响应 2xx 但没落盘 = 未绑定）；
 *   3. 项目级绑定成功后同法探测用户级（端点不同则独立登记，相同则共用端点）。
 *
 * 显式契约覆盖（验证会话用，可绕过 auto）：
 *   const contract = makeExplicitContract({
 *     endpoints: { user: '/api/...', project: '/api/...' },
 *     buildPayload: (level, presetId, value) => ({ ... }),   // 按设计文档绑定
 *   })
 *   —— 传给 save() 即生效；auto 探测失败也不影响显式契约。
 *
 * 注意：不校验模型可用性（需求明确运维端只做格式校验，可用性以引擎拉起 fail-loud 为准）。
 */

const PROBE_PRESET_ID = 'rdd-auditor'
const PROBE_VALUE = { provider: 'probe-provider', model: 'probe-model' }

/** POST 请求（JSON）；返回 {status, text}，网络错误收敛为 status 0。 */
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

/** 从 SSR HTML + app.js 文本抽取候选写端点（只认含 preset 的 /api/config/*）。 */
export function discoverSaveEndpoints({ html = '', appJs = '' } = {}) {
  const found = new Set()
  const patterns = [
    /\/api\/config\/[A-Za-z0-9/_.-]*preset[A-Za-z0-9/_.-]*/gi,
    /['"](\/api\/[A-Za-z0-9/_.-]*preset[A-Za-z0-9/_.-]*)['"]/gi,
  ]
  for (const text of [html, appJs]) {
    for (const pattern of patterns) {
      pattern.lastIndex = 0
      let match
      while ((match = pattern.exec(text)) !== null) {
        const endpoint = (match[1] ?? match[0]).replace(/[.'"]+$/, '')
        if (endpoint.startsWith('/api/')) found.add(endpoint)
      }
    }
  }
  const endpoints = [...found]
  const perLevel = {}
  for (const endpoint of endpoints) {
    if (perLevel.user === undefined && /user|global/i.test(endpoint)) perLevel.user = endpoint
    if (perLevel.project === undefined && /project|repo|local/i.test(endpoint)) perLevel.project = endpoint
  }
  return { endpoints, perLevel }
}

/**
 * 载荷候选：先行会话对提交形态的「不预设」表示——覆盖最常见的几种 patch 形状。
 * 命中哪一种由「文件是否真的落盘」判定，而不是由响应文案判定。
 */
const PAYLOAD_CANDIDATES = [
  { name: 'level+presetId+value', build: (level, presetId, value) => ({ level, presetId, value }) },
  { name: 'layer+presetId+value', build: (level, presetId, value) => ({ layer: level, presetId, value }) },
  { name: 'level+id+value', build: (level, presetId, value) => ({ level, id: presetId, value }) },
  { name: 'level+preset+value', build: (level, presetId, value) => ({ level, preset: presetId, value }) },
  { name: 'level+entries', build: (level, presetId, value) => ({ level, entries: { [presetId]: value } }) },
  { name: 'layer+entries', build: (level, presetId, value) => ({ layer: level, entries: { [presetId]: value } }) },
  { name: 'level+presetModels', build: (level, presetId, value) => ({ level, presetModels: { [presetId]: value } }) },
  { name: 'layer+presetModels', build: (level, presetId, value) => ({ layer: level, presetModels: { [presetId]: value } }) },
  { name: 'level+route', build: (level, presetId, value) => ({ level, presetId, route: value }) },
  { name: 'level+entry', build: (level, presetId, value) => ({ level, entry: { presetId, value } }) },
  { name: 'scoped', build: (level, presetId, value) => ({ [level]: { [presetId]: value } }) },
]

/** 深层 JSON 等价（只用于探针回读，键序不稳定时退化为字符串比较的保守版本）。 */
function sameJson(left, right) {
  if (left === right) return true
  if (typeof left !== 'object' || typeof right !== 'object' || left === null || right === null) return false
  if (Array.isArray(left) !== Array.isArray(right)) return false
  const leftKeys = Object.keys(left).sort()
  const rightKeys = Object.keys(right).sort()
  if (leftKeys.join('\u0000') !== rightKeys.join('\u0000')) return false
  return leftKeys.every((key) => sameJson(left[key], right[key]))
}

/** 读取一个层文件并取探针条目；无法解析时返回 undefined。 */
function readEntry(readText, presetId) {
  try {
    const parsed = JSON.parse(readText())
    if (parsed === null || typeof parsed !== 'object' || Array.isArray(parsed)) return undefined
    return parsed[presetId]
  } catch {
    return undefined
  }
}

/**
 * auto 绑定：探针落盘即命中。只读写调用方提供的临时文件，不做任何真实用户目录写入。
 * @param {{
 *   origin: string,
 *   discovery: {endpoints: string[], perLevel: {user?: string, project?: string}},
 *   reset: () => Promise<void>|void,          // 把两层文件重置为 {}
 *   readProject: () => string,                // 项目级文件文本（缺失返回 ''）
 *   readUser: () => string,                   // 用户级文件文本（缺失返回 ''）
 * }} options
 * @returns {Promise<null | {endpointFor: Function, buildPayload: Function, describe: Function, project: object, user: object|null}>}
 */
export async function bindSaveContract({ origin, discovery, reset, readProject, readUser }) {
  const endpoints = [...new Set([...(discovery.perLevel.project ? [discovery.perLevel.project] : []), ...discovery.endpoints])]
  let project = null
  for (const endpoint of endpoints) {
    for (const candidate of PAYLOAD_CANDIDATES) {
      await reset()
      const result = await postJson(origin, endpoint, candidate.build('project', PROBE_PRESET_ID, PROBE_VALUE))
      if (result.status < 200 || result.status >= 300) continue
      if (sameJson(readEntry(readProject, PROBE_PRESET_ID), PROBE_VALUE)) {
        project = { endpoint, candidate }
        break
      }
    }
    if (project !== null) break
  }
  if (project === null) return null

  const userEndpoints = [...new Set([discovery.perLevel.user, project.endpoint].filter(Boolean))]
  let user = null
  for (const endpoint of userEndpoints) {
    for (const candidate of PAYLOAD_CANDIDATES) {
      await reset()
      const result = await postJson(origin, endpoint, candidate.build('user', PROBE_PRESET_ID, PROBE_VALUE))
      if (result.status < 200 || result.status >= 300) continue
      if (sameJson(readEntry(readUser, PROBE_PRESET_ID), PROBE_VALUE)) {
        user = { endpoint, candidate }
        break
      }
    }
    if (user !== null) break
  }

  return {
    project,
    user,
    endpointFor: (level) => (level === 'user' ? (user?.endpoint ?? project.endpoint) : project.endpoint),
    buildPayload: (level) => (level === 'user' ? (user ?? project).candidate.build : project.candidate.build),
    describe: () =>
      `auto-bound project: ${project.candidate.name} → ${project.endpoint}` +
      (user === null ? '（用户级未绑定）' : `; user: ${user.candidate.name} → ${user.endpoint}`),
  }
}

/**
 * 显式契约（验证会话按 CTO 设计绑定）。buildPayload 必须返回完整请求体对象。
 * @param {{endpoints: {user: string, project: string}, buildPayload: (level: string, presetId: string, value: unknown) => object, name?: string}} binding
 */
export function makeExplicitContract(binding) {
  return {
    project: { endpoint: binding.endpoints.project, candidate: { name: binding.name ?? 'explicit' } },
    user: { endpoint: binding.endpoints.user, candidate: { name: binding.name ?? 'explicit' } },
    endpointFor: (level) => (level === 'user' ? binding.endpoints.user : binding.endpoints.project),
    buildPayload: () => binding.buildPayload,
    describe: () => `explicit-bound (${binding.name ?? 'unspecified'})`,
  }
}

/** 以契约提交一次保存；返回 {status, text, json|null}。 */
export async function save(origin, contract, level, presetId, value) {
  const endpoint = contract.endpointFor(level)
  const builder = contract.buildPayload(level)
  const payload = builder(level, presetId, value)
  const result = await postJson(origin, endpoint, payload)
  let json = null
  try {
    json = JSON.parse(result.text)
  } catch {
    json = null
  }
  return { ...result, endpoint, payload, json }
}

/** 直接 POST 原始文本（用于「请求体不是 JSON」的负向用例）。 */
export function postRaw(origin, endpoint, rawBody) {
  return fetch(origin + endpoint, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: rawBody,
    signal: AbortSignal.timeout(5000),
  }).then(async (response) => ({ status: response.status, text: await response.text() }))
}