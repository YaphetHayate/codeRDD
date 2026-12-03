// DEV self-test for the config-centre「预设默认模型」module (preset-models-config #3).
//
// Five faces:
//   1. contract anti-drift — this dashboard's frozen .mjs mirror vs the engine's
//      single source `dsh/shared/preset-models.ts` (imported through Node's type
//      stripping): KNOWN_PRESET_IDS, the path formulas, and a sample matrix where
//      throw/no-throw, error code, error message, entries and warnings must match
//      VERBATIM. Editing the engine side without the mirror makes this red.
//   2. reader units — both layers (missing / valid / invalid / unknown preset ids /
//      unknown entry keys / BOM), project-over-user whole-entry override,
//      `"default"` vs unconfigured, and the merged view locking itself when an
//      existing layer is invalid (never treated as an empty configuration).
//   3. write control plane over the real service — 405 / 400 / 413 / 422
//      unknown-preset / invalid-field / invalid-file / write-failure integrity;
//      only the submitted keys change, other entries and unknown keys survive,
//      `remove` deletes one key, a missing user-level file is created only from
//      the submitted entries, and every response path stays inside the temp home.
//   4. SSR truth — two absolute paths, three writable points, ten merged rows,
//      "被引擎忽略" marks, the fail-loud error bar, disabled save buttons (no-JS
//      honest face) and the client editor contract hooks.
//   5. the user-level redirection guarantee — USERPROFILE/HOME isolation; the
//      real `~/.rdd/preset-models.json` is snapshotted and must be untouched.
//
// Run: node rdd-engine/tests/test-dashboard-preset-models.mjs
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, mkdtempSync, readdirSync, readFileSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { homedir, tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const engineRoot = resolve(here, '..')
const repoRoot = resolve(engineRoot, '..')

// ── user-level isolation: snapshot the REAL home first, then redirect env ──
const realHome = homedir()
const realUserFile = join(realHome, '.rdd', 'preset-models.json')
const realUserDigest = existsSync(realUserFile) ? sha256(readFileSync(realUserFile)) : null
const originalEnv = { USERPROFILE: process.env.USERPROFILE, HOME: process.env.HOME }
const originalSourceEnv = {
  DSH_HOME: process.env.DSH_HOME,
  XDG_CONFIG_HOME: process.env.XDG_CONFIG_HOME,
  CLAUDE_CONFIG_DIR: process.env.CLAUDE_CONFIG_DIR,
}
const homeDir = mkdtempSync(join(tmpdir(), 'rdd-preset-dev-home-'))
process.env.USERPROFILE = homeDir
process.env.HOME = homeDir
// The candidate-source readers resolve DSH_HOME / XDG_CONFIG_HOME /
// CLAUDE_CONFIG_DIR per call; a machine-wide DSH_HOME would override the temp
// home, so the suite owns all three (the same discipline #3 applies to HOME).
delete process.env.DSH_HOME
delete process.env.XDG_CONFIG_HOME
delete process.env.CLAUDE_CONFIG_DIR
const userFile = join(homeDir, '.rdd', 'preset-models.json')

const mirror = await import(pathToFileURL(join(engineRoot, 'dashboard', 'lib', 'preset-models.mjs')).href)
const reader = await import(pathToFileURL(join(engineRoot, 'dashboard', 'lib', 'readers', 'preset-models.mjs')).href)
const yamlSubset = await import(pathToFileURL(join(engineRoot, 'dashboard', 'lib', 'yaml-subset.mjs')).href)
const sourceReader = await import(pathToFileURL(join(engineRoot, 'dashboard', 'lib', 'readers', 'preset-model-sources.mjs')).href)
const io = await import(pathToFileURL(join(engineRoot, 'dashboard', 'lib', 'io.mjs')).href)
const { MODULE_DEFS, readConfig } = await import(pathToFileURL(join(engineRoot, 'dashboard', 'lib', 'readers', 'config.mjs')).href)
const { startServer } = await import(pathToFileURL(join(engineRoot, 'dashboard', 'server.mjs')).href)

const results = []
const cleanups = []
function assertTrue(condition, name, detail = '') {
  results.push({ name, ok: Boolean(condition), detail })
  if (!condition) console.log(`FAIL  ${name}${detail === '' ? '' : `   ${detail}`}`)
}
function sha256(buffer) {
  return createHash('sha256').update(buffer).digest('hex')
}
function fileText(path) {
  return existsSync(path) ? readFileSync(path, 'utf8') : ''
}
function readJsonFile(path) {
  try {
    return JSON.parse(fileText(path).replace(/^\uFEFF/, ''))
  } catch {
    return undefined
  }
}
function writeTextFile(path, text) {
  mkdirSync(dirname(path), { recursive: true })
  writeFileSync(path, text, 'utf8')
  return path
}
function makeWorkspace(label) {
  const root = mkdtempSync(join(tmpdir(), `rdd-preset-dev-${label}-`))
  cleanups.push(() => rmSync(root, { recursive: true, force: true }))
  return root
}
function contextOf(root) {
  return { projectRoot: root, rddRoot: join(root, '.rdd') }
}
function projectFileOf(root) {
  return join(root, '.rdd', 'preset-models.json')
}
function seed(project, user) {
  if (project === null) rmSync(projectFileOf(seed.root), { force: true })
  else writeTextFile(projectFileOf(seed.root), typeof project === 'string' ? project : `${JSON.stringify(project, null, 2)}\n`)
  if (user === null) rmSync(userFile, { force: true })
  else writeTextFile(userFile, typeof user === 'string' ? user : `${JSON.stringify(user, null, 2)}\n`)
}
function deepJsonEqual(left, right) {
  if (left === right) return true
  if (typeof left !== 'object' || typeof right !== 'object' || left === null || right === null) return false
  if (Array.isArray(left) !== Array.isArray(right)) return false
  const leftKeys = Object.keys(left).sort()
  const rightKeys = Object.keys(right).sort()
  if (leftKeys.join('\u0000') !== rightKeys.join('\u0000')) return false
  return leftKeys.every((key) => deepJsonEqual(left[key], right[key]))
}
/** Map → plain object (JSON-serialisable for the parity comparison). */
function mapToObject(map) {
  const object = {}
  for (const [key, value] of map) object[key] = value
  return object
}
function listen(context) {
  return new Promise((resolveReady, rejectReady) => {
    const server = startServer({ context, port: 0, quiet: true, onReady: () => resolveReady(server) })
    server.on('error', rejectReady)
    cleanups.push(() => new Promise((resolveClose) => server.close(() => resolveClose())))
  })
}
async function postJson(origin, endpoint, body, raw = false) {
  const response = await fetch(origin + endpoint, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: raw ? body : JSON.stringify(body),
  })
  const text = await response.text()
  let payload = null
  try {
    payload = JSON.parse(text)
  } catch {
    payload = null
  }
  return { status: response.status, text, payload }
}
function visibleText(html) {
  return html
    .replace(/<script[\s\S]*?<\/script>/gi, ' ')
    .replace(/<style[\s\S]*?<\/style>/gi, ' ')
    .replace(/<[^>]+>/g, ' ')
    .replace(/\s+/g, ' ')
}
function hasPath(text, absolutePath) {
  const variants = [absolutePath, absolutePath.replaceAll('\\', '/')]
  const haystack = String(text).toLowerCase()
  return variants.some((variant) => haystack.includes(variant.toLowerCase()))
}

let exitCode = 0
try {
  // ══ 1. contract anti-drift (mirror vs engine single source) ═════════════
  const singleSourcePath = join(repoRoot, 'dsh', 'shared', 'preset-models.ts')
  let engine = null
  if (existsSync(singleSourcePath)) {
    engine = await import(pathToFileURL(singleSourcePath).href)
  } else {
    console.log(`WARN  contract: single source missing at ${singleSourcePath} (standalone install form) — parity checks skipped`)
  }

  assertTrue(mirror.PRESET_MODELS_FILENAME === 'preset-models.json' && mirror.DEFAULT_SENTINEL === 'default', 'mirror: filename + default sentinel are the engine constants')
  assertTrue(mirror.KNOWN_PRESET_IDS.length === 10, 'mirror: KNOWN_PRESET_IDS carries the ten frozen preset ids', mirror.KNOWN_PRESET_IDS.join(','))
  assertTrue(reader.userPresetModelsPath() === join(homedir(), '.rdd', 'preset-models.json'), 'paths: user level = homedir()/.rdd/preset-models.json (computed per call, env-redirected)')
  const formulaRoot = makeWorkspace('formula')
  assertTrue(reader.projectPresetModelsPath(contextOf(formulaRoot)) === join(formulaRoot, '.rdd', 'preset-models.json'), 'paths: project level = <data root>/.rdd/preset-models.json')

  if (engine !== null) {
    assertTrue(mirror.KNOWN_PRESET_IDS.join(',') === engine.KNOWN_PRESET_IDS.join(','), 'contract: KNOWN_PRESET_IDS matches the engine order verbatim', `${mirror.KNOWN_PRESET_IDS.join(',')} vs ${engine.KNOWN_PRESET_IDS.join(',')}`)
    assertTrue(mirror.DEFAULT_SENTINEL === engine.DEFAULT_SENTINEL && mirror.PRESET_MODELS_FILENAME === engine.PRESET_MODELS_FILENAME, 'contract: sentinel + filename match the engine constants')
    assertTrue(reader.userPresetModelsPath() === engine.userPresetModelsFile(), 'contract: the user-level path formula matches the engine helper')
    assertTrue(reader.projectPresetModelsPath(contextOf(formulaRoot)) === engine.projectPresetModelsFile(formulaRoot), 'contract: the project-level path formula matches the engine helper')

    const samples = [
      '{}',
      JSON.stringify({ 'rdd-dev': { provider: 'p', model: 'm' } }),
      JSON.stringify({ 'rdd-dev': 'default' }),
      JSON.stringify({ 'rdd-dev': { provider: 'p', model: 'm', reasoningEffort: 'high', fallback: { provider: 'f', model: 'g' } } }),
      JSON.stringify({ 'rdd-dev': { provider: 'p', model: 'm', fallback: { provider: 'f', model: 'g', reasoningEffort: 'low' } } }),
      JSON.stringify({ 'rdd-dev': { provider: '', model: 'm' } }),
      JSON.stringify({ 'rdd-dev': { provider: 'p' } }),
      JSON.stringify({ 'rdd-dev': { provider: 'p', model: 'm', reasoningEffort: '' } }),
      JSON.stringify({ 'rdd-dev': { provider: 'p', model: 'm', fallback: 'x' } }),
      JSON.stringify({ 'rdd-dev': { provider: 'p', model: 'm', fallback: { provider: 'f' } } }),
      JSON.stringify({ 'rdd-dev': 42 }),
      JSON.stringify({ 'rdd-dev': ['p', 'm'] }),
      JSON.stringify({ 'rdd-dev': null }),
      JSON.stringify({ 'rdd-unknown-x': { provider: 'p', model: 'm' }, 'rdd-dev': { provider: 'p', model: 'm', weird: 1 } }),
      JSON.stringify({ 'rdd-dev': { provider: 'p', model: 'm', fallback: { provider: 'f', model: 'g', zzz: 2 } } }),
      JSON.stringify([]),
      JSON.stringify(null),
      '{ bad json',
      `\uFEFF${JSON.stringify({ 'rdd-dev': { provider: 'p', model: 'm' } })}`,
    ]
    const mismatches = []
    for (const sample of samples) {
      let engineVerdict
      let mirrorVerdict
      try {
        const parsed = engine.parsePresetModels(sample, 'probe.json', 'project')
        engineVerdict = { threw: false, entries: mapToObject(parsed.entries), warnings: parsed.warnings }
      } catch (error) {
        engineVerdict = { threw: true, code: error.code, message: error.message }
      }
      try {
        const parsed = mirror.parsePresetModels(sample, 'probe.json', 'project')
        mirrorVerdict = { threw: false, entries: mapToObject(parsed.entries), warnings: parsed.warnings }
      } catch (error) {
        mirrorVerdict = { threw: true, code: error.code, message: error.message }
      }
      if (!deepJsonEqual(engineVerdict, mirrorVerdict)) mismatches.push(`${sample.slice(0, 60)} → engine=${JSON.stringify(engineVerdict)} mirror=${JSON.stringify(mirrorVerdict)}`)
    }
    assertTrue(mismatches.length === 0, 'contract: every parser sample matches the engine verdict (throw/code/message/entries/warnings)', mismatches.join(' | '))

    const userLayer = engine.parsePresetModels(JSON.stringify({ 'rdd-dev': { provider: 'u', model: 'u-m' }, 'rdd-cto': 'default' }), 'user.json', 'user')
    const projectLayer = engine.parsePresetModels(JSON.stringify({ 'rdd-dev': { provider: 'p', model: 'p-m' } }), 'project.json', 'project')
    const engineMerged = engine.mergePresetModels(userLayer, projectLayer)
    const mirrorMerged = mirror.mergePresetModels(userLayer, projectLayer)
    assertTrue(
      deepJsonEqual(mapToObject(engineMerged.entries), mapToObject(mirrorMerged.entries)) &&
        deepJsonEqual(mapToObject(engineMerged.sources), mapToObject(mirrorMerged.sources)) &&
        deepJsonEqual(engineMerged.warnings, mirrorMerged.warnings),
      'contract: mergePresetModels matches the engine (whole-entry override + sources + warnings)',
    )

    // The write-side validator must never accept a value the engine rejects.
    const validatorSamples = [
      { provider: 'p', model: 'm' },
      { provider: 'p', model: 'm', reasoningEffort: 'high' },
      { provider: 'p', model: 'm', fallback: { provider: 'f', model: 'g' } },
      'default',
      { provider: '', model: 'm' },
      { provider: 7, model: 'm' },
      { provider: 'p', model: 5 },
      { provider: 'p', model: 'm', reasoningEffort: '' },
      { provider: 'p', model: 'm', fallback: 'x' },
      { provider: 'p', model: 'm', fallback: { provider: '', model: 'm' } },
      42,
      null,
      ['p', 'm'],
    ]
    const validatorMismatches = []
    for (const value of validatorSamples) {
      let engineAccepts = true
      try {
        engine.parsePresetModels(JSON.stringify({ 'rdd-dev': value }), 'probe.json', 'project')
      } catch {
        engineAccepts = false
      }
      const mirrorAccepts = mirror.validatePresetEntry('rdd-dev', value).fieldErrors.length === 0
      if (engineAccepts !== mirrorAccepts) validatorMismatches.push(`${JSON.stringify(value)} engine=${engineAccepts} validator=${mirrorAccepts}`)
    }
    assertTrue(validatorMismatches.length === 0, 'contract: validatePresetEntry accepts exactly the engine-legal entries', validatorMismatches.join(' | '))
  }

  // ══ 2. reader units (two layers + merged view) ═════════════════════════
  const unitRoot = makeWorkspace('unit')
  seed.root = unitRoot
  const unitContext = contextOf(unitRoot)

  seed(null, null)
  let view = reader.readPresetModels(unitContext)
  assertTrue(
    view.user.status === 'missing' && view.user.exists === false && view.project.status === 'missing' && view.project.exists === false,
    'reader: both layers missing → status missing / exists false',
  )
  assertTrue(view.merged.available === true && view.merged.rows.length === 10 && view.merged.rows.every((row) => row.kind === 'unconfigured'), 'reader: both missing → merged view available with ten unconfigured rows')

  seed(
    { 'rdd-dev': { provider: 'project-provider', model: 'project-model-dev' }, 'rdd-qa': 'default', 'rdd-unknown-proj': { provider: 's', model: 't' }, 'rdd-pse': { provider: 'p', model: 'm', fallback: { provider: 'f', model: 'g' } } },
    { 'rdd-dev': { provider: 'user-provider', model: 'user-model-dev', reasoningEffort: 'high' }, 'rdd-cto': { provider: 'u', model: 'user-model-cto' }, 'rdd-pm': { provider: 'u', model: 'user-pm-model', mystery: 'keep-me' } },
  )
  view = reader.readPresetModels(unitContext)
  assertTrue(view.user.status === 'valid' && view.user.entries.length === 3 && view.project.entries.length === 4, 'reader: valid layers list every entry (including unknown ids)', `${view.user.entries.length}/${view.project.entries.length}`)
  const unknownProject = view.project.entries.find((entry) => entry.presetId === 'rdd-unknown-proj')
  assertTrue(unknownProject !== undefined && unknownProject.known === false && view.project.warnings.some((warning) => warning.includes('rdd-unknown-proj')), 'reader: unknown preset ids stay listed and warned (never silently dropped)')
  const pmUser = view.user.entries.find((entry) => entry.presetId === 'rdd-pm')
  assertTrue(pmUser !== undefined && pmUser.unknownKeys.includes('mystery'), 'reader: unknown keys inside an entry are surfaced per entry', JSON.stringify(pmUser?.unknownKeys))
  const devRow = view.merged.rows.find((row) => row.presetId === 'rdd-dev')
  assertTrue(
    devRow !== undefined && devRow.kind === 'pinned' && devRow.sourceLayer === 'project' && deepJsonEqual(devRow.value, { provider: 'project-provider', model: 'project-model-dev' }) && devRow.userEntryOverridden === true,
    'reader: project level replaces the user entry WHOLE (no effort inherited) and reports the override',
    JSON.stringify(devRow),
  )
  const qaRow = view.merged.rows.find((row) => row.presetId === 'rdd-qa')
  const ctoRow = view.merged.rows.find((row) => row.presetId === 'rdd-cto')
  const uxRow = view.merged.rows.find((row) => row.presetId === 'rdd-ux')
  assertTrue(qaRow.kind === 'default' && qaRow.sourceLayer === 'project' && ctoRow.kind === 'pinned' && ctoRow.sourceLayer === 'user' && uxRow.kind === 'unconfigured' && uxRow.sourceLayer === null, 'reader: "default" / user-pinned / unconfigured are three distinct row kinds')
  const pseRow = view.merged.rows.find((row) => row.presetId === 'rdd-pse')
  assertTrue(pseRow.kind === 'pinned' && deepJsonEqual(pseRow.value.fallback, { provider: 'f', model: 'g' }), 'reader: fallback rides the merged value')
  assertTrue(view.merged.rows[view.merged.rows.length - 1].kind === 'unconfigured' && view.merged.rows[0].kind !== 'unconfigured', 'reader: configured rows come first, unconfigured last (UX §2.3 sort)')

  // BOM tolerance on both layers.
  seed(`\uFEFF${JSON.stringify({ 'rdd-dev': { provider: 'bom-p', model: 'bom-m' } })}`, `\uFEFF${JSON.stringify({ 'rdd-cto': { provider: 'bom-u', model: 'bom-u-m' } })}`)
  view = reader.readPresetModels(unitContext)
  assertTrue(view.user.status === 'valid' && view.project.status === 'valid', 'reader: a leading UTF-8 BOM is tolerated on both layers')

  // An existing but invalid layer locks the merged view (never an empty config).
  seed('{ "rdd-dev": { "provider": "p", "model": ', { 'rdd-cto': { provider: 'u', model: 'u-m' } })
  view = reader.readPresetModels(unitContext)
  assertTrue(
    view.project.status === 'invalid' && view.project.entries.length === 0 && /JSON/.test(view.project.error) && view.project.error.includes(projectFileOf(unitRoot)),
    'reader: an invalid layer is reported with status + parse error + absolute path (no entries)',
    view.project.error,
  )
  assertTrue(view.merged.available === false && view.merged.blockedBy === projectFileOf(unitRoot) && view.merged.rows.length === 0, 'reader: an invalid existing layer makes the merged view unavailable (blockedBy = that path)')
  assertTrue(view.user.status === 'valid', 'reader: the other layer stays readable when one layer is invalid (two equal levels)')

  // A directory where the file should be → invalid, not a silent empty config.
  const dirRoot = makeWorkspace('dir')
  mkdirSync(join(dirRoot, '.rdd', 'preset-models.json'), { recursive: true })
  const dirView = reader.readPresetModels(contextOf(dirRoot))
  assertTrue(dirView.project.status === 'invalid' && dirView.merged.available === false, 'reader: an unreadable target (directory) degrades to invalid, never throws')

  // ══ 3. write control plane (real service, temp data root + temp home) ══
  seed.root = makeWorkspace('http')
  seed(null, null)
  const server = await listen(contextOf(seed.root))
  const origin = `http://127.0.0.1:${server.address().port}`

  const wrongMethod = await fetch(`${origin}/api/config/preset-models`)
  assertTrue(wrongMethod.status === 405 && (await wrongMethod.json()).code === 'method-not-allowed', 'POST preset: a non-POST request is 405')

  const shapeCases = [
    ['malformed body', 'not json {', true],
    ['missing layer', { entries: { 'rdd-dev': { provider: 'p', model: 'm' } } }, false],
    ['unknown layer', { layer: 'global', entries: { 'rdd-dev': { provider: 'p', model: 'm' } } }, false],
    ['entries not an object', { layer: 'project', entries: [] }, false],
    ['empty entries', { layer: 'project', entries: {} }, false],
    ['remove not an array', { layer: 'project', entries: {}, remove: 'rdd-dev' }, false],
  ]
  for (const [label, body, raw] of shapeCases) {
    const outcome = await postJson(origin, '/api/config/preset-models', body, raw)
    assertTrue(outcome.status === 400 && outcome.payload?.code === 'invalid-payload', `POST preset: ${label} → 400 invalid-payload`, `${outcome.status} ${outcome.text.slice(0, 120)}`)
  }
  const oversized = await postJson(origin, '/api/config/preset-models', { layer: 'project', entries: { 'rdd-dev': { provider: 'p', model: 'm'.repeat(9000) } } })
  assertTrue(oversized.status === 413 && oversized.payload?.code === 'payload-too-large', 'POST preset: an oversized body is 413')

  // 422 unknown-preset (misspelt id is rejected, not silently written).
  seed({ 'rdd-pm': { provider: 'keep-provider', model: 'keep-model' } }, null)
  const before422 = sha256(readFileSync(projectFileOf(seed.root)))
  const unknownOutcome = await postJson(origin, '/api/config/preset-models', { layer: 'project', entries: { 'rdd-dve': { provider: 'p', model: 'm' } } })
  assertTrue(
    unknownOutcome.status === 422 && unknownOutcome.payload?.code === 'unknown-preset' && Array.isArray(unknownOutcome.payload.fieldErrors) && unknownOutcome.payload.fieldErrors[0].preset === 'rdd-dve',
    'POST preset: an unknown preset id → 422 unknown-preset with the offending id',
    JSON.stringify(unknownOutcome.payload),
  )
  assertTrue(sha256(readFileSync(projectFileOf(seed.root))) === before422, 'POST preset: a rejected request leaves the file byte-identical')

  // 422 invalid-field lists EVERY field error with the absolute path.
  const invalidOutcome = await postJson(origin, '/api/config/preset-models', { layer: 'project', entries: { 'rdd-dev': { provider: '', model: 'm', fallback: { provider: '', model: 'g' } } } })
  const fieldPaths = (invalidOutcome.payload?.fieldErrors ?? []).map((error) => error.path)
  assertTrue(
    invalidOutcome.status === 422 && invalidOutcome.payload?.code === 'invalid-field' &&
      fieldPaths.includes('rdd-dev.provider') && fieldPaths.includes('rdd-dev.fallback.provider') &&
      hasPath(invalidOutcome.text, projectFileOf(seed.root)),
    'POST preset: an invalid field → 422 invalid-field with every offender + the absolute path',
    `${invalidOutcome.status} ${JSON.stringify(fieldPaths)}`,
  )
  assertTrue(sha256(readFileSync(projectFileOf(seed.root))) === before422, 'POST preset: invalid-field leaves the file byte-identical')
  const nullEntry = await postJson(origin, '/api/config/preset-models', { layer: 'project', entries: { 'rdd-dev': null } })
  assertTrue(nullEntry.status === 422 && nullEntry.payload?.code === 'invalid-field' && /default/.test(nullEntry.text), 'POST preset: a null entry value is rejected as an invalid entry (deletion travels as `remove`)')

  // 422 invalid-file: an existing but malformed target is read-only, never rewritten.
  seed('{ "rdd-dev": ', null)
  const invalidFileDigest = sha256(readFileSync(projectFileOf(seed.root)))
  const invalidFileOutcome = await postJson(origin, '/api/config/preset-models', { layer: 'project', entries: { 'rdd-dev': { provider: 'p', model: 'm' } } })
  assertTrue(
    invalidFileOutcome.status === 422 && invalidFileOutcome.payload?.code === 'invalid-file' && /not valid JSON/.test(invalidFileOutcome.payload.message) && hasPath(invalidFileOutcome.text, projectFileOf(seed.root)),
    'POST preset: an invalid target file → 422 invalid-file with the engine message + absolute path',
    JSON.stringify(invalidFileOutcome.payload),
  )
  assertTrue(sha256(readFileSync(projectFileOf(seed.root))) === invalidFileDigest, 'POST preset: invalid-file never rewrites the broken file (manual fix required)')

  // Write failure (unreadable target = directory) keeps the target intact, no tmp left.
  const dirRoot2 = makeWorkspace('writefail')
  mkdirSync(join(dirRoot2, '.rdd', 'preset-models.json'), { recursive: true })
  const dirServer = await listen(contextOf(dirRoot2))
  const dirOrigin = `http://127.0.0.1:${dirServer.address().port}`
  const writeFail = await postJson(dirOrigin, '/api/config/preset-models', { layer: 'project', entries: { 'rdd-dev': { provider: 'p', model: 'm' } } })
  const leftovers = readdirSync(join(dirRoot2, '.rdd')).filter((name) => /preset-models\.json\..*\.tmp$/.test(name))
  assertTrue(
    (writeFail.status >= 400 || writeFail.payload?.ok === false) && statSync(join(dirRoot2, '.rdd', 'preset-models.json')).isDirectory() && leftovers.length === 0,
    'POST preset: a write failure keeps the original object intact and leaves no tmp file',
    `status=${writeFail.status} tmp=${leftovers.join(',') || 'none'}`,
  )
  assertTrue((() => {
    const atomicRoot = makeWorkspace('atomic')
    writeFileSync(join(atomicRoot, 'file.txt'), 'x', 'utf8')
    try {
      io.writeJsonAtomic(join(atomicRoot, 'file.txt', 'x.json'), { a: 1 })
      return false
    } catch {
      return true
    }
  })(), 'io: writeJsonAtomic throws on an unwritable target (the handler maps that to 500 write-failed)')

  // 200 project save: only the submitted key changes; unknown keys/ids survive.
  seed(
    {
      'rdd-dev': { provider: 'keep-dev-provider', model: 'keep-dev-model' },
      'rdd-pm': { provider: 'keep-pm-provider', model: 'keep-pm-model', mystery: 'keep-me' },
      'rdd-unknown-keep': { provider: 'keep-unknown-provider', model: 'keep-unknown-model' },
    },
    { 'rdd-cto': { provider: 'user-keep-provider', model: 'user-keep-model' } },
  )
  const savedRoute = { provider: 'saved-provider', model: 'saved-model', reasoningEffort: 'high', fallback: { provider: 'saved-fb-provider', model: 'saved-fb-model' } }
  const saved = await postJson(origin, '/api/config/preset-models', { layer: 'project', entries: { 'rdd-qa': savedRoute } })
  const savedObject = readJsonFile(projectFileOf(seed.root))
  assertTrue(
    saved.status === 200 && saved.payload.ok === true && saved.payload.code === 'saved' && saved.payload.layer === 'project' &&
      typeof saved.payload.bytes === 'number' && typeof saved.payload.writtenAt === 'string' &&
      deepJsonEqual(savedObject?.['rdd-qa'], savedRoute) &&
      deepJsonEqual(savedObject?.['rdd-dev'], { provider: 'keep-dev-provider', model: 'keep-dev-model' }) &&
      deepJsonEqual(savedObject?.['rdd-pm'], { provider: 'keep-pm-provider', model: 'keep-pm-model', mystery: 'keep-me' }) &&
      deepJsonEqual(savedObject?.['rdd-unknown-keep'], { provider: 'keep-unknown-provider', model: 'keep-unknown-model' }),
    'POST preset: a legal save writes exactly the submitted entry, preserving the other entries + unknown keys',
    JSON.stringify(saved.payload),
  )
  assertTrue(saved.payload.layerView?.status === 'valid' && Array.isArray(saved.payload.merged?.rows), 'POST preset: the 200 body carries the post-write layer view + merged view')
  const savedText = fileText(projectFileOf(seed.root))
  assertTrue(savedText.endsWith('\n') && !savedText.endsWith('\n\n') && savedText.includes('\n  "rdd-dev"'), 'POST preset: the file keeps the shared write format (2-space indent + one trailing newline)')
  assertTrue(fileText(projectFileOf(seed.root)).includes('rdd-unknown-keep') && (!existsSync(userFile) || !fileText(userFile).includes('saved-model')), 'POST preset: a project write never touches the user-level file')

  // Editing an entry that carries hand-written unknown keys keeps those keys (D22 ① / AC-6).
  seed(
    {
      'rdd-pm': { provider: 'old-p', model: 'old-m', mystery: 'keep-me', fallback: { provider: 'fb-p', model: 'fb-m', zzz: 7 } },
      'rdd-cto': { provider: 'keep-cto-provider', model: 'keep-cto-model' },
    },
    null,
  )
  const editedWithUnknown = await postJson(origin, '/api/config/preset-models', {
    layer: 'project',
    entries: { 'rdd-pm': { provider: 'new-p', model: 'new-m', fallback: { provider: 'new-fb-p', model: 'new-fb-m' } } },
  })
  const editedObject = readJsonFile(projectFileOf(seed.root))
  assertTrue(
    editedWithUnknown.status === 200 &&
      deepJsonEqual(editedObject?.['rdd-pm'], {
        provider: 'new-p',
        model: 'new-m',
        fallback: { provider: 'new-fb-p', model: 'new-fb-m', zzz: 7 },
        mystery: 'keep-me',
      }) &&
      deepJsonEqual(editedObject?.['rdd-cto'], { provider: 'keep-cto-provider', model: 'keep-cto-model' }),
    'POST preset: editing an entry itself carries its unknown keys back (known fields take the submitted value)',
    JSON.stringify(editedObject?.['rdd-pm']),
  )

  // user-level save: first write outside the data root, redirected into the temp home.
  seed(null, null)
  const userSaved = await postJson(origin, '/api/config/preset-models', { layer: 'user', entries: { 'rdd-qa': { provider: 'user-saved-provider', model: 'user-saved-model' } } })
  const userObject = readJsonFile(userFile)
  assertTrue(
    userSaved.status === 200 && userSaved.payload.layer === 'user' && hasPath(userSaved.text, userFile) && existsSync(userFile) &&
      deepJsonEqual(userObject, { 'rdd-qa': { provider: 'user-saved-provider', model: 'user-saved-model' } }),
    'POST preset: a missing user-level file is created with ONLY the submitted entries (never an empty placeholder)',
    JSON.stringify(userSaved.payload),
  )
  assertTrue(resolve(userSaved.payload.path.replaceAll('/', require_sep())) === resolve(userFile), 'POST preset: the user-level write lands inside the redirected temp home', userSaved.payload.path)

  // existing user file: no silent overwrite, only the submitted key changes.
  seed({ 'rdd-dev': { provider: 'p', model: 'm' } }, { 'rdd-cto': { provider: 'user-keep-provider', model: 'user-keep-model' }, 'rdd-unknown-user-keep': { provider: 'u', model: 'v' } })
  const userMerged = await postJson(origin, '/api/config/preset-models', { layer: 'user', entries: { 'rdd-qa': { provider: 'new-qa-provider', model: 'new-qa-model' } } })
  const userAfter = readJsonFile(userFile)
  assertTrue(
    userMerged.status === 200 &&
      deepJsonEqual(userAfter?.['rdd-cto'], { provider: 'user-keep-provider', model: 'user-keep-model' }) &&
      deepJsonEqual(userAfter?.['rdd-unknown-user-keep'], { provider: 'u', model: 'v' }) &&
      deepJsonEqual(userAfter?.['rdd-qa'], { provider: 'new-qa-provider', model: 'new-qa-model' }),
    'POST preset: saving into an existing user file merges per entry (no silent overwrite)',
  )

  // "default" round trip + remove deletes exactly one key.
  const defaultSave = await postJson(origin, '/api/config/preset-models', { layer: 'project', entries: { 'rdd-dev': 'default' } })
  assertTrue(defaultSave.status === 200 && readJsonFile(projectFileOf(seed.root))?.['rdd-dev'] === 'default', 'POST preset: the "default" sentinel round-trips verbatim')
  const removed = await postJson(origin, '/api/config/preset-models', { layer: 'project', remove: ['rdd-dev'] })
  const afterRemove = readJsonFile(projectFileOf(seed.root))
  assertTrue(removed.status === 200 && afterRemove?.['rdd-dev'] === undefined, 'POST preset: `remove` deletes exactly the named key')
  seed({ 'rdd-dev': { provider: 'p', model: 'm' }, 'rdd-pm': { provider: 'keep-p', model: 'keep-m' } }, null)
  await postJson(origin, '/api/config/preset-models', { layer: 'project', remove: ['rdd-dev'] })
  assertTrue(deepJsonEqual(readJsonFile(projectFileOf(seed.root)), { 'rdd-pm': { provider: 'keep-p', model: 'keep-m' } }), 'POST preset: `remove` leaves the file\u2019s other entries untouched')

  // concurrent writes: every patch merges against the file as of its turn.
  seed({ 'rdd-pm': { provider: 'keep-concurrent-provider', model: 'keep-concurrent-model' } }, null)
  const concurrent = await Promise.all([
    postJson(origin, '/api/config/preset-models', { layer: 'project', entries: { 'rdd-dev': { provider: 'c1-p', model: 'c1-m' } } }),
    postJson(origin, '/api/config/preset-models', { layer: 'project', entries: { 'rdd-qa': { provider: 'c2-p', model: 'c2-m' } } }),
    postJson(origin, '/api/config/preset-models', { layer: 'project', entries: { 'rdd-eval': { provider: 'c3-p', model: 'c3-m' } } }),
    postJson(origin, '/api/config/preset-models', { layer: 'project', entries: { 'rdd-ux': { provider: 'c4-p', model: 'c4-m' } } }),
  ])
  const concurrentObject = readJsonFile(projectFileOf(seed.root))
  const concurrentTmp = readdirSync(join(seed.root, '.rdd')).filter((name) => /preset-models\.json\..*\.tmp$/.test(name))
  assertTrue(
    concurrent.every((result) => result.status === 200) &&
      deepJsonEqual(concurrentObject?.['rdd-pm'], { provider: 'keep-concurrent-provider', model: 'keep-concurrent-model' }) &&
      deepJsonEqual(concurrentObject?.['rdd-dev'], { provider: 'c1-p', model: 'c1-m' }) &&
      deepJsonEqual(concurrentObject?.['rdd-qa'], { provider: 'c2-p', model: 'c2-m' }) &&
      concurrentTmp.length === 0,
    'POST preset: concurrent saves all merge (no lost update) and leave no tmp residue',
    JSON.stringify(concurrentObject),
  )

  // ══ 4. SSR truth (observation face without JavaScript) ═════════════════
  seed(
    { 'rdd-dev': { provider: 'project-provider', model: 'project-model-dev' }, 'rdd-qa': 'default', 'rdd-pse': { provider: 'pse-provider', model: 'pse-model', fallback: { provider: 'fb-provider', model: 'fb-model' } }, 'rdd-unknown-proj': { provider: 's', model: 't' } },
    { 'rdd-dev': { provider: 'user-provider', model: 'user-model-dev', reasoningEffort: 'high' }, 'rdd-pm': { provider: 'u', model: 'user-pm-model', mystery: 'keep-me' }, 'rdd-unknown-layer': { provider: 'g', model: 'h' } },
  )
  const page = await (await fetch(`${origin}/config`)).text()
  const text = visibleText(page)
  assertTrue(page.includes('id="ops-module-preset"') && /id="ops-module-preset" open/.test(page), 'SSR: the preset module ships as the ninth module and is expanded by default')
  assertTrue(hasPath(text, userFile) && hasPath(text, projectFileOf(seed.root)), 'SSR: both absolute layer paths render in the page')
  assertTrue(text.includes('三个可写点') && /本机所有项目/.test(text) && /当前数据根/.test(text), 'SSR: the page declares three writable points and both influence scopes')
  assertTrue((text.match(/两层均无条目/g) ?? []).length >= 1 && text.includes('跟随部署默认'), 'SSR: the merged view spells out unconfigured = follow the deployment default')
  assertTrue(text.includes('用户级') && text.includes('项目级') && text.includes('覆盖用户级') && text.includes('项目级显式 default'), 'SSR: the merged view names the source and the whole-entry override fact')
  assertTrue(text.includes('rdd-unknown-layer') && text.includes('rdd-unknown-proj') && text.includes('mystery') && /被引擎忽略/.test(text), 'SSR: unknown preset ids and unknown keys are visible with the "被引擎忽略" mark')
  assertTrue(text.includes('rdd-pse') && text.includes('fb-provider') && text.includes('high') && text.includes('default'), 'SSR: route / effort / fallback / "default" values render in the layer cards')
  assertTrue(page.includes('<template id="preset-editor-template">') && page.includes('data-mode-input') && page.includes('data-f="fallback.provider"') && page.includes('data-act="save-layer"') && page.includes('data-act="remove-entry"') && page.includes('data-note'), 'SSR: the client editor template carries the full DOM contract')
  assertTrue(page.includes('id="preset-models-data"') && page.includes('preset-editor') && page.includes('aria-expanded="false"'), 'SSR: the data island + row editor shells ship (island feeds prefill/dirty check)')
  assertTrue((page.match(/data-act="toggle-editor"[^>]*disabled/g) ?? []).length === 10, 'SSR: all ten edit buttons ship disabled (JS enables them; no fake no-JS entry)')
  const island = (() => {
    const match = /<script type="application\/json" id="preset-models-data">([\s\S]*?)<\/script>/.exec(page)
    if (match === null) return null
    try {
      return JSON.parse(match[1])
    } catch {
      return null
    }
  })()
  assertTrue(
    island !== null && island.presets.length === 10 && island.files.user.state === 'present' && island.files.project.state === 'present' &&
      island.presets.every((preset) => preset.id !== '' && 'user' in preset && 'project' in preset),
    'SSR: the data island parses and carries both layers per known preset (client prefill source)',
    island === null ? 'unparseable' : JSON.stringify({ presets: island.presets?.length, user: island.files?.user?.state }),
  )
  assertTrue(
    (page.match(/<tr class="preset-editor" id="a-editor-[^"]+" data-client-editor="1"/g) ?? []).length === 10 &&
      (page.match(/data-editor="a-editor-[^"]+"/g) ?? []).length === 10,
    'SSR: every merged row has exactly one matching empty editor row (single-open row editors)',
  )
  assertTrue(page.includes('保存需启用 JavaScript'), 'SSR: the no-JS caveat states that saving needs JavaScript')
  const configApi = await (await fetch(`${origin}/api/config`)).json()
  assertTrue(
    configApi.data.presetModels?.knownPresetIds?.length === 10 &&
      configApi.data.presetModels?.user?.status === 'valid' && configApi.data.presetModels?.project?.status === 'valid' &&
      configApi.data.presetModels?.merged?.rows?.length === 10,
    'API: /api/config carries data.presetModels (layers + merged rows)',
  )

  // Invalid file → fail-loud in the page, never an empty configuration.
  seed('{ "rdd-dev": ', { 'rdd-pm': { provider: 'u', model: 'user-pm-model' } })
  const brokenPage = visibleText(await (await fetch(`${origin}/config`)).text())
  assertTrue(
    brokenPage.includes('文件非法') && brokenPage.includes('合并视图不可用') && hasPath(brokenPage, projectFileOf(seed.root)) && /JSON|not valid/.test(brokenPage) && brokenPage.includes('user-pm-model'),
    'SSR: an invalid layer shows 文件非法 + 合并视图不可用 + path + parse reason, while the other layer still renders',
  )
  seed({ 'rdd-dev': { provider: 'p', model: 'project-model-dev' } }, null)
  const missingUserPage = visibleText(await (await fetch(`${origin}/config`)).text())
  assertTrue(
    missingUserPage.includes('用户级文件不存在') && missingUserPage.includes('新建用户级文件并写入') && hasPath(missingUserPage, userFile) && missingUserPage.includes('project-model-dev'),
    'SSR: a missing user-level file shows path + 不存在 + the create affordance while the project level still renders',
  )

  // Module metadata (single source) — the ninth module's four rows.
  const presetModule = MODULE_DEFS.find((module) => module.key === 'preset')
  assertTrue(presetModule !== undefined && presetModule.items.length === 4 && presetModule.items.filter((item) => item.editable).length === 2, 'modules: the preset module contributes four rows, two editable (two layer files)')
  const configEnvelope = readConfig(contextOf(seed.root))
  assertTrue(configEnvelope.data.modules.defs.length === 9 && configEnvelope.data.modules.items.length === 34, 'modules: 9 defs / 34 items after the preset module', `${configEnvelope.data.modules.defs.length}/${configEnvelope.data.modules.items.length}`)

  // ══ 6. yaml-subset: the fail-closed block-YAML reader ══════════════════
  const fixtureDir = join(here, 'fixtures', 'preset-model-sources')
  const dshSample = readFileSync(join(fixtureDir, 'dsh-cordis.patch.sample.yml'), 'utf8')
  const yamlSample = yamlSubset.parseYamlSubset(dshSample)
  assertTrue(
    yamlSample.problem === null && Array.isArray(yamlSample.value) && yamlSample.value.length === 5,
    'yaml: the DSH-shaped sample parses to the five loader entries',
    JSON.stringify(yamlSample.problem),
  )
  const sampleEntries = Array.isArray(yamlSample.value) ? yamlSample.value : []
  assertTrue(sampleEntries.filter((entry) => entry.id === 'llm-pi-ai').length === 2, 'yaml: two same-id llm-pi-ai entries are preserved in document order (merge is the adapter\'s job)')
  assertTrue(sampleEntries.find((entry) => entry.id === 'disabled-provider')?.disabled === true, 'yaml: a boolean scalar resolves to true (disabled entries stay distinguishable)')
  const scalarSeq = yamlSubset.parseYamlSubset('- alpha\n- beta\n- "gamma delta"\n- \'it\'\'s\'\n')
  assertTrue(deepJsonEqual(scalarSeq.value, ['alpha', 'beta', 'gamma delta', "it's"]), 'yaml: `- scalar` sequences + both quote styles parse', JSON.stringify(scalarSeq))
  const emptyFlow = yamlSubset.parseYamlSubset('inject: []\nmeta: {}\nblank:\n')
  assertTrue(deepJsonEqual(emptyFlow.value, { inject: [], meta: {}, blank: null }), 'yaml: empty flow collections are empty sequence / mapping (a leading `[]` patch is not a parse error)', JSON.stringify(emptyFlow.value))
  const opaqueFlow = yamlSubset.parseYamlSubset('a: { b: 1 }\nc: [1, 2]\n')
  assertTrue(typeof opaqueFlow.value?.a === 'string' && typeof opaqueFlow.value?.c === 'string', 'yaml: non-empty flow collections stay opaque scalars (never descended into)')
  const tagged = yamlSubset.parseYamlSubset("baseURL: !!js process.env.X\nmode: !!js a ?? 'b'\n")
  assertTrue(tagged.value?.baseURL === 'process.env.X' && tagged.value?.mode === "a ?? 'b'", 'yaml: `!!tag` prefixes keep their remainder as an opaque string', JSON.stringify(tagged.value))
  const blockScalar = yamlSubset.parseYamlSubset('note: |\n  line one\n  line two\nafter: ok\n')
  assertTrue(blockScalar.value?.note === 'line one\nline two' && blockScalar.value?.after === 'ok', 'yaml: block scalars are opaque text and do not swallow following keys')
  const yamlRejections = [
    ['anchor', '- &a one\n', 'unsupported-yaml'],
    ['alias', '- *a\n', 'unsupported-yaml'],
    ['merge key', '<<: a\n', 'unsupported-yaml'],
    ['explicit key', '? a\n', 'unsupported-yaml'],
    ['tab indent', '- id: x\n\t- id: y\n', 'tab-indent'],
    ['duplicate key', 'a: 1\na: 2\n', 'duplicate-key'],
    ['multi doc', '- a\n---\n- b\n', 'multi-doc'],
    ['unterminated quote', 'a: "oops\n', 'parse-error'],
    ['bad indent', 'a:\n  - b\n c: 1\n', 'parse-error'],
  ]
  const yamlMisses = yamlRejections.filter(([, text, code]) => yamlSubset.parseYamlSubset(text).problem?.code !== code)
  assertTrue(yamlMisses.length === 0, 'yaml: every unsupported construct is rejected with its own problem code', yamlMisses.map(([label]) => label).join(','))
  const leakyYaml = yamlSubset.parseYamlSubset('- &SENTINEL-INLINE-LEAK value\n')
  assertTrue(
    leakyYaml.problem !== null && !leakyYaml.problem.message.includes('SENTINEL-INLINE-LEAK'),
    'yaml: a problem message carries the category + line number, never line content',
    leakyYaml.problem?.message,
  )
  assertTrue(io.parseJsonc('// c\n{ "a": 1, /* x */ "b": [1,2,], }\n').value !== null, 'io: parseJsonc strips comments + trailing commas')
  assertTrue(io.parseJsonc('{ not json').error !== null, 'io: parseJsonc reports unparsable input instead of throwing')
  assertTrue(io.sha256Text('abc') === sha256(Buffer.from('abc', 'utf8')), 'io: sha256Text matches createHash("sha256").update(text)')

  // ══ 7. candidate sources (three read-only adapters) ════════════════════
  const sourceHome = makeWorkspace('source-home')
  const sourcePaths = {
    dsh: join(sourceHome, '.dsh', 'profiles', 'web', 'cordis.patch.yml'),
    opencode: join(sourceHome, '.config', 'opencode', 'opencode.jsonc'),
    claude: join(sourceHome, '.claude', 'settings.json'),
  }
  const SENTINELS = { dsh: 'sk-SENTINEL-DSH-KEY', opencode: 'sk-SENTINEL-OPENCODE-KEY', mcp: 'sk-SENTINEL-MCP-TOKEN', claude: 'sk-SENTINEL-CLAUDE-TOKEN' }
  function useSourceHome() {
    process.env.DSH_HOME = join(sourceHome, '.dsh')
    process.env.XDG_CONFIG_HOME = join(sourceHome, '.config')
    process.env.CLAUDE_CONFIG_DIR = join(sourceHome, '.claude')
  }
  function writeAllSources() {
    useSourceHome()
    writeTextFile(sourcePaths.dsh, readFileSync(join(fixtureDir, 'dsh-cordis.patch.sample.yml'), 'utf8'))
    writeTextFile(sourcePaths.opencode, readFileSync(join(fixtureDir, 'opencode.sample.jsonc'), 'utf8'))
    writeTextFile(sourcePaths.claude, readFileSync(join(fixtureDir, 'claude-settings.sample.json'), 'utf8'))
  }
  writeAllSources()
  let candidates = sourceReader.readPresetModelCandidates()
  const dshSource = candidates.sources.find((source) => source.key === 'dsh')
  const openCodeSource = candidates.sources.find((source) => source.key === 'opencode')
  const claudeSource = candidates.sources.find((source) => source.key === 'claude')
  assertTrue(
    candidates.sources.length === 3 && dshSource.status === 'ok' && openCodeSource.status === 'ok' && claudeSource.status === 'ok',
    'sources: all three adapters read their fixture into status ok',
    candidates.sources.map((source) => `${source.key}:${source.status}:${source.reason ?? ''}`).join(','),
  )
  assertTrue(
    dshSource.path === sourcePaths.dsh && openCodeSource.path === sourcePaths.opencode && claudeSource.path === sourcePaths.claude,
    'sources: each source reports its resolved absolute path',
  )
  const gateway = candidates.providers.find((provider) => provider.id === 'acme-gateway')
  assertTrue(
    gateway !== undefined && deepJsonEqual(gateway.models.map((model) => model.id), ['acme-pro', 'acme-mini', 'shared-model', 'acme-opencode-only']) && deepJsonEqual(gateway.sources, ['dsh', 'opencode']) && gateway.nonDsh === true,
    'sources: same provider id across sources merges (later DSH entry wins its own models, OpenCode unions in)',
    JSON.stringify(gateway),
  )
  const official = candidates.providers.find((provider) => provider.id === 'deepseek-official')
  assertTrue(official !== undefined && official.models.length === 2 && official.sources.includes('dsh'), 'sources: llm-deepseek without config.provider maps to deepseek-official')
  assertTrue(!candidates.providers.some((provider) => provider.id === 'disabled-gateway'), 'sources: a disabled patch entry contributes no candidates')
  const anthropic = candidates.providers.find((provider) => provider.id === 'anthropic')
  assertTrue(
    anthropic !== undefined && anthropic.inferredProvider === true && anthropic.nonDsh === true && deepJsonEqual(anthropic.models.map((model) => model.name), ['Haiku', 'Sonnet', 'Opus']),
    'sources: Claude Code candidates use the inferred anthropic provider with tier names as display names',
    JSON.stringify(anthropic),
  )
  assertTrue(
    !candidates.providers.some((provider) => provider.id === '' || provider.models.some((model) => model.id === '')),
    'sources: empty provider / model ids never reach the candidate surface',
  )
  const dshText = JSON.stringify(candidates.sources)
  assertTrue(Object.values(SENTINELS).every((secret) => !dshText.includes(secret)), 'sources: the candidate payload carries zero secret fields (whitelist projection)')

  // Four states never impersonate each other, per source.
  useSourceHome()
  rmSync(sourcePaths.dsh, { force: true })
  let states = sourceReader.readPresetModelCandidates()
  assertTrue(states.sources.find((source) => source.key === 'dsh').status === 'missing', 'sources: an absent file is `missing`, never `empty`')
  writeTextFile(sourcePaths.dsh, '# empty patch layer\n[]\n')
  states = sourceReader.readPresetModelCandidates()
  assertTrue(
    states.sources.find((source) => source.key === 'dsh').status === 'empty' &&
      /内置路由/.test(states.sources.find((source) => source.key === 'dsh').note),
    'sources: a root `[]` patch is `empty` with the built-in-routes note (not a parse error)',
  )
  writeTextFile(sourcePaths.dsh, '- id: llm-pi-ai\n\tconfig: broken\n')
  states = sourceReader.readPresetModelCandidates()
  assertTrue(states.sources.find((source) => source.key === 'dsh').status === 'error' && states.sources.find((source) => source.key === 'dsh').reason === 'parse-error', 'sources: a tab-indented patch is `error parse-error`')
  writeTextFile(sourcePaths.dsh, '- &anchor one\n')
  states = sourceReader.readPresetModelCandidates()
  assertTrue(states.sources.find((source) => source.key === 'dsh').reason === 'unsupported-yaml', 'sources: an anchor keeps its own reason category (unsupported-yaml)')
  writeTextFile(sourcePaths.dsh, `- id: llm-pi-ai\n  pad: ${'x'.repeat(1024 * 1024 + 8)}\n`)
  states = sourceReader.readPresetModelCandidates()
  assertTrue(states.sources.find((source) => source.key === 'dsh').status === 'error' && states.sources.find((source) => source.key === 'dsh').reason === 'file-too-large', 'sources: a source over 1 MiB is `error file-too-large` (the byte guard replaces a wall-clock timeout)')
  rmSync(sourcePaths.dsh, { force: true })
  mkdirSync(sourcePaths.dsh, { recursive: true })
  states = sourceReader.readPresetModelCandidates()
  assertTrue(states.sources.find((source) => source.key === 'dsh').status === 'error', 'sources: a directory where the file should be is `error`, not silently empty')
  rmSync(sourcePaths.dsh, { recursive: true, force: true })
  writeTextFile(sourcePaths.opencode, '{ "provider": { "broken": ')
  writeTextFile(sourcePaths.claude, '{ "env": { "ANTHROPIC_AUTH_TOKEN": "sk-SENTINEL-CLAUDE-TOKEN"\n')
  states = sourceReader.readPresetModelCandidates()
  assertTrue(
    states.sources.find((source) => source.key === 'opencode').status === 'error' &&
      states.sources.find((source) => source.key === 'opencode').reason === 'parse-error' &&
      states.sources.find((source) => source.key === 'claude').status === 'error',
    'sources: each adapter fails independently with `error` + a reason category',
  )
  assertTrue(!JSON.stringify(states.sources).includes('sk-SENTINEL-CLAUDE-TOKEN'), 'sources: an error state never echoes file content')
  writeTextFile(sourcePaths.claude, `${JSON.stringify({ env: { ANTHROPIC_BASE_URL: 'x' } })}\n`)
  states = sourceReader.readPresetModelCandidates()
  assertTrue(states.sources.find((source) => source.key === 'claude').status === 'empty', 'sources: a settings file without the three model keys is `empty`')
  rmSync(sourcePaths.claude, { force: true })
  writeTextFile(sourcePaths.opencode, `${JSON.stringify({ model: 'x' })}\n`)
  states = sourceReader.readPresetModelCandidates()
  assertTrue(states.sources.find((source) => source.key === 'opencode').status === 'empty', 'sources: an OpenCode config without a provider key is `empty`')
  writeAllSources()

  // Home resolution follows DSH's own order ($DSH_HOME → ~/.dsh) and expands ~/.
  useSourceHome()
  const explicitHome = sourceReader.dshHome()
  process.env.DSH_HOME = '   '
  assertTrue(sourceReader.dshHome() === join(homedir(), '.dsh'), 'sources: a blank DSH_HOME falls back to ~/.dsh (same order as resolveDshHome)')
  process.env.DSH_HOME = '~/custom-dsh'
  assertTrue(sourceReader.dshHome() === join(homedir(), 'custom-dsh'), 'sources: a `~/`-prefixed DSH_HOME expands against the home directory')
  process.env.DSH_HOME = join(sourceHome, '.dsh')
  assertTrue(sourceReader.dshHome() === explicitHome, 'sources: an explicit DSH_HOME wins over ~/.dsh')
  process.env.XDG_CONFIG_HOME = '  '
  process.env.CLAUDE_CONFIG_DIR = '  '
  assertTrue(sourceReader.openCodePath() === join(homedir(), '.config', 'opencode', 'opencode.jsonc'), 'sources: a blank XDG_CONFIG_HOME falls back to ~/.config')
  assertTrue(sourceReader.claudeSettingsPath() === join(homedir(), '.claude', 'settings.json'), 'sources: a blank CLAUDE_CONFIG_DIR falls back to ~/.claude')
  writeAllSources()

  // ══ 8. raw write face (validate / apply) ═══════════════════════════════
  seed.root = makeWorkspace('raw')
  seed({ 'rdd-dev': { provider: 'keep-p', model: 'keep-m' } }, null)
  const rawServer = await listen(contextOf(seed.root))
  const rawOrigin = `http://127.0.0.1:${rawServer.address().port}`
  const projectTarget = projectFileOf(seed.root)
  const rawValid = await postJson(rawOrigin, '/api/config/preset-models/raw/validate', { layer: 'project', text: '{"rdd-dev":{"provider":"p","model":"m"}}\n' })
  assertTrue(
    rawValid.status === 200 && rawValid.payload?.ok === true && rawValid.payload?.code === 'valid' && hasPath(rawValid.text, projectTarget),
    'raw validate: a legal body is 200 {ok,code:valid,path} and writes nothing',
    JSON.stringify(rawValid.payload),
  )
  const validateFieldBad = await postJson(rawOrigin, '/api/config/preset-models/raw/validate', { layer: 'project', text: '{"rdd-dev":{"provider":"","model":"m","fallback":{"provider":"p","model":""}}}' })
  const validateFieldPaths = (validateFieldBad.payload?.errors ?? []).map((error) => error.path)
  assertTrue(
    validateFieldBad.status === 200 && validateFieldBad.payload?.code === 'invalid' &&
      validateFieldPaths.includes('rdd-dev.provider') && validateFieldPaths.includes('rdd-dev.fallback.model') &&
      typeof validateFieldBad.payload?.parserMessage === 'string' && hasPath(validateFieldBad.payload.parserMessage, projectTarget),
    'raw validate: semantic errors are positional JSON paths + the mirror message',
    JSON.stringify(validateFieldBad.payload),
  )
  const validateSyntax = await postJson(rawOrigin, '/api/config/preset-models/raw/validate', { layer: 'project', text: '{"a":1,}' })
  const syntaxError = validateSyntax.payload?.errors?.[0] ?? {}
  assertTrue(
    validateSyntax.payload?.code === 'invalid' && syntaxError.path === '$json' && syntaxError.line === 1 && typeof syntaxError.column === 'number',
    'raw validate: a JSON syntax error reports `$json` + parser line/column',
    JSON.stringify(syntaxError),
  )
  const validateTop = await postJson(rawOrigin, '/api/config/preset-models/raw/validate', { layer: 'project', text: '["p","m"]' })
  assertTrue(validateTop.payload?.code === 'invalid' && validateTop.payload?.errors?.[0]?.path === '<root>', 'raw validate: a non-object top level is reported as `<root>`')
  const validateWarn = await postJson(rawOrigin, '/api/config/preset-models/raw/validate', { layer: 'project', text: '{"rdd-dev":{"provider":"p","model":"m","mystery":1},"rdd-ghost":{"provider":"g","model":"g"}}' })
  assertTrue(
    validateWarn.payload?.code === 'valid' && Array.isArray(validateWarn.payload?.warnings) && validateWarn.payload.warnings.some((warning) => warning.includes('rdd-ghost')),
    'raw validate: unknown keys / unknown preset ids are warnings, not errors',
    JSON.stringify(validateWarn.payload),
  )
  const rawShapeCases = [
    ['missing layer', { text: '{}' }],
    ['bad layer', { layer: 'global', text: '{}' }],
    ['empty text', { layer: 'project', text: '   ' }],
    ['apply without baseline', { layer: 'project', text: '{}' }],
    ['apply with bad baseline', { layer: 'project', text: '{}', baseline: 'xyz' }],
  ]
  for (const [label, body] of rawShapeCases) {
    const endpoint = label.startsWith('apply') ? 'raw/apply' : 'raw/validate'
    const outcome = await postJson(rawOrigin, `/api/config/preset-models/${endpoint}`, body)
    assertTrue(outcome.status === 400 && outcome.payload?.code === 'invalid-payload', `raw: ${label} → 400 invalid-payload`, `${outcome.status}`)
  }
  const rawOversized = await postJson(rawOrigin, '/api/config/preset-models/raw/apply', { layer: 'project', text: `{"rdd-dev":{"provider":"p","model":"${'m'.repeat(9000)}"}}`, baseline: null })
  assertTrue(rawOversized.status === 413 && rawOversized.payload?.code === 'payload-too-large', 'raw apply: an oversized body is 413')

  // baseline gate: null ⇔ the file does not exist.
  rmSync(projectTarget, { force: true })
  const createApply = await postJson(rawOrigin, '/api/config/preset-models/raw/apply', { layer: 'project', text: '{"rdd-dev":{"provider":"created-p","model":"created-m"}}', baseline: null })
  const createdText = fileText(projectTarget)
  assertTrue(
    createApply.status === 200 && createApply.payload?.code === 'applied' && createApply.payload?.layer === 'project' &&
      deepJsonEqual(readJsonFile(projectTarget), { 'rdd-dev': { provider: 'created-p', model: 'created-m' } }) &&
      createdText === `${JSON.stringify({ 'rdd-dev': { provider: 'created-p', model: 'created-m' } }, null, 2)}\n`,
    'raw apply: a missing file is created from ONLY the submitted content, in the shared 2-space + newline format',
    JSON.stringify(createApply.payload),
  )
  assertTrue(typeof createApply.payload?.merged?.rows?.length === 'number' && typeof createApply.payload?.layerView === 'object', 'raw apply: the 200 body carries the post-write layer + merged views')
  rmSync(projectTarget, { force: true })
  const missingNonStale = await postJson(rawOrigin, '/api/config/preset-models/raw/apply', { layer: 'project', text: '{}', baseline: sha256(Buffer.from('', 'utf8')) })
  assertTrue(missingNonStale.status === 409 && missingNonStale.payload?.code === 'stale-baseline' && !existsSync(projectTarget), 'raw apply: a missing file rejects a non-null baseline (409), creating nothing')
  const currentText = fileText(projectTarget) === '' ? '{"rdd-qa":{"provider":"seed-p","model":"seed-m"}}\n' : fileText(projectTarget)
  writeTextFile(projectTarget, currentText)
  const baselineOfDisk = sha256(Buffer.from(currentText, 'utf8'))
  const staleDigest = sha256(Buffer.from(fileText(projectTarget), 'utf8'))
  const staleApply = await postJson(rawOrigin, '/api/config/preset-models/raw/apply', { layer: 'project', text: '{"rdd-qa":{"provider":"stale-p","model":"stale-m"}}', baseline: sha256(Buffer.from('something else', 'utf8')) })
  assertTrue(
    staleApply.status === 409 && staleApply.payload?.code === 'stale-baseline' && /文件已被修改|重新加载/.test(staleApply.text) &&
      sha256(Buffer.from(fileText(projectTarget), 'utf8')) === staleDigest,
    'raw apply: a stale baseline is 409 with the reload hint and leaves the file byte-identical',
    JSON.stringify(staleApply.payload),
  )
  const acceptedApply = await postJson(rawOrigin, '/api/config/preset-models/raw/apply', {
    layer: 'project',
    text: '{"rdd-pm":{"provider":"kept-p","model":"kept-m","mystery":"keep-me"},"rdd-dev":{"provider":"new-p","model":"new-m","fallback":{"provider":"f","model":"g"}},"rdd-ghost":{"provider":"g","model":"g"}}',
    baseline: baselineOfDisk,
  })
  const acceptedObject = readJsonFile(projectTarget)
  assertTrue(
    acceptedApply.status === 200 && deepJsonEqual(acceptedObject?.['rdd-dev'], { provider: 'new-p', model: 'new-m', fallback: { provider: 'f', model: 'g' } }) &&
      deepJsonEqual(acceptedObject?.['rdd-pm'], { provider: 'kept-p', model: 'kept-m', mystery: 'keep-me' }) &&
      deepJsonEqual(acceptedObject?.['rdd-ghost'], { provider: 'g', model: 'g' }) &&
      !('rdd-qa' in (acceptedObject ?? {})),
    'raw apply: key order, unknown keys and unknown preset ids survive (the submitted object is written verbatim)',
    JSON.stringify(acceptedObject),
  )
  assertTrue(
    readFileSync(projectTarget, 'utf8') === `${JSON.stringify(acceptedObject, null, 2)}\n`,
    'raw apply: the file is re-serialised in the shared write format (2 spaces + one trailing newline)',
  )
  const beforeInvalid = sha256(Buffer.from(fileText(projectTarget), 'utf8'))
  const invalidRawApply = await postJson(rawOrigin, '/api/config/preset-models/raw/apply', {
    layer: 'project',
    text: '{"rdd-dev":{"provider":"","model":"m"}}',
    baseline: sha256(Buffer.from(fileText(projectTarget), 'utf8')),
  })
  assertTrue(
    invalidRawApply.status === 422 && invalidRawApply.payload?.code === 'invalid-raw' &&
      (invalidRawApply.payload?.errors ?? []).some((error) => error.path === 'rdd-dev.provider') &&
      sha256(Buffer.from(fileText(projectTarget), 'utf8')) === beforeInvalid,
    'raw apply: an invalid body is 422 invalid-raw with field errors and the original bytes stay',
    JSON.stringify(invalidRawApply.payload),
  )
  const tmpLeftovers = readdirSync(join(seed.root, '.rdd')).filter((name) => /preset-models\.json\..*\.tmp$/.test(name))
  assertTrue(tmpLeftovers.length === 0, 'raw apply: no tmp file is left behind', tmpLeftovers.join(','))
  const userRawBaseline = existsSync(userFile) ? sha256(Buffer.from(fileText(userFile), 'utf8')) : null
  const userRawApply = await postJson(rawOrigin, '/api/config/preset-models/raw/apply', { layer: 'user', text: '{"rdd-eval":{"provider":"u-p","model":"u-m"}}', baseline: userRawBaseline })
  assertTrue(
    userRawApply.status === 200 && deepJsonEqual(readJsonFile(userFile), { 'rdd-eval': { provider: 'u-p', model: 'u-m' } }) &&
      resolve(userRawApply.payload.path.replaceAll('/', require_sep())) === resolve(userFile),
    'raw apply: the user level lands inside the redirected temp home',
    JSON.stringify(userRawApply.payload),
  )
  const rawFailRoot = makeWorkspace('raw-writefail')
  mkdirSync(join(rawFailRoot, '.rdd', 'preset-models.json'), { recursive: true })
  const rawFailServer = await listen(contextOf(rawFailRoot))
  const rawFailOrigin = `http://127.0.0.1:${rawFailServer.address().port}`
  const rawFailApply = await postJson(rawFailOrigin, '/api/config/preset-models/raw/apply', { layer: 'project', text: '{"rdd-dev":{"provider":"w","model":"m"}}', baseline: null })
  const rawFailTmp = readdirSync(join(rawFailRoot, '.rdd')).filter((name) => /preset-models\.json\..*\.tmp$/.test(name))
  assertTrue(
    rawFailApply.status >= 400 && rawFailApply.payload?.ok === false && statSync(join(rawFailRoot, '.rdd', 'preset-models.json')).isDirectory() && rawFailTmp.length === 0,
    'raw apply: a write failure is refused (no partial file, no tmp residue)',
    `status=${rawFailApply.status}`,
  )

  // ══ 9. same-gate contract: raw apply ⇔ inline patch ⇔ the mirror ═══════
  seed.root = makeWorkspace('gate')
  seed(null, null)
  const gateServer = await listen(contextOf(seed.root))
  const gateOrigin = `http://127.0.0.1:${gateServer.address().port}`
  const gateSamples = [
    { value: { provider: 'p', model: 'm' }, accept: true },
    { value: { provider: 'p', model: 'm', reasoningEffort: 'high', fallback: { provider: 'f', model: 'g', reasoningEffort: 'low' } }, accept: true },
    { value: 'default', accept: true },
    { value: { provider: '', model: 'm' }, accept: false },
    { value: { provider: 'p', model: '' }, accept: false },
    { value: { provider: 'p' }, accept: false },
    { value: { provider: 'p', model: 'm', reasoningEffort: '' }, accept: false },
    { value: { provider: 'p', model: 'm', fallback: 'x' }, accept: false },
    { value: { provider: 'p', model: 'm', fallback: { provider: 'f' } }, accept: false },
    { value: 42, accept: false },
    { value: null, accept: false },
    { value: ['p', 'm'], accept: false },
  ]
  const gateMismatches = []
  for (const sample of gateSamples) {
    const text = `${JSON.stringify({ 'rdd-dev': sample.value }, null, 2)}\n`
    let mirrorAccepts = true
    try {
      mirror.parsePresetModels(text, 'probe.json', 'project')
    } catch {
      mirrorAccepts = false
    }
    const inspected = mirror.inspectPresetModelsText(text, 'probe.json', 'project')
    if (mirrorAccepts !== sample.accept || inspected.ok !== sample.accept) {
      gateMismatches.push(`${JSON.stringify(sample.value)} parser=${mirrorAccepts} inspect=${inspected.ok} expected=${sample.accept}`)
    }
  }
  assertTrue(gateMismatches.length === 0, 'same gate: inspectPresetModelsText.ok ⇔ parsePresetModels throws ⇔ expected verdict', gateMismatches.join(' | '))
  const gateObject = { 'rdd-dev': { provider: 'same-p', model: 'same-m', fallback: { provider: 'same-fb-p', model: 'same-fb-m' } }, 'rdd-qa': 'default' }
  const gateRawText = `${JSON.stringify(gateObject, null, 2)}\n`
  const gateRaw = await postJson(gateOrigin, '/api/config/preset-models/raw/apply', { layer: 'project', text: gateRawText, baseline: null })
  const gateRawBytes = fileText(projectFileOf(seed.root))
  seed(null, null)
  for (const [presetId, value] of Object.entries(gateObject)) {
    await postJson(gateOrigin, '/api/config/preset-models', { layer: 'project', entries: { [presetId]: value } })
  }
  const gateInlineBytes = fileText(projectFileOf(seed.root))
  assertTrue(
    gateRaw.status === 200 && gateRawBytes !== '' && gateRawBytes === gateInlineBytes,
    'same gate: the raw apply and the inline patch produce byte-identical files for the same content',
    `raw=${JSON.stringify(gateRawBytes)} inline=${JSON.stringify(gateInlineBytes)}`,
  )
  const gateRawReject = await postJson(gateOrigin, '/api/config/preset-models/raw/apply', { layer: 'project', text: '{"rdd-dev":{"provider":"","model":"m"}}', baseline: sha256(Buffer.from(gateInlineBytes, 'utf8')) })
  const gateInlineReject = await postJson(gateOrigin, '/api/config/preset-models', { layer: 'project', entries: { 'rdd-dev': { provider: '', model: 'm' } } })
  assertTrue(gateRawReject.status === 422 && gateInlineReject.status === 422, 'same gate: the same illegal content is rejected by both write paths')

  // ══ 10. SSR truth for the new surfaces ═════════════════════════════════
  writeAllSources()
  seed.root = makeWorkspace('ssr')
  seed(
    { 'rdd-dev': { provider: 'project-provider', model: 'project-model' }, 'rdd-qa': 'default' },
    { 'rdd-cto': { provider: 'user-provider', model: 'user-model' } },
  )
  const ssrServer = await listen(contextOf(seed.root))
  const ssrOrigin = `http://127.0.0.1:${ssrServer.address().port}`
  const captured = []
  const originalWrite = process.stdout.write.bind(process.stdout)
  process.stdout.write = (chunk, encoding, callback) => {
    captured.push(typeof chunk === 'string' ? chunk : Buffer.from(chunk).toString('utf8'))
    return originalWrite(chunk, encoding, callback)
  }
  let ssrPage = ''
  let ssrApi = ''
  try {
    ssrPage = await (await fetch(`${ssrOrigin}/config`)).text()
    ssrApi = await (await fetch(`${ssrOrigin}/api/config`)).text()
  } finally {
    process.stdout.write = originalWrite
  }
  const ssrText = visibleText(ssrPage)
  const sourceRows = (ssrPage.match(/class="preset-source" data-source-key="(dsh|opencode|claude)"/g) ?? []).length
  assertTrue(sourceRows === 3, 'SSR: the candidate-source strip renders one row per source', String(sourceRows))
  assertTrue(
    hasPath(ssrText, sourcePaths.dsh) && hasPath(ssrText, sourcePaths.opencode) && hasPath(ssrText, sourcePaths.claude) &&
      /已读取 \d+ 个 provider · \d+ 个模型/.test(ssrText) && ssrText.includes('模型候选来源'),
    'SSR: each source row carries the absolute path and the「已读取 N 个 provider · M 个模型」status',
  )
  assertTrue(/非 DSH 路由 id/.test(ssrText) && /引擎校验/.test(ssrText), 'SSR: the non-DSH non-blocking note is present without JavaScript')
  assertTrue(
    (ssrPage.match(/data-act="toggle-raw" data-layer-raw="(user|project)" disabled/g) ?? []).length === 2,
    'SSR: both raw-editor entries ship disabled (no fake no-JS entry)',
  )
  assertTrue(ssrPage.includes('>编辑原文</button>') && ssrPage.includes('data-act="toggle-raw" data-layer-raw="user"'), 'SSR: the raw entry label follows the layer state (编辑原文 / 新建原文 / 修复原文)')
  assertTrue(
    (ssrPage.match(/data-f-select="/g) ?? []).length === 8 && ssrPage.includes('data-custom-input') && ssrPage.includes('data-enum-hint='),
    'SSR: the editor template carries four enum selects per layer plus the custom inputs and source hints',
    String((ssrPage.match(/data-f-select="/g) ?? []).length),
  )
  assertTrue(ssrPage.includes('data-custom>') && /data-sources="dsh/.test(ssrPage) && ssrPage.includes('data-non-dsh="1"'), 'SSR: provider options carry source / non-DSH annotations and the explicit「自定义…」item')
  assertTrue(ssrPage.includes('id="preset-raw-template"') && ssrPage.includes('data-raw-input') && ssrPage.includes('data-raw-errors') && ssrPage.includes('data-raw-warnings') && ssrPage.includes('data-raw-warn-actions'), 'SSR: the raw editor template carries the fixed DOM contract')
  const ssrIsland = (() => {
    const match = /<script type="application\/json" id="preset-models-data">([\s\S]*?)<\/script>/.exec(ssrPage)
    if (match === null) return null
    try {
      return JSON.parse(match[1])
    } catch {
      return null
    }
  })()
  assertTrue(
    ssrIsland !== null && Array.isArray(ssrIsland.candidates?.sources) && ssrIsland.candidates.sources.length === 3 && Array.isArray(ssrIsland.candidates.providers) &&
      typeof ssrIsland.raw?.user?.text === 'string' && typeof ssrIsland.raw?.project?.text === 'string' && /^[0-9a-f]{64}$/.test(ssrIsland.raw.project.baseline),
    'SSR: the data island carries candidates + raw text + a 64-hex baseline',
    ssrIsland === null ? 'unparseable' : JSON.stringify({ sources: ssrIsland.candidates?.sources?.length, baseline: ssrIsland.raw?.project?.baseline }),
  )
  assertTrue(ssrIsland !== null && ssrIsland.raw.project.text === fileText(projectFileOf(seed.root)), 'SSR: the raw prefill is the exact disk text (byte-for-byte, unknown keys included)')
  assertTrue((ssrPage.match(/data-act="toggle-editor"[^>]*disabled/g) ?? []).length === 10, 'SSR: the #3 assertion (all ten edit buttons disabled) is unchanged')
  const apiCandidates = JSON.parse(ssrApi).data?.presetModels?.candidates
  assertTrue(
    apiCandidates !== undefined && apiCandidates.sources.length === 3 && apiCandidates.providers.length > 0,
    'API: /api/config carries data.presetModels.candidates',
  )
  const leakHaystack = [ssrPage, ssrApi, captured.join('\n')].join('\n')
  const leaked = Object.values(SENTINELS).filter((secret) => leakHaystack.includes(secret))
  assertTrue(leaked.length === 0, 'zero exposure: no sentinel secret reaches the page, the API or the captured logs', leaked.join(','))
  seed('{ "rdd-dev": ', { 'rdd-cto': { provider: 'u', model: 'u-m' } })
  const brokenSsr = visibleText(await (await fetch(`${ssrOrigin}/config`)).text())
  assertTrue(
    brokenSsr.includes('修复原文') && /剩余|就地修复|无法安全解析/.test(brokenSsr) && hasPath(brokenSsr, projectFileOf(seed.root)),
    'SSR: an invalid layer still renders its raw entry as「修复原文」 with the absolute path (the in-place repair path)',
  )
  writeTextFile(sourcePaths.dsh, '# empty patch\n[]\n')
  const emptyPatchSsr = visibleText(await (await fetch(`${ssrOrigin}/config`)).text())
  assertTrue(
    hasPath(emptyPatchSsr, sourcePaths.dsh) && /文件存在 · 无候选/.test(emptyPatchSsr) && /patch 层为空/.test(emptyPatchSsr) && /内置路由/.test(emptyPatchSsr),
    'SSR: a root `[]` patch renders「文件存在 · 无候选」with the built-in-routes note (never a silent empty list)',
  )
  writeAllSources()

  // ══ 5. isolation guarantee ═════════════════════════════════════════════
  const realUserAfter = existsSync(realUserFile) ? sha256(readFileSync(realUserFile)) : null
  assertTrue(realUserAfter === realUserDigest, 'safety: the real ~/.rdd/preset-models.json is never touched by this suite')
} catch (error) {
  console.log(`FAIL  suite crashed: ${error instanceof Error ? error.stack : String(error)}`)
  results.push({ name: 'suite', ok: false, detail: 'crash' })
  exitCode = 1
} finally {
  for (const cleanup of cleanups.reverse()) {
    try {
      await cleanup()
    } catch {
      /* best effort */
    }
  }
  process.env.USERPROFILE = originalEnv.USERPROFILE
  process.env.HOME = originalEnv.HOME
  for (const [key, value] of Object.entries(originalSourceEnv)) {
    if (value === undefined) delete process.env[key]
    else process.env[key] = value
  }
}

const failed = results.filter((entry) => !entry.ok)
console.log('')
console.log(`total: ${results.length}  failed: ${failed.length}`)
if (failed.length > 0) {
  for (const entry of failed) console.log(`  - ${entry.name}   ${entry.detail}`)
  exitCode = 1
}
process.exitCode = exitCode

/** Local separator without importing node:path's sep twice (readability only). */
function require_sep() {
  return process.platform === 'win32' ? '\\' : '/'
}
