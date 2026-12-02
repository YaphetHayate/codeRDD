// DEV self-test for the project-home page + managed-project persistence (HTTP).
//
// Covers the acceptance-critical faces over the real service:
//   · `/` is the project home (not the overview) with the four card fields and
//     the footer engine-version tag; `/overview` keeps the six-domain overview;
//   · GET /api/projects follows the data envelope; switching reorders MRU and
//     keeps the "current" marker;
//   · the list survives a restart (same user root) and never appears inside any
//     managed project's .rdd (tree snapshot equality);
//   · corrupt / unwritable / deleted user roots degrade to the empty state with
//     a visible note and never block a switch (D18 degradation);
//   · deleted projects stay listed and are annotated unreachable;
//   · opening the switcher never asks for a directory (static wiring + 405).
//
// Run: node rdd-engine/tests/test-dashboard-home.mjs
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, relative, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

import { readProjectList, projectListPath } from '../dashboard/lib/project-list.mjs'
import { startServer } from '../dashboard/server.mjs'

const engineDir = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const ENGINE_VERSION = JSON.parse(readFileSync(join(engineDir, 'package.json'), 'utf8')).version
const appJs = readFileSync(join(engineDir, 'dashboard', 'static', 'app.js'), 'utf8')
const results = []
const cleanups = []

function assertTrue(condition, name, detail = '') {
  results.push({ name, ok: Boolean(condition), detail })
  console.log(`${condition ? 'PASS' : 'FAIL'}  ${name}${condition ? '' : `   ${detail}`}`)
}

function json(value) {
  return `${JSON.stringify(value, null, 2)}\n`
}

function write(root, relativePath, content) {
  const absolute = join(root, relativePath)
  mkdirSync(dirname(absolute), { recursive: true })
  writeFileSync(absolute, content, 'utf8')
  return absolute
}

function makeWorkspace(prefix) {
  const root = mkdtempSync(join(tmpdir(), `rdd-home-${prefix}-`))
  cleanups.push(() => rmSync(root, { recursive: true, force: true }))
  return root
}

/** A real-looking RDD project: install.json version + N archive directories. */
function makeProject(prefix, version, archiveCount) {
  const root = makeWorkspace(prefix)
  write(root, '.rdd/install.json', json({ version }))
  for (let index = 0; index < archiveCount; index += 1) {
    const archive = `2026-01-${String(index + 1).padStart(2, '0')}-archive-${index + 1}`
    write(root, `.rdd/changes/archive/${archive}/task.json`, json({
      archive,
      tasks: [{ id: 1, title: `需求 ${index + 1}`, lifecycle: 'active', requirement: 'requirements/r.md' }],
    }))
    write(root, `.rdd/changes/archive/${archive}/requirements/r.md`, '# 需求\n\n- **描述**：夹具。\n')
  }
  return root
}

/** Page text as a no-JS reader sees it (scripts/styles stripped). */
function pageText(html) {
  return html
    .replace(/<script[\s\S]*?<\/script>/g, ' ')
    .replace(/<style[\s\S]*?<\/style>/g, ' ')
    .replace(/<[^>]+>/g, ' ')
    .replace(/&amp;/g, '&')
    .replace(/&lt;/g, '<')
    .replace(/&gt;/g, '>')
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/\s+/g, ' ')
}

/** Every file under <project>/.rdd with size+mtime (zero-write proof). */
function snapshotProject(projectRoot) {
  const map = new Map()
  const rddRoot = join(projectRoot, '.rdd')
  const walk = (dir) => {
    for (const entry of readdirSync(dir, { withFileTypes: true })) {
      const absolute = join(dir, entry.name)
      if (entry.isDirectory()) walk(absolute)
      else {
        const stat = statSync(absolute)
        map.set(relative(projectRoot, absolute), `${stat.size}:${stat.mtimeMs}`)
      }
    }
  }
  if (existsSync(rddRoot)) walk(rddRoot)
  return map
}

function sameSnapshot(left, right) {
  if (left.size !== right.size) return false
  for (const [key, value] of left) if (right.get(key) !== value) return false
  return true
}

function listen(context, userRoot, port, options = {}) {
  return new Promise((resolvePromise, rejectPromise) => {
    const server = startServer({
      context,
      port,
      quiet: true,
      ...(userRoot === null ? {} : { userRoot }),
      onReady: () => resolvePromise(server),
    })
    if (options.onError) server.on('error', options.onError)
    else server.on('error', rejectPromise)
  })
}

function closeServer(server) {
  return new Promise((resolvePromise) => server.close(() => resolvePromise()))
}

async function fetchPage(base, path) {
  const response = await fetch(`${base}${path}`)
  return { status: response.status, html: await response.text() }
}

async function postJson(base, path, body) {
  const response = await fetch(`${base}${path}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  })
  return { status: response.status, payload: await response.json().catch(() => null) }
}

// ── fixtures ─────────────────────────────────────────────────────────
const alpha = makeProject('alpha', '1.4.0', 2)
const beta = makeProject('beta', '1.3.2', 5)
const gamma = makeProject('gamma', '1.2.0', 1)
const userRoot = makeWorkspace('user')
const contextAlpha = { projectRoot: alpha, rddRoot: join(alpha, '.rdd') }

// A function-local store must not exist inside a managed project (AC 5).
const alphaBefore = snapshotProject(alpha)
const betaBefore = snapshotProject(beta)

const portA = 8821
const baseA = `http://127.0.0.1:${portA}`
let serverA = await listen(contextAlpha, userRoot, portA)

// ── home page (AC 1, 8) ──────────────────────────────────────────────
const home = await fetchPage(baseA, '/')
const homeText = pageText(home.html)
assertTrue(home.status === 200 && /<title>项目主页 · RDD 运营看板<\/title>/.test(home.html), 'home: / serves the project-home document', `status=${home.status}`)
assertTrue(home.html.includes('项目主页') && home.html.includes('已纳管项目'), 'home: page carries the project-home word family')
assertTrue(!home.html.includes('数据域总览') && !home.html.includes('id="ops-hero"'), 'home: the six-domain overview grid is NOT on the landing page')
assertTrue(home.html.includes('class="project-card is-current"') && home.html.includes('aria-current="true"'), 'home: the startup project is a current-marked card')
assertTrue(home.html.includes(`data-project-path="${alpha}"`), 'home: the card exposes the project path as a machine-readable switch target')
assertTrue(homeText.includes('1.4.0') && homeText.includes('RDD 版本'), 'home: the card shows the project RDD version from .rdd/install.json', homeText.slice(0, 160))
assertTrue(homeText.includes('需求归档 2'), 'home: the card shows the requirement-archive count', homeText.slice(0, 200))
assertTrue(home.html.includes(`class="engine-version"`) && home.html.includes(`引擎版本`) && homeText.includes(ENGINE_VERSION), 'home: footer shows the engine version tag with the live package value', ENGINE_VERSION)
assertTrue(!homeText.includes(`RDD ${ENGINE_VERSION}`), 'home: the engine version is not presented as a project RDD version')

// ── /overview keeps the overview (route move, AC 1) ──────────────────
const overview = await fetchPage(baseA, '/overview')
const overviewText = pageText(overview.html)
assertTrue(overview.status === 200 && overview.html.includes('id="ops-hero"') && overviewText.includes('数据域总览'), 'overview: /overview carries the original six-domain overview', `status=${overview.status}`)
assertTrue(/<title>总览 · RDD 运营看板<\/title>/.test(overview.html), 'overview: /overview title is the overview title')

// ── GET /api/projects envelope (data face) ───────────────────────────
const projectsEnvelope = await (await fetch(`${baseA}/api/projects`)).json()
assertTrue(projectsEnvelope.domain === 'projects' && projectsEnvelope.available === true && Array.isArray(projectsEnvelope.data.projects), 'api: /api/projects follows the data envelope', JSON.stringify(Object.keys(projectsEnvelope)))
assertTrue(projectsEnvelope.data.engineVersion === ENGINE_VERSION && projectsEnvelope.data.cap === 50, 'api: envelope carries engineVersion + cap', JSON.stringify({ engineVersion: projectsEnvelope.data.engineVersion, cap: projectsEnvelope.data.cap }))
assertTrue(projectsEnvelope.data.listPath === projectListPath(userRoot), 'api: envelope reports the user-level list path')
const alphaCard = projectsEnvelope.data.projects.find((project) => project.projectRoot === alpha)
assertTrue(alphaCard !== undefined && alphaCard.isCurrent === true && alphaCard.rddVersion === '1.4.0' && alphaCard.archiveCount === 2 && alphaCard.reachable === true, 'api: the current project carries version + archive count', JSON.stringify(alphaCard))

// ── switch → MRU reorder + current marker (AC 2, 4) ──────────────────
const switched = await postJson(baseA, '/api/project/switch', { path: beta })
assertTrue(switched.status === 200 && switched.payload.ok === true && switched.payload.projectRoot === beta, 'switch: a listed project switches without any dialog', JSON.stringify(switched.payload))
const afterSwitch = await (await fetch(`${baseA}/api/projects`)).json()
const ordered = afterSwitch.data.projects.map((project) => project.projectRoot)
assertTrue(ordered[0] === beta && ordered[1] === alpha, 'switch: the newly used project is first (MRU)', JSON.stringify(ordered))
assertTrue(afterSwitch.data.projects[0].isCurrent === true && afterSwitch.data.projects[1].isCurrent === false, 'switch: the current marker follows the switch')
assertTrue(afterSwitch.data.projects[1].rddVersion === '1.4.0' && afterSwitch.data.projects[1].archiveCount === 2, 'switch: non-current cards still show their own project facts')
const homeAfterSwitch = pageText((await fetchPage(baseA, '/')).html)
assertTrue(homeAfterSwitch.includes('beta') && homeAfterSwitch.indexOf('beta') < homeAfterSwitch.indexOf('alpha'), 'switch: the home page lists them in MRU order')

// ── persistence + zero project writes (AC 4, 5) ──────────────────────
const persisted = readProjectList(userRoot)
assertTrue(persisted.error === null && persisted.projects.length === 2 && persisted.projects[0].projectRoot === beta, 'store: the user-level list persisted both projects (newest first)', JSON.stringify(persisted))
const storeRaw = readFileSync(projectListPath(userRoot), 'utf8')
assertTrue(storeRaw.includes(alpha.replace(/\\/g, '\\\\')) && storeRaw.includes(beta.replace(/\\/g, '\\\\')), 'store: the file contains both project roots')
assertTrue(sameSnapshot(alphaBefore, snapshotProject(alpha)), 'read-only: alpha .rdd tree is byte/metadata identical after start/switch/home reads')
assertTrue(sameSnapshot(betaBefore, snapshotProject(beta)), 'read-only: beta .rdd tree is byte/metadata identical after switch/home reads')

// ── a fresh server instance (same user root) keeps the list (AC 4) ──
const restartPort = 8826
const restartBase = `http://127.0.0.1:${restartPort}`
const serverRestart = await listen(contextAlpha, userRoot, restartPort)
const afterRestart = await (await fetch(`${restartBase}/api/projects`)).json()
const restartRoots = afterRestart.data.projects.map((project) => project.projectRoot)
assertTrue(restartRoots.length === 2 && restartRoots.includes(alpha) && restartRoots.includes(beta), 'restart: a fresh server instance still lists both projects (persisted)', JSON.stringify(restartRoots))
assertTrue(restartRoots[0] === alpha, 'restart: D18 startup touch makes the startup project most recent', JSON.stringify(restartRoots))
const restartHome = await fetchPage(restartBase, '/')
assertTrue(restartHome.html.includes('1.3.2') && restartHome.html.includes('1.4.0'), 'restart: both project cards render their own versions after restart')
await closeServer(serverRestart)

// ── engine version stays constant across switches (AC 8) ─────────────
await postJson(baseA, '/api/project/switch', { path: alpha })
const homeBack = pageText((await fetchPage(baseA, '/')).html)
assertTrue(homeBack.includes(`引擎版本 ${ENGINE_VERSION}`), 'engine-version: the footer value is unchanged after switching back', homeBack.slice(-160))

// ── unreachable project: annotated, kept, others healthy (AC 7) ──────
const switchGamma = await postJson(baseA, '/api/project/switch', { path: gamma })
assertTrue(switchGamma.status === 200 && switchGamma.payload.ok === true, 'unreachable: gamma can be managed before it disappears')
rmSync(gamma, { recursive: true, force: true })
const homeUnreachable = (await fetchPage(baseA, '/')).html
const unreachableText = pageText(homeUnreachable)
assertTrue(unreachableText.includes('gamma'), 'unreachable: the deleted project stays listed (never silently removed)')
assertTrue(unreachableText.includes('不可达') && homeUnreachable.includes('is-unreachable') && homeUnreachable.includes('disabled'), 'unreachable: the card is annotated and disabled')
assertTrue(unreachableText.includes('目录不存在'), 'unreachable: the visible reason names the cause')
assertTrue(unreachableText.includes('alpha') && unreachableText.includes('1.4.0'), 'unreachable: healthy cards keep their fields')
const unreachableApi = await (await fetch(`${baseA}/api/projects`)).json()
const gammaCard = unreachableApi.data.projects.find((project) => project.projectRoot === gamma)
assertTrue(gammaCard !== undefined && gammaCard.reachable === false && gammaCard.archiveCount === null, 'unreachable: the dead entry is skipped for deep reads (archive —)', JSON.stringify(gammaCard))
const healthySwitch = await postJson(baseA, '/api/project/switch', { path: alpha })
assertTrue(healthySwitch.status === 200 && healthySwitch.payload.ok === true, 'unreachable: a healthy project still switches while a dead entry is listed')

// ── corrupt list degrades, never blocks switching (AC 6, D18) ────────
const corruptUserRoot = makeWorkspace('corrupt-user')
const corruptPort = 8822
const corruptBase = `http://127.0.0.1:${corruptPort}`
const serverB = await listen(contextAlpha, corruptUserRoot, corruptPort)
await postJson(corruptBase, '/api/project/switch', { path: beta })
writeFileSync(projectListPath(corruptUserRoot), '{"projects": [ broken', 'utf8')
const degraded = await fetchPage(corruptBase, '/')
const degradedText = pageText(degraded.html)
assertTrue(degraded.status === 200, 'degrade: a corrupt list still serves the home page (200)', `status=${degraded.status}`)
assertTrue(degradedText.includes('还没有已纳管项目') && degraded.html.includes('id="ops-home-pick"'), 'degrade: corrupt list -> three-part empty state with the browse control')
assertTrue(degradedText.includes('已纳管清单读取失败') && degradedText.includes('JSON'), 'degrade: the visible note names the list failure (absolute path + cause)')
const switchAfterCorrupt = await postJson(corruptBase, '/api/project/switch', { path: beta })
assertTrue(switchAfterCorrupt.status === 200 && switchAfterCorrupt.payload.ok === true, 'degrade: switching is not blocked by a corrupt list')
const rebuiltText = pageText((await fetchPage(corruptBase, '/')).html)
assertTrue(rebuiltText.includes('beta') && readProjectList(corruptUserRoot).error === null, 'degrade: the switch rewrites a valid list and the card reappears (self-heal)')
await closeServer(serverB)

// ── no store -> empty state, zero user-level files (backward compat) ─
const noStorePort = 8823
const noStoreBase = `http://127.0.0.1:${noStorePort}`
const serverC = await listen(contextAlpha, null, noStorePort)
const noStoreHome = await fetchPage(noStoreBase, '/')
assertTrue(noStoreHome.html.includes('id="ops-home-pick"') && pageText(noStoreHome.html).includes('还没有已纳管项目'), 'no-store: the home page renders the empty-state guidance')
const noStoreApi = await (await fetch(`${noStoreBase}/api/projects`)).json()
assertTrue(noStoreApi.data.projects.length === 0 && noStoreApi.data.listPath === null, 'no-store: /api/projects reports an empty list and no path')
await closeServer(serverC)
await closeServer(serverA)

// ── switcher wiring: opening never calls pick; browse is the only pick path ─
function functionBody(name) {
  const start = appJs.indexOf(`function ${name}(`)
  if (start === -1) return ''
  let depth = 0
  let began = false
  for (let index = start; index < appJs.length; index += 1) {
    if (appJs[index] === '{') {
      depth += 1
      began = true
    } else if (appJs[index] === '}') {
      depth -= 1
      if (began && depth === 0) return appJs.slice(start, index + 1)
    }
  }
  return appJs.slice(start)
}
const toggleBody = functionBody('toggleSwitcherPanel')
const openBody = functionBody('openSwitcherPanel')
assertTrue(toggleBody !== '' && openBody !== '', 'wiring: toggle/open functions are present')
assertTrue(!/startPick|\/api\/project\/pick/.test(toggleBody) && !/startPick|\/api\/project\/pick/.test(openBody), 'wiring: opening the switcher panel never references the pick channel')
const pickBody = functionBody('startPick')
assertTrue(/\/api\/project\/pick/.test(pickBody), 'wiring: the browse control keeps the explicit pick channel', pickBody.slice(0, 120))
assertTrue(/SWITCH_LANDING_ROUTE = '\/overview'/.test(appJs) && /location\.href = SWITCH_LANDING_ROUTE/.test(functionBody('handleSwitchResult')), 'wiring: a successful switch lands on /overview')
const homePickBody = functionBody('bindHome')
assertTrue(/startPick\(homeEls\(\)\)/.test(homePickBody), 'wiring: the home empty-state button uses the same pick channel')

const noStorePickPort = 8825
const serverD = await listen(contextAlpha, null, noStorePickPort)
const pickGet = await fetch(`http://127.0.0.1:${noStorePickPort}/api/project/pick`)
assertTrue(pickGet.status === 405, 'wiring: GET /api/project/pick is method-guarded (a page load can never pop a dialog)', `status=${pickGet.status}`)
await closeServer(serverD)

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