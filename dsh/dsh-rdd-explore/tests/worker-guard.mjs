#!/usr/bin/env node
// Worker self-call guard test (run after `npm run build`: node tests/worker-guard.mjs).
//
// The dispatched worker inherits host-mounted tools, so it can see the very
// cache tool that dispatched it. The embedded protocol tells the CALLER to
// "search first, dispatch on a miss", and a worker that follows it dispatches
// another worker (observed: root -> agent-1 -> agent-1 -> agent-1). Two layers
// close that, both covered here:
//   1. workerSelfCallReason — the pure decision behind the unconditional
//      `tools/pre-execute` denial (worker preset + cache tool name).
//   2. buildDispatchPrompt — the scope rule up front names the cache tool and
//      tells the worker the caller-side step does not apply to it.
// @module @coderrdd/dsh-rdd-explore/worker-guard-test

import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { buildDispatchPrompt } from '../lib/dispatch.js'
import { WORKER_PRESET_ID, workerSelfCallReason } from '../lib/index.js'

const pkgRoot = dirname(dirname(fileURLToPath(import.meta.url)))
let failures = 0
const check = (name, condition, detail = '') => {
  const ok = condition === true
  if (!ok) failures += 1
  console.log(`${ok ? 'ok' : 'FAIL'} - ${name}${ok || detail === '' ? '' : ` :: ${detail}`}`)
}

const guard = { cacheTool: 'rdd_explore', workerPreset: WORKER_PRESET_ID }

// --- 1. the decision -------------------------------------------------------
const denied = workerSelfCallReason({ tool: 'rdd_explore', callerPreset: WORKER_PRESET_ID }, guard)
check('worker calling the cache tool is denied', typeof denied === 'string')
check('denial names the tool and the worker preset',
  typeof denied === 'string' && denied.includes('"rdd_explore"') && denied.includes(WORKER_PRESET_ID))
check('denial redirects to direct exploration and forbids the retry',
  typeof denied === 'string' && /read \/ glob \/ grep/u.test(denied) && /do not retry this call/u.test(denied))

// Every other caller keeps the tool: role presets, preset-less sessions, and
// children spawned by other tools under their own preset.
for (const callerPreset of ['rdd-pm', 'standard', null]) {
  check(`caller on preset ${String(callerPreset)} calling the cache tool is untouched`,
    workerSelfCallReason({ tool: 'rdd_explore', callerPreset }, guard) === undefined)
}
// The worker keeps its own read tools and every tool except the cache tool.
for (const tool of ['read', 'read_image', 'glob', 'grep', 'rdd_models', 'subagent']) {
  check(`worker calling ${tool} is untouched`,
    workerSelfCallReason({ tool, callerPreset: WORKER_PRESET_ID }, guard) === undefined)
}
// A deployment that renames either side: the guard follows configuration, not
// the built-in ids.
check('a renamed cache tool is guarded under its new name',
  typeof workerSelfCallReason({ tool: 'explore_cache', callerPreset: WORKER_PRESET_ID }, { cacheTool: 'explore_cache', workerPreset: WORKER_PRESET_ID }) === 'string')
check('the old name is not guarded once the tool is renamed',
  workerSelfCallReason({ tool: 'rdd_explore', callerPreset: WORKER_PRESET_ID }, { cacheTool: 'explore_cache', workerPreset: WORKER_PRESET_ID }) === undefined)
check('a foreign worker preset (registerMode worker) is guarded the same way',
  typeof workerSelfCallReason({ tool: 'rdd_explore', callerPreset: 'my-writer' }, { cacheTool: 'rdd_explore', workerPreset: 'my-writer' }) === 'string')
check('the built-in preset is not guarded once agentPreset points elsewhere',
  workerSelfCallReason({ tool: 'rdd_explore', callerPreset: WORKER_PRESET_ID }, { cacheTool: 'rdd_explore', workerPreset: 'my-writer' }) === undefined)

// --- 2. the prompt ---------------------------------------------------------
const base = {
  query: '归档产物结构',
  repoRoot: '/repo',
  explorationDir: '/repo/.rdd/exploration',
  artifactsDir: '/repo/.rdd/exploration/artifacts',
  engineRoot: join(pkgRoot, 'assets', 'rdd-engine'),
}
const pluginPrompt = await buildDispatchPrompt({ ...base, registerMode: 'plugin', cacheToolName: 'rdd_explore' })
check('dispatch prompt states the scope rule before the query',
  pluginPrompt.indexOf('Scope rule:') !== -1 && pluginPrompt.indexOf('Scope rule:') < pluginPrompt.indexOf('User exploration query:'))
check('dispatch prompt names the cache tool in the scope rule', pluginPrompt.includes('`rdd_explore`'))
check('dispatch prompt marks the caller-side search step as not applying to the worker',
  pluginPrompt.includes('第一步始终是 search 检索') && /not you/u.test(pluginPrompt))
check('dispatch prompt still carries the full protocol after the rule',
  pluginPrompt.includes('--- exploration-guide.md ---') && pluginPrompt.indexOf('Scope rule:') < pluginPrompt.indexOf('--- exploration-guide.md ---'))

const workerPrompt = await buildDispatchPrompt({ ...base, registerMode: 'worker' })
check('scope rule present without a cache tool name (generic wording)',
  workerPrompt.includes('Scope rule:') && workerPrompt.includes('the rdd_explore cache tool'))
check('plugin mode keeps its structured-result instruction', pluginPrompt.includes('STRUCTURED RESULT'))
check('worker mode keeps its registration instruction', workerPrompt.includes('-Type register'))

console.log(failures === 0 ? 'worker-guard: all checks pass' : `worker-guard: ${failures} FAIL`)
process.exit(failures === 0 ? 0 : 1)
