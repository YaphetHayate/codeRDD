#!/usr/bin/env node
/**
 * QA 验收套件 — 角色预设默认模型（preset-default-model）· 会话创建接缝
 *
 * 需求依据（requirements/preset-default-model.md 验收标准）：
 *   AC1 配置层：双层同构 JSON、项目级整条覆盖用户级、显式 "default" 回落、
 *       文件/条目缺失跟随部署默认、JSON/字段非法 fail loud、未知键告警不阻塞
 *   AC2 角色会话默认模型：marker 请求把配置 route 钉到新会话（首轮前），
 *       回显 provider/model/via/来源
 *   AC3 生效边界：无 marker（GUI 手动新建等价）不钉；部署默认不被写入
 *   AC4 降级与错误：主不可用走显式降级；都不可用/无降级则创建前失败且可操作
 *
 * 黑盒面：直接驱动 dsh/rdd-goal-tree/lib/rdd-api.js 的真实 serveRddApi 处理器
 * （构建产物，非 .ts 源码），宿主侧用最小替身：sessionController.create 走
 * 与宿主同形的 agents.create 路径，agentDefaultModel.saveSelection 记录任何
 * 写入尝试（必须为零）。
 *
 * 运行：node .rdd/tests/preset-default-model/goal-tree-model-policy.mjs
 * 退出码 0 = 全绿；非 0 = 有失败（逐条打印 TC 编号）。
 */
import assert from 'node:assert/strict'
import { createServer } from 'node:http'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const repoRoot = join(fileURLToPath(import.meta.url), '..', '..', '..', '..')
const apiDir = join(repoRoot, 'dsh', 'rdd-goal-tree', 'lib')
const load = relative => import(pathToFileURL(join(apiDir, relative)).href)
const { serveRddApi } = await load('rdd-api.js')
const { LineageStore } = await load('lineage.js')
const { BadgeStore } = await load('badges.js')

const root = mkdtempSync(join(tmpdir(), 'qa-preset-models-'))
const servers = []
let seq = 0
const results = []

function check(id, name, fn) {
  try {
    fn()
    results.push({ id, name, ok: true })
  } catch (error) {
    results.push({ id, name, ok: false, detail: error instanceof Error ? error.message : String(error) })
  }
}

/** One fake host: records every creation-side effect the acceptance criteria talk about. */
function makeWorld(options = {}) {
  const workspacePath = options.workspacePath ?? join(root, `ws-${++seq}`)
  mkdirSync(workspacePath, { recursive: true })
  const lineageFile = join(root, `lineage-${++seq}.json`)
  writeFileSync(lineageFile, JSON.stringify({ version: 1, sessions: {} }))
  const lineage = new LineageStore(lineageFile)
  const badges = new BadgeStore(join(root, `badges-${seq}.json`))

  const calls = {
    agents: [], host: [], attaches: [], probes: [], selections: [], defaultSaves: [], warns: [], mounts: [],
  }
  const headers = new Map()
  const members = new Set()
  const workspace = {
    id: 'ws-1',
    path: workspacePath,
    get sessionIds() { return [...members] },
    attachSession: async (sessionId) => { members.add(sessionId); calls.attaches.push(sessionId) },
  }
  const workspaceRegistry = { get: id => (id === 'ws-1' ? workspace : undefined) }
  const workspaceController = {
    create: async () => ({ workspace: { workspaceId: 'ws-1', sessionIds: [...members] } }),
    insertSessionBefore: async () => {},
  }
  const presets = {
    list: async () => [{ id: 'rdd-dev' }],
    resolve: async id => ({ id: id ?? 'preset-default' }),
    mount: async (agentCtx, id) => { calls.mounts.push({ id }); return { id } },
  }
  const deploymentDefault = { provider: 'deploy-provider', model: 'deploy-model', reasoningEffort: 'high' }
  const agentDefaultModel = {
    currentSelection: () => ({ ...deploymentDefault }),
    saveSelection: async (selection) => { calls.defaultSaves.push({ ...selection }) },
  }
  // The live catalog oracle: provider 'deepseek' serves deepseek-v4-flash /
  // deepseek-v4-pro (no effort support); everything else is unregistered.
  const llm = {
    resolveCallConfig: async (route) => {
      calls.probes.push({ ...route })
      if (route.provider !== 'deepseek') throw new Error(`provider "${route.provider}" has no registered adapter`)
      if (!['deepseek-v4-flash', 'deepseek-v4-pro'].includes(route.model)) {
        throw new Error(`model "${route.model}" is not in the live catalog`)
      }
      if (route.reasoningEffort !== undefined) {
        throw new Error(`provider "deepseek" model "${route.model}" does not support reasoning effort "${route.reasoningEffort}"`)
      }
      return route
    },
  }
  const fsStub = {
    resolve: async path => ({ raw: path }),
    processPath: target => `canonical:${target.raw}`,
  }
  const agentsCreate = async (request) => {
    calls.agents.push(request)
    const agentCtx = { on: () => () => {} }
    const agent = { model: { select: selection => calls.selections.push({ ...selection }) } }
    await request.setup(agentCtx, agent)
    if (options.rejectCreate === true) throw new Error('registry rejected the create')
    headers.set(request.sessionId, {
      cwd: request.meta?.cwd,
      agentPreset: request.meta?.agentPreset,
      parentSession: request.meta?.parentSession,
    })
    return { agent: { id: request.sessionId } }
  }
  const hostCreate = async (request) => {
    calls.host.push(request)
    const cwd = request.workspaceId === undefined ? request.cwd : workspaceRegistry.get(request.workspaceId)?.path
    const resolvedId = (await presets.resolve(request.agentPreset)).id
    const sessionId = `session-host-${++seq}`
    await agentsCreate({
      sessionId,
      agentOptions: {
        get provider() { return deploymentDefault.provider },
        get model() { return deploymentDefault.model },
        get reasoningEffort() { return deploymentDefault.reasoningEffort },
      },
      meta: { cwd: fsStub.processPath(await fsStub.resolve(cwd)), agentPreset: resolvedId },
      setup: async (agentCtx) => { await presets.mount(agentCtx, resolvedId) },
    })
    if (request.workspaceId !== undefined) await workspace.attachSession(sessionId)
    return { sessionId, agentPreset: resolvedId }
  }
  const services = {
    sessionController: {
      create: hostCreate,
      rename: async request => ({ title: request.title, seq: 0 }),
      prompt: async () => ({}),
    },
    workspaceController,
    agents: { create: agentsCreate },
    workspaceRegistry,
    agentPresets: presets,
    agentDefaultModel,
    llm: options.noLlm === true ? undefined : llm,
    fs: fsStub,
    sessions: { get: id => (headers.has(id) ? { header: headers.get(id) } : undefined) },
    logger: { info: () => {}, warn: line => calls.warns.push(line) },
  }
  const ctx = { get: name => services[name], logger: services.logger }
  return { ctx, lineage, badges, calls, headers, members, workspacePath, services }
}

async function startServer(world, options = {}) {
  const server = createServer((req, res) => {
    const pathname = decodeURIComponent(new URL(req.url ?? '/', 'http://localhost').pathname)
    void serveRddApi(req, res, world.ctx, world.badges, world.lineage, pathname, options).catch((error) => {
      res.writeHead(500, { 'content-type': 'application/json; charset=utf-8' })
      res.end(JSON.stringify({ error: error instanceof Error ? error.message : String(error) }))
    })
  })
  await new Promise(done => server.listen(0, '127.0.0.1', done))
  servers.push(server)
  return server
}

async function rpc(server, method, payload) {
  const { port } = server.address()
  const response = await fetch(`http://127.0.0.1:${port}/rdd-api/${method}`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ rpcId: 'qa-1', method, payload }),
  })
  return response.json()
}

/** One policy-marked create against a fresh world; returns everything asserted on. */
async function createWith(mapping, payload = {}, worldOptions = {}) {
  const world = makeWorld(worldOptions)
  const userFile = join(root, `user-${++seq}.json`)
  writeFileSync(userFile, typeof mapping === 'string' ? mapping : JSON.stringify(mapping ?? {}))
  const server = await startServer(world, { presetModelsFile: userFile })
  const body = await rpc(server, 'session.create', {
    workspaceId: 'ws-1', agentPreset: 'rdd-dev', modelPolicy: 'preset-config', ...payload,
  })
  return { world, userFile, body }
}

function writeProject(world, mapping) {
  mkdirSync(join(world.workspacePath, '.rdd'), { recursive: true })
  writeFileSync(join(world.workspacePath, '.rdd', 'preset-models.json'), typeof mapping === 'string' ? mapping : JSON.stringify(mapping))
}

try {
  // ---------------------------------------------------------------- AC1/AC2
  {
    const { world, body } = await createWith({})
    check('TC-001', '未配置（用户级空表、无项目级）→ 跟随部署默认，走宿主创建路径', () => {
      assert.equal(body.result.ok, true)
      assert.deepEqual(body.result.value.modelResolution, { policy: 'preset-config', preset: 'rdd-dev', outcome: 'unconfigured' })
      assert.equal(world.calls.host.length, 1, '宿主创建路径')
      assert.equal(world.calls.agents.length, 1, '只创建一次')
      assert.equal(world.calls.probes.length, 0, '未配置不查活模型目录')
      assert.deepEqual(world.calls.selections, [], '不记录任何选择')
      const options = world.calls.agents[0].agentOptions
      assert.deepEqual({ provider: options.provider, model: options.model }, { provider: 'deploy-provider', model: 'deploy-model' })
    })
  }

  {
    const { world, userFile, body } = await createWith({ 'rdd-dev': { provider: 'deepseek', model: 'deepseek-v4-flash' } })
    check('TC-002', '用户级配置 → 新会话钉在配置模型（agentOptions + 会话级选择），回显来源；部署默认不变', () => {
      assert.equal(body.result.ok, true)
      assert.equal(world.calls.host.length, 0, '钉模型的请求不走无法携带模型的宿主创建路径')
      const call = world.calls.agents[0]
      assert.deepEqual(call.agentOptions, { provider: 'deepseek', model: 'deepseek-v4-flash' }, '首轮前的 agentOptions 就是配置 route')
      assert.deepEqual(world.calls.selections, [{ provider: 'deepseek', model: 'deepseek-v4-flash' }], 'setup 里记录会话级选择')
      assert.deepEqual(world.calls.mounts.map(m => m.id), ['rdd-dev'], '预设照常挂载')
      assert.deepEqual(body.result.value.modelResolution, {
        policy: 'preset-config', preset: 'rdd-dev', outcome: 'pinned',
        provider: 'deepseek', model: 'deepseek-v4-flash', via: 'primary',
        source: 'user', sourcePath: userFile,
      })
      assert.deepEqual(world.calls.defaultSaves, [], '绝不写部署默认（R11）')
      assert.equal(world.services.agentDefaultModel.currentSelection().model, 'deploy-model', '部署默认原值')
      assert.deepEqual(world.calls.attaches, [body.result.value.sessionId], '新会话照常入账 workspace')
    })
  }

  {
    const world = makeWorld()
    const userFile = join(root, `user-${++seq}.json`)
    writeFileSync(userFile, JSON.stringify({ 'rdd-dev': { provider: 'deepseek', model: 'deepseek-v4-flash', reasoningEffort: 'high' } }))
    writeProject(world, { 'rdd-dev': { provider: 'deepseek', model: 'deepseek-v4-pro' } })
    const server = await startServer(world, { presetModelsFile: userFile })
    const body = await rpc(server, 'session.create', { workspaceId: 'ws-1', agentPreset: 'rdd-dev', modelPolicy: 'preset-config' })
    check('TC-003', '项目级整条覆盖用户级（不继承 effort），来源标项目级', () => {
      assert.equal(body.result.ok, true)
      assert.deepEqual(world.calls.agents[0].agentOptions, { provider: 'deepseek', model: 'deepseek-v4-pro' })
      assert.deepEqual(world.calls.probes, [{ provider: 'deepseek', model: 'deepseek-v4-pro' }], '只探项目级 route（用户级整条被替换）')
      assert.deepEqual(body.result.value.modelResolution, {
        policy: 'preset-config', preset: 'rdd-dev', outcome: 'pinned',
        provider: 'deepseek', model: 'deepseek-v4-pro', via: 'primary',
        source: 'project', sourcePath: join(world.workspacePath, '.rdd', 'preset-models.json'),
      })
    })
  }

  {
    const world = makeWorld()
    const userFile = join(root, `user-${++seq}.json`)
    writeFileSync(userFile, JSON.stringify({ 'rdd-dev': { provider: 'deepseek', model: 'deepseek-v4-flash' } }))
    writeProject(world, { 'rdd-dev': 'default' })
    const server = await startServer(world, { presetModelsFile: userFile })
    const body = await rpc(server, 'session.create', { workspaceId: 'ws-1', agentPreset: 'rdd-dev', modelPolicy: 'preset-config' })
    check('TC-004', '项目级 "default" 显式回落到部署默认（取消用户级映射）', () => {
      assert.equal(body.result.ok, true)
      assert.equal(world.calls.host.length, 1)
      assert.equal(world.calls.selections.length, 0)
      assert.deepEqual(body.result.value.modelResolution, {
        policy: 'preset-config', preset: 'rdd-dev', outcome: 'default',
        source: 'project', sourcePath: join(world.workspacePath, '.rdd', 'preset-models.json'),
      })
    })
  }

  {
    const { world, body } = await createWith({ 'rdd-qa': { provider: 'deepseek', model: 'deepseek-v4-flash' } })
    check('TC-005', '文件在但条目缺失 → 跟随部署默认（unconfigured）', () => {
      assert.equal(body.result.value.modelResolution.outcome, 'unconfigured')
      assert.equal(world.calls.host.length, 1)
      assert.equal(world.calls.probes.length, 0)
    })
  }

  {
    const { world, body } = await createWith('{ not json')
    check('TC-006', 'JSON 非法 → 拉起前 fail loud，未创建任何会话', () => {
      assert.equal(body.result.ok, false)
      assert.equal(body.result.error.code, 'preset-models-invalid')
      assert.equal(world.calls.agents.length + world.calls.host.length, 0)
      assert.equal(world.calls.attaches.length, 0)
    })
  }

  {
    const { world, body } = await createWith({ 'rdd-dev': { provider: '', model: 'deepseek-v4-flash' } })
    check('TC-007', '字段非法（provider 空串）→ preset-models-invalid', () => {
      assert.equal(body.result.ok, false)
      assert.equal(body.result.error.code, 'preset-models-invalid')
      assert.equal(world.calls.agents.length + world.calls.host.length, 0)
    })
  }

  {
    const { body } = await createWith({ 'rdd-dev': { provider: 'deepseek', model: 42 } })
    check('TC-008', '字段非法（model 非字符串）→ preset-models-invalid', () => {
      assert.equal(body.result.ok, false)
      assert.equal(body.result.error.code, 'preset-models-invalid')
    })
  }

  {
    const { body } = await createWith({ 'rdd-dev': { provider: 'deepseek', model: 'deepseek-v4-flash', reasoningEffort: '' } })
    check('TC-009', '字段非法（reasoningEffort 空串）→ preset-models-invalid', () => {
      assert.equal(body.result.ok, false)
      assert.equal(body.result.error.code, 'preset-models-invalid')
    })
  }

  {
    const { world, userFile, body } = await createWith({
      'rdd-dev': { provider: 'deepseek', model: 'deepseek-v4-flash' },
      'rdd-typo': { provider: 'x', model: 'y' },
    })
    check('TC-010', '未知预设 id 忽略并告警（不阻塞生效）', () => {
      assert.equal(body.result.ok, true)
      assert.equal(body.result.value.modelResolution.outcome, 'pinned')
      assert.equal(body.result.value.warnings.length, 1, '恰一条告警')
      assert.ok(body.result.value.warnings[0].includes(userFile) && body.result.value.warnings[0].includes('rdd-typo'))
      assert.equal(world.calls.agents.length, 1, '仍创建一次')
    })
  }

  {
    const { body } = await createWith({ 'rdd-dev': { provider: 'deepseek', model: 'deepseek-v4-flash', providerAlias: 'x' } })
    check('TC-011', '未知字段忽略并告警（条目仍生效）', () => {
      assert.equal(body.result.ok, true)
      assert.equal(body.result.value.modelResolution.outcome, 'pinned')
      assert.equal(body.result.value.warnings.length, 1)
      assert.ok(body.result.value.warnings[0].includes('providerAlias'))
    })
  }

  {
    const { world, body } = await createWith({
      'rdd-dev': { provider: 'dead', model: 'gone', fallback: { provider: 'deepseek', model: 'deepseek-v4-flash' } },
    })
    check('TC-012', '主模型不可用 → 使用显式降级模型（回显 via=fallback 与被拒主模型）', () => {
      assert.equal(body.result.ok, true)
      assert.deepEqual(world.calls.probes.map(p => p.provider), ['dead', 'deepseek'], '先探主再探降级')
      assert.deepEqual(world.calls.agents[0].agentOptions, { provider: 'deepseek', model: 'deepseek-v4-flash' })
      assert.deepEqual(body.result.value.modelResolution, {
        policy: 'preset-config', preset: 'rdd-dev', outcome: 'pinned',
        provider: 'deepseek', model: 'deepseek-v4-flash', via: 'fallback',
        primaryProvider: 'dead', primaryModel: 'gone',
        source: 'user', sourcePath: body.result.value.modelResolution.sourcePath,
      })
    })
  }

  {
    const { world, userFile, body } = await createWith({
      'rdd-dev': { provider: 'dead', model: 'a', fallback: { provider: 'dead', model: 'b' } },
    }, { parentSessionId: 'session-parent' })
    check('TC-013', '主+降级均不可用 → 创建前失败（可操作错误，零副作用）', () => {
      assert.equal(body.result.ok, false)
      assert.equal(body.result.error.code, 'preset-model-unavailable')
      const message = body.result.error.message
      assert.ok(message.includes('"rdd-dev"'), '指出预设')
      assert.ok(message.includes(userFile), '指出配置来源（用户级文件绝对路径）')
      assert.ok(message.includes('provider "dead" model "a"') && message.includes('provider "dead" model "b"'), '指出不可用的两个 route')
      assert.ok(message.includes('No session was created'), '明确未产生会话')
      assert.ok(message.includes('"default"') && message.includes('"fallback"') && message.includes('rdd_models'), '给出三条修法')
      assert.equal(world.calls.agents.length + world.calls.host.length, 0, '不创建任何会话（也无静默降级）')
      assert.equal(world.calls.attaches.length, 0)
      assert.deepEqual(Object.keys(world.lineage.list()), [], '未登记需求关联')
    })
  }

  {
    const { world, body } = await createWith({ 'rdd-dev': { provider: 'dead', model: 'a' } })
    check('TC-014', '主不可用且无降级 → 报错（消息说明无 fallback）', () => {
      assert.equal(body.result.ok, false)
      assert.equal(body.result.error.code, 'preset-model-unavailable')
      assert.ok(body.result.error.message.includes('No fallback is configured'))
      assert.equal(world.calls.agents.length + world.calls.host.length, 0)
    })
  }

  {
    const world = makeWorld()
    const userFile = join(root, `user-${++seq}.json`)
    writeFileSync(userFile, JSON.stringify({ 'rdd-dev': { provider: 'deepseek', model: 'deepseek-v4-flash' } }))
    const server = await startServer(world, { presetModelsFile: userFile })
    const body = await rpc(server, 'session.create', { workspaceId: 'ws-1', agentPreset: 'rdd-dev' })
    check('TC-015', '无 marker（GUI 手动新建等价）→ 旧行为：不钉、不回显、不查配置', () => {
      assert.deepEqual(Object.keys(body.result.value).sort(), ['agentPreset', 'sessionId'])
      assert.equal(world.calls.host.length, 1)
      assert.equal(world.calls.selections.length, 0)
      assert.equal(world.calls.probes.length, 0)
    })
  }

  {
    const world = makeWorld()
    const server = await startServer(world)
    const body = await rpc(server, 'session.create', { workspaceId: 'ws-1', agentPreset: 'rdd-dev', modelPolicy: 'preset-config-typo' })
    check('TC-016', '未知 modelPolicy 值 → 拒绝（不猜测、不创建）', () => {
      assert.equal(body.result.ok, false)
      assert.equal(world.calls.agents.length + world.calls.host.length, 0)
    })
  }

  {
    const world = makeWorld()
    const userFile = join(root, `user-${++seq}.json`)
    writeFileSync(userFile, JSON.stringify({ 'rdd-dev': { provider: 'deepseek', model: 'deepseek-v4-flash' } }))
    const server = await startServer(world, { presetModelsFile: userFile })
    const body = await rpc(server, 'session.create', { workspaceId: 'ws-1', agentPreset: 'rdd-custom', modelPolicy: 'preset-config' })
    check('TC-017', '非配置键的预设（不在支持清单）→ 跟随默认，不报错', () => {
      assert.equal(body.result.ok, true)
      assert.equal(body.result.value.modelResolution.outcome, 'unconfigured')
      assert.equal(world.calls.probes.length, 0)
    })
  }

  {
    const world = makeWorld()
    const userFile = join(root, `user-${++seq}.json`)
    writeFileSync(userFile, JSON.stringify({ 'rdd-dev': { provider: 'deepseek', model: 'deepseek-v4-flash' } }))
    const server = await startServer(world, { presetModelsFile: userFile })
    const first = await rpc(server, 'session.create', { workspaceId: 'ws-1', agentPreset: 'rdd-dev', modelPolicy: 'preset-config' })
    writeFileSync(userFile, JSON.stringify({ 'rdd-dev': { provider: 'deepseek', model: 'deepseek-v4-pro' } }))
    const second = await rpc(server, 'session.create', { workspaceId: 'ws-1', agentPreset: 'rdd-dev', modelPolicy: 'preset-config' })
    check('TC-018', '配置修改对下一次拉起即时生效（无进程内缓存，R14）', () => {
      assert.equal(first.result.value.modelResolution.model, 'deepseek-v4-flash')
      assert.equal(second.result.value.modelResolution.model, 'deepseek-v4-pro')
      assert.equal(world.calls.agents.length, 2)
    })
  }

  {
    const { world, body } = await createWith({
      'rdd-dev': {
        provider: 'deepseek', model: 'deepseek-v4-flash', reasoningEffort: 'ultra',
        fallback: { provider: 'deepseek', model: 'deepseek-v4-pro' },
      },
    })
    check('TC-019', '活模型目录拒绝的 effort 视为不可用 → 走降级', () => {
      assert.equal(body.result.ok, true)
      assert.equal(body.result.value.modelResolution.via, 'fallback')
      assert.equal(body.result.value.modelResolution.reasoningEffort, undefined, '降级 route 不带 effort')
      assert.equal(world.calls.agents.length, 1)
    })
  }

  {
    const { world, body } = await createWith({ 'rdd-dev': { provider: 'deepseek', model: 'deepseek-v4-flash' } }, {}, { noLlm: true })
    check('TC-020', '部署未挂 LLM 服务时配置了模型 → 报错（绝不猜可用性/静默跑默认）', () => {
      assert.equal(body.result.ok, false)
      assert.equal(body.result.error.code, 'preset-model-unavailable')
      assert.equal(world.calls.agents.length + world.calls.host.length, 0)
    })
  }

  {
    const { world, body } = await createWith(
      { 'rdd-dev': { provider: 'deepseek', model: 'deepseek-v4-flash' } },
      { parentSessionId: 'session-parent' },
    )
    check('TC-021', '钉模型与需求血统父亲的同一请求：模型与 parentSession 同时生效', () => {
      assert.equal(body.result.ok, true)
      const call = world.calls.agents[0]
      assert.equal(call.meta.parentSession, 'session-parent')
      assert.deepEqual(call.agentOptions, { provider: 'deepseek', model: 'deepseek-v4-flash' })
      assert.equal(body.result.value.modelResolution.outcome, 'pinned')
    })
  }

  {
    const { world, body } = await createWith(
      { 'rdd-dev': { provider: 'deepseek', model: 'deepseek-v4-flash' } },
      { parentSessionId: 'session-parent' },
      { rejectCreate: true },
    )
    check('TC-022', '钉住后创建失败 → 明确失败（不降级到会丢模型的宿主路径）', () => {
      assert.equal(body.result.ok, false)
      assert.equal(body.result.error.code, 'preset-model-pin-failed')
      assert.equal(world.calls.host.length, 0, '宿主路径（会丢掉钉住的模型）绝不使用')
      assert.equal(world.calls.attaches.length, 0)
    })
  }
} finally {
  await Promise.all(servers.map(server => new Promise(done => server.close(done))))
  rmSync(root, { recursive: true, force: true })
}

const failed = results.filter(r => !r.ok)
for (const r of results) {
  if (r.ok) console.log(`PASS ${r.id} ${r.name}`)
  else console.log(`FAIL ${r.id} ${r.name}\n     ${r.detail}`)
}
console.log(`\npreset-default-model (goal-tree 接缝): ${results.length - failed.length}/${results.length} passed`)
process.exit(failed.length === 0 ? 0 : 1)