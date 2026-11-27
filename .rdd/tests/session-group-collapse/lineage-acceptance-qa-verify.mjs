#!/usr/bin/env node
/**
 * session-group-collapse acceptance probe — QA (verification mode).
 *
 * Checks the delivered behaviour of "planner-derived role sessions collapse into
 * the archive's requirement-root group" against the LIVE dsh host, from the
 * outside: the engine's HTTP carrier (`/api` refused -> `/rdd-api`), the
 * Session header on disk (the field the host sidebar nests by), the plugin's
 * requirement store, and the anonymous `/rdd-lineage` read surface the hover
 * card consumes.
 *
 * Aggregates must hold for the ARCHIVE's requirement root recorded in
 * `.rdd/lineage.json` — not for any caller, and not for a folded ancestor.
 *
 * Default run is READ-ONLY. `--create` additionally dispatches one probe
 * session through `/rdd-api` (same RPC the engine uses), renames it and pins a
 * badge, then verifies header + store + hover read-back and the two sibling
 * rows sharing one flat group.
 *
 * Usage:
 *   node .rdd/tests/session-group-collapse/lineage-acceptance-qa-verify.mjs
 *   node .rdd/tests/session-group-collapse/lineage-acceptance-qa-verify.mjs --create
 *
 * Environment: DSH_HOME (store + session logs), DSH_WEB_URL (live host base),
 * DSH_INSTALL_DIR (optional, enables the host-render contract checks).
 */

import { existsSync, readFileSync, readdirSync, statSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'
import { zstdDecompressSync } from 'node:zlib'

const HERE = dirname(fileURLToPath(import.meta.url))
const REPO_ROOT = resolve(HERE, '..', '..', '..')
const ARCHIVE = '2026-11-27-dsh-session-group-collapse'
const DSH_HOME = process.env.DSH_HOME?.trim() !== '' && process.env.DSH_HOME?.trim() !== undefined
  ? process.env.DSH_HOME.trim()
  : join(homedir(), '.dsh')
const BASE_URL = (process.env.DSH_WEB_URL?.trim() || 'http://127.0.0.1:3080').replace(/\/+$/, '')
const CREATE = process.argv.includes('--create')

const results = []
function check(name, passed, detail = '') {
  results.push({ name, passed, detail })
  console.log(`${passed ? 'PASS' : 'FAIL'}  ${name}${detail === '' ? '' : `  [${detail}]`}`)
}
function skip(name, why) {
  results.push({ name, passed: true, skipped: true, detail: why })
  console.log(`SKIP  ${name}  [${why}]`)
}

/** One RPC over the engine's own envelope. */
async function rpc(base, method, payload) {
  const response = await fetch(`${base}/${method}`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify({ rpcId: `qa-${Date.now()}`, method, payload }),
  })
  const text = await response.text()
  let body
  try {
    body = JSON.parse(text)
  } catch {
    body = { error: `non-JSON response: ${text.slice(0, 120)}` }
  }
  return { status: response.status, body }
}

/** Read one session header from the host's on-disk session log. */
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

function readJson(file) {
  try {
    return JSON.parse(readFileSync(file, 'utf8'))
  } catch {
    return undefined
  }
}

function waitForHeader(sessionId, timeoutMs = 5000) {
  const deadline = Date.now() + timeoutMs
  while (Date.now() < deadline) {
    const header = headerOf(sessionId)
    if (header !== undefined) return header
    Atomics.wait(new Int32Array(new SharedArrayBuffer(4)), 0, 0, 150)
  }
  return undefined
}

function groupMembers(store, root) {
  return Object.entries(store.sessions ?? {})
    .filter(([, entry]) => entry?.root === root)
    .map(([sessionId]) => sessionId)
}

async function main() {
  // --- the archive's authority: the engine's requirement-root registry --------
  const registry = readJson(join(REPO_ROOT, '.rdd', 'lineage.json'))
  const root = registry?.archives?.[ARCHIVE]?.rootSessionId
  check('AC-1 registry records the archive requirement root', typeof root === 'string' && root.startsWith('session-'), String(root))
  if (typeof root !== 'string' || root === '') return

  // --- the engine carrier: /api needs a launch credential, /rdd-api does not --
  const viaApi = await rpc(`${BASE_URL}/api`, 'agentPreset.list', {})
  check('AC-6/AC-8 /api refuses an unauthenticated shell (401)', viaApi.status === 401, `http=${viaApi.status}`)
  const viaPlugin = await rpc(`${BASE_URL}/rdd-api`, 'agentPreset.list', {})
  check('AC-6 /rdd-api republication answers the handoff RPC', viaPlugin.status === 200 && viaPlugin.body?.result?.ok === true, `http=${viaPlugin.status}`)

  // --- the requirement store + the hover card read surface --------------------
  const store = readJson(join(DSH_HOME, 'rdd-lineage.json'))
  check('AC-6 requirement store is readable', typeof store === 'object' && store !== null && typeof store.sessions === 'object', `${Object.keys(store?.sessions ?? {}).length} entries`)

  // --- optional live dispatch: one probe session through the engine's RPC -----
  let probeId
  if (CREATE) {
    const workspace = await rpc(`${BASE_URL}/rdd-api`, 'workspace.create', { path: REPO_ROOT })
    const workspaceId = workspace.body?.result?.value?.workspace?.workspaceId
    check('AC-1 probe workspace resolves', typeof workspaceId === 'string' && workspaceId !== '', String(workspaceId))
    const created = await rpc(`${BASE_URL}/rdd-api`, 'session.create', {
      workspaceId,
      agentPreset: 'rdd-dev',
      parentSessionId: root,
    })
    probeId = created.body?.result?.value?.sessionId
    check('AC-1 parent-bearing session.create succeeds', created.body?.result?.ok === true && typeof probeId === 'string', String(probeId))
    if (typeof probeId === 'string') {
      const renamed = await rpc(`${BASE_URL}/rdd-api`, 'session.rename', {
        sessionId: probeId,
        title: `[QA探针] 折叠组验收 ${new Date().toISOString().slice(0, 19)}`,
      })
      check('AC-6 create→rename leg still answers', renamed.body?.result?.ok === true)
      const badged = await rpc(`${BASE_URL}/rdd-api`, 'session.setBadges', {
        sessionId: probeId,
        badges: [{ kind: 'rdd:role', label: 'QA' }],
      })
      check('AC-6 create→setBadges leg still answers', badged.body?.result?.ok === true)
    }
  }

  // --- AC-1 / AC-4: header identity, one flat group, per archive --------------
  const members = groupMembers(store, root)
  const checked = probeId === undefined ? members : [...new Set([...members, probeId])]
  check('AC-1 the group has at least one delivered member', checked.length >= 1, `${checked.length} member(s)`)
  const parentOf = new Map()
  for (const sessionId of checked) {
    const header = waitForHeader(sessionId)
    if (header === undefined) {
      check('AC-1 member session header is readable', false, sessionId.slice(0, 20))
      continue
    }
    parentOf.set(sessionId, header.parentSession)
  }
  const wrong = [...parentOf].filter(([, parent]) => parent !== root)
  check('AC-1 every member header carries the archive requirement root', parentOf.size > 0 && wrong.length === 0,
    wrong.map(([id, parent]) => `${id.slice(0, 20)}->${String(parent).slice(0, 20)}`).join(', '))

  // Flat one level: a member's parent is the group head, never another member.
  const memberSet = new Set(parentOf.keys())
  const nested = [...parentOf].filter(([, parent]) => memberSet.has(parent))
  check('AC-1 the group is flat (no member nests under another member)', nested.length === 0,
    nested.map(([id, parent]) => `${id.slice(0, 20)}->${String(parent).slice(0, 20)}`).join(', '))

  const rootHeader = headerOf(root)
  check('AC-4 the requirement root stays a top-level row', rootHeader !== undefined && rootHeader.parentSession === undefined,
    String(rootHeader?.parentSession ?? 'undefined'))

  // AC-4 isolation: a DIFFERENT archive's root is a different group.
  const otherArchive = Object.entries(registry?.archives ?? {})
    .find(([name, entry]) => name !== ARCHIVE && typeof entry?.rootSessionId === 'string' && entry.rootSessionId !== root)
  if (otherArchive === undefined) {
    skip('AC-4 groups are isolated per archive', 'no second archive root in the registry')
  } else {
    const [otherName, otherEntry] = otherArchive
    const otherMembers = groupMembers(store, otherEntry.rootSessionId)
    const overlap = otherMembers.filter(sessionId => parentOf.has(sessionId))
    check('AC-4 a different archive is a different group', overlap.length === 0 && otherEntry.rootSessionId !== root,
      `${otherName}: ${otherMembers.length} member(s)`)
  }

  // --- AC-6 hover card: the read surface names the same requirement root ------
  const lineageResponse = await fetch(`${BASE_URL}/rdd-lineage/list`)
  const lineageBody = lineageResponse.status === 200 ? await lineageResponse.json() : undefined
  const hoverRoots = checked.map(sessionId => lineageBody?.sessions?.[sessionId]?.root)
  check('AC-6 hover read surface serves the requirement tag', lineageResponse.status === 200 && hoverRoots.every(value => value === root),
    `http=${lineageResponse.status} roots=${hoverRoots.map(value => String(value).slice(0, 12)).join(',')}`)

  // --- AC-7 narration source matches what the header carries ------------------
  const startRole = readFileSync(join(REPO_ROOT, 'rdd-engine', 'scripts', 'start-role.ps1'), 'utf8')
  check('AC-7 narration states the group + chevron semantics',
    startRole.includes('归入需求根会话的折叠组') && startRole.includes('点击组头箭头折叠/展开'))
  check('AC-7 narration prints the same parent the create payload carried',
    /parentSessionId=\$\(\$Lineage\.parent\)/.test(startRole) && /New-DshHandoffSession -Preset \$Preset -LineageParent \$lineage\.parent/.test(startRole))

  // --- AC-2 / AC-3 / AC-5: the host renders nesting natively ------------------
  const installDir = process.env.DSH_INSTALL_DIR?.trim()
  const hostRoot = installDir === undefined || installDir === '' ? undefined : resolve(installDir, '..', '..')
  if (hostRoot === undefined || !existsSync(join(hostRoot, 'packages'))) {
    skip('AC-2/3/5 host-native fold/order/indent contract', 'no DSH checkout (DSH_INSTALL_DIR) to inspect')
  } else {
    const service = readFileSync(join(hostRoot, 'packages', 'api', 'session-controller', 'src', 'client', 'sessions', 'service.ts'), 'utf8')
    const tree = readFileSync(join(hostRoot, 'packages', 'client', 'ui-workspace', 'src', 'client', 'tree.ts'), 'utf8')
    const rows = readFileSync(join(hostRoot, 'packages', 'client', 'ui-workspace', 'src', 'client', 'rows', 'Rows.tsx'), 'utf8')
    const stores = readFileSync(join(hostRoot, 'packages', 'client', 'ui-workspace', 'src', 'client', 'stores.ts'), 'utf8')
    check('AC-2/3/5 header.parentSession reaches the sidebar as parentId',
      service.includes('parentSessionId !== undefined ? { parentId: entry.parentSessionId }'))
    check('AC-2/3/5 sidebar nests by that link after ordering (both orders share nestByParent)',
      tree.includes('summary?.parentId ?? summary?.parentSessionId') && (tree.match(/nestByParent\(/g)?.length ?? 0) >= 3)
    check('AC-2/5 chevron + indent are the host native lineage gutter',
      rows.includes('lineageToggle') && rows.includes('onToggleLineage') && rows.includes('lineageGutter'))
    check('AC-2 collapse memory persists in the browser view state',
      stores.includes('lineageCollapsed') && stores.includes('setLineageCollapsed'))

    // AC-8 scope conservation: the fix must not need host edits. Every host file
    // it leans on has to predate the delivered plugin build.
    const delivered = join(REPO_ROOT, 'dist', 'plugin', 'dsh-rdd-goal-tree.tgz')
    const buildMs = existsSync(delivered) ? statSync(delivered).mtimeMs : 0
    const implicated = [
      join(hostRoot, 'packages', 'api', 'session-controller', 'src', 'client', 'sessions', 'service.ts'),
      join(hostRoot, 'packages', 'client', 'ui-workspace', 'src', 'client', 'tree.ts'),
      join(hostRoot, 'packages', 'client', 'ui-workspace', 'src', 'client', 'rows', 'Rows.tsx'),
      join(hostRoot, 'packages', 'client', 'ui-workspace', 'src', 'client', 'stores.ts'),
    ]
    const newer = implicated.filter(file => existsSync(file) && statSync(file).mtimeMs > buildMs)
    check('AC-8 the host files this fix leans on predate the delivered build (zero host change)',
      buildMs > 0 && newer.length === 0, newer.map(file => file.split(/[\\/]/).slice(-2).join('/')).join(', '))
  }

  const failed = results.filter(entry => entry.passed !== true)
  console.log(`\nsession-group-collapse acceptance: ${results.length - failed.length} passed, ${failed.length} failed`)
  if (CREATE && probeId !== undefined) {
    console.log(`probe session: ${probeId} (grouped under ${root}; rename/delete it from the sidebar when no longer needed)`)
  }
  if (failed.length > 0) process.exitCode = 1
}

main().catch((error) => {
  console.error(`acceptance probe crashed: ${error instanceof Error ? error.stack : String(error)}`)
  process.exitCode = 2
})