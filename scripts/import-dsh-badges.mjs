#!/usr/bin/env node
/**
 * Import the retired `sessionBadges` projection rows into the plugin's badge
 * store, so sessions dispatched before the 0.2.x migration keep their role /
 * task / node chips in the sidebar.
 *
 * The old build folded `session/badges` log events into
 * `storages/session_projcache.json` rows. Those events cannot cross the 0.2.x
 * Session-format migration (the v0 vocabulary refuses unknown historical event
 * types), so the folded value is the only surviving carrier. This script reads
 * that value and writes it into `<DSH_HOME>/rdd-badges.json`, the store the
 * plugin's `/rdd-badges` surface serves.
 *
 * Idempotent: re-running re-reads the source and rewrites the same chips.
 * An existing store entry wins over the imported one, so chips written after
 * the cutover are never rolled back by a late import.
 *
 * usage: node import-dsh-badges.mjs [--from <projcache.json>] [--to <rdd-badges.json>] [--dry]
 */
import { existsSync, readFileSync, writeFileSync, mkdirSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { homedir } from 'node:os'

const LIMITS = { maxBadges: 8, maxTotalBytes: 512, maxKindBytes: 64, maxLabelBytes: 64 }

function arg(name, fallback) {
  const index = process.argv.indexOf(`--${name}`)
  return index === -1 || process.argv[index + 1] === undefined ? fallback : process.argv[index + 1]
}

const home = process.env.DSH_HOME?.trim() || join(homedir(), '.dsh')
const legacyHome = join(homedir(), '.dsh')
const from = arg('from', join(legacyHome, 'storages', 'session_projcache.json'))
const to = arg('to', join(home, 'rdd-badges.json'))
const dry = process.argv.includes('--dry')

/** Same acceptance rules the plugin's store applies; one bad row costs its own chips. */
function accept(value) {
  if (!Array.isArray(value)) return undefined
  if (value.length === 0) return []
  if (value.length > LIMITS.maxBadges) return undefined
  const chips = []
  for (const candidate of value) {
    if (typeof candidate !== 'object' || candidate === null || Array.isArray(candidate)) return undefined
    const kind = candidate.kind
    if (typeof kind !== 'string' || kind.trim() === '') return undefined
    if (Buffer.byteLength(kind, 'utf8') > LIMITS.maxKindBytes) return undefined
    const label = candidate.label
    if (label !== undefined && typeof label !== 'string') return undefined
    const trimmed = typeof label === 'string' ? label.trim() : undefined
    if (trimmed !== undefined && Buffer.byteLength(trimmed, 'utf8') > LIMITS.maxLabelBytes) return undefined
    chips.push(trimmed === undefined || trimmed === '' ? { kind: kind.trim() } : { kind: kind.trim(), label: trimmed })
  }
  if (Buffer.byteLength(JSON.stringify(chips), 'utf8') > LIMITS.maxTotalBytes) return undefined
  return chips
}

if (!existsSync(from)) throw new Error(`import-dsh-badges: source not found: ${from}`)
const document = JSON.parse(readFileSync(from, 'utf8'))
const records = document.tables?.sessions ?? {}
const existing = existsSync(to) ? JSON.parse(readFileSync(to, 'utf8')) : { version: 1, sessions: {} }
const sessions = { ...(existing.sessions ?? {}) }
let imported = 0
let kept = 0
let skipped = 0
for (const [sessionId, record] of Object.entries(records)) {
  const row = record?.rows?.sessionBadges
  if (row === undefined) continue
  const chips = accept(row.val)
  if (chips === undefined) { skipped++; continue }
  if (chips.length === 0) continue
  if (sessions[sessionId] !== undefined) { kept++; continue }
  sessions[sessionId] = chips
  imported++
}
const next = { version: 1, sessions }
if (dry) {
  process.stdout.write(`[dry] from=${from}\n[dry] to=${to}\n[dry] records=${Object.keys(records).length} imported=${imported} keptExisting=${kept} skipped=${skipped}\n`)
} else {
  mkdirSync(dirname(to), { recursive: true })
  writeFileSync(to, `${JSON.stringify(next, null, 2)}\n`, 'utf8')
  process.stdout.write(`from=${from}\nto=${to}\nrecords=${Object.keys(records).length} imported=${imported} keptExisting=${kept} skipped=${skipped} total=${Object.keys(sessions).length}\n`)
}