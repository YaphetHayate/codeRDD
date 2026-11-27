/**
 * rdd-goal-tree, badges half: the plugin-owned per-session chip store behind
 * the sidebar role badges.
 *
 * The chips are display-layer facts the RDD engine pins onto a session at
 * dispatch time (`rdd:planner`, `rdd:task T3`, `rdd:node n20`, `rdd:role QA`).
 * They live OUTSIDE the Session log on purpose: the 0.2.x Session format
 * vocabulary has no badge event, and a v0 log refuses unknown historical event
 * types outright, so a log-backed carrier could neither migrate old histories
 * nor survive a future format change. One JSON document in the DSH home keeps
 * the data readable by every build and writable by the engine's HTTP caller.
 *
 * The store is whole-value and last-writer-wins per session, matching the
 * replaced `session.setBadges` service semantics: one write carries the
 * complete chip array, an empty array clears the session's chips, and every
 * accepted payload passes the same size caps. Reads are mtime-cached so the
 * sidebar's poll costs one `stat` while nothing writes.
 *
 * @module @coderrdd/dsh-rdd-goal-tree/badges
 */

import { readFileSync, renameSync, statSync, writeFileSync } from 'node:fs'
import { mkdirSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join } from 'node:path'
import type { IncomingMessage, ServerResponse } from 'node:http'

/** One structured identity chip: an open `rdd:*` kind plus an optional short label. */
export interface RddBadge {
  /** Structural fact this chip names, conventionally `namespace:fact`. */
  readonly kind: string
  /** Short display value (`n20`, `T3`, `QA`); omitted for self-describing kinds. */
  readonly label?: string
}

/** Hard acceptance limits shared by every writer (the retired setBadges caps). */
export const RDD_BADGE_LIMITS = Object.freeze({
  /** Maximum chips accepted in one payload. */
  maxBadges: 8,
  /** Maximum total UTF-8 bytes of one session's chip array. */
  maxTotalBytes: 512,
  /** Maximum UTF-8 bytes of one chip's kind. */
  maxKindBytes: 64,
  /** Maximum UTF-8 bytes of one chip's label. */
  maxLabelBytes: 64,
})

/** The stored document: one version stamp plus the per-session chip arrays. */
interface BadgeDocument {
  readonly version: 1
  readonly sessions: Record<string, readonly RddBadge[]>
}

const DOCUMENT_VERSION = 1
const EMPTY: BadgeDocument = { version: DOCUMENT_VERSION, sessions: {} }

/** UTF-8 byte length, mirroring the retired service's cap arithmetic. */
function utf8Bytes(text: string): number {
  return Buffer.byteLength(text, 'utf8')
}

/**
 * Resolve the store file: an explicit plugin setting wins, then the DSH home
 * this process belongs to (`DSH_HOME`), then the default home directory.
 */
export function resolveBadgesFile(override?: string): string {
  if (override !== undefined && override.trim() !== '') return override
  const home = process.env.DSH_HOME?.trim()
  return join(home !== undefined && home !== '' ? home : join(homedir(), '.dsh'), 'rdd-badges.json')
}

/**
 * Validate one caller payload into a detached chip array.
 * @param value - untrusted payload (the HTTP body's `badges` member).
 * @returns the accepted chips.
 * @throws when the array shape or any cap is violated.
 */
export function validateBadges(value: unknown): RddBadge[] {
  if (!Array.isArray(value)) throw new Error('badges must be an array')
  if (value.length > RDD_BADGE_LIMITS.maxBadges) {
    throw new Error(`badges accept at most ${String(RDD_BADGE_LIMITS.maxBadges)} chips, got ${String(value.length)}`)
  }
  const badges: RddBadge[] = []
  for (const candidate of value) {
    if (typeof candidate !== 'object' || candidate === null || Array.isArray(candidate)) {
      throw new Error('each badge must be an object')
    }
    const kind = (candidate as { kind?: unknown }).kind
    if (typeof kind !== 'string' || kind.trim() === '') throw new Error('badge kind must be a non-empty string')
    if (utf8Bytes(kind) > RDD_BADGE_LIMITS.maxKindBytes) throw new Error(`badge kind exceeds ${String(RDD_BADGE_LIMITS.maxKindBytes)} UTF-8 bytes`)
    const rawLabel = (candidate as { label?: unknown }).label
    if (rawLabel !== undefined && typeof rawLabel !== 'string') throw new Error('badge label must be a string when present')
    const label = typeof rawLabel === 'string' ? rawLabel.trim() : undefined
    if (label !== undefined && utf8Bytes(label) > RDD_BADGE_LIMITS.maxLabelBytes) {
      throw new Error(`badge label exceeds ${String(RDD_BADGE_LIMITS.maxLabelBytes)} UTF-8 bytes`)
    }
    badges.push(label === undefined || label === '' ? { kind: kind.trim() } : { kind: kind.trim(), label })
  }
  if (utf8Bytes(JSON.stringify(badges)) > RDD_BADGE_LIMITS.maxTotalBytes) {
    throw new Error(`badges payload exceeds ${String(RDD_BADGE_LIMITS.maxTotalBytes)} UTF-8 bytes`)
  }
  return badges
}

/** Read + shape-check one stored document; any damage degrades to "no chips". */
function parseDocument(text: string): BadgeDocument {
  try {
    const parsed: unknown = JSON.parse(text)
    if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) return EMPTY
    const sessions = (parsed as { sessions?: unknown }).sessions
    if (typeof sessions !== 'object' || sessions === null || Array.isArray(sessions)) return EMPTY
    const accepted: Record<string, readonly RddBadge[]> = {}
    for (const [sessionId, chips] of Object.entries(sessions as Record<string, unknown>)) {
      try {
        const valid = validateBadges(chips)
        if (valid.length > 0) accepted[sessionId] = valid
      } catch {
        // One damaged entry costs its own chips, never the whole store.
      }
    }
    return { version: DOCUMENT_VERSION, sessions: accepted }
  } catch {
    return EMPTY
  }
}

/** Per-session chip store backed by one atomically replaced JSON document. */
export class BadgeStore {
  private cache: { readonly mtimeMs: number; readonly document: BadgeDocument } | undefined

  /** @param file - absolute store path resolved once at plugin mount. */
  constructor(readonly file: string) {}

  /** Current chips for every session that has any. */
  list(): Record<string, readonly RddBadge[]> {
    let mtimeMs: number
    try {
      mtimeMs = statSync(this.file).mtimeMs
    } catch {
      this.cache = undefined
      return {}
    }
    if (this.cache !== undefined && this.cache.mtimeMs === mtimeMs) return this.cache.document.sessions
    let document = EMPTY
    try {
      document = parseDocument(readFileSync(this.file, 'utf8'))
    } catch {
      document = EMPTY
    }
    this.cache = { mtimeMs, document }
    return document.sessions
  }

  /**
   * Accept one whole chip array for one session (empty clears it).
   * @param sessionId - target Session id.
   * @param badges - untrusted chip payload.
   * @returns the accepted chips.
   * @throws when the payload violates the caps.
   */
  set(sessionId: string, badges: unknown): readonly RddBadge[] {
    const accepted = validateBadges(badges)
    const sessions = { ...this.list() }
    if (accepted.length === 0) delete sessions[sessionId]
    else sessions[sessionId] = accepted
    this.write({ version: DOCUMENT_VERSION, sessions })
    return accepted
  }

  /** Atomically replace the document, then serve the new state from cache. */
  private write(document: BadgeDocument): void {
    mkdirSync(dirname(this.file), { recursive: true })
    const temporary = `${this.file}.tmp`
    writeFileSync(temporary, `${JSON.stringify(document, null, 2)}\n`, 'utf8')
    renameSync(temporary, this.file)
    this.cache = undefined
  }
}

/** Read one request body as UTF-8 JSON, bounded so a stray caller cannot exhaust memory. */
export async function readJsonBody(req: IncomingMessage): Promise<unknown> {
  const chunks: Buffer[] = []
  let total = 0
  for await (const chunk of req) {
    const buffer = Buffer.isBuffer(chunk) ? chunk : Buffer.from(chunk as string)
    total += buffer.length
    if (total > 64 * 1024) throw new Error('request body too large')
    chunks.push(buffer)
  }
  const text = Buffer.concat(chunks).toString('utf8').trim()
  if (text === '') return {}
  return JSON.parse(text)
}

/**
 * Serve the badge surface: `GET /rdd-badges/list` reads every session's
 * chips, `POST /rdd-badges/set` writes one session's whole array.
 * @param req - incoming HTTP request.
 * @param res - response writer.
 * @param store - the plugin's store.
 * @param pathname - decoded request path.
 */
export async function serveBadges(
  req: IncomingMessage,
  res: ServerResponse,
  store: BadgeStore,
  pathname: string,
): Promise<void> {
  const send = (status: number, body: unknown): void => {
    res.writeHead(status, { 'content-type': 'application/json; charset=utf-8', 'cache-control': 'no-store' })
    res.end(JSON.stringify(body))
  }
  if (pathname === '/rdd-badges/list') {
    if (req.method !== 'GET' && req.method !== 'HEAD') {
      send(405, { error: 'method not allowed' })
      return
    }
    send(200, { version: DOCUMENT_VERSION, sessions: store.list() })
    return
  }
  if (pathname === '/rdd-badges/set') {
    if (req.method !== 'POST') {
      send(405, { error: 'method not allowed' })
      return
    }
    let body: unknown
    try {
      body = await readJsonBody(req)
    } catch (error) {
      send(400, { error: error instanceof Error ? error.message : String(error) })
      return
    }
    if (typeof body !== 'object' || body === null || Array.isArray(body)) {
      send(400, { error: 'body must be an object' })
      return
    }
    const sessionId = (body as { sessionId?: unknown }).sessionId
    if (typeof sessionId !== 'string' || sessionId.trim() === '') {
      send(400, { error: 'sessionId must be a non-empty string' })
      return
    }
    try {
      const accepted = store.set(sessionId.trim(), (body as { badges?: unknown }).badges)
      send(200, { sessionId: sessionId.trim(), badges: accepted })
    } catch (error) {
      send(400, { code: 'badges-invalid', error: error instanceof Error ? error.message : String(error) })
    }
    return
  }
  send(404, { error: 'unknown resource' })
}