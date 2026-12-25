import { useLayoutEffect, useRef, useSyncExternalStore } from 'react'
import type { PropsRuntime } from '@deepseek-ai/dsh-client-ui-slots'
import type {} from '@deepseek-ai/dsh-client-ui-sidebar/client'
import { getSidebarSnapshot, subscribeSidebar, type RddSidebarSnapshot } from './badges-store.js'
import { rowFacts } from './session-badges.js'

export type GroupProps = PropsRuntime<'sidebar.footer.action'>
type SessionId = PropsRuntime<'sidebar.session.row.leading'>['sessionId']
type Session = {
  id: SessionId; displayTitle: string; title?: string; cwd?: string
  blank: boolean; origin?: string; retainedBy: { mainView?: number }
  parentId?: string; parentSessionId?: string
  projectionValues?: Record<string, unknown>
}
type Catalog = { ids: readonly string[]; byId: Record<string, Session> }
type Workspaces = { items: readonly { sessionIds: readonly string[] }[]; archivedSessionIds: readonly string[] }
type Model = { list: Catalog; workspaces: Workspaces; state: RddSidebarSnapshot; openSession: (id: SessionId) => void }
const PREF = 'coderrdd.session-groups.v1'
const ROW = '[role="treeitem"][data-row-key^="session:"]'

function readPrefs(): Record<string, boolean> {
  try {
    const saved = JSON.parse(localStorage.getItem(PREF) ?? '{}')
    if (saved && typeof saved === 'object' && !Array.isArray(saved)) return saved
  } catch { /* In-memory preferences still work. */ }
  return {}
}

// The desktop host has no row-order slot. Limit presentation changes to
// recognized HoverCard wrappers. Never move, clone or unmount a host row.
function parentsOf({ list, workspaces, state }: Model) {
  const owners = new Map<string, number>()
  workspaces.items.forEach((ws, index) => ws.sessionIds.forEach(id => owners.set(id, index)))
  const archived = new Set(workspaces.archivedSessionIds)
  const visible = new Set(list.ids.filter(id => {
    const s = list.byId[id]
    return s && !s.blank && s.origin !== 'subagent' && s.origin !== 'side' && !archived.has(id)
  }))
  const parents = new Map<string, string>()
  for (const id of visible) {
    const s = list.byId[id]
    const parent = s.parentId ?? s.parentSessionId ?? state.lineage[id]?.root
    if (!parent || id === parent || !visible.has(parent) || owners.get(parent) !== owners.get(id)) continue
    if (!owners.has(id) && (!s.cwd || s.cwd !== list.byId[parent].cwd)) continue
    parents.set(id, parent)
  }
  // Break corrupt cycles deterministically so folding never hides the entire group.
  const checked = new Set<string>()
  for (const id of parents.keys()) {
    const path = new Set<string>()
    let key: string | undefined = id
    while (key && !checked.has(key)) {
      if (path.has(key)) { parents.delete(key); break }
      path.add(key)
      key = parents.get(key)
    }
    for (const seen of path) checked.add(seen)
  }
  return parents
}

// Only synthesize a navigation target when pagination has omitted the
// parent. The host owns the real row as soon as "Show more" brings it in.
function pageHead(s: Session, model: Model) {
  const row = document.createElement('div')
  row.className = 'rdgt-pageHead'
  row.dataset.rdgtHead = s.id
  row.setAttribute('role', 'treeitem')
  row.setAttribute('aria-selected', String((s.retainedBy.mainView ?? 0) > 0))
  row.tabIndex = 0
  const badge = document.createElement('span')
  const preset = s.projectionValues?.agentPreset
  const { role } = rowFacts(model.state, s.id, typeof preset === 'string' ? preset : undefined)
  if (role) { badge.textContent = role.text.slice(0, 3); badge.style.background = role.color }
  const title = document.createElement('span')
  title.textContent = row.title = s.title?.trim() || s.displayTitle || s.id
  row.append(badge, title)
  row.onclick = () => model.openSession(s.id)
  row.onkeydown = e => {
    if (e.target === row && (e.key === 'Enter' || e.key === ' ')) { e.preventDefault(); row.click() }
  }
  return row
}

function mountGroups(scope: HTMLElement, getModel: () => Model) {
  const prefs = readPrefs()
  const undo: (() => void)[] = []
  const clear = () => { for (const dispose of undo.splice(0)) dispose() }
  const observer = new MutationObserver(records => {
    if (records.some(record => [...Array.from(record.addedNodes), ...Array.from(record.removedNodes)]
      .some(n => n instanceof Element && (n.matches(ROW) || n.querySelector(ROW))))) refresh()
  })

  function project(container: HTMLElement, rows: Map<string, HTMLElement>, parents: Map<string, string>, model: Model) {
    const more = container.querySelector(':scope > [data-row-key^="overflow:"]')
    const children = new Map<string, Set<string>>()
    const roots = new Set<string>()
    // Use first occurrence in host order as the position of the whole block.
    // This preserves recent activity, pinned blocks and manual ordering.
    for (const id of rows.keys()) {
      let current = id
      while (true) {
        const parent = parents.get(current)
        if (!parent || (!rows.has(parent) && !more)) break
        if (!children.has(parent)) children.set(parent, new Set())
        children.get(parent)!.add(current)
        current = parent
      }
      roots.add(current)
    }
    if (!children.size) return
    container.classList.add('rdgt-inline')
    undo.push(() => container.classList.remove('rdgt-inline'))
    let order = 0
    function visit(id: string, depth: number, hidden: boolean): number {
      const session = model.list.byId[id]
      const native = rows.get(id)
      const row = native ?? pageHead(session, model)
      const wrap = native?.parentElement ?? row
      if (!native) { container.append(row); undo.push(() => row.remove()) }
      wrap.style.setProperty('--rdgt-order', String(++order))
      wrap.classList.add('rdgt-inlineRow')
      wrap.classList.toggle('rdgt-folded', hidden)
      undo.push(() => {
        wrap.style.removeProperty('--rdgt-order')
        wrap.classList.remove('rdgt-inlineRow', 'rdgt-folded')
      })
      const kids = children.get(id)
      if (!depth && !kids) return 1
      row.style.setProperty('--rdgt-depth', String(depth))
      const gutter = document.createElement('span')
      gutter.className = 'rdgt-gutter'
      row.insertBefore(gutter, row.children[1] ?? null)
      undo.push(() => {
        gutter.remove()
        row.style.removeProperty('--rdgt-depth')
      })
      if (!kids) return 1
      const key = 'group/' + id
      let expanded = prefs[key] !== false
      let count = 0
      for (const child of kids) count += visit(child, depth + 1, hidden || !expanded)
      const button = document.createElement('button')
      button.type = 'button'
      button.dataset.rdgtToggle = id
      button.setAttribute('aria-expanded', String(expanded))
      button.setAttribute('aria-label', (session.title || session.displayTitle || id) + ' (' + count + ')')
      button.onclick = e => {
        e.stopPropagation()
        expanded = !expanded
        prefs[key] = expanded
        try { localStorage.setItem(PREF, JSON.stringify(prefs)) } catch { /* Storage unavailable. */ }
        refresh()
        focusToggle(id)
      }
      button.ondblclick = e => e.stopPropagation()
      gutter.append(button)
      return 1 + count
    }
    for (const root of roots) visit(root, 0, false)
  }

  function focusToggle(id: string) {
    scope.querySelector<HTMLElement>('[data-rdgt-toggle="' + window.CSS.escape(id) + '"]')?.focus({ preventScroll: true })
  }
  function refresh() {
    const focused = document.activeElement instanceof HTMLElement ? document.activeElement.dataset.rdgtToggle : undefined
    observer.disconnect()
    clear()
    try {
      const model = getModel()
      const parents = parentsOf(model)
      if (!parents.size) return
      const blocks = new Map<HTMLElement, Map<string, HTMLElement>>()
      for (const row of Array.from(scope.querySelectorAll<HTMLElement>('[data-sidebar-list-area] [role="tree"] ' + ROW))) {
        const wrap = row.parentElement
        const container = wrap?.parentElement
        if (!container || wrap?.tagName !== 'SPAN' || wrap.firstElementChild !== row) continue
        if (!blocks.has(container)) blocks.set(container, new Map())
        blocks.get(container)!.set(row.dataset.rowKey!.slice('session:'.length), row)
      }
      for (const [container, rows] of blocks) {
        if (Array.from(rows.values()).some(row => row.style.getPropertyValue('--dsh-workspace-indent') ||
          row.querySelector(':scope > span:nth-child(2) > button[aria-expanded]'))) continue
        project(container, rows, parents, model)
      }
      if (focused) focusToggle(focused)
    } catch (err) {
      clear()
      console.warn('codeRDD session groups unavailable', err)
    } finally {
      observer.observe(scope, { childList: true, subtree: true })
    }
  }
  return { refresh, dispose() { observer.disconnect(); clear() } }
}

export function SessionGroups({ useSessions, useWorkspaces, openSession }: GroupProps & Pick<Model, 'openSession'>) {
  const state = useSyncExternalStore(subscribeSidebar, getSidebarSnapshot)
  const list = useSessions(s => s)
  const workspaces = useWorkspaces(s => s)
  const anchor = useRef<HTMLSpanElement>(null)
  const adapter = useRef<ReturnType<typeof mountGroups> | null>(null)
  const model = useRef({ list, workspaces, state, openSession })
  useLayoutEffect(() => {
    const scope = anchor.current?.closest<HTMLElement>('[data-slot="sidebar"]')
    if (!scope) return
    adapter.current = mountGroups(scope, () => model.current)
    return () => { adapter.current?.dispose(); adapter.current = null }
  }, [])
  useLayoutEffect(() => {
    model.current = { list, workspaces, state, openSession }
    adapter.current?.refresh()
  }, [list, workspaces, state, openSession])
  return <span hidden ref={anchor} />
}

export const GROUPS_CSS = `
.rdgt-inline {display:flex;flex-direction:column}
.rdgt-inline > * {flex-shrink:0}
.rdgt-inline > .rdgt-inlineRow {order:var(--rdgt-order);min-width:0;margin-block-start:2px}
.rdgt-inline > [data-row-key^="overflow:"] {order:2147483647}
.rdgt-inline > .rdgt-folded {display:none!important}
.rdgt-inline [role="treeitem"]:has(> .rdgt-gutter) {
  padding-inline-start:calc(var(--dsh-sidebar-row-padding,12px) - var(--dsh-sidebar-paint-inset,0px) + var(--dsh-workspace-indent,0px) + var(--rdgt-depth) * 14px)
}
.rdgt-gutter,.rdgt-gutter button {
  display:inline-flex;flex:none;align-items:center;justify-content:center;width:14px;height:16px;
  color:var(--dsw-alias-label-caption,currentColor)
}
.rdgt-gutter button {cursor:pointer;border:none;padding:0;background:transparent;border-radius:var(--dsw-radius-xs,4px)}
.rdgt-gutter button::before {content:"";border-block:4px solid transparent;border-inline-start:5px solid currentColor}
.rdgt-gutter button[aria-expanded=true]::before {transform:rotate(90deg)}
.rdgt-gutter button:hover,.rdgt-pageHead:hover,.rdgt-pageHead[aria-selected=true] {background-color:var(--dsw-alias-interactive-bg-hover,#8882)}
.rdgt-pageHead {display:flex;align-items:center;box-sizing:border-box;height:32px;cursor:pointer;
  color:var(--dsw-alias-label-primary,inherit);font-size:var(--dsw-font-size-sm,13px);border-radius:var(--dsw-radius-md,6px);
  border-inline:var(--dsh-sidebar-paint-inset,0px) solid transparent;background-clip:padding-box}
.rdgt-pageHead>span:first-child {display:inline-grid;place-items:center;flex:none;width:16px;height:16px;border-radius:4px;color:white;font:bold 8px sans-serif}
.rdgt-pageHead>span:last-child {overflow:hidden;white-space:nowrap;text-overflow:ellipsis;margin-inline:var(--dsh-sidebar-label-gap,6px) 12px}
`
