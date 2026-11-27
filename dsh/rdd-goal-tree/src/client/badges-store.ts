/**
 * Browser-side store for the two RDD sidebar facts: role chips and requirement
 * lineage.
 *
 * The host half owns both documents (`GET /rdd-badges/list`,
 * `GET /rdd-lineage/list`); this module keeps the latest snapshot and notifies
 * mounted rows. Polling replaces a subscription because the writer is the RDD
 * engine's HTTP caller, not this page: one small poll per visible 15 s keeps a
 * dispatch visible without a stream carrier, and the visibility listener
 * refreshes immediately when the tab returns instead of waiting out the
 * interval.
 *
 * A failed read keeps the last good values — the sidebar degrades to slightly
 * stale chips, never to a broken row.
 *
 * @module @coderrdd/dsh-rdd-goal-tree/client/badges-store
 */

/** One structured identity chip served by the host store. */
export interface RddBadge {
  /** Structural fact this chip names, conventionally `namespace:fact`. */
  readonly kind: string
  /** Short display value (`n20`, `T3`, `QA`). */
  readonly label?: string
}

/** One recorded requirement link served by the host lineage store. */
export interface LineageEntry {
  /** Requirement root session id. */
  readonly root: string
  /** Recording time (ordering fact only). */
  readonly at: number
}

/** Everything the sidebar rows read in one published snapshot. */
export interface RddSidebarSnapshot {
  /** Chips by Session id; an absent key means the session rides no chip. */
  readonly badges: Readonly<Record<string, readonly RddBadge[]>>
  /** Requirement root by Session id. */
  readonly lineage: Readonly<Record<string, LineageEntry>>
}

const POLL_MS = 15_000

let snapshot: RddSidebarSnapshot = { badges: {}, lineage: {} }
const listeners = new Set<() => void>()
let timer: number | undefined
let inFlight = false

/** Publish one fresh snapshot to every mounted row. */
function publish(next: RddSidebarSnapshot): void {
  snapshot = next
  for (const listener of listeners) listener()
}

/** Read one JSON endpoint, answering undefined on any failure. */
async function readJson<T>(url: string): Promise<T | undefined> {
  try {
    const response = await fetch(url, { headers: { accept: 'application/json' } })
    if (!response.ok) return undefined
    return await response.json() as T
  } catch {
    return undefined
  }
}

/** Read the host stores once; a failure keeps the previous snapshot. */
async function refresh(): Promise<void> {
  if (inFlight || document.hidden) return
  inFlight = true
  try {
    const [badges, lineage] = await Promise.all([
      readJson<{ sessions?: Readonly<Record<string, readonly RddBadge[]>> }>('/rdd-badges/list'),
      readJson<{ sessions?: Readonly<Record<string, LineageEntry>> }>('/rdd-lineage/list'),
    ])
    publish({
      badges: badges?.sessions ?? snapshot.badges,
      lineage: lineage?.sessions ?? snapshot.lineage,
    })
  } finally {
    inFlight = false
  }
}

/** Refresh as soon as the tab becomes visible again. */
function onVisible(): void {
  if (!document.hidden) void refresh()
}

/**
 * Subscribe one row to the sidebar snapshot.
 * @param listener - called after every published snapshot.
 * @returns the unsubscribe function; the last unmount stops polling.
 */
export function subscribeSidebar(listener: () => void): () => void {
  listeners.add(listener)
  if (timer === undefined) {
    void refresh()
    timer = window.setInterval(() => { void refresh() }, POLL_MS)
    document.addEventListener('visibilitychange', onVisible)
  }
  return () => {
    listeners.delete(listener)
    if (listeners.size > 0 || timer === undefined) return
    window.clearInterval(timer)
    timer = undefined
    document.removeEventListener('visibilitychange', onVisible)
  }
}

/** Current snapshot (stable between publishes, as `useSyncExternalStore` requires). */
export function getSidebarSnapshot(): RddSidebarSnapshot {
  return snapshot
}

/** Resolve one session's requirement root, following recorded links upward. */
export function requirementRootOf(record: Readonly<Record<string, LineageEntry>>, sessionId: string): string | undefined {
  let current = sessionId
  for (let step = 0; step < 16; step += 1) {
    const entry = record[current]
    if (entry === undefined) return current === sessionId ? undefined : current
    current = entry.root
  }
  return current
}