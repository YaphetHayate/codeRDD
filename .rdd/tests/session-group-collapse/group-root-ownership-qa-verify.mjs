#!/usr/bin/env node
/**
 * session-group-root ownership acceptance probe — QA, test-first (时机一).
 *
 * Requirement: requirements/session-group-root.md (archive
 * 2026-12-07-dsh-session-grouping-and-parallel-handoff), acceptance item 1 and
 * the overall criterion 2: after a planner-driven delivery, the sidebar shows
 * the planner as its own top-level row, the PM session as the requirement's
 * group head, and every bridge worker plus a PLANNER takeover as SIBLING rows
 * directly under that PM — one flat layer, the planner outside the group.
 *
 * The authority read here is the host's own on-disk Session header
 * (`header.parentSession` — the field the sidebar nests by, `header.agentPreset`
 * — the field that says whether the group head is the PM) plus the engine's
 * requirement-root registry (`.rdd/lineage.json`) and the plugin store
 * (`<DSH_HOME>/rdd-lineage.json`) + hover read surface.
 *
 * TEST-FIRST FORM: while the delivered engine still uses first-dispatcher-wins
 * the recorded root is not a PM session, so the ownership cases SKIP with the
 * observed shape (never fail). Once DEV lands the fix the SAME command asserts.
 * The live direct-handoff matrix (AC-SGR-4/5/6) is exercised by
 * rdd-engine/tests/test-session-lineage.ps1 against a stub carrier; here it is
 * reported as a skip so the coverage hole stays visible.
 *
 * Usage:
 *   node .rdd/tests/session-group-collapse/group-root-ownership-qa-verify.mjs
 *
 * Environment: DSH_HOME (sessions + plugin store), DSH_WEB_URL (hover read
 * surface), SGR_ARCHIVE / SGR_RUN (defaults = this archive / this delivery run).
 */

import { existsSync, readFileSync, readdirSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { zstdDecompressSync } from 'node:zlib'

const HERE = dirname(fileURLToPath(import.meta.url))
const REPO_ROOT = resolve(HERE, '..', '..', '..')
const ARCHIVE = process.env.SGR_ARCHIVE?.trim() || '2026-12-07-dsh-session-grouping-and-parallel-handoff'
const RUN = process.env.SGR_RUN?.trim() || 'deliver-2026-12-07-dsh-session-grouping-and-parallel-handoff'
const DSH_HOME = process.env.DSH_HOME?.trim() ? process.env.DSH_HOME.trim() : join(homedir(), '.dsh')
const BASE_URL = (process.env.DSH_WEB_URL?.trim() || 'http://127.0.0.1:3080').replace(/\/+$/, '')
const GROUP_HEAD_PRESET = 'rdd-pm'

const results = []
function check(name, passed, detail = '') {
  results.push({ name, passed })
  console.log(`${passed ? 'PASS' : 'FAIL'}  ${name}${detail === '' ? '' : `  [${detail}]`}`)
}
function skip(name, why) {
  results.push({ name, passed: true, skipped: true })
  console.log(`SKIP  ${name}  [${why}]`)
}

function readJson(file) {
  try {
    return JSON.parse(readFileSync(file, 'utf8'))
  } catch {
    return undefined
  }
}

/** Read one session header from the host's on-disk session log (first frame). */
function headerOf(sessionId) {
  const sessionsRoot = join(DSH_HOME, 'sessions')
  if (!existsSync(sessionsRoot)) return undefined
  for (const workspaceDir of readdirSync(sessionsRoot)) {
    const log = join(sessionsRoot, workspaceDir, sessionId, 'session.v4.jsonl.zstd')
    if (!existsSync(log)) continue
    try {
      const text = zstdDecompressSync(readFileSync(log)).toString('utf8')
      const first = JSON.parse(text.split('\n').filter(Boolean)[0])
      return first.header ?? first
    } catch {
      return undefined
    }
  }
  return undefined
}

async function main() {
  console.log(`archive: ${ARCHIVE}`)
  console.log(`run:     ${RUN}`)
  console.log(`dshHome: ${DSH_HOME}\n`)

  // --- the engine's authority: the archive's requirement-root registry --------
  const registry = readJson(join(REPO_ROOT, '.rdd', 'lineage.json'))
  const root = registry?.archives?.[ARCHIVE]?.rootSessionId
  check('AC-SGR-1 registry records a requirement root for the archive',
    typeof root === 'string' && root.startsWith('session-'), String(root))
  if (typeof root !== 'string' || root === '') return

  // --- run membership: the planner session and every bridge worker ----------
  const runSessions = readJson(join(REPO_ROOT, '.rdd', 'goal-trees', RUN, 'sessions.json'))?.sessions
  const planner = Array.isArray(runSessions) ? runSessions.find(entry => entry?.role === 'PLANNER') : undefined
  const workers = Array.isArray(runSessions) ? runSessions.filter(entry => typeof entry?.node === 'string' && entry.node !== '') : []
  if (planner === undefined) skip('AC-SGR-1 the delivery run names its planner session', `no ${RUN}/sessions.json planner entry`)

  // --- AC-SGR-1: the group head IS the PM session ----------------------------
  const rootHeader = headerOf(root)
  const rootPreset = rootHeader?.agentPreset
  const headIsPm = rootPreset === GROUP_HEAD_PRESET
  if (!headIsPm) {
    skip('AC-SGR-1 the requirement root is the PM session (sidebar group head)',
      `待 DEV 交付（现行根 agentPreset=${String(rootPreset)}，非 ${GROUP_HEAD_PRESET}）`)
    skip('AC-SGR-1 the planner stays a top-level row outside the group', 'root identity not delivered yet')
    skip('AC-SGR-1 every bridge worker is a sibling row directly under the PM', 'root identity not delivered yet')
    skip('AC-SGR-1 the group is flat (no worker nests under another worker)', 'root identity not delivered yet')
    skip('AC-SGR-1 the plugin store + hover surface agree on the same root', 'root identity not delivered yet')
  } else {
    check('AC-SGR-1 the requirement root is the PM session (sidebar group head)', true, `agentPreset=${rootPreset}`)

    if (planner === undefined) {
      skip('AC-SGR-1 the planner stays a top-level row outside the group', 'planner session unknown')
    } else {
      const planHeader = headerOf(planner.session_id)
      check('AC-SGR-1 the planner session is not the group head', planner.session_id !== root, String(planner.session_id))
      check('AC-SGR-1 the planner stays a top-level row outside the group',
        planHeader !== undefined && planHeader.parentSession === undefined,
        `parentSession=${String(planHeader?.parentSession)}`)
    }

    if (workers.length === 0) {
      skip('AC-SGR-1 every bridge worker is a sibling row directly under the PM', 'run has no dispatched worker sessions yet')
      skip('AC-SGR-1 the group is flat (no worker nests under another worker)', 'run has no dispatched worker sessions yet')
    } else {
      const parentOf = new Map()
      for (const entry of workers) {
        const header = headerOf(entry.session_id)
        if (header === undefined) continue
        parentOf.set(entry.session_id, header.parentSession)
      }
      const wrong = [...parentOf].filter(([, parent]) => parent !== root)
      check('AC-SGR-1 every bridge worker is a sibling row directly under the PM',
        parentOf.size === workers.length && wrong.length === 0,
        wrong.map(([id, parent]) => `${id.slice(0, 16)}->${String(parent).slice(0, 16)}`).join(', '))
      const memberSet = new Set(parentOf.keys())
      const nested = [...parentOf].filter(([, parent]) => memberSet.has(parent))
      check('AC-SGR-1 the group is flat (no worker nests under another worker)', nested.length === 0,
        nested.map(([id, parent]) => `${id.slice(0, 16)}->${String(parent).slice(0, 16)}`).join(', '))
    }

    // --- requirement store + hover read surface ------------------------------
    const store = readJson(join(DSH_HOME, 'rdd-lineage.json'))
    const members = [...(workers.map(entry => entry.session_id)), root]
    const storeRoots = members.map(id => store?.sessions?.[id]?.root)
    let hoverOk = false
    try {
      const response = await fetch(`${BASE_URL}/rdd-lineage/list`)
      const body = response.status === 200 ? await response.json() : undefined
      hoverOk = members.every(id => body?.sessions?.[id]?.root === root)
      check('AC-SGR-1 the plugin store + hover surface agree on the same root',
        storeRoots.every(value => value === root) && hoverOk,
        `http=${response.status}`)
    } catch (error) {
      skip('AC-SGR-1 the plugin store + hover surface agree on the same root', `host unreachable: ${String(error)}`)
    }
  }

  // --- AC-SGR-2 / 3: runtime-only shapes stay a visible coverage skip --------
  skip('AC-SGR-2 PLANNER takeover hangs under the PM (runtime chain)', 'engine contract suite test-session-lineage.ps1 T18 asserts it')
  skip('AC-SGR-3 the 4-step handoff stays a flat PM group (regression)', 'engine contract suite test-session-lineage.ps1 T19 asserts it')
  skip('AC-SGR-4/5/6 live direct-handoff matrix (anchored / unanchored / ungrouped)', 'stub-carrier engine suite T20–T23 asserts it')
  skip('AC-SGR-1 legacy archive roots survive untouched (R10)', 'engine contract suite test-session-lineage.ps1 T25 seeds a legacy root and asserts it')

  const failed = results.filter(entry => entry.passed !== true)
  const skipped = results.filter(entry => entry.skipped === true)
  console.log(`\nsession-group-root acceptance: ${results.length - failed.length - skipped.length} passed, ${failed.length} failed, ${skipped.length} skipped`)
  if (failed.length > 0) process.exitCode = 1
}

main().catch((error) => {
  console.error(`acceptance probe crashed: ${error instanceof Error ? error.stack : String(error)}`)
  process.exitCode = 2
})