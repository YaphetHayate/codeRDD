import { useMemo, useState, useSyncExternalStore } from 'react'
import type { PropsLocale, PropsRuntime } from '@deepseek-ai/dsh-client-ui-slots'
import type {} from '@deepseek-ai/dsh-client-ui-sidebar/client'
import { getSidebarSnapshot, subscribeSidebar, type RddSidebarSnapshot } from './badges-store.js'
import { rowFacts } from './session-badges.js'

export type GroupProps = PropsRuntime<'sidebar.footer.action'> & PropsLocale<'rddGoalTree'>
type SessionId = PropsRuntime<'sidebar.session.row.leading'>['sessionId']
type Session = {
  id: SessionId; displayTitle: string; title?: string; cwd?: string; updatedAt: number
  blank: boolean; origin?: string; retainedBy: { mainView?: number }
  projectionValues?: Record<string, unknown>
}
type Workspace = { title: string; path: string; sessionIds: readonly SessionId[] }
type Member = ReturnType<typeof member>
type Group = { head: Member; workspace: string; children: Member[]; recent: number; pinned: boolean }

function member(row: Session, state: RddSidebarSnapshot) {
  const preset = row.projectionValues?.agentPreset
  const { role, node } = rowFacts(state, row.id, typeof preset === 'string' ? preset : undefined)
  const title = row.title?.trim() || row.displayTitle || row.id
  return { id: row.id, title, role, node, current: (row.retainedBy.mainView ?? 0) > 0,
    updated: row.updatedAt, search: [title, role?.text, node?.text, row.id].join(' ').toLowerCase() }
}

// A PM can also be a worker in another requirement. Read direct links
// without chasing ancestors, so overlapping requirements stay separate.
function groupsOf(list: { ids: readonly SessionId[]; byId: Record<string, Session> },
  workspaces: { items: readonly Workspace[]; archivedSessionIds: readonly SessionId[]; pinnedSessionIds: readonly SessionId[] },
  state: RddSidebarSnapshot): Group[] {
  const owners = new Map<string, Workspace>()
  for (const ws of workspaces.items) for (const id of ws.sessionIds) owners.set(id, ws)
  const archived = new Set(workspaces.archivedSessionIds)
  const pinned = new Set(workspaces.pinnedSessionIds)
  const visible = new Map<string, Session>()
  for (const id of list.ids) {
    const row = list.byId[id]
    if (row && !row.blank && row.origin !== 'subagent' && row.origin !== 'side' && !archived.has(id)) visible.set(id, row)
  }
  const groups = new Map<string, Group>()
  for (const [id, child] of visible) {
    const parent = visible.get(state.lineage[id]?.root)
    if (!parent || parent === child) continue
    const ws = owners.get(id)
    if (owners.get(parent.id) !== ws || (!ws && (!child.cwd || child.cwd !== parent.cwd))) continue
    const group: Group = groups.get(parent.id) ?? {
      head: member(parent, state), children: [], recent: parent.updatedAt, pinned: pinned.has(parent.id),
      workspace: ws?.title?.trim() || ws?.path || child.cwd || '',
    }
    group.children.push(member(child, state))
    group.recent = Math.max(group.recent, child.updatedAt)
    groups.set(parent.id, group)
  }
  for (const group of groups.values()) group.children.sort((a, b) => b.updated - a.updated)
  return [...groups.values()].sort((a, b) => Number(b.pinned) - Number(a.pinned) || b.recent - a.recent)
}

const PREF = 'coderrdd.session-groups.v1'
function readPrefs(): Record<string, boolean> {
  try {
    const saved = JSON.parse(localStorage.getItem(PREF) ?? '{}')
    if (saved && typeof saved === 'object' && !Array.isArray(saved)) return saved
  } catch { /* A disabled store still allows in-memory toggles. */ }
  return {}
}

/** The host paginates before running row slots. Read the full catalog here
 * so the PM and its siblings remain reachable across page boundaries. */
export function SessionGroups({ useSessions, useWorkspaces, t, openSession }: GroupProps & { openSession: (id: SessionId) => void }) {
  const state = useSyncExternalStore(subscribeSidebar, getSidebarSnapshot)
  const list = useSessions(s => s)
  const workspaces = useWorkspaces(s => s)
  const groups = useMemo(() => groupsOf(list, workspaces, state), [list, workspaces, state])
  const [prefs, setPrefs] = useState(readPrefs)
  const [query, setQuery] = useState('')
  const search = query.trim().toLowerCase()
  const [folds, setFolds] = useState<Record<string, boolean>>({})
  function remember(key: string, value: boolean) {
    const next = { ...prefs, [key]: value }
    setPrefs(next)
    try { localStorage.setItem(PREF, JSON.stringify(next)) } catch { /* Keep the in-memory state. */ }
  }
  function link(item: Member) {
    return <button type="button" className="rdgt-groupLink" title={item.title} aria-current={item.current ? 'page' : undefined}
      onClick={() => openSession(item.id)}>
      {item.role && <b style={{ background: item.role.color }}>{item.role.text}</b>}
      <span>{item.title}</span>{item.node && <small>{item.node.text}</small>}
    </button>
  }
  if (!groups.length) return null
  const open = prefs.open === true
  const matches = open ? groups.filter(g => !search || g.head.search.includes(search) || g.workspace.toLowerCase().includes(search)
    || g.children.some(item => item.search.includes(search))) : []
  return <section className="rdgt-groups" aria-label={t('groups.title')}>
    <button type="button" className="rdgt-groupToggle" aria-expanded={open} onClick={() => remember('open', !open)}>
      <span aria-hidden="true">{open ? '▾' : '▸'}</span>{t('groups.title')}<small>{groups.length}</small>
    </button>
    {open && <>
      <input type="search" placeholder={t('groups.search')} aria-label={t('groups.search')} value={query}
        onChange={e => { setQuery(e.target.value); setFolds({}) }} />
      <div className="rdgt-groupList">
        {!matches.length && <small>{t('groups.empty')}</small>}
        {matches.map(({ head, children, workspace }, index) => {
          const key = 'group/' + head.id
          const expanded = search ? folds[key] ?? true : prefs[key] ?? (index === 0 || children.some(c => c.current))
          return <div key={key} className="rdgt-group">
            <small title={workspace}>{workspace}</small>
            <div className="rdgt-groupHead">
              <button type="button" aria-label={head.title + ' (' + children.length + ')'} aria-expanded={expanded}
                onClick={() => search ? setFolds({ ...folds, [key]: !expanded }) : remember(key, !expanded)}>
                {expanded ? '▾' : '▸'} {children.length}
              </button>
              {link(head)}
            </div>
            {expanded && <div className="rdgt-groupChildren">{children.map(child => <div key={child.id}>{link(child)}</div>)}</div>}
          </div>
        })}
      </div>
    </>}
  </section>
}

export const GROUPS_CSS = `
[data-slot="sidebar.footer.action"]:has(.rdgt-groups){display:block!important;width:100%;min-width:0}
.rdgt-groups{flex:1;min-width:0;width:100%;box-sizing:border-box;padding:2px 8px;font-size:13px;color:var(--dsw-alias-label-primary,inherit)}
.rdgt-groups button,.rdgt-groups input{background:transparent;color:inherit;font:inherit;border:0;border-radius:6px;padding:4px 6px;box-sizing:border-box}
.rdgt-groups button{cursor:pointer;flex:none;min-height:28px}
.rdgt-groups button:is(:hover,[aria-current]){background:var(--dsw-alias-interactive-bg-hover,#8882)}
.rdgt-groups :focus-visible{outline:2px solid var(--dsw-alias-state-business-primary,#4c8dff);outline-offset:-2px}
.rdgt-groups input{width:100%;border:1px solid var(--dsw-alias-border-l2,#8885);font-size:12px;margin:3px 0}
.rdgt-groups small{font-size:11px;color:var(--dsw-alias-label-secondary,inherit)}
.rdgt-groupToggle,.rdgt-groupHead,.rdgt-groups .rdgt-groupLink{display:flex;align-items:center;gap:5px;width:100%;text-align:start}
.rdgt-groupToggle small{margin-inline-start:auto}
.rdgt-groupList{max-height:35vh;overflow:auto;overscroll-behavior:contain}
.rdgt-group{padding:4px 0}
.rdgt-group>small,.rdgt-groupLink span{display:block;white-space:nowrap;overflow:hidden;text-overflow:ellipsis}
.rdgt-group>small{padding:0 6px;direction:rtl;text-align:left;unicode-bidi:plaintext}
.rdgt-groups .rdgt-groupLink{flex:1;min-width:0}
.rdgt-groupLink b{color:white;font-size:10px;padding:1px 4px;border-radius:4px}
.rdgt-groupLink small{margin-inline-start:auto}
.rdgt-groupChildren{margin-inline-start:13px;border-inline-start:1px solid var(--dsw-alias-border-l2,#8885);padding-inline-start:9px}
`
