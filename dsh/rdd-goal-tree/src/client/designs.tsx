import { useEffect, useId, useRef } from 'react'
import type { GoalTreeKey } from './index.js'
import type { NodeDocsView, NodeDocLink } from './node-detail.js'

const icons = {
  gallery: 'M3 5h18v14H3z M12 5v14 M6 9h3 M15 9h3',
  design: 'M3 4h18v16H3z M3 9h18 M9 9v11',
  draft: 'M3 5h18v14H3z M3 16l5-5 4 4 3-3 6 6 M15 8h.5',
  prototype: 'M5 3l15 10-7 1-4 7z',
  flow: 'M8 3h8v5H8z M12 8v4 M5 16v-4h14v4 M2 16h6v5H2z M16 16h6v5h-6z',
  branch: 'M7 3v13 M7 16c0-7 10-2 10-9 M4 19a3 3 0 1 0 6 0 3 3 0 1 0-6 0 M14 5a3 3 0 1 0 6 0 3 3 0 1 0-6 0',
  doc: 'M5 3h9l5 5v13H5z M14 3v5h5 M9 12h6 M9 16h4',
  arrow: 'M5 12h14 M13 6l6 6-6 6',
  down: 'M6 9l6 6 6-6',
  close: 'M6 6l12 12 M18 6L6 18',
}

function Icon({ name, size = 16 }: { name: keyof typeof icons; size?: number }) {
  return <svg aria-hidden="true" width={size} height={size} viewBox="0 0 24 24" fill="none"
    stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round"><path d={icons[name]} /></svg>
}

type DesignProps = {
  docs?: NodeDocsView | null
  onOpenDoc: (abs: string) => void
  t: (key: GoalTreeKey) => string
}

const kinds = ['gallery', 'variant', 'draft', 'prototype', 'flow', 'branch'] as const
type Kind = typeof kinds[number] | 'doc'

export function designGroups(items: NodeDocLink[]) {
  return kinds.map(kind => ({ kind, group: items.filter(doc => (doc.kind ?? 'variant') === kind) }))
}

function FileRow({ doc, kind, index, t, onOpenDoc }: DesignProps & { doc: NodeDocLink; kind: Kind; index: number }) {
  const file = doc.rel.split('/').pop()
  const name = doc.label?.trim() || file
  const compare = kind === 'gallery'
  return (
    <button className="rdgt-file" data-kind={kind} type="button" title={doc.rel}
      disabled={!doc.exists} onClick={() => onOpenDoc(doc.abs)}>
      <span className="rdgt-fileIcon" aria-hidden>
        {kind === 'variant' ? String(index + 1).padStart(2, '0') : <Icon name={kind} />}
      </span>
      <span className="rdgt-fileName">{compare ? t('ux.gallery') : name}</span>
      {!doc.exists ? <span className="rdgt-fileType">{t('docs.missing')}</span> : (
        <>
          {kind !== 'doc' && kind !== 'variant' && !compare && <span className="rdgt-fileType">{t(`ux.${kind}`)}</span>}
          <Icon name="arrow" size={15} />
        </>
      )}
    </button>
  )
}

/** Same task scope and ordering in the compact dock, detail and header. */
export function UxDesigns({ docs, t, onOpenDoc }: DesignProps) {
  const items = docs?.mockups ?? []
  const refs = [...(docs?.requirement ? [docs.requirement] : []), ...(docs?.designs ?? [])]
  const row = (kind: Kind) => (doc: NodeDocLink, index: number) =>
    <FileRow key={doc.abs} {...{ doc, index, kind, t, onOpenDoc }} />
  return (
    <section className="rdgt-designs" aria-label={t('ux.title')}>
      {!items.length && <div className="rdgt-designEmpty"><Icon name="design" size={22} />{t('ux.empty')}</div>}
      {designGroups(items).map(({ kind, group }) => {
        if (!group.length) return null
        return (
          <div key={kind} className="rdgt-fileGroup" data-kind={kind}>
            {kind === 'variant' && <div className="rdgt-groupLabel">{t('ux.variant')}</div>}
            {group.map(row(kind))}
          </div>
        )
      })}
      {!!refs.length && (
        <details className="rdgt-refs">
          <summary>{t('ux.refs')}<span>{refs.length}</span><Icon name="down" size={14} /></summary>
          <div className="rdgt-refList">{refs.map(row('doc'))}</div>
        </details>
      )}
    </section>
  )
}

// Native popover keeps the menu above clipped session chrome and restores
// focus on Escape. The parent keys this component by session, run and node.
export function DesignMenu({ docs, nodeId, title, t, onOpenDoc, refresh }: DesignProps & {
  nodeId: string; title: string; refresh: () => void
}) {
  const id = useId()
  const trigger = useRef<HTMLButtonElement>(null)
  const panel = useRef<HTMLDivElement>(null)
  const count = docs?.mockups.length ?? 0
  useEffect(() => {
    const button = trigger.current!
    const popup = panel.current!
    // Set these natively for React 18's DOM attribute support.
    button.setAttribute('popovertarget', id)
    popup.setAttribute('popover', 'auto')
    const place = () => {
      const rect = button.getBoundingClientRect()
      const top = Math.round(rect.bottom + 6)
      popup.style.top = top + 'px'
      popup.style.setProperty('--rdgt-right', Math.round(window.innerWidth - rect.right) + 'px')
      popup.style.setProperty('--rdgt-available', Math.max(0, window.innerHeight - top - 8) + 'px')
    }
    const observer = new ResizeObserver(place)
    const toggle = (event: Event) => {
      const open = (event as ToggleEvent).newState === 'open'
      button.setAttribute('aria-expanded', String(open))
      if (open) {
        place()
        observer.observe(button)
        if (button.parentElement) observer.observe(button.parentElement)
        if (button.parentElement?.parentElement) observer.observe(button.parentElement.parentElement)
        window.addEventListener('resize', place)
        requestAnimationFrame(() => {
          if (popup.matches(':popover-open')) popup.focus({ preventScroll: true })
        })
      } else {
        observer.disconnect()
        window.removeEventListener('resize', place)
      }
    }
    popup.addEventListener('beforetoggle', toggle)
    return () => {
      popup.removeEventListener('beforetoggle', toggle)
      observer.disconnect()
      window.removeEventListener('resize', place)
    }
  }, [id])
  return (
    <>
      <button type="button" ref={trigger} className="rdgt-designTrigger" aria-haspopup="dialog"
        aria-controls={id} aria-expanded="false" title={t('ux.title')} aria-label={`${t('ux.title')} · ${count}`}
        onClick={() => { if (!panel.current?.matches(':popover-open')) refresh() }}>
        <Icon name="design" size={17} />
        <span className="rdgt-designLabel">{t('ux.title')}</span>
        <span className="rdgt-designCount">{count}</span>
      </button>
      <div id={id} ref={panel} role="dialog" tabIndex={-1} aria-label={t('ux.title')} className="rdgt-designPopup">
        <div className="rdgt-designTop">
          <strong>{t('ux.title')}</strong>
          <span className="rdgt-designContext" title={title}>{nodeId}{title && ' · ' + title}</span>
          <button type="button" aria-label={t('ux.close')} onClick={() => panel.current?.hidePopover()}><Icon name="close" /></button>
        </div>
        <UxDesigns docs={docs} t={t} onOpenDoc={abs => {
          panel.current?.hidePopover()
          onOpenDoc(abs)
        }} />
      </div>
    </>
  )
}

export const DESIGN_CSS = `
.rdgt-designTrigger,.rdgt-designPopup,.rdgt-designs,.rdgt-ndPanel{
  --rdgt-fg:var(--dsw-alias-label-primary,CanvasText);
  --rdgt-sub:var(--dsw-alias-label-secondary,color-mix(in srgb,CanvasText 72%,Canvas));
  --rdgt-muted:var(--dsw-alias-label-tertiary,color-mix(in srgb,CanvasText 60%,Canvas));
  --rdgt-line:var(--dsw-alias-border-l2,#8883);
  --rdgt-surface:var(--dsw-alias-bg-layer-2,Canvas);
  --rdgt-accent:var(--dsw-alias-link,#4868b2);
  --rdgt-tint:color-mix(in srgb,var(--rdgt-accent) 9%,transparent);
  --rdgt-hover:var(--dsw-alias-interactive-bg-hover,#8882);
}
.rdgt-designTrigger,.rdgt-designTop button,.rdgt-file{
  display:flex;align-items:center;cursor:pointer;font:inherit;color:inherit;
  border:0;background:none;box-sizing:border-box;margin:0;padding:0;border-radius:7px;
}
.rdgt-designTrigger{display:inline-flex;flex:none;vertical-align:middle;height:28px;gap:6px;padding:0 6px;color:var(--rdgt-sub);font-size:13px;line-height:20px;white-space:nowrap}
.rdgt-designCount{min-width:17px;padding:0 4px;box-sizing:border-box;background:var(--rdgt-tint);color:var(--rdgt-accent);border-radius:5px;font-size:11px;line-height:17px;text-align:center;font-weight:600;font-variant-numeric:tabular-nums}
@container (max-width:460px){.rdgt-designTrigger{padding:0 3px;gap:4px}.rdgt-designLabel{display:none}}
.rdgt-designTrigger:hover,.rdgt-designTop button:hover,.rdgt-file:enabled:hover{background:var(--rdgt-hover);color:var(--rdgt-fg)}
.rdgt-designTrigger[aria-expanded=true]{background:var(--rdgt-tint);color:var(--rdgt-accent)}
.rdgt-designTrigger:focus-visible,.rdgt-designPopup button:focus-visible,.rdgt-designs button:focus-visible,.rdgt-designs summary:focus-visible,.rdgt-ndPanel button:focus-visible,.rdgt-ndPanel summary:focus-visible{outline:2px solid var(--rdgt-accent);outline-offset:-2px}
.rdgt-designPopup:not(:popover-open){display:none}
.rdgt-designPopup{
  --rdgt-width:min(340px,100vw - 16px);
  position:fixed;inset:auto;right:clamp(8px,var(--rdgt-right),100vw - var(--rdgt-width) - 8px);display:flex;flex-direction:column;box-sizing:border-box;overflow:hidden;
  margin:0;padding:0;width:var(--rdgt-width);max-height:min(520px,75vh,var(--rdgt-available,90vh));
  border:1px solid var(--rdgt-line);border-radius:14px;outline:none;
  box-shadow:0 2px 6px color-mix(in srgb,var(--dsw-alias-bg-mask-1,#10182840) 16%,transparent),0 12px 36px -6px color-mix(in srgb,var(--dsw-alias-bg-mask-1,#10182840) 75%,transparent);
  background:var(--rdgt-surface);color:var(--rdgt-fg);font:inherit;font-size:13px;white-space:normal;text-align:left;
}
.rdgt-designTop{display:flex;align-items:center;gap:10px;flex:none;padding:10px 9px 10px 16px;border-bottom:1px solid var(--rdgt-line)}
.rdgt-designTop strong{flex:none;font-size:14px;font-weight:600;line-height:22px}
.rdgt-designContext{flex:1;min-width:0;overflow:hidden;text-overflow:ellipsis;white-space:nowrap;font-size:12px;color:var(--rdgt-muted)}
.rdgt-designTop button{width:26px;height:26px;flex:none;justify-content:center;color:var(--rdgt-muted)}
.rdgt-designs{min-width:0;color:var(--rdgt-fg);font-size:13px;line-height:20px}
.rdgt-designPopup .rdgt-designs{padding:8px;overflow:auto;overscroll-behavior:contain;scrollbar-width:thin}
.rdgt-designEmpty{display:flex;align-items:center;justify-content:center;gap:10px;padding:24px 8px;color:var(--rdgt-muted);font-size:12px}
.rdgt-fileGroup{display:grid;grid-template-columns:minmax(0,1fr);gap:2px}
.rdgt-groupLabel{grid-column:1/-1;padding:5px 8px 2px;font-size:12px;color:var(--rdgt-muted)}
.rdgt-fileGroup[data-kind=gallery]{margin-bottom:5px}
.rdgt-fileGroup[data-kind=variant]+.rdgt-fileGroup,.rdgt-refs{border-top:1px solid var(--rdgt-line);margin-top:6px;padding-top:5px}
.rdgt-file{width:100%;min-width:0;min-height:36px;gap:10px;padding:7px 9px;text-align:left;line-height:20px;white-space:normal}
.rdgt-fileIcon{display:grid;place-items:center;flex:none;width:20px;color:var(--rdgt-sub);font:500 11px/20px ui-monospace,Consolas,monospace}
.rdgt-file[data-kind=variant] .rdgt-fileIcon{border-radius:5px;background:var(--rdgt-hover)}
.rdgt-fileName{min-width:0;flex:1;overflow-wrap:anywhere}
.rdgt-fileType{max-width:40%;font-size:11px;color:var(--rdgt-muted);overflow-wrap:anywhere}
.rdgt-file>svg{flex:none;color:var(--rdgt-muted);opacity:.65}
.rdgt-file:hover>svg,.rdgt-file:focus-visible>svg{color:var(--rdgt-accent);opacity:1}
.rdgt-file[data-kind=gallery]:enabled{min-height:40px;background:var(--rdgt-tint);font-weight:600;color:var(--rdgt-accent)}
.rdgt-file[data-kind=gallery] .rdgt-fileIcon,.rdgt-file[data-kind=gallery] svg{color:inherit;opacity:1}
.rdgt-file[data-kind=gallery]:enabled:hover{background:color-mix(in srgb,var(--rdgt-accent) 15%,transparent)}
.rdgt-file:disabled{cursor:default;color:var(--rdgt-muted)}
.rdgt-refs summary{display:flex;align-items:center;gap:7px;padding:6px 9px;cursor:pointer;color:var(--rdgt-sub);font-size:12px;border-radius:6px}
.rdgt-refs summary:hover{background:var(--rdgt-hover)}
.rdgt-refs summary span{color:var(--rdgt-muted);font-variant-numeric:tabular-nums}
.rdgt-refs summary svg{margin-left:auto}
.rdgt-refs[open] summary svg{transform:rotate(180deg)}
.rdgt-body .rdgt-designs{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,220px),1fr));gap:3px 10px;flex:none}
.rdgt-body .rdgt-fileGroup{display:contents}
.rdgt-body .rdgt-groupLabel{display:none}
.rdgt-body .rdgt-file,.rdgt-body .rdgt-refs summary{min-height:28px;padding:4px 6px;font-size:12px}
.rdgt-body .rdgt-file[data-kind=gallery]:enabled{min-height:28px}
.rdgt-body .rdgt-refs,.rdgt-body .rdgt-designEmpty{grid-column:1/-1}
.rdgt-body .rdgt-refs{margin-top:2px;padding-top:3px}
.rdgt-body .rdgt-designEmpty{padding:4px;justify-content:flex-start}
.rdgt-body .rdgt-refList{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(100%,250px),1fr));gap:3px 10px}
`
