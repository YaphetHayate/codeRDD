// Runtime data-root state — one holder per server instance (CTO decision 7).
//
// The dashboard used to freeze the resolved context in a startServer closure;
// the project switcher turns that into a swappable "current root". A factory
// (not a module singleton) keeps the two same-process test servers isolated,
// and switching is a plain reference swap: a request reads getCurrent() once,
// so every domain in that request reads the same root — no mixed state, and
// requests already in flight finish on the root they captured.
//
// The optional second argument injects the user-level managed-project store
// (project-home): the holder is the single place a root CHANGE happens, so it
// is also the single place that records it (startup root + every accepted
// switch). Without a store the holder behaves exactly as before — no
// persistence, no user-level files.
import { validateProjectRoot } from './paths.mjs'

/**
 * Create an isolated current-root holder.
 * @param {{projectRoot: string, rddRoot: string, source?: string}} initialContext
 * @param {{store?: object}} [options]
 * @returns {{
 *   getCurrent: () => {projectRoot: string, rddRoot: string, source: string},
 *   switchTo: (candidate: string) => object,
 *   listProjects: () => {projects: object[], error: string|null, path: string|null}
 * }}
 */
export function createDataRootHolder(initialContext, options = {}) {
  const store = options.store ?? null
  let current = { source: 'startup', ...initialContext }

  // Startup root is a project the operator opened: record it before serving.
  // touch() never throws (fail-soft: a broken user root must not stop the board).
  if (store !== null) store.touch(current.projectRoot)

  return {
    getCurrent: () => current,
    switchTo(candidate) {
      const verdict = validateProjectRoot(candidate)
      if (verdict.ok !== true) return verdict
      const previousRoot = current.projectRoot
      current = { projectRoot: verdict.projectRoot, rddRoot: verdict.rddRoot, source: 'runtime-switch' }
      // Record AFTER the reference swap: a failed list write never rolls the
      // switch back and never changes the returned shape (CTO decision 19).
      if (store !== null) store.touch(verdict.projectRoot)
      return { ok: true, projectRoot: verdict.projectRoot, previousRoot }
    },
    listProjects() {
      if (store === null) return { projects: [], error: null, path: null }
      return store.list()
    },
  }
}