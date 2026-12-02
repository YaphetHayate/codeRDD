// DEV self-test for the user-level managed-project list (project-home §persistence).
//
// Covers the store contract in isolation (no HTTP): path resolution + env
// escape hatch, missing/corrupt/invalid-shape degradation, touch upsert with
// addedAt preserved, MRU ordering, win32 case dedupe, the 50-entry cap, atomic
// write hygiene (no .tmp leftovers) and the holder integration (startup touch /
// switch touch / refused switch does not touch / store-less holder is inert).
//
// Run: node rdd-engine/tests/test-dashboard-project-list.mjs
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'

import {
  createProjectStore,
  projectListPath,
  PROJECT_LIST_CAP,
  PROJECT_LIST_SCHEMA,
  readProjectList,
  resolveUserRoot,
} from '../dashboard/lib/project-list.mjs'
import { createDataRootHolder } from '../dashboard/lib/data-root.mjs'

const results = []
const cleanups = []

function assertTrue(condition, name, detail = '') {
  results.push({ name, ok: Boolean(condition), detail })
  console.log(`${condition ? 'PASS' : 'FAIL'}  ${name}${condition ? '' : `   ${detail}`}`)
}

function json(value) {
  return `${JSON.stringify(value, null, 2)}\n`
}

function makeWorkspace(prefix) {
  const root = mkdtempSync(join(tmpdir(), `rdd-projects-${prefix}-`))
  cleanups.push(() => rmSync(root, { recursive: true, force: true }))
  return root
}

/** A directory that satisfies looksLikeDataRoot (has .rdd/changes). */
function makeProjectRoot(prefix) {
  const root = makeWorkspace(prefix)
  mkdirSync(join(root, '.rdd', 'changes', 'archive'), { recursive: true })
  writeFileSync(join(root, '.rdd', 'install.json'), json({ version: '1.4.0' }), 'utf8')
  return root
}

// ── path resolution ───────────────────────────────────────────────────
assertTrue(resolveUserRoot({ env: {}, home: 'C:\\Users\\demo' }) === join('C:\\Users\\demo', '.rdd'), 'path: default user root is <home>/.rdd')
const overrideRoot = resolve(makeWorkspace('override'))
assertTrue(resolveUserRoot({ env: { RDD_USER_ROOT: overrideRoot }, home: 'C:\\Users\\demo' }) === overrideRoot, 'path: RDD_USER_ROOT overrides the home root')
assertTrue(projectListPath(overrideRoot) === join(overrideRoot, 'dashboard', 'projects.json'), 'path: list lives under <userRoot>/dashboard/projects.json')

// ── missing file -> [] without error ─────────────────────────────────
const emptyUserRoot = makeWorkspace('empty')
const missing = readProjectList(emptyUserRoot)
assertTrue(Array.isArray(missing.projects) && missing.projects.length === 0 && missing.error === null, 'read: missing file is an empty list, not an error', JSON.stringify(missing))

// ── touch creates the file, shape + timestamps ───────────────────────
const store = createProjectStore({ userRoot: emptyUserRoot })
const alpha = makeProjectRoot('alpha')
const beta = makeProjectRoot('beta')
const firstTouch = store.touch(alpha)
assertTrue(firstTouch.ok === true && firstTouch.count === 1, 'touch: first project creates the file', JSON.stringify(firstTouch))
const createdPath = projectListPath(emptyUserRoot)
assertTrue(existsSync(createdPath), 'touch: the list file exists on disk')
const created = JSON.parse(readFileSync(createdPath, 'utf8'))
assertTrue(created.$schema === PROJECT_LIST_SCHEMA && Array.isArray(created.projects) && created.projects.length === 1, 'touch: stored shape carries $schema + projects[]', JSON.stringify(created))
assertTrue(created.projects[0].projectRoot === resolve(alpha) && /^\d{4}-\d{2}-\d{2}T/.test(created.projects[0].addedAt) && /^\d{4}-\d{2}-\d{2}T/.test(created.projects[0].lastUsedAt), 'touch: entry stores the resolved root + ISO stamps', JSON.stringify(created.projects[0]))

// ── same root twice -> one entry, addedAt preserved ──────────────────
const addedAt = created.projects[0].addedAt
const secondTouch = store.touch(alpha)
const afterSecond = readProjectList(emptyUserRoot)
assertTrue(secondTouch.ok === true && afterSecond.projects.length === 1, 'touch: re-touching one root keeps exactly one entry', JSON.stringify(afterSecond.projects))
assertTrue(afterSecond.projects[0].addedAt === addedAt, 'touch: addedAt is preserved across touches', `${afterSecond.projects[0].addedAt} != ${addedAt}`)

// ── MRU ordering ─────────────────────────────────────────────────────
store.touch(beta)
let listed = readProjectList(emptyUserRoot).projects
assertTrue(listed.length === 2 && listed[0].projectRoot === resolve(beta), 'order: the newest project is first (MRU)', JSON.stringify(listed.map((entry) => entry.projectRoot)))
store.touch(alpha)
listed = readProjectList(emptyUserRoot).projects
assertTrue(listed[0].projectRoot === resolve(alpha) && listed[1].projectRoot === resolve(beta), 'order: touching the older project promotes it to the front', JSON.stringify(listed.map((entry) => entry.projectRoot)))
assertTrue(listed[0].addedAt === addedAt, 'order: promotion keeps the original addedAt', listed[0].addedAt)

// ── win32 case-insensitive dedupe (drive letter / casing) ────────────
if (process.platform === 'win32') {
  const upper = resolve(alpha).toUpperCase()
  store.touch(upper)
  const cased = readProjectList(emptyUserRoot).projects
  assertTrue(cased.filter((entry) => entry.projectRoot.toLowerCase() === resolve(alpha).toLowerCase()).length === 1, 'dedupe: win32 casing variants collapse to one entry', JSON.stringify(cased.map((entry) => entry.projectRoot)))
}

// ── cap 50: oldest (least recently used) evicted ─────────────────────
const capRoot = makeWorkspace('cap')
const capStore = createProjectStore({ userRoot: capRoot })
for (let index = 0; index < PROJECT_LIST_CAP + 5; index += 1) {
  capStore.touch(join(capRoot, `project-${String(index).padStart(2, '0')}`))
}
const capped = readProjectList(capRoot).projects
assertTrue(capped.length === PROJECT_LIST_CAP, `cap: the list is capped at ${PROJECT_LIST_CAP}`, `count=${capped.length}`)
assertTrue(capped[0].projectRoot === resolve(join(capRoot, `project-${String(PROJECT_LIST_CAP + 4).padStart(2, '0')}`)), 'cap: newest project is first', capped[0].projectRoot)
assertTrue(capped[capped.length - 1].projectRoot === resolve(join(capRoot, 'project-05')), 'cap: the oldest entries are evicted', capped[capped.length - 1].projectRoot)

// ── atomic write hygiene: no .tmp leftovers ──────────────────────────
const leftovers = readdirSync(join(capRoot, 'dashboard')).filter((name) => name.endsWith('.tmp'))
assertTrue(leftovers.length === 0, 'atomic: no temp files survive a successful write', leftovers.join(','))

// ── corrupt / invalid shape degrade to [] + reason, then self-heal ───
const corruptRoot = makeWorkspace('corrupt')
mkdirSync(join(corruptRoot, 'dashboard'), { recursive: true })
writeFileSync(projectListPath(corruptRoot), '{"projects": [ broken', 'utf8')
const corrupt = readProjectList(corruptRoot)
assertTrue(corrupt.projects.length === 0 && typeof corrupt.error === 'string' && corrupt.error.includes('JSON'), 'degrade: corrupt JSON -> [] + parse reason', String(corrupt.error))
const corruptStore = createProjectStore({ userRoot: corruptRoot })
const healed = corruptStore.touch(alpha)
assertTrue(healed.ok === true && readProjectList(corruptRoot).error === null && readProjectList(corruptRoot).projects.length === 1, 'degrade: the next touch rewrites a valid list (self-heal)')

const shapeRoot = makeWorkspace('shape')
mkdirSync(join(shapeRoot, 'dashboard'), { recursive: true })
writeFileSync(projectListPath(shapeRoot), json({ $schema: 'rdd-dashboard-projects/1', projects: { nope: true } }), 'utf8')
const shape = readProjectList(shapeRoot)
assertTrue(shape.projects.length === 0 && typeof shape.error === 'string' && shape.error.includes('形状'), 'degrade: invalid shape -> [] + shape reason', String(shape.error))

// ── unwritable user root: soft failure, never throws ─────────────────
const unwritableParent = makeWorkspace('blocked')
const blocker = join(unwritableParent, 'not-a-directory')
writeFileSync(blocker, 'x', 'utf8')
const blockedRoot = join(blocker, 'user-root') // parent is a file -> mkdir/read fail
let blockedOutcome = null
let blockedThrew = false
try {
  blockedOutcome = createProjectStore({ userRoot: blockedRoot }).touch(alpha)
} catch (error) {
  blockedThrew = true
}
assertTrue(blockedThrew === false && blockedOutcome !== null && blockedOutcome.ok === false, 'fail-soft: an unwritable user root returns ok:false instead of throwing', JSON.stringify(blockedOutcome))
const blockedRead = readProjectList(blockedRoot)
assertTrue(blockedRead.projects.length === 0 && (blockedRead.error === null || typeof blockedRead.error === 'string'), 'fail-soft: the unreadable list degrades to [] and never throws', String(blockedRead.error))

// ── holder integration: startup touch / switch touch / refused switch ─
const holderUserRoot = makeWorkspace('holder')
const holderStore = createProjectStore({ userRoot: holderUserRoot })
const holder = createDataRootHolder({ projectRoot: alpha, rddRoot: join(alpha, '.rdd') }, { store: holderStore })
let holderList = holder.listProjects()
assertTrue(holderList.projects.length === 1 && holderList.projects[0].projectRoot === resolve(alpha), 'holder: the startup root is recorded immediately', JSON.stringify(holderList.projects))
const switched = holder.switchTo(beta)
assertTrue(switched.ok === true && switched.previousRoot === alpha, 'holder: switchTo keeps its return shape')
holderList = holder.listProjects()
assertTrue(holderList.projects.length === 2 && holderList.projects[0].projectRoot === resolve(beta), 'holder: an accepted switch records the new root first (MRU)', JSON.stringify(holderList.projects.map((entry) => entry.projectRoot)))
const refused = holder.switchTo(join(alpha, 'no-such-dir'))
assertTrue(refused.ok === false, 'holder: an invalid switch is still refused')
assertTrue(holder.listProjects().projects.length === 2, 'holder: a refused switch never touches the list')
const inert = createDataRootHolder({ projectRoot: alpha, rddRoot: join(alpha, '.rdd') })
const inertList = inert.listProjects()
assertTrue(Array.isArray(inertList.projects) && inertList.projects.length === 0 && inertList.path === null, 'holder: without a store it never persists and reports an empty list')

for (const cleanup of cleanups.reverse()) {
  try {
    cleanup()
  } catch {
    /* best effort */
  }
}

const failed = results.filter((entry) => !entry.ok)
console.log('')
console.log(`total: ${results.length}  failed: ${failed.length}`)
if (failed.length > 0) {
  for (const entry of failed) console.log(`  FAILED  ${entry.name}   ${entry.detail}`)
}
process.exit(failed.length > 0 ? 1 : 0)