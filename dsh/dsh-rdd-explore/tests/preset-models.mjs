#!/usr/bin/env node
// Preset default-model tests (run after `node scripts/build-dsh-plugin.mjs`:
// node tests/preset-models.mjs).
//
// preset-default-model: the vendored parser (src/_vendor/preset-models.ts, a
// byte-identical copy of dsh/shared/preset-models.ts) plus this plugin's
// dispatch-time glue (loadWorkerPresetModels / resolveWorkerModelOptions).
// Coverage, one block per contract:
//   1. single-source anchor — both vendored copies are byte-identical to
//      dsh/shared/preset-models.ts (the build scripts fail --check on drift;
//      this pins it from the test side too)
//   2. parse — entry shapes, explicit "default", unknown preset ids / keys
//      (warn + ignore), malformed JSON / invalid known fields (throw), BOM
//   3. merge — project entry REPLACES the user entry whole; sources tracked
//   4. load — missing file = follow default; unreadable = throw; paths
//   5. resolve — unconfigured / default / pinned primary / pinned fallback /
//      both rejected (throw with preset + path + routes + three fixes)
//   6. worker glue — what the explore tool hands to startActivation
// @module @coderrdd/dsh-rdd-explore/preset-models-test

import { readFileSync, rmSync, writeFileSync, mkdirSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import {
  DEFAULT_SENTINEL,
  KNOWN_PRESET_IDS,
  PresetModelsError,
  loadPresetModels,
  mergePresetModels,
  parsePresetModels,
  projectPresetModelsFile,
  readPresetModelsLayer,
  resolvePresetModel,
  userPresetModelsFile,
} from '../lib/_vendor/preset-models.js'
import { WORKER_PRESET_ID, loadWorkerPresetModels, resolveWorkerModelOptions } from '../lib/index.js'

const pkgRoot = dirname(dirname(fileURLToPath(import.meta.url)))
const repoRoot = join(pkgRoot, '..', '..')
let failures = 0
const check = (name, condition, detail = '') => {
  const ok = condition === true
  if (!ok) failures += 1
  console.log(`${ok ? 'ok' : 'FAIL'} - ${name}${ok || detail === '' ? '' : ` :: ${detail}`}`)
}
const throws = (fn, code) => {
  try {
    fn()
    return `did not throw`
  } catch (error) {
    if (!(error instanceof PresetModelsError)) return `threw ${error?.constructor?.name}: ${error?.message}`
    if (code !== undefined && error.code !== code) return `code ${error.code}, expected ${code}`
    return true
  }
}
const throwsAsync = async (fn, code) => {
  try {
    await fn()
    return 'did not throw'
  } catch (error) {
    if (!(error instanceof PresetModelsError)) return `threw ${error?.constructor?.name}: ${error?.message}`
    if (code !== undefined && error.code !== code) return `code ${error.code}, expected ${code}`
    return true
  }
}

// --- 1. single-source anchor ---------------------------------------------------
{
  const source = readFileSync(join(repoRoot, 'dsh', 'shared', 'preset-models.ts'))
  const exploreCopy = readFileSync(join(pkgRoot, 'src', '_vendor', 'preset-models.ts'))
  const goalTreeCopy = readFileSync(join(repoRoot, 'dsh', 'rdd-goal-tree', 'src', '_vendor', 'preset-models.ts'))
  check('vendored copy in this package is byte-identical to dsh/shared/preset-models.ts', source.equals(exploreCopy))
  check('vendored copy in rdd-goal-tree is byte-identical to dsh/shared/preset-models.ts', source.equals(goalTreeCopy))
  check('the single source imports node built-ins only (no host package)',
    !/from\s+'@deepseek-ai\//u.test(source.toString('utf8')))
  check('the worker preset id is a known key', KNOWN_PRESET_IDS.includes(WORKER_PRESET_ID))
  check('every RDD role preset plus the worker is a known key',
    ['rdd-pm', 'rdd-cto', 'rdd-ux', 'rdd-dev', 'rdd-qa', 'rdd-eval', 'rdd-pse', 'rdd-planner', 'rdd-auditor', 'rdd-explore-worker']
      .every(id => KNOWN_PRESET_IDS.includes(id)))
}

// --- 2. parse ------------------------------------------------------------------
{
  const path = 'C:/cfg/preset-models.json'
  const parsed = parsePresetModels(JSON.stringify({
    'rdd-pm': { provider: 'deepseek', model: 'v4-pro', reasoningEffort: 'high', fallback: { provider: 'deepseek', model: 'v4-flash' } },
    'rdd-dev': { provider: 'deepseek', model: 'v4-flash' },
    'rdd-qa': DEFAULT_SENTINEL,
    'rdd-qa-typo': { provider: 'x', model: 'y' },
    'rdd-ux': { provider: 'x', model: 'y', effor: 'high' },
  }), path, 'user')
  check('entry with effort + fallback parses every field',
    JSON.stringify(parsed.entries.get('rdd-pm')) === JSON.stringify({
      provider: 'deepseek', model: 'v4-pro', reasoningEffort: 'high', fallback: { provider: 'deepseek', model: 'v4-flash' },
    }))
  check('entry without optional fields carries no effort/fallback keys',
    JSON.stringify(parsed.entries.get('rdd-dev')) === JSON.stringify({ provider: 'deepseek', model: 'v4-flash' }))
  check('the explicit default spelling parses as the sentinel', parsed.entries.get('rdd-qa') === DEFAULT_SENTINEL)
  check('unknown preset id is ignored (not applied)', !parsed.entries.has('rdd-qa-typo'))
  check('unknown preset id is reported', parsed.warnings.some(w => w.includes(path) && w.includes('"rdd-qa-typo"')))
  check('unknown entry key is reported and the entry still applies',
    parsed.warnings.some(w => w.includes('"effor"')) && parsed.entries.has('rdd-ux'))
  check('layer + path are recorded on the layer', parsed.layer === 'user' && parsed.path === path)

  check('malformed JSON throws preset-models-invalid naming the path',
    throws(() => parsePresetModels('{ this is not json', path, 'user'), 'preset-models-invalid') === true)
  const malformed = (() => { try { parsePresetModels('{', path, 'user') } catch (e) { return e } })()
  check('malformed JSON error message quotes the source path and the parse reason',
    malformed instanceof PresetModelsError && malformed.message.includes(path) && malformed.details.sourcePath === path)
  check('array top level throws', throws(() => parsePresetModels('[]', path, 'user'), 'preset-models-invalid') === true)
  check('scalar top level throws', throws(() => parsePresetModels('"x"', path, 'user'), 'preset-models-invalid') === true)
  check('missing provider throws', throws(() => parsePresetModels('{"rdd-dev":{"model":"m"}}', path, 'user'), 'preset-models-invalid') === true)
  check('empty model throws', throws(() => parsePresetModels('{"rdd-dev":{"provider":"p","model":" "}}', path, 'user'), 'preset-models-invalid') === true)
  check('non-string provider throws', throws(() => parsePresetModels('{"rdd-dev":{"provider":1,"model":"m"}}', path, 'user'), 'preset-models-invalid') === true)
  check('empty reasoningEffort throws', throws(() => parsePresetModels('{"rdd-dev":{"provider":"p","model":"m","reasoningEffort":""}}', path, 'user'), 'preset-models-invalid') === true)
  check('fallback without model throws', throws(() => parsePresetModels('{"rdd-dev":{"provider":"p","model":"m","fallback":{"provider":"p"}}}', path, 'user'), 'preset-models-invalid') === true)
  check('fallback as string throws', throws(() => parsePresetModels('{"rdd-dev":{"provider":"p","model":"m","fallback":"x"}}', path, 'user'), 'preset-models-invalid') === true)
  check('entry as number throws', throws(() => parsePresetModels('{"rdd-dev":42}', path, 'user'), 'preset-models-invalid') === true)
  check('any other string value throws (only "default" is a sentinel)', throws(() => parsePresetModels('{"rdd-dev":"flash"}', path, 'user'), 'preset-models-invalid') === true)
  check('null effort is rejected (not a string)', throws(() => parsePresetModels('{"rdd-dev":{"provider":"p","model":"m","reasoningEffort":null}}', path, 'user'), 'preset-models-invalid') === true)
  check('a leading UTF-8 BOM is tolerated', parsePresetModels('\uFEFF{"rdd-dev":"default"}', path, 'user').entries.get('rdd-dev') === DEFAULT_SENTINEL)
}

// --- 3. merge ------------------------------------------------------------------
{
  const user = parsePresetModels(JSON.stringify({
    'rdd-pm': { provider: 'u', model: 'pm' },
    'rdd-dev': { provider: 'u', model: 'dev', reasoningEffort: 'high' },
    'rdd-qa': { provider: 'u', model: 'qa' },
  }), 'C:/user.json', 'user')
  const project = parsePresetModels(JSON.stringify({
    'rdd-dev': { provider: 'p', model: 'dev' },
    'rdd-qa': DEFAULT_SENTINEL,
    'rdd-cto': { provider: 'p', model: 'cto' },
  }), 'C:/repo/.rdd/preset-models.json', 'project')
  const merged = mergePresetModels(user, project)
  check('project entry replaces the user entry WHOLE (no effort inherited from the user route)',
    JSON.stringify(merged.entries.get('rdd-dev')) === JSON.stringify({ provider: 'p', model: 'dev' }))
  check('a project "default" cancels the user mapping', merged.entries.get('rdd-qa') === DEFAULT_SENTINEL)
  check('a user entry without a project counterpart survives', JSON.stringify(merged.entries.get('rdd-pm')) === JSON.stringify({ provider: 'u', model: 'pm' }))
  check('a project-only entry is present', JSON.stringify(merged.entries.get('rdd-cto')) === JSON.stringify({ provider: 'p', model: 'cto' }))
  check('sources name the project file for a replaced entry', merged.sources.get('rdd-dev')?.layer === 'project' && merged.sources.get('rdd-dev')?.path.endsWith('preset-models.json'))
  check('sources name the user file for an untouched entry', merged.sources.get('rdd-pm')?.layer === 'user')
  check('sources name the project file for an explicit default', merged.sources.get('rdd-qa')?.layer === 'project')
  check('merge with no layers is empty', mergePresetModels(undefined, undefined).entries.size === 0)
  check('merge with one layer keeps its warnings', mergePresetModels(user, undefined).warnings.length === user.warnings.length)
}

// --- 4. load -------------------------------------------------------------------
{
  const tmp = join(tmpdir(), `rdd-pm-test-${Date.now()}`)
  const userFile = join(tmp, 'user', 'preset-models.json')
  const projectFile = join(tmp, 'repo', '.rdd', 'preset-models.json')
  mkdirSync(dirname(userFile), { recursive: true })
  try {
    check('a missing file reads as undefined (follow the deployment default)', readPresetModelsLayer(userFile, 'user') === undefined)
    const none = loadPresetModels({ userFile, projectFile })
    check('both files missing -> empty config', none.entries.size === 0 && none.warnings.length === 0)

    writeFileSync(userFile, '{"rdd-dev":{"provider":"u","model":"dev"}}')
    mkdirSync(dirname(projectFile), { recursive: true })
    writeFileSync(projectFile, '{"rdd-dev":{"provider":"p","model":"dev"}}')
    const both = loadPresetModels({ userFile, projectFile })
    check('loadPresetModels overlays project over user', JSON.stringify(both.entries.get('rdd-dev')) === JSON.stringify({ provider: 'p', model: 'dev' }))
    check('loadPresetModels accepts an undefined projectFile', loadPresetModels({ userFile, projectFile: undefined }).sources.get('rdd-dev')?.layer === 'user')

    writeFileSync(userFile, '{broken')
    check('a malformed file throws on load (fail loud, never degrade to default)',
      throws(() => loadPresetModels({ userFile }), 'preset-models-invalid') === true)

    check('userPresetModelsFile() is ~/.rdd/preset-models.json',
      userPresetModelsFile().replace(/\\/g, '/').endsWith('/.rdd/preset-models.json'))
    check('projectPresetModelsFile() is <root>/.rdd/preset-models.json',
      projectPresetModelsFile('D:/repo').replace(/\\/g, '/').endsWith('/repo/.rdd/preset-models.json'))
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
}

// --- 5. resolve ----------------------------------------------------------------
{
  const path = 'C:/cfg/preset-models.json'
  // resolvePresetModel reads a MERGED config (entries + sources); a project-only
  // file is the shape a repo-scoped mapping has.
  const config = mergePresetModels(undefined, parsePresetModels(JSON.stringify({
    'rdd-pm': { provider: 'deepseek', model: 'v4-pro' },
    'rdd-dev': { provider: 'deepseek', model: 'v4-flash', reasoningEffort: 'high' },
    'rdd-qa': DEFAULT_SENTINEL,
    'rdd-ux': { provider: 'dead', model: 'route', fallback: { provider: 'deepseek', model: 'v4-flash' } },
    'rdd-eval': { provider: 'dead', model: 'route', fallback: { provider: 'dead', model: 'too' } },
    'rdd-pse': { provider: 'dead', model: 'route' },
  }), path, 'project'))
  const probe = () => {
    const seen = []
    const resolver = {
      resolveCallConfig: async route => {
        seen.push({ ...route })
        if (route.provider !== 'deepseek') throw new Error(`provider "${route.provider}" has no registered adapter`)
        if (route.reasoningEffort === 'ultra') throw new Error(`provider "${route.provider}" model "${route.model}" does not support reasoning effort "ultra"`)
        return route
      },
    }
    return { resolver, seen }
  }

  let p = probe()
  check('unconfigured preset resolves unconfigured without touching the catalog',
    (await resolvePresetModel(config, 'rdd-cto', p.resolver)).kind === 'unconfigured' && p.seen.length === 0)
  check('undefined preset id resolves unconfigured', (await resolvePresetModel(config, undefined, p.resolver)).kind === 'unconfigured')
  p = probe()
  const dflt = await resolvePresetModel(config, 'rdd-qa', p.resolver)
  check('explicit default resolves default with its source and no catalog call',
    dflt.kind === 'default' && dflt.source.layer === 'project' && dflt.source.path === path && p.seen.length === 0)
  p = probe()
  const primary = await resolvePresetModel(config, 'rdd-pm', p.resolver)
  check('available primary pins on it (via primary)',
    primary.kind === 'pinned' && primary.via === 'primary' && primary.selection.provider === 'deepseek' && primary.selection.model === 'v4-pro' && primary.primary === undefined)
  check('the catalog saw exactly the primary route once', p.seen.length === 1 && p.seen[0].model === 'v4-pro')
  p = probe()
  const effort = await resolvePresetModel(config, 'rdd-dev', p.resolver)
  check('effort travels to the catalog and into the selection', effort.kind === 'pinned' && p.seen[0].reasoningEffort === 'high' && effort.selection.reasoningEffort === 'high')
  p = probe()
  const fb = await resolvePresetModel(config, 'rdd-ux', p.resolver)
  check('rejected primary + available fallback pins on the fallback (via fallback) and keeps the primary',
    fb.kind === 'pinned' && fb.via === 'fallback' && fb.selection.model === 'v4-flash' && fb.primary?.provider === 'dead')
  check('the catalog saw primary then fallback, in order', p.seen.map(r => r.provider).join(',') === 'dead,deepseek')

  p = probe()
  const both = await resolvePresetModel(config, 'rdd-eval', p.resolver).catch(e => e)
  check('both rejected throws preset-model-unavailable', both instanceof PresetModelsError && both.code === 'preset-model-unavailable')
  check('the error names the preset, the source path, both routes and both reasons',
    both.message.includes('"rdd-eval"') && both.message.includes(path)
    && both.message.includes('provider "dead" model "route"') && both.message.includes('provider "dead" model "too"')
    && both.message.includes('no registered adapter'))
  check('the error states no session was created and offers the three fixes',
    both.message.includes('No session was created') && both.message.includes('"default"') && both.message.includes('rdd_models') && both.message.includes('"fallback"'))
  check('the error carries structured details', both.details.preset === 'rdd-eval' && both.details.sourcePath === path && both.details.fallback?.model === 'too' && typeof both.details.primaryError === 'string' && typeof both.details.fallbackError === 'string')

  p = probe()
  const noFb = await resolvePresetModel(config, 'rdd-pse', p.resolver).catch(e => e)
  check('rejected primary with NO fallback throws', noFb instanceof PresetModelsError && noFb.code === 'preset-model-unavailable')
  check('the no-fallback error says so explicitly', noFb.message.includes('No fallback is configured'))
  check('the no-fallback error probes the catalog once', p.seen.length === 1)

  const noLlm = await resolvePresetModel(config, 'rdd-pm', undefined).catch(e => e)
  check('a configured route with no LLM service mounted throws (never guesses availability)',
    noLlm instanceof PresetModelsError && noLlm.code === 'preset-model-unavailable' && noLlm.message.includes('no LLM service'))

  p = probe()
  const badEffort = mergePresetModels(undefined, parsePresetModels('{"rdd-dev":{"provider":"deepseek","model":"v4-flash","reasoningEffort":"ultra"}}', path, 'user'))
  const ultra = await resolvePresetModel(badEffort, 'rdd-dev', p.resolver).catch(e => e)
  check('an unsupported effort counts as unavailable (the catalog is the only oracle)',
    ultra instanceof PresetModelsError && ultra.message.includes('does not support reasoning effort'))
}

// --- 6. worker glue ------------------------------------------------------------
{
  const tmp = join(tmpdir(), `rdd-pm-glue-${Date.now()}`)
  const repo = join(tmp, 'repo')
  const userFile = join(tmp, 'home', 'preset-models.json')
  mkdirSync(join(repo, '.rdd'), { recursive: true })
  mkdirSync(dirname(userFile), { recursive: true })
  const seen = []
  const resolver = {
    resolveCallConfig: async route => {
      seen.push(route.model)
      if (route.provider !== 'deepseek') throw new Error(`no adapter for ${route.provider}`)
      return route
    },
  }
  try {
    seen.length = 0
    check('no files -> worker inherits its parent route (no agentOptions), catalog untouched',
      (await resolveWorkerModelOptions(loadWorkerPresetModels(repo, userFile), resolver)) === undefined && seen.length === 0)

    writeFileSync(userFile, JSON.stringify({ 'rdd-explore-worker': { provider: 'deepseek', model: 'v4-flash', reasoningEffort: 'low' } }))
    const pinned = await resolveWorkerModelOptions(loadWorkerPresetModels(repo, userFile), resolver)
    check('configured worker -> agentOptions route with the branded effort',
      pinned?.provider === 'deepseek' && pinned?.model === 'v4-flash' && pinned?.reasoningEffort === 'low')
    check('the options object carries only route fields', Object.keys(pinned).sort().join(',') === 'model,provider,reasoningEffort')

    writeFileSync(join(repo, '.rdd', 'preset-models.json'), JSON.stringify({ 'rdd-explore-worker': 'default' }))
    seen.length = 0
    check('project "default" cancels the user mapping -> inherit, catalog untouched',
      (await resolveWorkerModelOptions(loadWorkerPresetModels(repo, userFile), resolver)) === undefined && seen.length === 0)

    writeFileSync(join(repo, '.rdd', 'preset-models.json'), JSON.stringify({ 'rdd-explore-worker': { provider: 'dead', model: 'x' } }))
    const rejected = await resolveWorkerModelOptions(loadWorkerPresetModels(repo, userFile), resolver).catch(e => e)
    check('rejected worker route throws (the tool must NOT dispatch)',
      rejected instanceof PresetModelsError && rejected.code === 'preset-model-unavailable' && rejected.message.includes('"rdd-explore-worker"'))

    writeFileSync(join(repo, '.rdd', 'preset-models.json'), '{broken')
    // loadWorkerPresetModels is synchronous; inside the tool's async execute a
    // sync throw becomes the call's rejection — mirror that here.
    const broken = await (async () => resolveWorkerModelOptions(loadWorkerPresetModels(repo, userFile), resolver))().catch(e => e)
    check('malformed project file throws before any dispatch', broken instanceof PresetModelsError && broken.code === 'preset-models-invalid')
  } finally {
    rmSync(tmp, { recursive: true, force: true })
  }
}

console.log(failures === 0 ? 'preset-models: all checks pass' : `preset-models: ${failures} FAIL`)
process.exit(failures === 0 ? 0 : 1)
