#!/usr/bin/env node
/**
 * QA 验收套件 — 角色预设默认模型（preset-default-model）· 探索 worker 模型
 *
 * 需求依据：
 *   AC5 探索 worker：每次 rdd_explore 派遣使用 `rdd-explore-worker` 配置的模型；
 *       主模型不可用时用降级；仍不可用则工具返回可操作错误且不派遣；未配置跟随默认。
 *   AC1 同一套双层配置语义（项目级整条覆盖、显式 "default"、非法 fail loud）。
 *   AC7 改配置后新派遣即时生效（无缓存）。
 *
 * 黑盒面：驱动 dsh/dsh-rdd-explore/lib/index.js 的导出解析面
 * （loadWorkerPresetModels / resolveWorkerModelOptions），即派遣前唯一决策点；
 * 返回 undefined = 不携带 agentOptions（继承父 route，未配置语义）。
 *
 * 运行：node .rdd/tests/preset-default-model/explore-worker-model.mjs
 */
import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const repoRoot = join(fileURLToPath(import.meta.url), '..', '..', '..', '..')
const libDir = join(repoRoot, 'dsh', 'dsh-rdd-explore', 'lib')
const plugin = await import(pathToFileURL(join(libDir, 'index.js')).href)
const { loadWorkerPresetModels, resolveWorkerModelOptions, WORKER_PRESET_ID } = plugin

const root = mkdtempSync(join(tmpdir(), 'qa-explore-model-'))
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

/** One repo root + one user-level file, the two levels the worker's dispatch reads. */
function fixture(userMapping, projectMapping, repoPath = join(root, `repo-${++seq}`)) {
  mkdirSync(repoPath, { recursive: true })
  const userFile = join(root, `test-preset-models-${++seq}.json`)
  writeFileSync(userFile, typeof userMapping === 'string' ? userMapping : JSON.stringify(userMapping))
  if (projectMapping !== undefined) {
    mkdirSync(join(repoPath, '.rdd'), { recursive: true })
    writeFileSync(
      join(repoPath, '.rdd', 'preset-models.json'),
      typeof projectMapping === 'string' ? projectMapping : JSON.stringify(projectMapping),
    )
  }
  return { repoPath, userFile }
}

function catalog(onProbe = () => {}) {
  return {
    resolveCallConfig: async (route) => {
      onProbe(route)
      if (route.provider !== 'deepseek') throw new Error(`provider "${route.provider}" has no registered adapter`)
      if (route.reasoningEffort !== undefined) throw new Error(`reasoning effort "${route.reasoningEffort}" is not supported`)
      return route
    },
  }
}

const resolveFor = (fixtureSpec, resolver = catalog()) => {
  const config = loadWorkerPresetModels(fixtureSpec.repoPath, fixtureSpec.userFile)
  return resolveWorkerModelOptions(config, resolver)
}

try {
  // --------------------------------------------------------------- AC1/AC5
  check('TC-W01', 'worker 预设 id 键控为 rdd-explore-worker', () => {
    assert.equal(WORKER_PRESET_ID, 'rdd-explore-worker')
  })

  {
    const probes = []
    const opts = await resolveFor(fixture({}), catalog(r => probes.push(r)))
    check('TC-W02', '未配置 → 不携带 agentOptions（继承父 route），不查活模型目录', () => {
      assert.equal(opts, undefined)
      assert.deepEqual(probes, [])
    })
  }

  {
    const probes = []
    const spec = fixture({ 'rdd-explore-worker': { provider: 'deepseek', model: 'deepseek-v4-flash' } })
    const opts = await resolveFor(spec, catalog(r => probes.push(r)))
    check('TC-W03', '配置了 worker 模型 → 派遣使用该 route（首轮请求前覆盖），只带 route 字段', () => {
      assert.deepEqual(opts, { provider: 'deepseek', model: 'deepseek-v4-flash' })
      assert.equal(probes.length, 1, '活模型目录校验一次')
    })
  }

  {
    const spec = fixture(
      { 'rdd-explore-worker': { provider: 'deepseek', model: 'deepseek-v4-flash', reasoningEffort: 'high' } },
      { 'rdd-explore-worker': { provider: 'deepseek', model: 'deepseek-v4-pro' } },
    )
    const opts = await resolveFor(spec)
    check('TC-W04', '项目级整条覆盖用户级（不继承 effort）', () => {
      assert.deepEqual(opts, { provider: 'deepseek', model: 'deepseek-v4-pro' })
    })
  }

  {
    const spec = fixture(
      { 'rdd-explore-worker': { provider: 'deepseek', model: 'deepseek-v4-flash' } },
      { 'rdd-explore-worker': 'default' },
    )
    const opts = await resolveFor(spec)
    check('TC-W05', '项目级 "default" 取消用户级映射 → 继承父 route', () => {
      assert.equal(opts, undefined)
    })
  }

  {
    const opts = await resolveFor(fixture({ 'rdd-dev': { provider: 'deepseek', model: 'deepseek-v4-flash' } }))
    check('TC-W06', '其他预设的条目不影响 worker（未配置 → 继承）', () => {
      assert.equal(opts, undefined)
    })
  }

  {
    const spec = fixture({
      'rdd-explore-worker': { provider: 'dead', model: 'gone', fallback: { provider: 'deepseek', model: 'deepseek-v4-flash' } },
    })
    const opts = await resolveFor(spec)
    check('TC-W07', '主模型不可用 → 使用显式降级模型', () => {
      assert.deepEqual(opts, { provider: 'deepseek', model: 'deepseek-v4-flash' })
    })
  }

  {
    const spec = fixture({
      'rdd-explore-worker': { provider: 'dead', model: 'a', fallback: { provider: 'dead', model: 'b' } },
    })
    let error
    try { await resolveFor(spec) } catch (caught) { error = caught }
    check('TC-W08', '主+降级均不可用 → 抛可操作错误（调用方不得派遣）', () => {
      assert.ok(error, '必须抛出')
      assert.equal(error.code, 'preset-model-unavailable')
      const message = error.message
      assert.ok(message.includes('"rdd-explore-worker"'), '指出预设')
      assert.ok(message.includes(spec.userFile), '指出配置来源')
      assert.ok(message.includes('provider "dead" model "a"') && message.includes('provider "dead" model "b"'))
      assert.ok(message.includes('No session was created') || message.includes('No worker'), '明确未派遣')
      assert.ok(message.includes('rdd_models'), '给出可操作指引')
    })
  }

  {
    const spec = fixture({ 'rdd-explore-worker': { provider: 'dead', model: 'a' } })
    let error
    try { await resolveFor(spec) } catch (caught) { error = caught }
    check('TC-W09', '主不可用且无降级 → 抛错（不静默跑默认模型）', () => {
      assert.ok(error)
      assert.equal(error.code, 'preset-model-unavailable')
      assert.ok(error.message.includes('No fallback is configured'))
    })
  }

  {
    const spec = fixture({ 'rdd-explore-worker': { provider: 'deepseek', model: 'deepseek-v4-flash', reasoningEffort: 'high' } })
    const accepting = { resolveCallConfig: async route => route }
    const opts = await resolveFor(spec, accepting)
    check('TC-W10', '配置 effort 时随 agentOptions 一并生效（活模型目录认可即透传）', () => {
      assert.deepEqual(opts, { provider: 'deepseek', model: 'deepseek-v4-flash', reasoningEffort: 'high' })
    })
  }

  {
    const spec = fixture({ 'rdd-explore-worker': { provider: 'deepseek', model: 'deepseek-v4-flash' } })
    const first = await resolveFor(spec)
    writeFileSync(spec.userFile, JSON.stringify({ 'rdd-explore-worker': { provider: 'deepseek', model: 'deepseek-v4-pro' } }))
    const second = await resolveFor(spec)
    check('TC-W11', '配置修改对下一次派遣即时生效（无进程内缓存，R14）', () => {
      assert.equal(first.model, 'deepseek-v4-flash')
      assert.equal(second.model, 'deepseek-v4-pro')
    })
  }

  {
    let error
    try {
      const spec = fixture('{ broken json')
      await resolveFor(spec)
    } catch (caught) { error = caught }
    check('TC-W12', '配置 JSON 非法 → 派派遣前抛错（fail loud）', () => {
      assert.ok(error)
      assert.equal(error.code, 'preset-models-invalid')
    })
  }

  {
    let error
    try {
      const spec = fixture({ 'rdd-explore-worker': { provider: 'deepseek' } })
      await resolveFor(spec)
    } catch (caught) { error = caught }
    check('TC-W13', '配置字段非法（缺 model）→ 派遣前抛错', () => {
      assert.ok(error)
      assert.equal(error.code, 'preset-models-invalid')
    })
  }
} finally {
  rmSync(root, { recursive: true, force: true })
}

const failed = results.filter(r => !r.ok)
for (const r of results) {
  if (r.ok) console.log(`PASS ${r.id} ${r.name}`)
  else console.log(`FAIL ${r.id} ${r.name}\n     ${r.detail}`)
}
console.log(`\npreset-default-model (explore worker): ${results.length - failed.length}/${results.length} passed`)
process.exit(failed.length === 0 ? 0 : 1)