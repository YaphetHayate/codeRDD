// QA test-first probe — 项目主页与已纳管项目清单（切换入口不再自动弹窗）
// requirement #1, archive 2026-12-02-ops-dashboard-project-home.
// Feature: ops-dashboard-project-home.
//
// Two groups:
//   baseline (TC-005..TC-015) — pins the contracts this change must NOT break:
//     the retained manual-paste switch channel + its rejection semantics, the
//     six-domain data face belonging to the current root, and the read-only
//     invariant over every fixture .rdd tree. Green today; must stay green.
//   pending (TC-030..TC-085) — the undelivered project-home behaviour,
//     skip-guarded: a delivered-probe looks for project-home affordances on the
//     default landing page. No affordances -> every pending TC SKIPs as
//     "待 DEV 交付"; re-running the same command after delivery activates them.
//     RDD_QA_FORCE_DELIVERED=1 forces the pending pipeline for rehearsal only.
//
// Contracts bind behaviour, not implementation form:
//   - home detection is a union of project-home affordances (已纳管/项目主页/
//     data-project|managed…), never a fixed new route;
//   - card fields are asserted inside a per-project window anchored by the
//     project's unique install.json version (name / path tail / RDD version /
//     archive count), so full-vs-shortened paths and card markup stay free;
//   - the no-auto-popup contract is pinned on the EXISTING switch trigger id +
//     app.js call graph (the toggle path must not reach pick; the browse
//     control must), because today's bug is exactly a startPick() call inside
//     the panel-open path;
//   - the managed-list storage location is deliberately NOT pinned: isolation
//     injects userRoot (in-process startServer defaults to NO store) plus
//     RDD_USER_ROOT/env overrides; evidence is a persisted file outside every
//     project .rdd tree plus a genuinely fresh server process (restart).
//
// D18 ruling (planner, 2026-12-02, per user D8/D11 + CTO decision 16): the
// service touches the startup root on start, so a fresh store is NOT empty.
// The AC-6 empty guidance is a DEGRADED state (store file missing/corrupt or
// user-level root unwritable) — TC-030 uses an unwritable user root, TC-075 a
// corrupted store file; TC-025 pins "startup root auto-registered + current
// marker + first switch becomes MRU".
//
// Noise policy: fixture archive dirs use fixed names; no per-request timestamp
// (generatedAt/data-at) is asserted. Read-only comparison is size+mtime+sha256.
//
// Run: node .rdd/tests/ops-dashboard-project-home/project-home-qa-verify.mjs
import { spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import {
  mkdirSync,
  mkdtempSync,
  readdirSync,
  readFileSync,
  rmSync,
  statSync,
  writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const repoRoot = resolve(here, '..', '..', '..')
const ENGINE_VERSION = JSON.parse(readFileSync(join(repoRoot, 'rdd-engine', 'package.json'), 'utf8')).version

const results = []
const cleanups = []
const tempRoots = []

function pass(name) {
  results.push({ name, kind: 'PASS' })
  console.log(`PASS  ${name}`)
}
function fail(name, detail = '') {
  results.push({ name, kind: 'FAIL', detail })
  console.log(`FAIL  ${name}${detail ? `   ${detail}` : ''}`)
}
function skip(name, reason) {
  results.push({ name, kind: 'SKIP', detail: reason })
  console.log(`SKIP  ${name}   ${reason}`)
}
function check(condition, name, detail = '') {
  if (condition) pass(name)
  else fail(name, detail)
}
/** One pending TC may emit several checks; a thrown error is a FAIL, never a crash. */
async function runCase(id, body) {
  try {
    await body()
  } catch (error) {
    fail(`${id} threw`, error instanceof Error ? error.message : String(error))
  }
}

// ── user-level store isolation (must happen BEFORE the server module loads) ──
const userHome = mkdtempSync(join(tmpdir(), 'rdd-projhome-user-'))
const TEST_USER_ROOT = join(userHome, '.rdd')
const userEnv = {
  USERPROFILE: userHome,
  HOME: userHome,
  APPDATA: join(userHome, 'AppData', 'Roaming'),
  LOCALAPPDATA: join(userHome, 'AppData', 'Local'),
  // The delivered store resolves RDD_USER_ROOT first (project-list.resolveUserRoot);
  // injecting it is the carrier-agnostic way to pin the user-level location.
  RDD_USER_ROOT: TEST_USER_ROOT,
}
for (const [name, value] of Object.entries(userEnv)) {
  mkdirSync(value, { recursive: true })
  process.env[name] = value
}
const DEFAULT_USER_ROOTS = {
  home: userEnv.USERPROFILE,
  appdata: userEnv.APPDATA,
  localappdata: userEnv.LOCALAPPDATA,
  userRoot: TEST_USER_ROOT,
}
const { startServer } = await import('../../../rdd-engine/dashboard/server.mjs')

// ── fixture projects ─────────────────────────────────────────────────
const WORK = mkdtempSync(join(tmpdir(), 'rdd-projhome-fixtures-'))
const ARCHIVE_MONTHS = ['01', '02', '03', '04', '05']

function writeAt(absolute, content) {
  mkdirSync(dirname(absolute), { recursive: true })
  writeFileSync(absolute, content, 'utf8')
}

function makeProject(key, name, installVersion, archiveCount) {
  const projectRoot = join(WORK, name)
  const rddRoot = join(projectRoot, '.rdd')
  mkdirSync(join(rddRoot, 'changes', 'archive'), { recursive: true })
  writeAt(join(rddRoot, 'install.json'), `${JSON.stringify({ version: installVersion }, null, 2)}\n`)
  const archives = []
  for (let index = 1; index <= archiveCount; index += 1) {
    const archiveName = `2026-${ARCHIVE_MONTHS[index % ARCHIVE_MONTHS.length]}-0${index}-${name}-archive-${index}`
    archives.push({ name: archiveName, title: `${name} 子需求 entry ${index}` })
    writeAt(
      join(rddRoot, 'changes', 'archive', archiveName, 'task.json'),
      `${JSON.stringify(
        {
          archive: archiveName,
          generatedAt: '2026-01-01T00:00:00',
          version: 1,
          tasks: [{ id: 1, title: `${name} 子需求 entry ${index}`, lifecycle: 'completed', phase: 'VERIFY', currentOwners: [] }],
        },
        null,
        2
      )}\n`
    )
  }
  return { key, name, projectRoot, rddRoot, installVersion, archiveCount, archives }
}

const PROJECTS = [
  makeProject('alpha', 'projhome-alpha', '1.4.0', 2),
  makeProject('beta', 'projhome-beta', '1.3.2', 5),
  makeProject('gamma', 'projhome-gamma', '1.2.0', 3),
]
const [ALPHA, BETA, GAMMA] = PROJECTS
const MANAGED = [ALPHA, BETA]
const missingRoot = join(WORK, 'projhome-missing')
const notADataRoot = join(WORK, 'projhome-not-a-root')
mkdirSync(join(notADataRoot, '.rdd'), { recursive: true })

/** Fresh, writable user-level roots (startup touch must be able to persist). */
function makeUserRoots(prefix) {
  const root = mkdtempSync(join(tmpdir(), `rdd-projhome-${prefix}-`))
  tempRoots.push(root)
  const roots = {
    home: root,
    appdata: join(root, 'AppData', 'Roaming'),
    localappdata: join(root, 'AppData', 'Local'),
    userRoot: join(root, '.rdd'),
  }
  mkdirSync(roots.appdata, { recursive: true })
  mkdirSync(roots.localappdata, { recursive: true })
  mkdirSync(roots.userRoot, { recursive: true })
  return roots
}

/** User-level roots whose common ancestor is a regular file -> mkdir/write must fail. */
function blockedUserRoots() {
  const blocker = join(WORK, 'user-root-blocker')
  writeFileSync(blocker, 'not a directory\n', 'utf8')
  return {
    home: join(blocker, 'home'),
    appdata: join(blocker, 'appdata'),
    localappdata: join(blocker, 'localappdata'),
    userRoot: join(blocker, 'rdd'),
  }
}

/** relpath -> [size, mtimeMs, sha256] for every file under root. */
function treeSnapshot(root) {
  const snapshot = new Map()
  const walk = (directory) => {
    for (const name of readdirSync(directory)) {
      const absolute = join(directory, name)
      const stat = statSync(absolute)
      if (stat.isDirectory()) walk(absolute)
      else {
        const rel = relative(root, absolute).replaceAll('\\', '/')
        snapshot.set(`${rel}:${stat.size}:${stat.mtimeMs}:${createHash('sha256').update(readFileSync(absolute)).digest('hex')}`, true)
      }
    }
  }
  walk(root)
  return [...snapshot.keys()].sort()
}
const SNAPSHOT_BEFORE = treeSnapshot(ALPHA.rddRoot).concat(treeSnapshot(BETA.rddRoot))

// ── service instances ───────────────────────────────────────────────
function listen(context, userRoot = TEST_USER_ROOT) {
  return new Promise((resolveReady, rejectReady) => {
    // Production main() always injects the real user root; without this option
    // startServer deliberately runs store-less (existing-test isolation), so a
    // verification probe MUST inject the isolated root to exercise the list.
    const server = startServer({ context, port: 0, quiet: true, userRoot, onReady: () => resolveReady(server) })
    server.on('error', rejectReady)
    cleanups.push(() => new Promise((resolveClose) => server.close(() => resolveClose())))
  })
}
const server = await listen({ projectRoot: ALPHA.projectRoot, rddRoot: ALPHA.rddRoot, source: 'startup' })
const origin = `http://127.0.0.1:${server.address().port}`

async function getPage(targetOrigin, path) {
  const response = await fetch(targetOrigin + path)
  return { status: response.status, body: await response.text() }
}
async function getJson(targetOrigin, path) {
  const response = await fetch(targetOrigin + path)
  let json = null
  try {
    json = await response.json()
  } catch {
    json = null
  }
  return { status: response.status, json }
}
async function postJson(targetOrigin, path, payload) {
  const response = await fetch(targetOrigin + path, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(payload),
  })
  let json = null
  try {
    json = await response.json()
  } catch {
    json = null
  }
  return { status: response.status, json }
}
async function switchTo(project) {
  return postJson(origin, '/api/project/switch', { path: project.projectRoot })
}

// ── home / card readers (behaviour contracts, markup-agnostic) ──────
const HOME_MARKERS =
  /(已纳管|项目主页|管理项目|最近使用|data-(?:managed|project-list|project-card|project-root|project-item|project-path|home)[\w-]*)/i

function stripTags(html) {
  return String(html)
    .replace(/<script[\s\S]*?<\/script>/gi, ' ')
    .replace(/<[^>]+>/g, ' ')
}

async function resolveHome(targetOrigin) {
  const root = await getPage(targetOrigin, '/')
  if (HOME_MARKERS.test(root.body)) return { path: '/', page: root }
  for (const match of [...root.body.matchAll(/<a\b[^>]*href="([^"]+)"[^>]*>([\s\S]*?)<\/a>/gi)].slice(0, 60)) {
    const href = match[1]
    if (!href.startsWith('/') || href.startsWith('/static/')) continue
    if (!/主页|项目|首页|home/i.test(stripTags(match[2]))) continue
    const page = await getPage(targetOrigin, href)
    if (HOME_MARKERS.test(page.body)) return { path: href, page }
  }
  return null
}

function projectAnchor(body, project) {
  const tail = project.projectRoot.slice(-18)
  let from = 0
  for (;;) {
    const at = body.indexOf(project.installVersion, from)
    if (at < 0) break
    const window = body.slice(Math.max(0, at - 900), at + 900)
    if (window.includes(project.name) || window.includes(tail)) return at
    from = at + 1
  }
  const nameAt = body.indexOf(project.name)
  if (nameAt >= 0) return nameAt
  return body.indexOf(tail)
}

function cardAnchors(body) {
  return MANAGED.map((project) => ({ project, at: projectAnchor(body, project) }))
}

function cardWindow(body, project, anchors) {
  const at = projectAnchor(body, project)
  if (at < 0) return null
  const later = anchors.filter((anchor) => anchor.at > at).map((anchor) => anchor.at)
  const end = later.length > 0 ? Math.min(...later) : Math.min(body.length, at + 1800)
  return body.slice(Math.max(0, at - 900), end)
}

const hasNumber = (text, value) =>
  new RegExp(`(^|[^0-9A-Za-z._-])${value}([^0-9A-Za-z._-]|$)`).test(stripTags(text))
const hasPathTail = (text, project) => text.includes(project.projectRoot.slice(-18))
const hasSwitchAffordance = (text) =>
  /(<a\b|<button\b|<form\b|role="button"|data-(?:project|switch|open|card)[\w-]*=)/i.test(text)

function cardShapeProblems(body, project) {
  const anchors = cardAnchors(body)
  const window = cardWindow(body, project, anchors)
  if (window === null) return [`${project.name}: card not found`]
  const problems = []
  if (!window.includes(project.name)) problems.push(`${project.name}: name`)
  if (!hasPathTail(window, project)) problems.push(`${project.name}: path`)
  if (!window.includes(project.installVersion)) problems.push(`${project.name}: install version ${project.installVersion}`)
  if (!hasNumber(window, project.archiveCount)) problems.push(`${project.name}: archive count ${project.archiveCount}`)
  if (!hasSwitchAffordance(window)) problems.push(`${project.name}: switch affordance`)
  return problems
}

async function assertCurrentRootData(targetOrigin, project, label) {
  const requirements = await getJson(targetOrigin, '/api/requirements')
  check(
    requirements.status === 200 && requirements.json?.data?.totalCount === project.archiveCount,
    `${label}: /api/requirements totalCount=${project.archiveCount} for ${project.name}`,
    `status=${requirements.status} got=${requirements.json?.data?.totalCount}`
  )
  const page = await getPage(targetOrigin, '/requirements')
  check(
    page.status === 200 && project.archives.every((archive) => page.body.includes(archive.name)),
    `${label}: /requirements renders ${project.name} archive names (six-domain data belongs to the selected project)`,
    `status=${page.status}`
  )
}

/** Follow the selected-project landing page; tolerate / vs a labelled 总览 link. */
async function resolveOverview(targetOrigin) {
  const landing = await getPage(targetOrigin, '/')
  if (/数据域总览|id="ops-hero"/.test(landing.body)) return landing
  for (const match of [...landing.body.matchAll(/<a\b[^>]*href="([^"]+)"[^>]*>([\s\S]*?)<\/a>/gi)].slice(0, 60)) {
    if (!match[1].startsWith('/') || match[1].startsWith('/static/')) continue
    if (!/总览|六域|overview/i.test(stripTags(match[2]))) continue
    const page = await getPage(targetOrigin, match[1])
    if (/数据域总览|id="ops-hero"/.test(page.body)) return page
  }
  return null
}

/** Extract the path a project card hands to the switch machinery. */
function extractSwitchPath(body, project) {
  const tail = project.projectRoot.slice(-18)
  for (const match of body.matchAll(/(?:data-[\w-]+|value|href|action)="([^"]+)"/gi)) {
    const raw = match[1]
    if (!raw.includes(project.projectRoot) && !raw.includes(tail)) continue
    if (/^[a-zA-Z]:[\\/]/.test(raw) || raw.includes(project.projectRoot)) return raw
    if (raw.startsWith('/')) return raw
  }
  return null
}

// ── static wiring readers (app.js) ──────────────────────────────────
function functionBody(source, name) {
  const escaped = name.replace(/[.*+?^${}()|[\]\\]/g, '\\$&')
  const match = new RegExp(`function\\s+${escaped}\\s*\\(`).exec(source)
  if (match === null) return null
  const open = source.indexOf('{', match.index)
  if (open < 0) return null
  let depth = 0
  for (let index = open; index < source.length; index += 1) {
    if (source[index] === '{') depth += 1
    else if (source[index] === '}') {
      depth -= 1
      if (depth === 0) return source.slice(match.index, index + 1)
    }
  }
  return source.slice(match.index)
}

function callClosure(seed, source, depth) {
  let text = seed
  const seen = new Set()
  let frontier = [...seed.matchAll(/([A-Za-z_$][\w$]*)\s*\(/g)].map((match) => match[1])
  for (let level = 0; level < depth; level += 1) {
    const next = []
    for (const name of frontier) {
      if (seen.has(name)) continue
      seen.add(name)
      const body = functionBody(source, name)
      if (body === null) continue
      text += `\n${body}`
      for (const match of body.matchAll(/([A-Za-z_$][\w$]*)\s*\(/g)) next.push(match[1])
    }
    frontier = next
  }
  return text
}

function listenerCallback(source, token) {
  const at = source.indexOf(token)
  if (at < 0) return null
  const fnAt = source.indexOf('function', at)
  if (fnAt < 0 || fnAt > at + 160) return null
  const open = source.indexOf('{', fnAt)
  if (open < 0) return null
  let depth = 0
  for (let index = open; index < source.length; index += 1) {
    if (source[index] === '{') depth += 1
    else if (source[index] === '}') {
      depth -= 1
      if (depth === 0) return source.slice(fnAt, index + 1)
    }
  }
  return null
}

function toggleWiring(appJs) {
  const candidates = []
  for (const name of ['toggleSwitcherPanel', 'openSwitcherPanel']) {
    const body = functionBody(appJs, name)
    if (body !== null) candidates.push(body)
  }
  for (const token of [
    "els.toggle.addEventListener('click'",
    'els.toggle.addEventListener("click"',
    "getElementById('ops-project-switch').addEventListener",
    'getElementById("ops-project-switch").addEventListener',
  ]) {
    // Only the callback BODY — a wider slice would also swallow sibling
    // bindings (e.g. the browse control right below) and fake a leak.
    const callback = listenerCallback(appJs, token)
    if (callback !== null) candidates.push(callClosure(callback, appJs, 3))
  }
  return { found: candidates.length > 0, text: candidates.join('\n') }
}

function browseWiring(appJs) {
  const body = functionBody(appJs, 'startPick')
  if (body !== null) return { found: true, text: body }
  const at = appJs.indexOf('ops-project-pick')
  if (at < 0) return { found: false, text: '' }
  return { found: true, text: callClosure(appJs.slice(at, at + 700), appJs, 2) }
}

// ═══ capture the first screen BEFORE any interaction ═════════════════
const initialHome = await resolveHome(origin)
const FORCE = process.env.RDD_QA_FORCE_DELIVERED === '1'
const DELIVERED = initialHome !== null || FORCE
console.log(
  `INFO  delivered-probe: project-home affordances on first screen = ${initialHome !== null} (force=${FORCE})`
)

// ═══ baseline group (green today; pins what the change must keep) ════
await runCase('TC-005', async () => {
  const toBeta = await switchTo(BETA)
  check(
    toBeta.status === 200 && toBeta.json?.ok === true && toBeta.json?.projectRoot === BETA.projectRoot,
    'TC-005 baseline: retained manual-paste channel switches A→B (POST /api/project/switch)',
    `status=${toBeta.status} body=${JSON.stringify(toBeta.json)}`
  )
  const noRdd = await postJson(origin, '/api/project/switch', { path: missingRoot })
  check(
    noRdd.status === 422 && noRdd.json?.ok === false,
    'TC-005 baseline: nonexistent path is rejected with 422, not a switch',
    `status=${noRdd.status} code=${noRdd.json?.code}`
  )
  const notRoot = await postJson(origin, '/api/project/switch', { path: notADataRoot })
  check(
    notRoot.status === 422 && notRoot.json?.ok === false && notRoot.json?.code !== noRdd.json?.code,
    'TC-005 baseline: .rdd-without-data-marker path is rejected with a distinguishable reason',
    `status=${notRoot.status} code=${notRoot.json?.code}`
  )
  await assertCurrentRootData(origin, BETA, 'TC-005 baseline: after rejection the data root is still B')
})

await runCase('TC-010', async () => {
  await assertCurrentRootData(origin, BETA, 'TC-010 baseline')
  const envelope = await getJson(origin, '/api/overview')
  check(
    envelope.status === 200 &&
      envelope.json?.domain === 'overview' &&
      typeof envelope.json?.available === 'boolean' &&
      typeof envelope.json?.meta?.generatedAt === 'string',
    'TC-010 baseline: /api/overview keeps the {domain,available,meta,data} envelope',
    `status=${envelope.status} keys=${Object.keys(envelope.json ?? {}).join(',')}`
  )
  check(
    envelope.json?.data?.domains?.requirements?.data?.totalCount === BETA.archiveCount,
    'TC-010 baseline: /api/overview embeds the selected project requirements count',
    `got=${envelope.json?.data?.domains?.requirements?.data?.totalCount}`
  )
})

await runCase('TC-015', async () => {
  await getPage(origin, '/')
  await getPage(origin, '/requirements')
  await getPage(origin, '/static/app.js')
  const after = treeSnapshot(ALPHA.rddRoot).concat(treeSnapshot(BETA.rddRoot))
  check(
    JSON.stringify(after) === JSON.stringify(SNAPSHOT_BEFORE),
    'TC-015 baseline: read/switch interactions leave every fixture .rdd tree byte-identical (size+mtime+sha256)',
    `drift=${after.filter((entry) => !SNAPSHOT_BEFORE.includes(entry)).join(' | ')}`
  )
})

// ═══ pending group (skip-guarded until DEV delivers the project home) ═
const PENDING_IDS = ['TC-025', 'TC-030', 'TC-035', 'TC-040', 'TC-045', 'TC-050', 'TC-055', 'TC-060', 'TC-065', 'TC-070', 'TC-075', 'TC-080', 'TC-085']
if (!DELIVERED) {
  const reason = '待 DEV 交付：默认落地页未探测到项目主页/已纳管清单语义（现已纳管/项目主页/data-project|managed 词族并集）'
  for (const id of PENDING_IDS) skip(id, reason)
} else {
  // TC-025 (AC-1/整体判据-1, D18): a fresh user-level store is NOT empty —
  // startup touches the startup root, which is registered and marked current.
  // The first switch makes the new root the most recent entry and moves the
  // current marker.
  await runCase('TC-025', async () => {
    const freshOrigin = await spawnDashboard({ projectRoot: ALPHA.projectRoot, userRoots: makeUserRoots('fresh') })
    check(freshOrigin !== null, 'TC-025: a fresh service starts with a writable user-level store (D18)')
    if (freshOrigin === null) return
    const home = await resolveHome(freshOrigin)
    check(home !== null, 'TC-025: fresh-service home renders')
    if (home === null) return
    const problems = cardShapeProblems(home.page.body, ALPHA)
    check(problems.length === 0, 'TC-025: startup root is auto-registered as a full managed card (D18)', problems.join('; '))
    const alphaWindow = cardWindow(home.page.body, ALPHA, cardAnchors(home.page.body)) ?? ''
    check(
      /当前|current|已选中|active|aria-current/i.test(alphaWindow),
      'TC-025: startup root card is marked as the current project'
    )
    const switched = await postJson(freshOrigin, '/api/project/switch', { path: BETA.projectRoot })
    check(switched.status === 200 && switched.json?.ok === true, 'TC-025: first switch on a fresh store succeeds', `status=${switched.status}`)
    const after = await resolveHome(freshOrigin)
    check(after !== null, 'TC-025: home after the first switch renders')
    if (after === null) return
    const anchors = cardAnchors(after.page.body)
    const betaAt = anchors.find((anchor) => anchor.project.key === 'beta')?.at ?? -1
    const alphaAt = anchors.find((anchor) => anchor.project.key === 'alpha')?.at ?? -1
    check(betaAt >= 0 && alphaAt >= 0 && betaAt < alphaAt, 'TC-025: switched root joins the list and ranks first (MRU)', `betaAt=${betaAt} alphaAt=${alphaAt}`)
    const betaWindow = cardWindow(after.page.body, BETA, anchors) ?? ''
    check(
      /当前|current|已选中|active|aria-current/i.test(betaWindow),
      'TC-025: current-project marker moves to the switched root'
    )
  })

  // TC-030 (AC-1/AC-6, D18 degraded fixture): with an unwritable user-level root
  // the store cannot be created, so the service must still start and render the
  // empty guidance with the usable #ops-home-pick control (not the overview).
  await runCase('TC-030', async () => {
    const degradedOrigin = await spawnDashboard({ projectRoot: ALPHA.projectRoot, userRoots: blockedUserRoots() })
    check(degradedOrigin !== null, 'TC-030: service starts even when the user-level root is unwritable (degraded)')
    if (degradedOrigin === null) return
    const home = await resolveHome(degradedOrigin)
    check(home !== null, 'TC-030: degraded service still renders the project home')
    if (home === null) return
    const body = home.page.body
    check(home.page.status === 200, 'TC-030: degraded project home responds 200 (no crash page)', `status=${home.page.status}`)
    check(!/数据域总览|id="ops-hero"/.test(body), 'TC-030: first screen is NOT the six-domain overview (degraded too)')
    check(/id="ops-home-pick"/.test(body), 'TC-030: degraded empty-state exposes the usable #ops-home-pick control')
    check(
      /(浏览目录|选择目录|打开项目|添加项目|暂无)/.test(stripTags(body)),
      'TC-030: degraded empty-state shows the browse/selection guidance text'
    )
  })

  // TC-035 (AC-1): after opening both projects, every card carries name/path/
  // install.json version/archive count; versions are the PROJECT versions.
  await runCase('TC-035', async () => {
    for (const project of [ALPHA, BETA]) {
      const switched = await switchTo(project)
      check(switched.status === 200 && switched.json?.ok === true, `TC-035: opened ${project.name} through the switch channel`, `status=${switched.status}`)
    }
    const home = await resolveHome(origin)
    check(home !== null, 'TC-035: home page reachable after opening projects')
    if (home === null) return
    for (const project of MANAGED) {
      const problems = cardShapeProblems(home.page.body, project)
      check(problems.length === 0, `TC-035: ${project.name} card shows name/path/RDD version/archive count`, problems.join('; '))
      check(
        home.page.body.includes(project.installVersion) && project.installVersion !== ENGINE_VERSION,
        `TC-035: card RDD version is the project's install.json version (${project.installVersion} ≠ engine ${ENGINE_VERSION})`
      )
    }
  })

  // TC-040 (AC-4): most-recently-used project ranks first.
  await runCase('TC-040', async () => {
    const orderOf = (body) => cardAnchors(body).map((anchor) => anchor.project.key)
    await switchTo(BETA)
    const afterBeta = await resolveHome(origin)
    check(afterBeta !== null, 'TC-040: home reachable after switching to B')
    if (afterBeta !== null) {
      const anchors = cardAnchors(afterBeta.page.body)
      const betaAt = anchors.find((anchor) => anchor.project.key === 'beta')?.at ?? -1
      const alphaAt = anchors.find((anchor) => anchor.project.key === 'alpha')?.at ?? -1
      check(betaAt >= 0 && alphaAt >= 0 && betaAt < alphaAt, 'TC-040: most recently used project (B) ranks first', `order=${orderOf(afterBeta.page.body).join(',')}`)
    }
    await switchTo(ALPHA)
    const afterAlpha = await resolveHome(origin)
    check(afterAlpha !== null, 'TC-040: home reachable after switching back to A')
    if (afterAlpha !== null) {
      const anchors = cardAnchors(afterAlpha.page.body)
      const alphaAt = anchors.find((anchor) => anchor.project.key === 'alpha')?.at ?? -1
      const betaAt = anchors.find((anchor) => anchor.project.key === 'beta')?.at ?? -1
      check(alphaAt >= 0 && betaAt >= 0 && alphaAt < betaAt, 'TC-040: switching back re-orders the list (A first)', `order=${orderOf(afterAlpha.page.body).join(',')}`)
    }
  })

  // TC-045 (AC-4): the list survives a genuine service restart (fresh process,
  // same overridden user-level store), order preserved.
  await runCase('TC-045', async () => {
    const restartedOrigin = await spawnRestart()
    check(restartedOrigin !== null, 'TC-045: a fresh dashboard process starts from the persisted managed list')
    if (restartedOrigin === null) return
    const home = await resolveHome(restartedOrigin)
    check(home !== null, 'TC-045: home reachable on the restarted service')
    if (home === null) return
    const body = home.page.body
    check(body.includes(ALPHA.name) && body.includes(BETA.name), 'TC-045: restart keeps both opened projects in the list')
    const anchors = cardAnchors(body)
    const alphaAt = anchors.find((anchor) => anchor.project.key === 'alpha')?.at ?? -1
    const betaAt = anchors.find((anchor) => anchor.project.key === 'beta')?.at ?? -1
    check(alphaAt >= 0 && betaAt >= 0 && alphaAt < betaAt, 'TC-045: restart preserves most-recent-first order (A then B)', `alphaAt=${alphaAt} betaAt=${betaAt}`)
  })

  // TC-050 (AC-2): opening the switch entry is a pure list disclosure — the
  // toggle path must not reach the pick endpoint; the list is SSR-rendered.
  await runCase('TC-050', async () => {
    const appJs = (await getPage(origin, '/static/app.js')).body
    const toggle = toggleWiring(appJs)
    const leaks = toggle.found && /startPick|\/api\/project\/pick/.test(toggle.text)
    check(!leaks, 'TC-050: opening the switch entry does not reach POST /api/project/pick (no auto-popup)', `toggleWiringFound=${toggle.found}`)
    const home = await resolveHome(origin)
    check(home !== null, 'TC-050: home page available for the switch-entry contract')
    if (home === null) return
    const panel = home.page.body.slice(home.page.body.indexOf('ops-project-panel'))
    check(
      /data-(?:project|managed)[\w-]*=|已纳管|<details|aria-controls="ops-project-panel"/i.test(panel),
      'TC-050: switch entry expands a project list/disclosure (SSR), not a bare pick trigger'
    )
    check(
      home.page.body.includes('ops-project-switch') && /aria-expanded|aria-controls|<details/i.test(home.page.body),
      'TC-050: the switch entry carries a disclosure state (aria-expanded/aria-controls/details)'
    )
  })

  // TC-055 (AC-2): choosing a listed project switches to it and lands on that
  // project's six-domain overview — no second directory pick.
  await runCase('TC-055', async () => {
    const home = await resolveHome(origin)
    check(home !== null, 'TC-055: home available for list-entry selection')
    if (home === null) return
    const target = extractSwitchPath(home.page.body, BETA)
    check(target !== null, 'TC-055: the B card exposes a machine-readable switch target')
    if (target === null) return
    let switched
    if (target.startsWith('/')) {
      const page = await getPage(origin, target)
      switched = { status: page.status }
    } else {
      switched = await postJson(origin, '/api/project/switch', { path: target })
    }
    check(switched.status >= 200 && switched.status < 400, 'TC-055: driving the card target succeeds', `status=${switched.status}`)
    const overview = await resolveOverview(origin)
    check(overview !== null, 'TC-055: landing page is the selected project six-domain overview')
    await assertCurrentRootData(origin, BETA, 'TC-055: six-domain data belongs to the selected project')
  })

  // TC-060 (AC-3): only the browse control reaches the pick endpoint; the
  // retained manual-paste path still shares the switch channel; GET pick = 405.
  await runCase('TC-060', async () => {
    const appJs = (await getPage(origin, '/static/app.js')).body
    const browse = browseWiring(appJs)
    check(browse.found && /startPick|\/api\/project\/pick/.test(browse.text), 'TC-060: the browse-directory control is wired to POST /api/project/pick', `found=${browse.found}`)
    const getPick = await getPage(origin, '/api/project/pick')
    check(getPick.status === 405, 'TC-060: GET /api/project/pick is method-guarded (page loads cannot trigger a dialog)', `status=${getPick.status}`)
    const home = await resolveHome(origin)
    const homeBody = home === null ? (await getPage(origin, '/')).body : home.page.body
    check(/ops-project-path|data-project-path|手动输入路径/.test(homeBody), 'TC-060: the manual-paste path entry is retained on the switch surface')
  })

  // TC-065 (AC-7): a stale managed entry is marked unreachable, never silently
  // dropped, and the healthy entries keep working.
  await runCase('TC-065', async () => {
    await switchTo(GAMMA)
    rmSync(GAMMA.projectRoot, { recursive: true, force: true })
    const home = await resolveHome(origin)
    check(home !== null, 'TC-065: home renders with a stale managed entry')
    if (home === null) return
    const body = home.page.body
    const tail = GAMMA.projectRoot.slice(-18)
    // The deleted root is also the CURRENT root, so its path shows up in the
    // topbar/footer too — inspect every occurrence and accept the card one
    // (the occurrence whose neighbourhood carries the unreachable wording).
    const occurrences = []
    for (let from = 0; ; ) {
      const at = body.indexOf(tail, from)
      if (at < 0) break
      occurrences.push(at)
      from = at + 1
    }
    check(occurrences.length > 0 || body.includes(GAMMA.name), 'TC-065: the stale entry is still listed (not silently removed)')
    const unreachableRe = /(不可达|失效|不存在|已删除|已移动|无法访问|missing|unreachable)/i
    const marked = occurrences.some((at) => unreachableRe.test(stripTags(body.slice(Math.max(0, at - 900), at + 900))))
    check(marked, 'TC-065: the stale entry is explicitly marked unreachable')
    const alphaProblems = cardShapeProblems(body, ALPHA)
    const betaProblems = cardShapeProblems(body, BETA)
    check(alphaProblems.length === 0 && betaProblems.length === 0, 'TC-065: healthy cards keep their full shape next to a stale entry', [...alphaProblems, ...betaProblems].join('; '))
    const back = await switchTo(ALPHA)
    check(back.status === 200 && back.json?.ok === true, 'TC-065: a healthy entry still switches after a stale one is present')
  })

  // TC-070 (AC-8): engine's own version is labelled and equals
  // rdd-engine/package.json, distinct from each project's install version, and
  // unchanged after switching away and back.
  await runCase('TC-070', async () => {
    const engineLabel = (body) => {
      const at = body.indexOf(ENGINE_VERSION)
      return at < 0 ? null : stripTags(body.slice(Math.max(0, at - 320), at + 320))
    }
    const home = await resolveHome(origin)
    check(home !== null, 'TC-070: home available for the engine version label')
    if (home === null) return
    const window = engineLabel(home.page.body)
    check(window !== null && /引擎|engine/i.test(window), 'TC-070: engine version is visible with an identifiable label', `window=${window?.slice(0, 120)}`)
    check(window !== null && window.includes(ENGINE_VERSION), `TC-070: engine version equals rdd-engine/package.json (${ENGINE_VERSION})`)
    check(
      home.page.body.includes(ALPHA.installVersion) && home.page.body.includes(BETA.installVersion),
      'TC-070: project cards show their own RDD versions, distinct from the engine version'
    )
    await switchTo(BETA)
    const afterSwitch = await resolveHome(origin)
    check(afterSwitch !== null && engineLabel(afterSwitch.page.body)?.includes(ENGINE_VERSION), 'TC-070: engine version label unchanged after switching project')
    await switchTo(ALPHA)
    const backHome = await resolveHome(origin)
    check(backHome !== null && engineLabel(backHome.page.body)?.includes(ENGINE_VERSION), 'TC-070: engine version label unchanged after switching back')
  })

  // TC-075 (AC-6, D18 degraded fixture): a corrupt managed-list file degrades to
  // the empty guidance; the retained switch channel still works and re-registers
  // the selected project (degraded state is not a dead end).
  await runCase('TC-075', async () => {
    await switchTo(ALPHA)
    await switchTo(BETA)
    const storeFiles = findUserStoreFiles()
    check(storeFiles.length > 0, 'TC-075: managed-list store exists before corruption', `candidates=${storeFiles.length}`)
    if (storeFiles.length === 0) return
    for (const file of storeFiles) writeFileSync(file, '{ this is not a valid managed list', 'utf8')
    const degraded = await resolveHome(origin)
    check(degraded !== null, 'TC-075: corrupt managed list still renders the project home (no crash)')
    if (degraded === null) return
    check(
      /(id="ops-home-pick"|浏览目录|选择目录)/.test(degraded.page.body),
      'TC-075: corrupt managed list degrades to the empty-state guidance'
    )
    const switched = await switchTo(BETA)
    check(switched.status === 200 && switched.json?.ok === true, 'TC-075: switching stays available in the degraded state', `status=${switched.status}`)
    const overview = await resolveOverview(origin)
    check(overview !== null, 'TC-075: degraded state still lands on the selected project overview')
    const recovered = await resolveHome(origin)
    check(
      recovered !== null && cardShapeProblems(recovered.page.body, BETA).length === 0,
      'TC-075: the selected project is re-registered after the degraded switch'
    )
  })

  // TC-080 (AC-5): persistence is user-level — project .rdd trees unchanged and
  // a store file containing both project roots exists outside them.
  await runCase('TC-080', async () => {
    await switchTo(ALPHA)
    await switchTo(BETA)
    const after = treeSnapshot(ALPHA.rddRoot).concat(treeSnapshot(BETA.rddRoot))
    check(
      JSON.stringify(after) === JSON.stringify(SNAPSHOT_BEFORE),
      'TC-080: switching/list persistence writes nothing into any managed project .rdd tree',
      `drift=${after.filter((entry) => !SNAPSHOT_BEFORE.includes(entry)).join(' | ')}`
    )
    const storeFiles = findUserStoreFiles()
    check(storeFiles.length > 0, 'TC-080: a user-level store file names both managed projects', `candidates=${storeFiles.length}`)
  })

  // TC-085 (AC-4 boundary): repeated switching keeps one entry per project and
  // the ordering stable (no duplicate rows, no dropped rows).
  await runCase('TC-085', async () => {
    await switchTo(BETA)
    await switchTo(ALPHA)
    await switchTo(BETA)
    const home = await resolveHome(origin)
    check(home !== null, 'TC-085: home renders after repeated switching')
    if (home === null) return
    const body = home.page.body
    const anchors = cardAnchors(body)
    check(anchors.filter((anchor) => anchor.at >= 0).length === MANAGED.length, 'TC-085: one card per managed project after repeated switching')
    const betaAt = anchors.find((anchor) => anchor.project.key === 'beta')?.at ?? -1
    const alphaAt = anchors.find((anchor) => anchor.project.key === 'alpha')?.at ?? -1
    check(betaAt >= 0 && alphaAt >= 0 && betaAt < alphaAt, 'TC-085: most recent project still ranks first after repeated switching')
  })
}

// ── helpers that touch the filesystem / child process ───────────────
function findUserStoreFiles() {
  const hits = []
  const walk = (directory) => {
    for (const name of readdirSync(directory, { withFileTypes: true })) {
      const absolute = join(directory, name.name)
      if (name.isDirectory()) {
        walk(absolute)
        continue
      }
      let text = ''
      try {
        text = readFileSync(absolute, 'utf8')
      } catch {
        continue
      }
      if (MANAGED.every((project) => pathForms(project.projectRoot).some((form) => text.includes(form)))) hits.push(absolute)
    }
  }
  walk(userHome)
  return hits
}

function pathForms(projectRoot) {
  // A JSON store escapes backslashes ("D:\\x\\y"); keep the raw, the
  // forward-slash and the JSON-escaped forms so the locator stays
  // carrier-format tolerant.
  return [projectRoot, projectRoot.replaceAll('\\', '/'), JSON.stringify(projectRoot).slice(1, -1)]
}

async function spawnRestart() {
  return spawnDashboard({ projectRoot: ALPHA.projectRoot, userRoots: DEFAULT_USER_ROOTS })
}

async function spawnDashboard({ projectRoot, userRoots }) {
  for (let attempt = 0; attempt < 3; attempt += 1) {
    const port = 20000 + Math.floor(Math.random() * 12000)
    const child = spawn(
      process.execPath,
      [join(repoRoot, 'rdd-engine', 'dashboard', 'server.mjs'), '-Port', String(port)],
      {
        cwd: repoRoot,
        env: {
          ...process.env,
          RDD_PROJECT_ROOT: projectRoot,
          RDD_USER_ROOT: userRoots.userRoot ?? join(userRoots.home, '.rdd'),
          USERPROFILE: userRoots.home,
          HOME: userRoots.home,
          APPDATA: userRoots.appdata,
          LOCALAPPDATA: userRoots.localappdata,
        },
        stdio: 'ignore',
        windowsHide: true,
      }
    )
    cleanups.push(
      () =>
        new Promise((resolveCleaned) => {
          if (child.exitCode !== null) {
            resolveCleaned()
            return
          }
          child.once('exit', () => resolveCleaned())
          try {
            child.kill()
          } catch {
            resolveCleaned()
          }
          setTimeout(resolveCleaned, 2000).unref?.()
        })
    )
    let exited = false
    child.on('exit', () => {
      exited = true
    })
    const originUrl = `http://127.0.0.1:${port}`
    for (let poll = 0; poll < 40; poll += 1) {
      if (exited) break
      try {
        const response = await fetch(`${originUrl}/api/overview`)
        if (response.status === 200) return originUrl
      } catch {
        /* not listening yet */
      }
      await new Promise((waiter) => setTimeout(waiter, 250))
    }
  }
  return null
}

// ── summary ──────────────────────────────────────────────────────────
const total = results.length
const passed = results.filter((item) => item.kind === 'PASS').length
const failed = results.filter((item) => item.kind === 'FAIL').length
const skipped = results.filter((item) => item.kind === 'SKIP').length
console.log(`\nSUMMARY total=${total} pass=${passed} fail=${failed} skip=${skipped}`)
process.exitCode = failed > 0 ? 1 : 0
// Temp roots are removed last: servers/children (pushed earlier) must be gone
// before the fixture and user-home trees disappear.
const removeTree = (root) => rmSync(root, { recursive: true, force: true, maxRetries: 5, retryDelay: 120 })
cleanups.push(
  () => removeTree(WORK),
  () => removeTree(userHome),
  ...tempRoots.map((root) => () => removeTree(root))
)
for (const cleanup of cleanups) {
  try {
    await cleanup()
  } catch {
    /* closing an already-closed server is fine */
  }
}