// Home view (/): the landing page — managed projects, not the six-domain overview.
//
// Everything is server-rendered on every request (no fetch-then-paint): the
// project cards carry name / path / the project's own RDD version / archive
// count even without JavaScript. app.js only adds the switching behaviour.
import { icon, noteBar } from '../components.mjs'
import { esc, num } from '../format.mjs'
import { domainHeader, renderLayout } from '../layout.mjs'

/** "1.4.0" / "未记录" (UX C5): a missing version is weakened, never faked. */
function versionCell(project) {
  if (project.rddVersion === null || project.rddVersion === undefined) {
    return '<span class="ps-value is-missing" title="该项目 .rdd/install.json 不存在或未写 version">未记录</span>'
  }
  return `<span class="ps-value">${esc(project.rddVersion)}</span>`
}

/** Archive cell: a reachable project always has a count; an unreadable one shows —. */
function archiveCell(project) {
  if (project.archiveCount === null || project.archiveCount === undefined) {
    return '<span class="ps-value is-missing">—</span>'
  }
  return `<span class="ps-value">${esc(num(project.archiveCount))}</span>`
}

/** Accessible label for one card (current = navigation, other = action). */
function cardLabel(project) {
  if (!project.reachable) return `${project.name} 不可达，无法进入：${project.unreachableTitle || project.unreachableReason}`
  const version = project.rddVersion === null ? 'RDD 未记录' : `RDD ${project.rddVersion}`
  const archives = project.archiveCount === null ? '归档 —' : `归档 ${num(project.archiveCount)} 个`
  const lead = project.isCurrent ? '进入' : '切换到'
  return `${lead} ${project.name} 的六域总览（${project.isCurrent ? '当前项目，' : ''}${version}，${archives}）`
}

/** Current project card: a plain link to the overview (no switch request). */
function currentCard(project) {
  return `<a class="project-card is-current" href="/overview" data-project-path="${esc(project.projectRoot)}" aria-label="${esc(cardLabel(project))}">
<div class="project-card-top">${icon('home', 'project-icon')}<h3 class="project-name">${esc(project.name)}</h3><span class="chip chip-strong project-flag">当前</span></div>
<div class="project-path"><code title="${esc(project.projectRoot)}">${esc(project.projectRoot)}</code></div>
<div class="project-stats"><span class="project-stat"><span class="ps-label">RDD 版本</span>${versionCell(project)}</span><span class="project-stat"><span class="ps-label">需求归档</span>${archiveCell(project)}</span></div>
<span class="project-go">进入总览 →</span>
</a>`
}

/** Other reachable project: a button that runs the shared switch channel. */
function switchCard(project) {
  return `<button class="project-card" type="button" data-project-path="${esc(project.projectRoot)}" aria-label="${esc(cardLabel(project))}">
<div class="project-card-top">${icon('home', 'project-icon')}<h3 class="project-name">${esc(project.name)}</h3></div>
<div class="project-path"><code title="${esc(project.projectRoot)}">${esc(project.projectRoot)}</code></div>
<div class="project-stats"><span class="project-stat"><span class="ps-label">RDD 版本</span>${versionCell(project)}</span><span class="project-stat"><span class="ps-label">需求归档</span>${archiveCell(project)}</span></div>
<span class="project-go">进入总览 →</span>
</button>`
}

/** Dead project: kept in place, annotated, disabled (never silently removed). */
function unreachableCard(project) {
  return `<button type="button" class="project-card is-unreachable" data-project-path="${esc(project.projectRoot)}" disabled aria-disabled="true" aria-label="${esc(cardLabel(project))}" title="${esc(project.unreachableTitle || project.unreachableReason)}">
<div class="project-card-top">${icon('home', 'project-icon')}<h3 class="project-name">${esc(project.name)}</h3><span class="badge-unreachable"><span class="dot-error" aria-hidden="true"></span>不可达</span></div>
<div class="project-path"><code title="${esc(project.projectRoot)}">${esc(project.projectRoot)}</code></div>
<div class="project-stats"><span class="project-stat"><span class="ps-label">RDD 版本</span>${versionCell(project)}</span><span class="project-stat"><span class="ps-label">需求归档</span>${archiveCell(project)}</span></div>
<p class="project-reason">${esc(project.unreachableReason)}</p>
</button>`
}

/** One project card, shape chosen by reachability + current marker. */
function projectCard(project) {
  if (!project.reachable) return unreachableCard(project)
  return project.isCurrent ? currentCard(project) : switchCard(project)
}

/** Visible degradation note for a broken/unreadable list (UX C25). */
function listErrorNote(projectListPath, error) {
  if (!error) return ''
  const path = projectListPath === null || projectListPath === undefined ? '' : projectListPath
  return noteBar({
    variant: 'error',
    html: `已纳管清单读取失败（<code>${esc(path)}</code>）：${esc(error)}。本次按空清单展示；修复或删除该文件后刷新即可恢复。`,
  })
}

/**
 * Three-part empty state with the one usable action (UX C21).
 * Built locally (not via emptyState) because the action button must be raw
 * markup: emptyState escapes its `extra` slot, which would hide #ops-home-pick.
 */
function emptyProjects() {
  return `<div class="empty-state">
<div class="es-title">还没有已纳管项目</div>
<div class="es-row"><span class="es-key">事实</span><span class="es-fact">项目清单是空的，这里还没有你在运维端打开过的项目。</span></div>
<div class="es-row"><span class="es-key">原因</span><span class="es-fact">清单只记录在运维端打开过的项目，不扫描本机其它目录。</span></div>
<div class="es-row"><span class="es-key">行动</span><span class="es-fact">点下方「浏览目录选择…」，选定一个 RDD 项目目录即可纳管并进入其总览。</span></div>
<div class="es-extra"><button type="button" class="btn btn-primary" id="ops-home-pick">${icon('switch', 'btn-icon')}<span class="btn-text">浏览目录选择…</span></button></div>
</div>`
}

/** The projects section: heading + count, visible note slot, cards or empty state. */
function projectsSection(input) {
  const projects = input.projects
  const note = listErrorNote(input.projectsListPath, input.projectsError)
  const body = projects.length === 0 ? emptyProjects() : `<div class="project-grid">${projects.map(projectCard).join('')}</div>`
  return `<section class="home-section" aria-labelledby="home-projects-title">
<div class="section-head"><h2 class="home-section-title" id="home-projects-title">已纳管项目 <span class="home-count">${esc(num(projects.length))}</span></h2><span class="home-section-note">最近使用优先 · 卡片上的「RDD 版本」是该项目的版本，「引擎版本」在页脚</span></div>
<div class="home-note" id="ops-home-note" aria-live="polite">${note}</div>
${body}
</section>`
}

/** The home page body: domain header + managed-project section. */
function homeBody(input) {
  const header = domainHeader({
    title: '项目主页',
    subtitle: '在运维端打开过的项目会列在这里。点一个项目进入它的六域总览；纳管新项目时用顶栏「切换」→「浏览目录…」。',
    envelope: { meta: { source: '~/.rdd/dashboard/projects.json', generatedAt: input.generatedAt } },
  })
  return `${header}${projectsSection(input)}`
}

/**
 * Render the home page inside the shared AppShell.
 * @param {{projects: object[], projectsError: string|null, projectsListPath?: string, currentRoot: string, counts: object, generatedAt: string, route?: string, notice?: string}} input
 */
export function renderHomePage(input) {
  return renderLayout({
    title: '项目主页',
    activeKey: 'home',
    counts: input.counts,
    options: { ...input },
    body: `${input.notice ?? ''}${homeBody(input)}`,
  })
}