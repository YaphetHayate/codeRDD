// AppShell layout: sidebar + topbar + content + footer (UX §4.1, §5.1–5.3).
//
// The page is rendered server-side on every request, so the numbers are in the
// served HTML (no fetch-then-paint dependency) and app.js only adds behaviour:
// theme, sidebar collapse, refresh, keyboard shortcuts, copy, row filtering.
import { basename } from 'node:path'

import { DOMAIN_DEFS } from './overview.mjs'
import { esc, dateTime } from './format.mjs'
import { icon } from './components.mjs'
import { ENGINE_VERSION } from './readers/config.mjs'

/** Critical design tokens inlined to avoid a flash of unstyled content. */
const CRITICAL_TOKENS = `:root{--ops-bg-app:rgb(245,246,247);--ops-bg-surface:#FFFFFF;--ops-text-primary:rgb(15,17,21);--ops-text-secondary:rgb(97,102,107);--ops-border-subtle:rgba(0,0,0,0.06);--ops-action-primary:rgb(65,118,230);--ops-action-fill:rgb(72,104,178);--ops-sidebar-width:220px;--ops-font-sans:"PingFang SC","Microsoft YaHei","Segoe UI",system-ui,-apple-system,sans-serif}html[data-theme="dark"]{--ops-bg-app:rgb(21,21,23);--ops-bg-surface:rgb(35,35,36);--ops-text-primary:rgb(249,250,251);--ops-text-secondary:rgb(207,211,214);--ops-border-subtle:rgba(255,255,255,0.08);--ops-action-primary:rgb(103,158,254)}html,body{margin:0;background:var(--ops-bg-app);color:var(--ops-text-primary);font-family:var(--ops-font-sans);font-size:14px}`

/** Inline boot script: applies the stored theme before first paint (no FOUC). */
const THEME_BOOT = `(function(){try{var t=localStorage.getItem('ops-dashboard:theme');if(t==='dark'||t==='light'){document.documentElement.setAttribute('data-theme',t)}}catch(e){}})()`

/** One sidebar navigation item. */
function navItem(definition, activeKey, count) {
  const isActive = definition.key === activeKey
  const badgeValue = count === undefined ? '' : `<span class="nav-count">${esc(count)}</span>`
  return `<a class="nav-item${isActive ? ' is-active' : ''}" href="${esc(definition.route)}"${
    isActive ? ' aria-current="page"' : ''
  }>${icon(definition.icon, 'nav-icon')}<span class="nav-text">${esc(definition.title)}</span>${badgeValue}</a>`
}

/** Sidebar: brand, project-home first, then the six domains, read-only badge. */
function renderSidebar(activeKey, counts) {
  const items = [
    navItem({ key: 'home', title: '项目主页', route: '/', icon: 'home' }, activeKey, undefined),
    navItem({ key: 'overview', title: '总览', route: '/overview', icon: 'overview' }, activeKey, undefined),
    ...DOMAIN_DEFS.map((definition) => navItem(definition, activeKey, counts[definition.key])),
    navItem({ key: 'testing', title: '测试中心', route: '/testing', icon: 'flask' }, activeKey, undefined),
  ].join('')
  return `<aside class="sidebar" id="ops-sidebar"><div class="brand"><span class="brand-mark">${icon('home', 'brand-icon')}</span><div class="brand-text"><span class="brand-name">RDD 看板</span><span class="brand-sub">本地 · 三点可写</span></div></div><div class="nav-group"><span class="nav-group-title">数据域</span>${items}</div><div class="sidebar-foot"><span class="chip chip-strong">只读数据面</span><span class="sidebar-note">消费 .rdd/ · 可写：search-config.json + ux_subagent.json + preset-models.json（配置中心）</span><span class="sidebar-note">preset-models.json 的用户级在 ~/.rdd/，首次跨出数据根、影响本机所有项目</span><span class="sidebar-note">清单存 ~/.rdd/dashboard/projects.json，不写各项目 .rdd/</span></div></aside>`
}

/** One managed-project row inside the switcher panel (SSR, truthful without JS). */
function switcherRow(project) {
  const classes = ['switcher-item']
  if (project.isCurrent) classes.push('is-current')
  if (!project.reachable) classes.push('is-unreachable')
  const stateAttrs = project.reachable
    ? project.isCurrent
      ? ' aria-current="true"'
      : ''
    : ' disabled aria-disabled="true"'
  const currentChip = project.isCurrent ? ' <span class="chip-mini">当前</span>' : ''
  const badge = project.reachable
    ? ''
    : ' <span class="badge-unreachable"><span class="dot-error" aria-hidden="true"></span>不可达</span>'
  const meta =
    project.rddVersion === null && project.archiveCount === null
      ? ''
      : `<span class="sr-meta">RDD ${esc(project.rddVersion ?? '未记录')} · 归档 ${esc(project.archiveCount ?? '—')}</span>`
  const title = project.reachable
    ? ''
    : ` title="${esc(project.unreachableTitle || project.unreachableReason)}"`
  const label = project.reachable
    ? project.isCurrent
      ? `进入 ${project.name} 的六域总览（当前项目）`
      : `切换到 ${project.name} 并进入其六域总览`
    : `${project.name} 不可达，无法进入：${project.unreachableTitle || project.unreachableReason}`
  return `<button type="button" class="${classes.join(' ')}" data-project-path="${esc(project.projectRoot)}"${stateAttrs}${title} aria-label="${esc(label)}"><span class="switcher-item-main"><span class="sr-name">${esc(project.name)}${currentChip}${badge}</span><code class="sr-path">${esc(project.projectRoot)}</code></span>${meta}</button>`
}

/** Switcher panel: the managed-project list is the entry point; pick is explicit. */
function renderSwitcherPanel(options) {
  const projects = Array.isArray(options.projects) ? options.projects : []
  const list =
    projects.length === 0
      ? `<div class="switcher-empty"><p class="switcher-hint" style="margin:0">还没有已纳管项目。点「浏览目录…」选择一个 RDD 项目目录，加入清单并切换过去。也可以手动粘贴路径。</p></div>`
      : `<div class="switcher-list" id="ops-project-list" role="group" aria-label="已纳管项目">${projects.map(switcherRow).join('')}</div>`
  return `<section class="switcher switcher-projects" id="ops-project-panel" role="region" aria-label="切换项目" hidden>
<div class="switcher-head"><div class="switcher-title">切换项目</div><span class="switcher-count">已纳管 ${esc(projects.length)} 个</span><button type="button" class="btn btn-ghost switcher-close" id="ops-project-close">${icon('chevron', 'btn-icon')}<span class="btn-text">收起</span></button></div>
${list}
<div class="switcher-actions"><button type="button" class="btn btn-primary" id="ops-project-pick">${icon('switch', 'btn-icon')}<span class="btn-text">浏览目录…</span></button><p class="switcher-hint">只有纳管新项目时才点这里，会弹出 Windows 目录选择窗口；切换已有项目不会弹窗。</p></div>
<div class="switcher-divider"><span>或 手动输入路径</span></div>
<div class="switcher-manual"><label class="switcher-label" for="ops-project-path">项目路径</label><input class="switcher-input" id="ops-project-path" type="text" placeholder="D:\\work\\other-rdd-project" autocomplete="off" spellcheck="false"><button type="button" class="btn" id="ops-project-apply"><span class="btn-text">校验并切换</span></button></div>
<div class="switcher-note" id="ops-project-note" aria-live="polite"></div>
</section>`
}

/** TopBar: current project, project switch, freshness, refresh + theme controls. */
function renderTopBar(options) {
  const switcherTitle = '切换项目（快捷键 P）'
  const projectName = basename(options.projectRoot)
  return `<header class="topbar"><span class="root-chip">当前项目 <b class="root-name">${esc(projectName)}</b> <code>${esc(options.projectRoot)}</code></span><button type="button" class="btn btn-ghost topbar-switch" id="ops-project-switch" aria-expanded="false" aria-controls="ops-project-panel" title="${esc(switcherTitle)}" aria-label="${esc(switcherTitle)}">${icon('switch', 'btn-icon')}<span class="btn-text">切换</span></button><span class="freshness" id="ops-freshness" data-at="${esc(options.generatedAt)}">最近更新 <b>${esc(dateTime(options.generatedAt))}</b> <span class="freshness-tz">UTC</span></span><span class="topbar-actions"><button type="button" class="btn btn-primary" id="ops-refresh" aria-live="polite">${icon('refresh', 'btn-icon')}<span class="btn-text">刷新</span></button><button type="button" class="btn" id="ops-theme" aria-pressed="false">${icon('theme', 'btn-icon')}<span class="btn-text">深色</span></button></span>${renderSwitcherPanel(options)}</header>`
}

/** Page footer: read-only statement, current project, generation time, engine version. */
function renderFooter(options) {
  const fixture = options.fixture
  const fixtureText =
    fixture === undefined || fixture.excludedCount === 0
      ? '统计口径：仅含真实交付数据，未发现测试夹具目录。'
      : `统计口径：已排除 ${fixture.excludedCount} 个测试夹具目录（枚举 ${fixture.enumeratedCount} 个交付树目录）。`
  return `<footer class="page-foot"><span>数据面只读 · 可写：search-config.json / ux_subagent.json / preset-models.json（配置中心；preset 用户级在 ~/.rdd/，跨数据根、影响本机所有项目） · 当前项目 <code>${esc(options.projectRoot)}</code></span><span>生成时间 ${esc(dateTime(options.generatedAt))} UTC</span><span>${esc(fixtureText)}</span><span class="engine-version" title="运行中的 rdd-engine 自身版本，不随所选项目变化"><span class="ev-label">引擎版本</span> <code>${esc(ENGINE_VERSION)}</code></span></footer>`
}

/**
 * Render the complete HTML document.
 * @param {{title: string, activeKey: string, counts: object, options: object, body: string, boot?: object}} input
 */
export function renderLayout(input) {
  const options = input.options
  const boot = JSON.stringify({
    route: options.route ?? '/',
    generatedAt: options.generatedAt,
    theme: 'light',
  })
  return `<!DOCTYPE html>
<html lang="zh-CN">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<title>${esc(input.title)} · RDD 运营看板</title>
<link rel="stylesheet" href="/static/style.css">
${input.activeKey === 'testing' ? '<link rel="stylesheet" href="/static/testing.css">' : ''}
<style>${CRITICAL_TOKENS}</style>
<script>${THEME_BOOT}</script>
</head>
<body data-route="${esc(input.activeKey)}">
<a class="skip-link" href="#ops-main">跳到主内容</a>
<div class="app" id="ops-app">
${renderSidebar(input.activeKey, input.counts)}
<div class="main">
${renderTopBar(options)}
<main class="content" id="ops-main">
<div id="ops-flash-slot" hidden></div>
${input.body}
</main>
${renderFooter(options)}
</div>
</div>
<script type="application/json" id="ops-boot">${boot.replace(/</g, '\\u003c')}</script>
<script type="module" src="/static/app.js"></script>
</body>
</html>`
}

/**
 * Standard page header for domain views (UX §3.2.2).
 * @param {{title: string, subtitle: string, envelope: object, badgeHtml?: string}} input
 */
export function domainHeader(input) {
  const meta = input.envelope.meta
  return `<header class="domain-head"><div class="domain-title"><h1>${esc(input.title)}</h1>${input.badgeHtml ?? ''}</div><p class="domain-sub">${esc(input.subtitle)}</p><div class="domain-meta"><span>来源 <code>${esc(meta.source)}</code></span><span>生成于 ${esc(dateTime(meta.generatedAt))} UTC</span></div></header>`
}
