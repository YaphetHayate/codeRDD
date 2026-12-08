#!/usr/bin/env node
/**
 * INTEGRATION / E2E probe — archive 2026-12-02-ops-dashboard-project-home (node n16).
 *
 * The [集成/联调] node exists to prove the three delivered features actually READ
 * AND CALL EACH OTHER on one live service, in the order a user would use them —
 * not to re-run each feature's own sub-acceptance:
 *
 *   #1 project home + managed list + switcher  →  the SAME server session is
 *      switched to another project, and the six-domain data face followed it;
 *   #2 exploration KPI expansion               →  the /exploration page rendered
 *      AFTER the switch carries project B's counts, and its tile↔panel↔row
 *      wiring is internally consistent (tile count = panel row count);
 *   #3 preset-models config centre             →  the project-level file it writes
 *      lands in project B's .rdd/ (the root #1 switched to), and the ENGINE's own
 *      single-source resolver (`dsh/shared/preset-models.ts`, the exact module the
 *      launch path loads) reads the new route back — then a service restart keeps
 *      the list, and switching again re-scopes the project-level file.
 *
 * Interaction coverage boundary (stated honestly in the report):
 *   - the client state machine (KPI tile toggle / Esc focus / switcher keyboard /
 *     preset editor enabling) runs under the repo's stub-DOM suite, which this
 *     probe executes as a child process (INT-28);
 *   - pointer/geometry behaviour was verified by QA's real-browser probe during
 *     the feature VERIFY rounds (recorded in tests/qa-verify-exploration-kpi-
 *     expansion.md); this sandbox cannot start Chromium at all (exit
 *     0x80000003 on the job-object restriction), so it is not re-run here.
 *
 * Everything runs against throwaway fixtures: a temp HOME (for the user-level
 * list and preset file) and two temp project roots under %TEMP%. No repo data,
 * no real ~/.rdd/ file and no real DSH session is touched.
 *
 * Output: `PASS/FAIL INT-xx <label>` lines, then a SUMMARY line; exit 0 iff no
 * FAIL. The acceptance report §1 quotes the summary and the evidence per item.
 *
 * Run: node .rdd/tests/ops-dashboard-integration/integration-e2e.mjs
 */
import { spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, readdirSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
const repoRoot = resolve(here, '..', '..', '..')
const results = []
const cleanups = []
let exitCode = 0

function pass(name) {
  results.push({ name, kind: 'PASS' })
  console.log(`PASS  ${name}`)
}
function fail(name, detail = '') {
  results.push({ name, kind: 'FAIL', detail })
  console.log(`FAIL  ${name}${detail ? `   ${detail}` : ''}`)
}
function check(condition, name, detail = '') {
  if (condition) pass(name)
  else fail(name, detail)
}
const sleep = (ms) => new Promise((resolveWait) => setTimeout(resolveWait, ms))
const sha256 = (buffer) => createHash('sha256').update(buffer).digest('hex')
function sha256File(path) {
  return existsSync(path) ? sha256(readFileSync(path)) : null
}
function writeText(path, text) {
  mkdirSync(dirname(path), { recursive: true })
  writeFileSync(path, text, 'utf8')
}
function writeJson(path, value) {
  writeText(path, `${JSON.stringify(value, null, 2)}\n`)
}
function readJson(path) {
  return JSON.parse(readFileSync(path, 'utf8'))
}
function samePath(left, right) {
  return typeof left === 'string' && typeof right === 'string' && resolve(left).toLowerCase() === resolve(right).toLowerCase()
}

// ── isolated environment: temp HOME + temp user root ─────────────────────────
// Set BEFORE importing the dashboard (the preset reader computes homedir() per
// call, but the order keeps the isolation explicit). The temp dir prefix is not
// `qa-`: the dashboard drops any path segment starting with `qa-` as fixture.
const tempRoot = mkdtempSync(join(tmpdir(), 'rdd-ops-integration-'))
const tempHome = join(tempRoot, 'home')
const userRoot = join(tempHome, '.rdd')
mkdirSync(tempHome, { recursive: true })
mkdirSync(userRoot, { recursive: true })
const originalUserProfile = process.env.USERPROFILE
const originalHome = process.env.HOME
process.env.USERPROFILE = tempHome
process.env.HOME = tempHome
cleanups.push(() => {
  process.env.USERPROFILE = originalUserProfile
  process.env.HOME = originalHome
  rmSync(tempRoot, { recursive: true, force: true })
})

// ── two reachable projects + one stale (unreachable) list entry ──────────────
const projectsRoot = join(tempRoot, 'projects')
const alpha = join(projectsRoot, 'alpha-project')
const beta = join(projectsRoot, 'beta-project')
const ghost = join(projectsRoot, 'ghost-project') // deliberately never created

const BETA_HOT = [
  { key: 'beta-hot-one', tags: ['beta-zone-hot', 'integration'], brief: '贝塔热区条目一', registeredAt: '2026-05-01T01:00:00Z' },
  { key: 'beta-hot-two', tags: ['beta-zone-hot'], brief: '贝塔热区条目二', registeredAt: '2026-05-01T02:00:00Z' },
  { key: 'beta-hot-three', tags: ['beta-zone-hot', 'integration'], brief: '贝塔热区条目三', registeredAt: '2026-05-01T03:00:00Z' },
]
const BETA_INDEX = [
  { key: 'beta-index-one', tags: ['beta-zone-index'], brief: '贝塔持久条目一', registeredAt: '2026-05-02T01:00:00Z' },
  { key: 'beta-index-two', tags: ['beta-zone-index'], brief: '贝塔持久条目二', registeredAt: '2026-05-02T02:00:00Z' },
]
const ALPHA_HOT = [
  { key: 'alpha-hot-one', tags: ['alpha-zone-hot'], brief: '阿尔法热区条目一', registeredAt: '2026-04-01T01:00:00Z' },
]

function seedProject(root, { version, archiveNames, hot, index, artifactCount }) {
  writeJson(join(root, '.rdd', 'install.json'), { version, installedAt: '2026-01-01T00:00:00Z' })
  writeJson(join(root, '.rdd', 'exploration', 'hot.json'), { entries: hot })
  writeJson(join(root, '.rdd', 'exploration', 'index.json'), { entries: index })
  for (const name of archiveNames) {
    writeText(join(root, '.rdd', 'changes', 'archive', name, 'overview.md'), `# fixture legacy archive ${name}\n`)
  }
  for (let number = 1; number <= artifactCount; number += 1) {
    writeText(join(root, '.rdd', 'exploration', 'artifacts', `beta-art-${number}.md`), `# artifact ${number}\n`)
    writeText(join(root, '.rdd', 'exploration', 'artifacts', `beta-art-${number}.summary.md`), `summary ${number}\n`)
  }
}

seedProject(alpha, { version: '1.4.9', archiveNames: ['2026-03-01-alpha-one', '2026-04-01-alpha-two'], hot: ALPHA_HOT, index: [], artifactCount: 0 })
seedProject(beta, {
  version: '1.5.2',
  archiveNames: ['2026-03-01-beta-one', '2026-04-01-beta-two', '2026-05-01-beta-three'],
  hot: BETA_HOT,
  index: BETA_INDEX,
  artifactCount: 3,
})
// Snapshot taken BEFORE the authorised preset write: after the whole journey the
// only delta inside a managed project must be `.rdd/preset-models.json`.
const betaRddBefore = readdirSync(join(beta, '.rdd')).sort()

// Project-level preset file (BETA) — one known entry carrying a hand-written
// unknown key, one unknown preset id. NOT in alpha: alpha proves the layers
// re-scope when the switcher moves the root.
const betaPresetPath = join(beta, '.rdd', 'preset-models.json')
writeJson(betaPresetPath, {
  'rdd-cto': { provider: 'project-fixture', model: 'cto-project-old', mystery: 'keep-me-project' },
  'rdd-unknown-y': { provider: 'x', model: 'y' },
})
const userPresetPath = join(userRoot, 'preset-models.json')
writeJson(userPresetPath, {
  'rdd-cto': { provider: 'user-fixture', model: 'cto-user-old' },
  'rdd-dev': { provider: 'user-fixture', model: 'dev-user' },
  'rdd-unknown-x': { provider: 'x', model: 'y' },
})

// Managed list: ghost (stale, oldest) + beta + alpha; the startup root is
// alpha, so starting the service re-touches alpha and it leads the MRU order.
const listPath = join(userRoot, 'dashboard', 'projects.json')
writeJson(listPath, {
  $schema: 'rdd-dashboard-projects/1',
  projects: [
    { projectRoot: ghost, addedAt: '2026-01-01T00:00:00.000Z', lastUsedAt: '2026-01-01T00:00:00.000Z' },
    { projectRoot: beta, addedAt: '2026-01-02T00:00:00.000Z', lastUsedAt: '2026-01-02T00:00:00.000Z' },
    { projectRoot: alpha, addedAt: '2026-01-03T00:00:00.000Z', lastUsedAt: '2026-01-03T00:00:00.000Z' },
  ],
})

const engineVersion = readJson(join(repoRoot, 'rdd-engine', 'package.json')).version

// The dashboard modules are imported AFTER the temp HOME is in place.
const { startServer } = await import('../../../rdd-engine/dashboard/server.mjs')
const pmSingleSource = await import(pathToFileURL(join(repoRoot, 'dsh', 'shared', 'preset-models.ts')).href)

// ── service helpers ──────────────────────────────────────────────────────────
const servers = []
async function startDashboard(initialRoot) {
  const server = await new Promise((resolveReady, rejectReady) => {
    const instance = startServer({
      context: { projectRoot: initialRoot, rddRoot: join(initialRoot, '.rdd') },
      port: 0,
      quiet: true,
      userRoot,
      onReady: () => resolveReady(instance),
    })
    instance.on('error', rejectReady)
  })
  servers.push(server)
  return { server, origin: `http://127.0.0.1:${server.address().port}` }
}
async function closeDashboard(server) {
  if (typeof server.closeAllConnections === 'function') server.closeAllConnections()
  await new Promise((resolveClose) => server.close(() => resolveClose()))
}
async function getJson(origin, path) {
  const response = await fetch(`${origin}${path}`)
  return { status: response.status, body: await response.json() }
}
async function getText(origin, path) {
  const response = await fetch(`${origin}${path}`)
  return { status: response.status, text: await response.text() }
}
async function postJson(origin, path, body) {
  const response = await fetch(`${origin}${path}`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify(body),
  })
  return { status: response.status, body: await response.json() }
}

// ── HTML scraping helpers (the server-rendered faces of the same data) ───────
/** Split the home page into per-card blocks (card order = display order). */
function cardBlocks(html) {
  const starts = [...html.matchAll(/class="project-card(?: [a-z-]+)*"/g)].map((match) => match.index)
  return starts.map((start, index) => html.slice(start, index + 1 < starts.length ? starts[index + 1] : html.length))
}
/** The number rendered inside one KPI tile. */
function tileNumber(html, zone) {
  const match = new RegExp(`id="kpi-${zone}"[^>]*>[\\s\\S]*?<div class="stat-value">(\\d+)`).exec(html)
  return match === null ? null : Number(match[1])
}
/** The rendered block of one preset row in the merged table. */
function presetRowBlock(html, presetId) {
  const start = html.indexOf(`<tr data-preset="${presetId}"`)
  if (start < 0) return ''
  const end = html.indexOf('<tr', start + 1)
  return html.slice(start, end < 0 ? html.length : end)
}
/** The merged preset data island the client editor is fed from. */
function presetIsland(html) {
  const match = /<script type="application\/json" id="preset-models-data">([\s\S]*?)<\/script>/.exec(html)
  return match === null ? null : JSON.parse(match[1])
}

// ═════════════════════════════════════════════════════════════════════════════
let origin = null
let server = null

try {
  // ── fixture self-check + first server ──────────────────────────────────────
  const pathsModule = await import('../../../rdd-engine/dashboard/lib/paths.mjs')
  const alphaVerdict = pathsModule.validateProjectRoot(alpha)
  const betaVerdict = pathsModule.validateProjectRoot(beta)
  const ghostVerdict = pathsModule.validateProjectRoot(ghost)
  check(
    alphaVerdict.ok === true && betaVerdict.ok === true && ghostVerdict.ok === false && ghostVerdict.code === 'no-rdd-dir',
    'INT-01 fixture: two valid data roots + one stale list entry (deleted directory)',
    JSON.stringify({ alpha: alphaVerdict.ok, beta: betaVerdict.ok, ghost: ghostVerdict.code }),
  )

  const started = await startDashboard(alpha)
  server = started.server
  origin = started.origin
  cleanups.push(async () => {
    for (const instance of servers) {
      try {
        await closeDashboard(instance)
      } catch {
        /* already closed by an explicit step */
      }
    }
  })

  // ── home first paint (#1) ─────────────────────────────────────────────────
  const home = await getText(origin, '/')
  check(
    home.status === 200 && home.text.includes('项目主页') && home.text.includes('已纳管项目') && home.text.includes('id="ops-home-pick"') === false,
    'INT-02 GET / is the project home (landing page), not the six-domain overview',
    `status=${home.status}`,
  )

  const homeJson = await getJson(origin, '/api/projects')
  const projectsData = homeJson.body?.data ?? {}
  const cardByPath = (list, projectPath) =>
    list.find((card) => resolve(card.projectRoot).toLowerCase() === resolve(projectPath).toLowerCase())
  const alphaCard = cardByPath(projectsData.projects ?? [], alpha)
  const betaCard = cardByPath(projectsData.projects ?? [], beta)
  const ghostCard = cardByPath(projectsData.projects ?? [], ghost)
  check(
    homeJson.status === 200 &&
      alphaCard?.rddVersion === '1.4.9' &&
      alphaCard?.archiveCount === 2 &&
      betaCard?.rddVersion === '1.5.2' &&
      betaCard?.archiveCount === 3 &&
      ghostCard?.reachable === false,
    'INT-03 /api/projects: per-card RDD version (from each .rdd/install.json) + archive count; stale entry reachable=false',
    JSON.stringify({ alpha: alphaCard, beta: betaCard, ghost: ghostCard?.reachable }),
  )
  check(
    projectsData.engineVersion === engineVersion &&
      samePath(projectsData.currentRoot, alpha) &&
      samePath(projectsData.listPath, listPath),
    'INT-04 /api/projects: engine version + current root + user-level list path are the live truth (list lives outside every project .rdd)',
    JSON.stringify({ engineVersion: projectsData.engineVersion, currentRoot: projectsData.currentRoot, listPath: projectsData.listPath }),
  )

  const blocks = cardBlocks(home.text)
  const engineFooter = /class="engine-version"[^>]*>[\s\S]*?<span class="ev-label">([^<]*)<\/span>\s*<code>([^<]*)<\/code>/.exec(home.text)
  check(
    blocks.length === 3 &&
      blocks[0].includes('is-current') &&
      blocks[0].includes(`data-project-path="${alpha}"`) &&
      blocks[0].includes('ps-value">1.4.9<') &&
      blocks[0].includes('ps-value">2<') &&
      blocks[1].includes(`data-project-path="${beta}"`) &&
      blocks[1].includes('ps-value">1.5.2<') &&
      blocks[1].includes('ps-value">3<') &&
      blocks[2].includes('is-unreachable') &&
      blocks[2].includes('disabled') &&
      blocks[2].includes('不可达'),
    'INT-05 home cards: name/path/RDD version/archive count per project, current + stale markers, order = MRU (startup root re-touched first)',
    JSON.stringify(blocks.map((block) => block.slice(0, 90))),
  )
  check(
    engineFooter !== null && engineFooter[1].trim() === '引擎版本' && engineFooter[2].trim() === engineVersion,
    'INT-06 footer shows the ENGINE version with a distinguishable label (value = rdd-engine/package.json), different from every card version',
    JSON.stringify(engineFooter),
  )

  // ── switcher face + "no dialog on open" at the wiring level (#1) ──────────
  const appJs = readFileSync(join(repoRoot, 'rdd-engine', 'dashboard', 'static', 'app.js'), 'utf8')
  const startPickCalls = [...appJs.matchAll(/startPick\(/g)].map((match) => appJs.slice(Math.max(0, match.index - 160), match.index))
  const clickBoundCalls = startPickCalls.filter((before) => before.includes("addEventListener('click'"))
  check(
    home.text.includes('id="ops-project-panel"') &&
      home.text.includes('id="ops-project-list"') &&
      home.text.includes('id="ops-project-pick"') &&
      /id="ops-project-panel"[^>]*hidden/.test(home.text) &&
      startPickCalls.length === 3 &&
      clickBoundCalls.length === 2 &&
      !/window\.location\.href\s*=\s*['"]\/api\/project\/pick/.test(appJs),
    'INT-07 the switcher is a collapsed panel that lists managed projects; only an explicit click on 浏览目录 runs startPick (no pick on open/startup)',
    JSON.stringify({ panelHidden: /id="ops-project-panel"[^>]*hidden/.test(home.text), startPickCalls: startPickCalls.length, clickBoundCalls: clickBoundCalls.length }),
  )
  check(
    /id="ops-project-panel"[\s\S]*?switcher-count[^>]*>已纳管 3 个/.test(home.text) &&
      (home.text.match(/class="switcher-item(?: [a-z-]+)*"/g) ?? []).length === 3,
    'INT-08 the switcher panel carries all three managed rows (same list as the home cards)',
    JSON.stringify({ rows: (home.text.match(/class="switcher-item(?: [a-z-]+)*"/g) ?? []).length }),
  )

  // ── the actual switch: same server, root changes, data follows ───────────
  const switchBeta = await postJson(origin, '/api/project/switch', { path: beta })
  const overview = await getText(origin, '/overview')
  const switched = await getJson(origin, '/api/overview')
  check(
    switchBeta.status === 200 && switchBeta.body.projectRoot !== undefined && samePath(switchBeta.body.projectRoot, beta),
    'INT-09 POST /api/project/switch moves the current root to beta (the switcher\'s only switch channel)',
    JSON.stringify(switchBeta.body),
  )
  check(
    overview.text.includes('<b class="root-name">beta-project</b>') && overview.text.includes(beta),
    'INT-09b the six-domain overview renders beta-project as the current root',
    JSON.stringify({ rootName: /<b class="root-name">([^<]*)<\/b>/.exec(overview.text)?.[1] }),
  )
  check(
    switched.body?.data?.domains?.requirements?.data?.totalCount === 3 &&
      switched.body?.data?.domains?.exploration?.data?.totalCount === 5,
    'INT-10 the six-domain data follows the switch (beta: 3 archives / 5 exploration entries — not alpha\'s 2/1)',
    JSON.stringify({
      requirements: switched.body?.data?.domains?.requirements?.data?.totalCount,
      exploration: switched.body?.data?.domains?.exploration?.data?.totalCount,
    }),
  )

  const homeAfter = await getText(origin, '/')
  const blocksAfter = cardBlocks(homeAfter.text)
  const footerAfter = /class="engine-version"[^>]*>[\s\S]*?<code>([^<]*)<\/code>/.exec(homeAfter.text)
  check(
    blocksAfter[0].includes(`data-project-path="${beta}"`) &&
      blocksAfter[0].includes('is-current') &&
      blocksAfter[1].includes(`data-project-path="${alpha}"`) &&
      blocksAfter.length === 3,
    'INT-11 returning home keeps both projects and puts the just-used one first (MRU)',
    JSON.stringify(blocksAfter.map((block) => /data-project-path="([^"]*)"/.exec(block)?.[1]?.split(/[\\/]/).pop())),
  )
  check(footerAfter?.[1]?.trim() === engineVersion, 'INT-11b the engine version is unchanged after switching and returning (engine property, not the project\'s)', `footer=${footerAfter?.[1]}`)

  const listOnDisk = readJson(listPath).projects.map((entry) => resolve(entry.projectRoot).toLowerCase())
  check(
    listOnDisk[0] === resolve(beta).toLowerCase() && listOnDisk.includes(resolve(alpha).toLowerCase()) && listOnDisk.length === 3,
    'INT-12 the user-level list on disk records the switch (beta first) and keeps the stale entry (annotated, never dropped)',
    JSON.stringify(listOnDisk),
  )

  // ── #2 exploration KPI expansion on the SWITCHED project ─────────────────
  const explorationPage = await getText(origin, '/exploration')
  const explorationApi = (await getJson(origin, '/api/exploration')).body.data
  const tileNumbers = {
    total: tileNumber(explorationPage.text, 'total'),
    hot: tileNumber(explorationPage.text, 'hot'),
    index: tileNumber(explorationPage.text, 'index'),
    pairs: tileNumber(explorationPage.text, 'pairs'),
  }
  check(
    explorationPage.status === 200 &&
      tileNumbers.total === explorationApi.totalCount &&
      tileNumbers.hot === explorationApi.hotCount &&
      tileNumbers.index === explorationApi.indexCount &&
      tileNumbers.pairs === explorationApi.artifacts.count &&
      tileNumbers.total === 5 &&
      tileNumbers.hot === 3 &&
      tileNumbers.index === 2 &&
      tileNumbers.pairs === 3,
    'INT-13 /exploration rendered after the switch carries the SWITCHED project\'s KPI counts (5/3/2/3) and equals the API truth',
    JSON.stringify({ tiles: tileNumbers, api: { total: explorationApi.totalCount, hot: explorationApi.hotCount, index: explorationApi.indexCount, artifacts: explorationApi.artifacts.count } }),
  )

  const panelSpec = [
    { zone: 'total', rowPattern: /data-entry="row-total-/g },
    { zone: 'hot', rowPattern: /data-entry="row-hot-/g },
    { zone: 'index', rowPattern: /data-entry="row-index-/g },
    { zone: 'pairs', rowPattern: /data-pair="/g },
  ]
  const panelChecks = panelSpec.map(({ zone, rowPattern }) => {
    const start = explorationPage.text.indexOf(`id="exp-${zone}"`)
    const end = explorationPage.text.indexOf('class="kpi-expansion"', start + 10)
    const block = explorationPage.text.slice(start, end < 0 ? explorationPage.text.length : end)
    return {
      zone,
      linked: block.includes(`aria-labelledby="kpi-${zone}"`),
      collapsed: /^id="exp-[a-z]+"[^>]*hidden/.test(block) || block.includes(' hidden>'),
      rows: (block.match(rowPattern) ?? []).length,
      rowsAreTriggers: /data-entry="row-total-0"[^>]*aria-controls="row-total-0"/.test(block) || zone === 'pairs',
    }
  })
  check(
    panelChecks.length === 4 &&
      panelChecks.every((entry) => entry.linked && entry.collapsed) &&
      panelChecks[0].rows === 5 &&
      panelChecks[1].rows === 3 &&
      panelChecks[2].rows === 2 &&
      panelChecks[3].rows === 3 &&
      panelChecks[0].rowsAreTriggers === true,
    'INT-14 the four count tiles are each wired to their own in-place panel (aria-labelledby, default-collapsed) and every panel row count equals its tile count',
    JSON.stringify(panelChecks),
  )

  const totalStart = explorationPage.text.indexOf('id="exp-total"')
  const totalBlock = explorationPage.text.slice(totalStart, explorationPage.text.indexOf('id="exp-hot"', totalStart))
  check(
    totalBlock.includes('所属区') &&
      totalBlock.includes('tags') &&
      totalBlock.includes('涉及文件数') &&
      totalBlock.includes('vscode://file/') &&
      totalBlock.includes('在编辑器中打开') &&
      totalBlock.includes('复制路径') &&
      totalBlock.includes('id="row-total-0"'),
    'INT-15 every entry row ships its full detail (zone/tags/files/registered), its 在编辑器中打开 link and 复制路径 action — the expansion payload follows the current root',
    JSON.stringify({ hasDetail: totalBlock.includes('id="row-total-0"') }),
  )

  // Client state machine: the repo's stub-DOM suite drives the REAL app.js
  // (KPI toggle / Esc focus / visible response / switcher keyboard), so the
  // interaction layer is executed in this same integration run.
  const clientSuite = await new Promise((resolveRun) => {
    const child = spawn(process.execPath, [join(repoRoot, 'rdd-engine', 'tests', 'test-dashboard-page-contract.mjs')], { stdio: 'ignore' })
    child.on('error', () => resolveRun({ code: -1 }))
    child.on('exit', (code) => resolveRun({ code }))
  })
  check(clientSuite.code === 0, 'INT-16 the real app.js client state machine passes its stub-DOM suite (tile toggle / Esc refocus / switcher / preset editor) in this run', JSON.stringify(clientSuite))

  // ── #3 config centre preset models on the switched project ───────────────
  const configPage = await getText(origin, '/config')
  const presetIslandData = presetIsland(configPage.text)
  const initialConfig = (await getJson(origin, '/api/config')).body.data.presetModels
  const userBarPath = /data-layer="user"[\s\S]*?<div class="preset-filebar-path"><code>([^<]*)<\/code>/.exec(configPage.text)?.[1] ?? ''
  const projectBarPath = /data-layer="project"[\s\S]*?<div class="preset-filebar-path"><code>([^<]*)<\/code>/.exec(configPage.text)?.[1] ?? ''
  const ctoBlock = presetRowBlock(configPage.text, 'rdd-cto')
  const devBlock = presetRowBlock(configPage.text, 'rdd-dev')
  const pmBlock = presetRowBlock(configPage.text, 'rdd-pm')
  check(
    configPage.status === 200 &&
      configPage.text.includes('id="ops-module-preset"') &&
      (configPage.text.match(/class="preset-filebar"/g) ?? []).length === 2 &&
      samePath(userBarPath, userPresetPath) &&
      samePath(projectBarPath, betaPresetPath) &&
      (configPage.text.match(/<tr data-preset="/g) ?? []).length === 10 &&
      configPage.text.includes('id="preset-editor-template"') &&
      presetIslandData !== null &&
      configPage.text.includes('data-layer-edit="user"') &&
      configPage.text.includes('data-layer-edit="project"'),
    'INT-17 预设默认模型 module: two equal layers with absolute paths — user under temp HOME, project under the SWITCHED root — plus the 10-row merged table and editor hooks',
    JSON.stringify({ layers: 2, rows: (configPage.text.match(/<tr data-preset="/g) ?? []).length, userBarPath, projectBarPath }),
  )
  check(
    ctoBlock.includes('cto-project-old') &&
      ctoBlock.includes('覆盖用户级') &&
      devBlock.includes('dev-user') &&
      devBlock.includes('>用户级<') &&
      pmBlock.includes('跟随部署默认') &&
      configPage.text.includes('未知字段 <code>mystery</code>') &&
      initialConfig.merged.rows.find((row) => row.presetId === 'rdd-cto')?.sourceLayer === 'project',
    'INT-18 initial merged view: project overrides user (whole entry), user-only entry shows 用户级, absent entry follows the deployment default, unknown field annotated',
    JSON.stringify({ cto: ctoBlock.slice(0, 120), pm: pmBlock.slice(0, 120) }),
  )
  const islandRows = Object.fromEntries((presetIslandData?.presets ?? []).map((entry) => [entry.id, entry]))
  check(
    islandRows['rdd-cto']?.source === 'project' &&
      islandRows['rdd-cto']?.value?.model === 'cto-project-old' &&
      islandRows['rdd-dev']?.source === 'user' &&
      islandRows['rdd-eval']?.value === null,
    'INT-18b the client data island agrees with the merged view (the editor is pre-filled from the same truth)',
    JSON.stringify(islandRows['rdd-cto']),
  )

  // Project-layer save — the same payload the page editor sends.
  const projectBytesBefore = sha256File(betaPresetPath)
  const projectSave = await postJson(origin, '/api/config/preset-models', {
    layer: 'project',
    entries: { 'rdd-cto': { provider: 'project-fixture', model: 'cto-project-new', reasoningEffort: 'high' } },
  })
  const projectFileAfter = readJson(betaPresetPath)
  const projectRowSaved = projectSave.body?.merged?.rows?.find((row) => row.presetId === 'rdd-cto')
  check(
    projectSave.status === 200 &&
      projectSave.body.code === 'saved' &&
      projectFileAfter['rdd-cto']?.model === 'cto-project-new' &&
      projectFileAfter['rdd-cto']?.reasoningEffort === 'high' &&
      projectFileAfter['rdd-cto']?.mystery === 'keep-me-project' &&
      projectFileAfter['rdd-unknown-y'] !== undefined &&
      projectFileAfter['rdd-dev'] === undefined &&
      projectRowSaved?.sourceLayer === 'project' &&
      projectRowSaved?.userEntryOverridden === true &&
      samePath(projectSave.body.path, betaPresetPath) &&
      sha256File(betaPresetPath) !== projectBytesBefore,
    'INT-19 the project-layer save is atomic, keeps the edited entry\'s unknown key + other entries, and the merged view immediately reports 项目级 + override',
    JSON.stringify({ file: projectFileAfter, saved: projectRowSaved, path: projectSave.body.path }),
  )

  // User-layer save — the payload the page editor sends (the UI adds a confirm
  // dialog; the endpoint contract is identical).
  const userSave = await postJson(origin, '/api/config/preset-models', {
    layer: 'user',
    entries: { 'rdd-eval': { provider: 'user-fixture', model: 'eval-user-new' } },
  })
  const userFileAfter = readJson(userPresetPath)
  const evalRowSaved = userSave.body?.merged?.rows?.find((row) => row.presetId === 'rdd-eval')
  check(
    userSave.status === 200 &&
      userFileAfter['rdd-eval']?.model === 'eval-user-new' &&
      userFileAfter['rdd-dev']?.model === 'dev-user' &&
      userFileAfter['rdd-cto']?.model === 'cto-user-old' &&
      userFileAfter['rdd-unknown-x'] !== undefined &&
      evalRowSaved?.sourceLayer === 'user' &&
      samePath(userSave.body.path, userPresetPath),
    'INT-20 the user-layer save (first cross-data-root write face) writes only the submitted entry and keeps the file\'s other entries + unknown preset id',
    JSON.stringify({ file: userFileAfter, saved: evalRowSaved }),
  )

  const configAfterSave = await getText(origin, '/config')
  check(
    presetRowBlock(configAfterSave.text, 'rdd-cto').includes('cto-project-new') &&
      presetRowBlock(configAfterSave.text, 'rdd-eval').includes('eval-user-new'),
    'INT-20b a fresh page render reflects both saved layers (no restart, no cache)',
  )

  // Invalid input is rejected, the original bytes stay identical.
  const projectBytesAfterSave = sha256File(betaPresetPath)
  const invalidField = await postJson(origin, '/api/config/preset-models', { layer: 'project', entries: { 'rdd-pm': { provider: '', model: '' } } })
  const unknownPreset = await postJson(origin, '/api/config/preset-models', { layer: 'project', entries: { 'rdd-not-a-preset': { provider: 'p', model: 'm' } } })
  const projectBytesAfterInvalid = sha256File(betaPresetPath)
  check(
    invalidField.status === 422 &&
      invalidField.body.code === 'invalid-field' &&
      Array.isArray(invalidField.body.fieldErrors) &&
      samePath(invalidField.body.path, betaPresetPath) &&
      projectBytesAfterInvalid === projectBytesAfterSave,
    'INT-21 invalid-field is rejected (422 + field-level reasons + absolute path) and the file bytes are untouched',
    JSON.stringify(invalidField.body),
  )
  check(
    unknownPreset.status === 422 &&
      unknownPreset.body.code === 'unknown-preset' &&
      projectBytesAfterInvalid === projectBytesAfterSave,
    'INT-21b an unknown preset id is rejected (422 unknown-preset) and the file bytes are untouched',
    JSON.stringify(unknownPreset.body),
  )

  // ── #3 → engine: the launch-path resolver reads the saved value ──────────
  const engineConfig = pmSingleSource.loadPresetModels({ userFile: userPresetPath, projectFile: betaPresetPath })
  const dashboardRows = (await getJson(origin, '/api/config')).body.data.presetModels.merged.rows
  const alignment = []
  for (const presetId of pmSingleSource.KNOWN_PRESET_IDS) {
    const row = dashboardRows.find((candidate) => candidate.presetId === presetId)
    const engineValue = engineConfig.entries.get(presetId)
    const engineSource = engineConfig.sources.get(presetId)?.layer ?? null
    const expectedKind = engineValue === undefined ? 'unconfigured' : engineValue === 'default' ? 'default' : 'pinned'
    if (row === undefined) {
      alignment.push({ presetId, problem: 'dashboard row missing' })
      continue
    }
    if (row.kind !== expectedKind || (row.sourceLayer ?? null) !== engineSource) {
      alignment.push({ presetId, dashboard: { kind: row.kind, source: row.sourceLayer }, engine: { kind: expectedKind, source: engineSource } })
    } else if (expectedKind === 'pinned' && JSON.stringify(row.value) !== JSON.stringify(engineValue)) {
      alignment.push({ presetId, dashboardValue: row.value, engineValue })
    }
  }
  check(
    alignment.length === 0 &&
      engineConfig.entries.get('rdd-cto')?.model === 'cto-project-new' &&
      engineConfig.sources.get('rdd-cto')?.layer === 'project' &&
      engineConfig.entries.get('rdd-eval')?.model === 'eval-user-new' &&
      engineConfig.sources.get('rdd-eval')?.layer === 'user' &&
      engineConfig.warnings.some((warning) => warning.includes('rdd-unknown-y')) &&
      engineConfig.warnings.some((warning) => warning.includes('rdd-unknown-x')),
    'INT-22 the ENGINE single-source resolver (loadPresetModels) reads the dashboard-written files and agrees with the dashboard merged view on all 10 presets',
    JSON.stringify({ alignment, cto: engineConfig.entries.get('rdd-cto'), eval: engineConfig.entries.get('rdd-eval'), warnings: engineConfig.warnings }),
  )

  const startRoleText = readFileSync(join(repoRoot, 'rdd-engine', 'scripts', 'start-role.ps1'), 'utf8')
  const rddApiText = readFileSync(join(repoRoot, 'dsh', 'rdd-goal-tree', 'src', 'rdd-api.ts'), 'utf8')
  check(
    startRoleText.includes('modelPolicy = "preset-config"') &&
      startRoleText.includes('预设模型:') &&
      startRoleText.includes('来源:') &&
      rddApiText.includes('loadPresetModels') &&
      rddApiText.includes('projectPresetModelsFile(projectRoot)') &&
      rddApiText.includes('userPresetModelsFile()'),
    'INT-23 the launch chain reads the same file pair: start-role marks modelPolicy=preset-config and prints 预设模型/来源; /rdd-api resolves it via loadPresetModels(userPresetModelsFile(), projectPresetModelsFile(root))',
  )

  // ── restart persistence (#1) + per-project preset layering (#3 × #1) ─────
  await closeDashboard(server)
  servers.length = 0

  const restarted = await startDashboard(alpha)
  server = restarted.server
  origin = restarted.origin
  const afterRestart = await getText(origin, '/')
  const afterRestartJson = await getJson(origin, '/api/projects')
  const restartedPaths = (afterRestartJson.body?.data?.projects ?? []).map((card) => resolve(card.projectRoot).toLowerCase())
  check(
    afterRestart.status === 200 &&
      restartedPaths.length === 3 &&
      restartedPaths.includes(resolve(beta).toLowerCase()) &&
      restartedPaths.includes(resolve(alpha).toLowerCase()) &&
      afterRestart.text.includes('beta-project'),
    'INT-24 a service restart keeps the managed list (both projects still on the home page)',
    JSON.stringify(restartedPaths),
  )

  const switchBetaAgain = await postJson(origin, '/api/project/switch', { path: beta })
  const betaConfig = (await getJson(origin, '/api/config')).body.data.presetModels
  check(
    switchBetaAgain.status === 200 &&
      samePath(betaConfig.project.path, betaPresetPath) &&
      betaConfig.merged.rows.find((row) => row.presetId === 'rdd-cto')?.value?.model === 'cto-project-new',
    'INT-25 after the restart + switch, the config centre reads beta\'s project-level file (the saved value persisted on disk)',
    JSON.stringify({ status: switchBetaAgain.status, projectPath: betaConfig.project.path }),
  )

  const switchAlpha = await postJson(origin, '/api/project/switch', { path: alpha })
  const alphaPreset = (await getJson(origin, '/api/config')).body.data.presetModels
  const alphaCto = alphaPreset.merged.rows.find((row) => row.presetId === 'rdd-cto')
  check(
    switchAlpha.status === 200 &&
      samePath(alphaPreset.project.path, join(alpha, '.rdd', 'preset-models.json')) &&
      alphaPreset.project.status === 'missing' &&
      alphaCto?.sourceLayer === 'user' &&
      alphaCto?.value?.model === 'cto-user-old',
    'INT-26 switching to the other project re-scopes the project-level layer (alpha has no project file → the user-level entry applies)',
    JSON.stringify({ projectPath: alphaPreset.project.path, status: alphaPreset.project.status, cto: alphaCto }),
  )
  const restoreBeta = await postJson(origin, '/api/project/switch', { path: beta })
  check(restoreBeta.status === 200, 'INT-26b switching back to beta succeeds (root restored for the record)', JSON.stringify(restoreBeta.body))

  const betaRddAfter = readdirSync(join(beta, '.rdd')).sort()
  const expectedAfter = [...betaRddBefore, 'preset-models.json'].sort()
  check(
    JSON.stringify(betaRddAfter) === JSON.stringify(expectedAfter) && !existsSync(join(beta, '.rdd', 'dashboard')),
    'INT-27 switching never writes list state into a managed project — beta/.rdd gained only the authorised preset-models.json',
    JSON.stringify({ before: betaRddBefore, after: betaRddAfter }),
  )
} catch (error) {
  fail('INT-00 probe execution', error instanceof Error ? `${error.message}\n${error.stack ?? ''}` : String(error))
} finally {
  for (const cleanup of cleanups.reverse()) {
    try {
      await cleanup()
    } catch {
      /* best effort — assertions already recorded */
    }
  }
}

const failed = results.filter((entry) => entry.kind === 'FAIL')
const passed = results.filter((entry) => entry.kind === 'PASS')
console.log('')
console.log(`SUMMARY total=${results.length}  pass=${passed.length}  fail=${failed.length}`)
if (failed.length > 0) {
  console.log('FAILED:')
  for (const entry of failed) console.log(`  ${entry.name}   ${entry.detail}`)
  exitCode = 1
}
if (exitCode === 0 && process.exitCode === undefined) process.exitCode = 0
else if (exitCode !== 0) process.exitCode = exitCode