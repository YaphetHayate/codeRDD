/**
 * rdd-goal-tree, lineage half: the requirement group each dispatched role
 * session belongs to.
 *
 * The 0.1.x build carried a `parentSessionId` on `session.create`, and its
 * sidebar nested a requirement's roles into one collapsible group. The 0.2.x
 * create request lost that field, but the host still stores
 * `header.parentSession` and the sidebar still nests by it
 * (`nestByParent` reads `parentId ?? parentSessionId`), so the plugin's
 * creation path now writes the requirement root into that header directly and
 * the nesting, chevron, indent, collapse memory and ordering-independence are
 * all the host's own (see `createLineageSession` in ./rdd-api.ts). This store
 * then serves the two effects that remain plugin-owned:
 *
 *  - the sidebar's hover card shows the requirement tag the rows share;
 *  - the requirement root the header carries is read back from this store, so
 *    the tag and the group head always name the same session.
 *
 * The store is one JSON document in the DSH home, keyed by child session id.
 * The engine's parent is recorded VERBATIM (no folding on write): the engine's
 * own requirement registry is the group authority, and folding would merge two
 * requirements whenever their dispatch chains overlap. {@link LineageStore.rootOf}
 * still walks recorded links upward, but only for read-side lookups (the
 * workspace cluster hint); it never rewrites what a new session's header gets.
 *
 * @module @coderrdd/dsh-rdd-goal-tree/lineage
 */

import { existsSync, readFileSync, renameSync, statSync, writeFileSync } from 'node:fs'
import { mkdirSync } from 'node:fs'
import { homedir } from 'node:os'
import { dirname, join } from 'node:path'

/** One recorded link: the requirement root a session belongs to. */
export interface LineageEntry {
  /** Requirement root session id (never a child once resolved). */
  readonly root: string
  /** Recording time, used only to make the document order deterministic. */
  readonly at: number
}

/** The stored document. */
interface LineageDocument {
  readonly version: 1
  readonly sessions: Record<string, LineageEntry>
}

const DOCUMENT_VERSION = 1

/** Resolve the store file: `<DSH_HOME>/rdd-lineage.json`. */
export function resolveLineageFile(override?: string): string {
  if (override !== undefined && override.trim() !== '') return override
  const home = process.env.DSH_HOME?.trim()
  return join(home !== undefined && home !== '' ? home : join(homedir(), '.dsh'), 'rdd-lineage.json')
}

/** Read + shape-check one stored document; damage degrades to "no groups". */
function parseDocument(text: string): LineageDocument {
  try {
    const parsed: unknown = JSON.parse(text)
    if (typeof parsed !== 'object' || parsed === null || Array.isArray(parsed)) return { version: DOCUMENT_VERSION, sessions: {} }
    const sessions = (parsed as { sessions?: unknown }).sessions
    if (typeof sessions !== 'object' || sessions === null || Array.isArray(sessions)) return { version: DOCUMENT_VERSION, sessions: {} }
    const accepted: Record<string, LineageEntry> = {}
    for (const [sessionId, value] of Object.entries(sessions as Record<string, unknown>)) {
      if (typeof value !== 'object' || value === null || Array.isArray(value)) continue
      const root = (value as { root?: unknown }).root
      const at = (value as { at?: unknown }).at
      if (typeof root !== 'string' || root === '') continue
      accepted[sessionId] = { root, at: typeof at === 'number' ? at : 0 }
    }
    return { version: DOCUMENT_VERSION, sessions: accepted }
  } catch {
    return { version: DOCUMENT_VERSION, sessions: {} }
  }
}

/** Requirement-group store backed by one atomically replaced JSON document. */
export class LineageStore {
  private cache: { readonly mtimeMs: number; readonly document: LineageDocument } | undefined

  /** @param file - absolute store path resolved once at plugin mount. */
  constructor(readonly file: string) {}

  /** Every recorded session's requirement root. */
  list(): Record<string, LineageEntry> {
    let mtimeMs: number
    try {
      mtimeMs = statSync(this.file).mtimeMs
    } catch {
      this.cache = undefined
      return {}
    }
    if (this.cache !== undefined && this.cache.mtimeMs === mtimeMs) return this.cache.document.sessions
    let document: LineageDocument = { version: DOCUMENT_VERSION, sessions: {} }
    try {
      document = parseDocument(readFileSync(this.file, 'utf8'))
    } catch {
      document = { version: DOCUMENT_VERSION, sessions: {} }
    }
    this.cache = { mtimeMs, document }
    return document.sessions
  }

  /**
   * Resolve one session's requirement root: its own record, then that root's
   * own record, until a session with no parent (cycle-guarded).
   */
  rootOf(sessionId: string): string | undefined {
    const sessions = this.list()
    let current = sessionId
    for (let step = 0; step < 16; step += 1) {
      const entry = sessions[current]
      if (entry === undefined) return current === sessionId ? undefined : current
      current = entry.root
    }
    return current
  }

  /**
   * Record one link. The caller passes the engine's resolved requirement parent
   * and it is stored VERBATIM: the engine's own requirement registry
   * (`.rdd/lineage.json`) is the group authority, so folding a parent that is
   * itself a recorded child would merge two requirements whose dispatch chains
   * merely overlap — an archive's root session is routinely created from the
   * previous requirement's session, before this archive has a recorded root of
   * its own (2026-11-27 ruling; see the archive's decision ledger).
   * @param sessionId - the dispatched role session.
   * @param root - resolution supplied by the engine; stored as given.
   * @returns the stored requirement root (the supplied value).
   */
  record(sessionId: string, root: string): string {
    const sessions = this.list()
    const next: LineageDocument = {
      version: DOCUMENT_VERSION,
      sessions: { ...sessions, [sessionId]: { root, at: Date.now() } },
    }
    mkdirSync(dirname(this.file), { recursive: true })
    const temporary = `${this.file}.tmp`
    writeFileSync(temporary, `${JSON.stringify(next, null, 2)}\n`, 'utf8')
    renameSync(temporary, this.file)
    this.cache = undefined
    return root
  }
}