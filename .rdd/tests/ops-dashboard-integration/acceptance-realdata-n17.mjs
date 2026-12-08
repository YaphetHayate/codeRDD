#!/usr/bin/env node
/**
 * ACCEPTANCE probe (archive 2026-12-02-ops-dashboard-project-home, node n17).
 *
 * The [整体验收] pass must prove the four overview criteria on REAL data, not
 * only on throwaway fixtures. This probe starts the delivered dashboard with
 * THIS repository as the data root and a temp user root (so the managed-list
 * file is written under %TEMP%, never into the repo or the real ~/.rdd), then
 * asserts the criterion-1/4 facts that are observable on real files:
 *
 *   - `/` is the PROJECT HOME (title 项目主页), not the six-domain overview;
 *   - the footer carries the ENGINE's own version (rdd-engine/package.json),
 *     labelled as 引擎版本 (distinct from a project's RDD version);
 *   - `/api/projects` reports this repo: archiveCount == the real archive-dir
 *     count, engineVersion == the real package version;
 *   - `/config` renders the 预设默认模型 module from the REAL project-level
 *     `.rdd/preset-models.json` (two-layer view: user layer absent), with the
 *     merged rows' effective value/source equal to the engine single-source
 *     resolver reading the same file pair.
 *
 * Read-only over the repo: the only write is the temp user-root list file.
 *
 * Run: node .rdd/tests/ops-dashboard-integration/acceptance-realdata-n17.mjs
 */
import { mkdtempSync, readdirSync, readFileSync, rmSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

import { startServer } from '../../../rdd-engine/dashboard/server.mjs'
import { readPresetModels } from '../../../rdd-engine/dashboard/lib/readers/preset-models.mjs'

const here = dirname(fileURLToPath(import.meta.url))
const repoRoot = resolve(here, '..', '..', '..')
const results = []
const cleanups = []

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

function readEngineVersion() {
  return JSON.parse(readFileSync(join(repoRoot, 'rdd-engine', 'package.json'), 'utf8')).version
}
function countArchives() {
  return readdirSync(join(repoRoot, '.rdd', 'changes', 'archive'), { withFileTypes: true })
    .filter((entry) => entry.isDirectory()).length
}

async function main() {
  const engineVersion = readEngineVersion()
  const archiveCount = countArchives()
  const userRoot = mkdtempSync(join(tmpdir(), 'n17-accept-home-'))
  cleanups.push(() => rmSync(userRoot, { recursive: true, force: true }))

  const server = await new Promise((ready, reject) => {
    const instance = startServer({
      context: { projectRoot: repoRoot, rddRoot: join(repoRoot, '.rdd') },
      port: 0,
      quiet: true,
      userRoot,
      onReady: () => ready(instance),
    })
    instance.on('error', reject)
  })
  cleanups.push(() => new Promise((done) => {
    if (typeof server.closeAllConnections === 'function') server.closeAllConnections()
    server.close(() => done())
  }))
  const origin = `http://127.0.0.1:${server.address().port}`

  // ── criterion 1: first screen is the project home, footer has engine version
  const home = await fetch(`${origin}/`)
  const homeHtml = await home.text()
  check(home.status === 200, 'REAL-01 GET / returns 200', `status=${home.status}`)
  check(homeHtml.includes('项目主页'), 'REAL-02 default landing page is the PROJECT HOME (项目主页)')
  check(!homeHtml.includes('数据域总览'), 'REAL-03 landing page is NOT the six-domain overview (数据域总览)')
  check(homeHtml.includes('engine-version') && homeHtml.includes('引擎版本'), 'REAL-04 footer carries a labelled ENGINE version (引擎版本)')
  check(homeHtml.includes(`<code>${engineVersion}</code>`), `REAL-05 engine version equals rdd-engine/package.json (${engineVersion})`)
  check(homeHtml.includes('已纳管项目'), 'REAL-06 home lists 已纳管项目')
  check(homeHtml.includes('最近使用优先'), 'REAL-07 home states the MRU ordering')
  check(homeHtml.includes(escapeAttr(repoRoot)), 'REAL-08 the real data root appears as a managed project card')

  // ── /api/projects: real archive count + engine version
  const projects = await (await fetch(`${origin}/api/projects`)).json()
  const projectList = projects.data?.projects || []
  const self = projectList.find((p) => samePath(p.projectRoot, repoRoot))
  check(Boolean(self), 'REAL-09 /api/projects contains this repo', `entries=${projectList.length}`)
  if (self) {
    check(typeof self.archiveCount === 'number' && self.archiveCount === archiveCount,
      `REAL-10 card archiveCount equals the real archive dirs (${archiveCount})`, `got=${self.archiveCount}`)
    check(self.rddVersion === null || self.rddVersion === undefined,
      'REAL-11 repo has no .rdd/install.json -> rddVersion is null (never fabricated)', `got=${self.rddVersion}`)
  }
  check(projects.data?.engineVersion === engineVersion, `REAL-12 envelope engineVersion equals package version (${engineVersion})`, `got=${projects.data?.engineVersion}`)

  // ── criterion 4: preset-models module over the REAL project-level file
  const presetPath = join(repoRoot, '.rdd', 'preset-models.json')
  const realPresetFile = JSON.parse(readFileSync(presetPath, 'utf8'))
  const observed = readPresetModels({ projectRoot: repoRoot, rddRoot: join(repoRoot, '.rdd') })
  check(observed.project.status === 'valid', 'REAL-13 the real project-level preset file parses as valid')
  check(samePath(observed.project.path, presetPath), 'REAL-14 the project layer path is the real absolute file')
  check(observed.user.exists === false, 'REAL-15 no real user-level preset file exists (new-file state, not silently fabricated)')
  check(Object.keys(observed.project.entries).length === Object.keys(realPresetFile).length,
    'REAL-16 every entry of the real project file is observed')

  const config = await (await fetch(`${origin}/config`)).text()
  check(config.includes('预设默认模型'), 'REAL-17 config centre has the 预设默认模型 module')
  check(config.includes('用户级') && config.includes('项目级'), 'REAL-18 config centre shows both layers')
  check(config.includes(escapeAttr(presetPath)),
    'REAL-19 the page shows the PROJECT-LEVEL absolute file path (real repo .rdd/preset-models.json)')
  check(config.includes('用户级文件不存在'), 'REAL-22 the missing user-level file is shown as an explicit new-file state (never fake empty entries)')
  for (const presetId of Object.keys(realPresetFile)) {
    const row = new RegExp(`<tr[^>]*data-preset="${presetId}"[^>]*>`).exec(config)
    if (!row) { fail(`REAL-20 merged row present for ${presetId}`, 'row missing'); continue }
    check(row[0].includes('data-source="project"'), `REAL-20 ${presetId}: merged source is the project layer`, row[0])
  }
  const qa = observed.project.entries.find((entry) => entry.presetId === 'rdd-qa')?.value
  const qaRow = new RegExp('<tr[^>]*data-preset="rdd-qa"[^>]*>([\\s\\S]*?)</tr>').exec(config)
  check(Boolean(qaRow) && qa && qaRow[1].includes(`>${qa.provider}<`) && qaRow[1].includes(`>${qa.model}<`),
    'REAL-21 rdd-qa merged row shows the real effective provider/model', qaRow ? qaRow[1].slice(0, 300) : 'row missing')

  const failed = results.filter((entry) => entry.kind === 'FAIL')
  console.log(`\nSUMMARY total=${results.length} pass=${results.length - failed.length} fail=${failed.length}`)
  if (failed.length > 0) {
    for (const entry of failed) console.log(`  FAIL ${entry.name} ${entry.detail}`)
    process.exitCode = 1
  }
}

function samePath(a, b) {
  return String(a).replace(/\\/g, '/').toLowerCase() === String(b).replace(/\\/g, '/').toLowerCase()
}
function escapeAttr(value) {
  return String(value).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;')
}

try {
  await main()
} finally {
  for (const cleanup of cleanups.reverse()) {
    try { await cleanup() } catch { /* best-effort */ }
  }
}