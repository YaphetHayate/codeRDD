/**
 * Sidebar role badges: the Session-row seats that show which RDD role a
 * conversation is and which goal node it works on.
 *
 * Two seats, two densities. `sidebar.session.row.leading` is the 16px cell
 * before the title: it carries the ROLE as a solid colour chip (white text on
 * the role's own colour), because the role is the fact a reader scans for.
 * `sidebar.session.row.trailing` carries the goal node (`n12`) as a quiet
 * muted chip, so the pair reads at a glance instead of competing inside one
 * cell. `sidebar.session.row.hover` repeats everything in full text.
 *
 * Grouping no longer needs a colour of its own: requirement membership shows
 * as indentation and a fold control on the row, so the leading chip keeps the
 * role's colour undiluted.
 *
 * The role falls back to the row's `agentPreset` projection: an engine
 * dispatch always binds the role preset even when its badge write failed,
 * which is the guarantee the retired renderer-derived pill provided. Only an
 * RDD role preset is a role: a host preset (the deployment's `standard`,
 * `minimal`, …) contributes no chip, so an automation-created Session shows
 * the row's schedule clock alone instead of a truncated preset name.
 *
 * @module @coderrdd/dsh-rdd-goal-tree/client/session-badges
 */

import { useSyncExternalStore } from 'react'
import type { PropsRuntime } from '@deepseek-ai/dsh-client-ui-slots'
// Type-only: pulls the ui-workspace SlotMap merge (the row seats) and the
// ui-session standard-kit merge (`useSessions` over SessionListState).
import type {} from '@deepseek-ai/dsh-client-ui-workspace/client'
import type {} from '@deepseek-ai/dsh-client-ui-session/client'
import { getSidebarSnapshot, subscribeSidebar, type RddBadge } from './badges-store.js'

/** Short label per RDD agent preset. */
const ROLE_LABELS: Readonly<Record<string, string>> = {
  'rdd-planner': 'PLN',
  'rdd-pm': 'PM',
  'rdd-cto': 'CTO',
  'rdd-ux': 'UX',
  'rdd-dev': 'DEV',
  'rdd-qa': 'QA',
  'rdd-pse': 'PSE',
  'rdd-eval': 'EVAL',
}

/** Saturated role colours: white text stays legible at 9px on every one. */
const ROLE_COLORS: Readonly<Record<string, string>> = {
  planner: '#6d28d9',
  pm: '#0369a1',
  cto: '#b45309',
  ux: '#be185d',
  dev: '#047857',
  qa: '#b91c1c',
  pse: '#4338ca',
  eval: '#0f766e',
}

/** Preset id → role family (`rdd-qa` → `qa`). */
function familyOfPreset(preset: string): string {
  return preset.replace(/^rdd-/, '')
}

/**
 * Stable colour for any role name: a known family keeps its brand colour, and
 * a name this palette has never seen (older rosters carry roles such as `sta`)
 * gets its own hue so every role stays distinguishable.
 */
function colorForRole(name: string): string {
  const known = ROLE_COLORS[name]
  if (known !== undefined) return known
  let hash = 0
  for (const char of name) hash = (hash * 31 + char.charCodeAt(0)) % 360
  return `hsl(${String(hash)} 58% 36%)`
}

/** Split a chip kind into its `rdd:` family (the part after the colon). */
function familyOf(kind: string): string {
  const colon = kind.indexOf(':')
  return colon === -1 ? kind : kind.slice(colon + 1)
}

const NO_CHIPS: readonly RddBadge[] = []
const NODE_COLOR = '#475569'

/** Short requirement tag shown in the hover card. */
function shortRoot(root: string): string {
  const tail = root.startsWith('session-') ? root.slice('session-'.length) : root
  return tail.slice(0, 6)
}

/** One compact label for a chip: its own label, else a family short form. */
function chipText(badge: RddBadge): string {
  const family = familyOf(badge.kind)
  if (badge.label !== undefined && badge.label !== '') {
    return family === 'node' || family === 'task' ? `${family} ${badge.label}` : badge.label
  }
  return family
}

/** Resolve the row's role from its chips, then from the bound preset. */
function roleOf(chips: readonly RddBadge[], preset: string | undefined): { text: string; color: string } | undefined {
  const explicit = chips.find(badge => familyOf(badge.kind) === 'role' && badge.label !== undefined && badge.label !== '')
  if (explicit?.label !== undefined) {
    return { text: explicit.label, color: colorForRole(explicit.label) }
  }
  const familyChip = chips.find(badge => ROLE_COLORS[familyOf(badge.kind)] !== undefined || /^(sta|dev|qa|pm|cto|ux|pse|eval|planner)$/.test(familyOf(badge.kind)))
  if (familyChip !== undefined) {
    const family = familyOf(familyChip.kind)
    return { text: familyChip.label !== undefined && familyChip.label !== '' ? familyChip.label : (ROLE_LABELS[`rdd-${family}`] ?? family.toUpperCase()), color: colorForRole(family) }
  }
  if (preset === undefined) return undefined
  // Only an RDD role preset names a role. A host preset (`standard`, `minimal`,
  // `ptc`, `cordis`) is not an RDD role: deriving a chip from its family name is
  // how a `standard` Session — the preset every automation-created Session runs
  // — showed a meaningless three-letter `STA` beside the row's schedule clock.
  const label = ROLE_LABELS[preset]
  if (label === undefined) return undefined
  return { text: label, color: colorForRole(familyOfPreset(preset)) }
}

/** Resolve the row's goal node (preferred) or task chip. */
function nodeOf(chips: readonly RddBadge[]): { text: string; color: string } | undefined {
  const node = chips.find(badge => familyOf(badge.kind) === 'node' && badge.label !== undefined && badge.label !== '')
  if (node?.label !== undefined) return { text: node.label, color: NODE_COLOR }
  const task = chips.find(badge => familyOf(badge.kind) === 'task' && badge.label !== undefined && badge.label !== '')
  if (task?.label !== undefined) return { text: task.label, color: '#0e7490' }
  return undefined
}

/** Selector share: the row's chips, preset, and requirement root. */
export function rowFacts(
  state: ReturnType<typeof getSidebarSnapshot>,
  sessionId: string,
  preset: string | undefined,
): { chips: readonly RddBadge[]; role: { text: string; color: string } | undefined; node: { text: string; color: string } | undefined } {
  const chips = state.badges[sessionId] ?? NO_CHIPS
  return { chips, role: roleOf(chips, preset), node: nodeOf(chips) }
}

/** Read one row's bound preset through the list selector hook. */
function usePreset(useSessions: PropsRuntime<'sidebar.session.row.leading'>['useSessions'], sessionId: string): string | undefined {
  return useSessions((list) => {
    const values = list.byId[sessionId]?.projectionValues as { readonly agentPreset?: unknown } | undefined
    return typeof values?.agentPreset === 'string' ? values.agentPreset : undefined
  })
}

/** Solid colour chip body shared by both seats. */
function chipStyle(color: string, solid: boolean): Record<string, string | number> {
  return {
    display: 'inline-flex',
    alignItems: 'center',
    justifyContent: 'center',
    borderRadius: 4,
    fontWeight: 700,
    lineHeight: 1,
    whiteSpace: 'nowrap',
    pointerEvents: 'none',
    userSelect: 'none',
    ...solid
      ? { background: color, color: '#ffffff' }
      : { background: `${color}1f`, color },
  }
}

/** Role chip in the row's leading cell; falls back to the node when no role exists. */
export function SessionBadgeMark({ sessionId, useSessions }: PropsRuntime<'sidebar.session.row.leading'>) {
  const state = useSyncExternalStore(subscribeSidebar, getSidebarSnapshot)
  const preset = usePreset(useSessions, sessionId)
  const { chips, role, node } = rowFacts(state, sessionId, preset)
  const primary = role ?? node
  if (primary === undefined) return null
  const text = primary.text.length > 3 ? primary.text.slice(0, 3) : primary.text
  const size = text.length > 2 ? 7 : 8.5
  const title = chips.length === 0 ? `role ${preset ?? 'unknown'}` : chips.map(chipText).join(' · ')
  return (
    <span
      title={title}
      style={{
        ...chipStyle(primary.color, true),
        width: 16,
        height: 16,
        fontSize: size,
        letterSpacing: '-0.2px',
      }}
    >{text}</span>
  )
}

/** Goal-node chip after the time label, shown only when the leading cell carries a role. */
export function SessionNodeMark({ sessionId, useSessions }: PropsRuntime<'sidebar.session.row.trailing'>) {
  const state = useSyncExternalStore(subscribeSidebar, getSidebarSnapshot)
  const preset = usePreset(useSessions, sessionId)
  const { role, node } = rowFacts(state, sessionId, preset)
  if (role === undefined || node === undefined) return null
  return (
    <span
      title={`node ${node.text}`}
      style={{
        ...chipStyle(node.color, false),
        height: 14,
        padding: '0 4px',
        fontSize: 8.5,
        fontWeight: 600,
        letterSpacing: '-0.1px',
      }}
    >{node.text}</span>
  )
}

/** Full chips inside the row's hover card, after the relative time. */
export function SessionBadgeHover({ sessionId, useSessions }: PropsRuntime<'sidebar.session.row.hover'>) {
  const state = useSyncExternalStore(subscribeSidebar, getSidebarSnapshot)
  const preset = usePreset(useSessions, sessionId)
  const { chips } = rowFacts(state, sessionId, preset)
  const root = state.lineage[sessionId]?.root
  // The preset adds a `role …` chip only when it names an RDD role; a host
  // preset stays out of the card the same way it stays out of the row.
  const roleLabel = preset === undefined ? undefined : ROLE_LABELS[preset]
  if (chips.length === 0 && roleLabel === undefined && root === undefined) return null
  return (
    <div style={{ display: 'flex', flexWrap: 'wrap', gap: 4, padding: '4px 0' }}>
      {root === undefined
        ? null
        : (
          <span
            title={root}
            style={{
              display: 'inline-flex',
              alignItems: 'center',
              height: 18,
              padding: '0 6px',
              borderRadius: 9,
              background: 'var(--dsw-alias-interactive-bg-hover, #00000010)',
              fontSize: 10,
              fontWeight: 600,
              whiteSpace: 'nowrap',
            }}
          >需求 {shortRoot(root)}</span>
        )}
      {chips.map((badge, index) => {
        const family = familyOf(badge.kind)
        const color = family === 'node' ? NODE_COLOR : family === 'task' ? '#0e7490' : colorForRole(family)
        return (
          <span
            key={`${badge.kind}:${badge.label ?? ''}:${String(index)}`}
            style={{
              display: 'inline-flex',
              alignItems: 'center',
              height: 18,
              padding: '0 6px',
              borderRadius: 9,
              background: `${color}1f`,
              color,
              fontSize: 10,
              fontWeight: 600,
              whiteSpace: 'nowrap',
            }}
          >{chipText(badge)}</span>
        )
      })}
      {chips.length === 0 && roleLabel !== undefined
        ? (
          <span
            style={{
              display: 'inline-flex',
              alignItems: 'center',
              height: 18,
              padding: '0 6px',
              borderRadius: 9,
              background: '#6d28d91f',
              color: '#6d28d9',
              fontSize: 10,
              fontWeight: 600,
            }}
          >role {roleLabel}</span>
        )
        : null}
    </div>
  )
}
