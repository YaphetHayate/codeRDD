/**
 * View: config-centre module「预设默认模型」— two-layer observation + editing.
 *
 * Renders (server-side, so a no-JS reader sees every fact):
 *   1. two 口径 note bars (生效优先级 / 三态口径);
 *   2. two equal file cards (用户级 / 项目级): influence badge, file status,
 *      ABSOLUTE path, the file's real entries (known routes / `"default"` /
 *      unknown preset ids / unknown keys), and a summary line;
 *   3. the merged effective view — one row per known preset with the effective
 *      value + its source (项目级 / 用户级 / 两层均无条目) and the whole-entry
 *      override fact; an existing-but-invalid layer makes the whole view
 *      unavailable (never rendered as an empty configuration);
 *   4. the JS-gated row editor: an empty `<td>` per row plus one `<template>`
 *      the client clones on first toggle (a disabled button with no editor is
 *      the honest no-JS face), and the data island that feeds it.
 *
 * DOM hooks are the shared DEV/UX/QA contract: `.preset-filebar[data-layer]`,
 * `tr[data-preset][data-source][data-effective-kind]`, `[data-act="toggle-editor"]`,
 * `tr.preset-editor#<id>` + `fieldset[data-layer-edit][data-preset][data-path]`,
 * `[data-mode-input]`, `[data-f="provider|model|reasoningEffort|fallback.*"]`,
 * `[data-act="save-layer"]`, `[data-act="remove-entry"]`, `[data-note]`,
 * `data-original` (the layer's current value, for the client dirty check).
 */
import { badge, noteBar } from '../components.mjs'
import { esc } from '../format.mjs'
import { DEFAULT_SENTINEL } from '../preset-models.mjs'

/** Chinese role label per frozen preset id (display only, never parsed). */
const PRESET_ROLES = {
  'rdd-pm': 'PM · 强推理',
  'rdd-cto': 'CTO · 强推理',
  'rdd-ux': 'UX · 执行 / 探索',
  'rdd-dev': 'DEV · 执行',
  'rdd-qa': 'QA · 验收',
  'rdd-eval': 'EVAL · 评估',
  'rdd-pse': 'PSE · 提示工程',
  'rdd-planner': 'PLANNER · 强推理',
  'rdd-auditor': 'AUDITOR · 审查',
  'rdd-explore-worker': '探索 worker · 代码探索',
}

/** Auto-create affordance shown when the user-level file does not exist yet. */
const USER_MISSING_ACTION = '＋ 新建用户级文件并写入：在下方合并视图任一行点「编辑」，填写用户级字段并保存——只会写入你提交的条目。'

/** One route (or `"default"`) as the shared value markup. */
function routeHtml(value) {
  if (value === DEFAULT_SENTINEL) {
    return `<span class="route route-default"><b>default</b><span class="route-sub">显式跟随部署默认</span></span>`
  }
  const route = typeof value === 'object' && value !== null ? value : {}
  const effort = route.reasoningEffort === undefined
    ? ''
    : `<span class="route-effort">effort ${esc(route.reasoningEffort)}</span>`
  let fallback = ''
  if (typeof route.fallback === 'object' && route.fallback !== null) {
    const fb = route.fallback
    const fbEffort = fb.reasoningEffort === undefined ? '' : `（· effort ${esc(fb.reasoningEffort)}）`
    fallback = `<span class="route-fallback">兜底 fallback：${esc(fb.provider)} / ${esc(fb.model)}${fbEffort}</span>`
  }
  return `<span class="route"><span class="route-provider">${esc(route.provider)}</span><span class="route-sep">/</span><span class="route-model">${esc(route.model)}</span>${effort}</span>${fallback}`
}

/** Unknown preset ids keep their raw shape visible (they are ignored upstream). */
function rawValueHtml(value) {
  if (value === null || value === undefined) return '<span class="td-muted">null</span>'
  if (typeof value === 'string') return `<span class="route-unset">${esc(value)}</span>`
  if (typeof value === 'object' && !Array.isArray(value) && (value.provider !== undefined || value.model !== undefined)) {
    return routeHtml(value)
  }
  return `<span class="td-mono">${esc(JSON.stringify(value))}</span>`
}

/** One file-card entry cell: value + unknown-field warnings + unknown-id mark. */
function entryCellHtml(entry) {
  const parts = [entry.known ? routeHtml(entry.value) : rawValueHtml(entry.value)]
  for (const key of entry.unknownKeys) {
    parts.push(`<span class="entry-unknown">未知字段 <code>${esc(key)}</code> · 被引擎忽略，保存时原样保留</span>`)
  }
  if (!entry.known) {
    parts.push(`<span class="badge badge-neutral"><span class="dot dot-warn"></span>未知预设 id · 被引擎忽略</span>`)
  }
  return parts.join('')
}

/** Status badge: colour dot + text (colour alone never carries the meaning). */
function fileStatusBadge(layer) {
  if (layer.status === 'valid') {
    return `<span class="badge badge-neutral"><span class="dot dot-success"></span>文件存在 · ${layer.entries.length} 条</span>`
  }
  if (layer.status === 'invalid') {
    return `<span class="badge badge-neutral"><span class="dot dot-error"></span>文件非法</span>${badge('本层只读', 'neutral')}`
  }
  return `<span class="badge badge-neutral"><span class="dot dot-neutral"></span>文件不存在 · 未配置</span>`
}

/** Per-layer summary line (clauses with a zero count are omitted, UX §5.2). */
function layerSummary(layer) {
  if (layer.status === 'missing') {
    return layer.layer === 'user'
      ? '~/.rdd/preset-models.json 不存在，所有预设跟随部署默认（或项目级映射）。'
      : '该层文件不存在；本层没有任何预设映射，所有预设取用户级或部署默认。'
  }
  if (layer.status === 'invalid') {
    return '无法安全解析本层文件，条目表与编辑入口不渲染；修正文件后刷新恢复。'
  }
  const unknownIds = layer.entries.filter((entry) => !entry.known).length
  const unknownFields = layer.entries.reduce((total, entry) => total + entry.unknownKeys.length, 0)
  const clauses = [`该层共 ${layer.entries.length} 条`]
  if (unknownIds > 0) clauses.push(`${unknownIds} 个未知预设 id 被引擎忽略`)
  if (unknownFields > 0) clauses.push(`${unknownFields} 个未知字段保存时原样保留`)
  return `${clauses.join('，')}。`
}

/** One equal file card (用户级 / 项目级). */
function fileCard(layer) {
  const scope = layer.layer === 'user' ? '影响本机所有项目' : '仅当前数据根'
  let body
  if (layer.status === 'invalid') {
    body = noteBar({
      variant: 'error',
      badge: '文件状态',
      html: `文件非法（JSON 解析失败或已知字段不合法）：<code>${esc(layer.path)}</code> —— ${esc(layer.error)}。引擎拉起时会拒绝，页面不把它当空配置静默展示；修正文件后才可编辑本层。`,
    })
  } else if (layer.status === 'missing') {
    const action = layer.layer === 'user'
      ? `<p class="preset-hint">${esc(USER_MISSING_ACTION)}</p>`
      : ''
    body = `<div class="empty-state"><div class="es-title">${layer.layer === 'user' ? '用户级文件不存在' : '项目级文件不存在'}</div><div class="es-row"><span class="es-key">事实</span><span class="es-fact">${esc(layerSummary(layer))}</span></div><div class="es-row"><span class="es-key">原因</span><span class="es-fact">${layer.layer === 'user' ? '尚未在本机建立用户级默认模型。' : '当前数据根尚未建立项目级默认模型。'}</span></div><div class="es-row"><span class="es-key">行动</span><span class="es-fact">选择要写入本层的预设并保存；只会写入你提交的条目。</span></div></div>${action}`
  } else {
    const rows = layer.entries
      .map((entry) => `<tr><td><span class="preset-id">${esc(entry.presetId)}</span></td><td>${entryCellHtml(entry)}</td></tr>`)
      .join('')
    const table = layer.entries.length === 0
      ? '<div class="table-wrap"><table class="data-table preset-table preset-mini-table"><thead><tr><th>预设</th><th>值</th></tr></thead><tbody><tr class="table-empty"><td colspan="2">该层暂无条目</td></tr></tbody></table></div>'
      : `<div class="table-wrap"><table class="data-table preset-table preset-mini-table"><thead><tr><th>预设</th><th>值</th></tr></thead><tbody>${rows}</tbody></table></div>`
    body = `<div class="preset-filebar-table">${table}</div>`
  }
  return `<div class="preset-filebar" data-layer="${esc(layer.layer)}">
  <div class="preset-filebar-head"><span class="preset-filebar-title">${layer.layer === 'user' ? '用户级' : '项目级'}</span><span class="badge badge-info">${scope}</span>${fileStatusBadge(layer)}</div>
  <div class="preset-filebar-path"><code>${esc(layer.path)}</code></div>
  ${body}
  <div class="preset-filebar-note">${esc(layerSummary(layer))}</div>
</div>`
}

/** The source cell of one merged row (dot + layer + the override/absence fact). */
function sourceHtml(row) {
  if (row.kind === 'unconfigured') {
    return '<span class="source-line"><span class="chip">两层均无条目</span><span class="preset-override">跟随部署默认</span></span>'
  }
  const swatch = row.sourceLayer === 'project' ? 'var(--ops-deepseek-500)' : 'var(--ops-neutral-400)'
  const notes = []
  if (row.sourceLayer === 'project') {
    if (row.kind === 'default') notes.push('项目级显式 default')
    if (row.userEntryOverridden) notes.push(row.userKind === 'default' ? '覆盖用户级（用户级为 default）' : '覆盖用户级')
  } else {
    notes.push('项目级未配置')
  }
  const noteHtml = notes.map((note) => `<span class="preset-override">${esc(note)}</span>`).join('')
  return `<span class="source-line"><span class="chip"><span class="chip-swatch" style="background:${swatch}"></span>${row.sourceLayer === 'project' ? '项目级' : '用户级'}</span>${noteHtml}</span>`
}

/** The effective-value cell of one merged row. */
function effectiveHtml(row) {
  if (row.kind === 'unconfigured') return '<span class="route route-unset">跟随部署默认</span>'
  if (row.kind === 'default') return routeHtml(DEFAULT_SENTINEL)
  return routeHtml(row.value)
}

/** The merged table — one row per known preset plus its empty editor row. */
function mergedTable(merged) {
  if (!merged.available) {
    const layerName = merged.blockedLayer === 'user' ? '用户级' : '项目级'
    return `<div class="table-wrap preset-wrap">${noteBar({
      variant: 'error',
      badge: '合并视图不可用',
      html: `合并视图不可用：${layerName}文件非法（<code>${esc(merged.blockedBy)}</code>）——修正文件后刷新恢复；不把非法文件当空配置参与合并。`,
    })}</div>`
  }
  const rows = merged.rows.map((row) => {
    const editorId = `a-editor-${row.presetId}`
    const effectiveKind = row.kind === 'unconfigured' ? 'unconfigured' : row.kind === 'default' ? 'default' : 'route'
    return `<tr data-preset="${esc(row.presetId)}" data-source="${row.sourceLayer === null ? 'none' : esc(row.sourceLayer)}" data-effective-kind="${esc(effectiveKind)}">
<td><span class="preset-id">${esc(row.presetId)}</span><span class="preset-role">${esc(PRESET_ROLES[row.presetId] ?? '')}</span></td>
<td data-cell="effective">${effectiveHtml(row)}</td>
<td>${sourceHtml(row)}</td>
<td><button type="button" class="btn" data-act="toggle-editor" data-editor="${esc(editorId)}" data-preset="${esc(row.presetId)}" data-label="编辑" aria-expanded="false" disabled>编辑</button></td>
</tr>
<tr class="preset-editor" id="${esc(editorId)}" data-client-editor="1" data-preset="${esc(row.presetId)}" hidden><td colspan="4"></td></tr>`
  }).join('\n')
  return `<div class="table-wrap preset-wrap"><table class="data-table preset-table"><thead><tr><th>预设</th><th>有效值</th><th>来源</th><th>操作</th></tr></thead><tbody>
${rows}
</tbody></table></div>`
}

/** The editor template: two equal layers, each saved on its own. */
function editorTemplate() {
  const layerBlock = (layer, label) => `<fieldset class="preset-layer-edit" data-layer-edit="${layer}">
<legend class="preset-legend"><span class="preset-layer-name">${label}</span><code class="preset-legend-id"></code></legend>
<div class="preset-layer-file"><code class="preset-layer-path"></code><span class="preset-layer-status badge badge-neutral"></span></div>
<div class="preset-mode" role="radiogroup" aria-label="${label}取值方式"><label class="preset-radio"><input type="radio" value="route" data-mode-input> 指定路由</label><label class="preset-radio"><input type="radio" value="default" data-mode-input> 跟随部署默认（"default"）</label></div>
<div class="preset-route-fields" data-route-fields>
  <div class="config-field"><label class="config-label">provider</label><input class="config-input" data-f="provider" spellcheck="false"><span class="preset-hint">非空字符串</span></div>
  <div class="config-field"><label class="config-label">model</label><input class="config-input" data-f="model" spellcheck="false"><span class="preset-hint">非空字符串，须为宿主活模型目录内可解析的路由</span></div>
  <div class="config-field"><label class="config-label">reasoningEffort</label><input class="config-input" data-f="reasoningEffort" spellcheck="false"><span class="preset-hint">可选；填写后须非空</span></div>
  <div class="preset-fallback"><span class="preset-fallback-title">兜底 fallback（可选，主路由不可用时引擎按它拉起）</span>
    <div class="config-field"><label class="config-label">fallback.provider</label><input class="config-input" data-f="fallback.provider" spellcheck="false"><span class="preset-hint">填写则需 provider + model 同时填写</span></div>
    <div class="config-field"><label class="config-label">fallback.model</label><input class="config-input" data-f="fallback.model" spellcheck="false"><span class="preset-hint">非空字符串</span></div>
    <div class="config-field"><label class="config-label">fallback.reasoningEffort</label><input class="config-input" data-f="fallback.reasoningEffort" spellcheck="false"><span class="preset-hint">可选</span></div>
  </div>
</div>
<div class="preset-edit-actions"><button type="button" class="btn btn-primary" data-act="save-layer">保存${label}</button><button type="button" class="btn btn-danger" data-act="remove-entry" hidden>移除该层条目</button><span class="preset-hint">保存后下一次拉起新会话即生效（无需重启 DSH）；文件内其它条目与未知键原样保留。</span></div>
<div class="preset-note" data-note aria-live="polite"></div>
</fieldset>`
  return `<template id="preset-editor-template">
<div class="preset-editor" data-editor>
  <div class="preset-editor-head"><span class="preset-edit-title">编辑 <code class="preset-edit-id"></code> · <span class="preset-edit-role"></span></span><span class="preset-hint">两层对等：各自保存、各自生效；项目级同键入整体覆盖用户级</span></div>
  <div class="preset-editor-grid">
    ${layerBlock('user', '用户级')}
    ${layerBlock('project', '项目级')}
  </div>
</div>
</template>`
}

/** Known entry value for one layer, or null when the layer has no such entry. */
function layerEntryValue(layer, presetId) {
  if (layer.status !== 'valid') return null
  const entry = layer.entries.find((candidate) => candidate.presetId === presetId && candidate.known)
  return entry === undefined ? null : entry.value
}

/** Island file state the client uses to prefill/badge each layer editor. */
function islandFile(layer) {
  return {
    path: layer.path,
    state: layer.status === 'valid' ? 'present' : layer.status === 'invalid' ? 'invalid' : 'missing',
    count: layer.status === 'valid' ? layer.entries.filter((entry) => entry.known).length : 0,
  }
}

/**
 * The data island + template the client needs. JSON is injected as
 * `application/json` with `<` escaped, so no file-provided string can close the
 * script tag; QA text windows strip scripts, keeping the merged table clean.
 */
function dataIsland(presetModels) {
  const rowsById = new Map(presetModels.merged.rows.map((row) => [row.presetId, row]))
  const payload = {
    files: { user: islandFile(presetModels.user), project: islandFile(presetModels.project) },
    presets: presetModels.knownPresetIds.map((presetId) => {
      const row = rowsById.get(presetId)
      return {
        id: presetId,
        role: PRESET_ROLES[presetId] ?? '',
        user: layerEntryValue(presetModels.user, presetId),
        project: layerEntryValue(presetModels.project, presetId),
        value: row !== undefined && row.kind === 'pinned' ? row.value : row !== undefined && row.kind === 'default' ? DEFAULT_SENTINEL : null,
        source: row === undefined ? 'none' : row.sourceLayer === null ? 'none' : row.sourceLayer,
      }
    }),
  }
  const json = JSON.stringify(payload).replace(/</g, '\\u003c')
  return `<script type="application/json" id="preset-models-data">${json}</script>`
}

/**
 * Render the whole module body (called by views/config.mjs moduleExtras).
 * @param {{knownPresetIds: string[], user: object, project: object, merged: object}} presetModels
 */
export function renderPresetModelsPanels(presetModels) {
  const notes = [
    noteBar({
      variant: 'info',
      badge: '生效口径',
      html: '生效优先级 项目级 → 用户级 → 跟随部署默认（不做字段级合并）；模型是否可用以引擎拉起时的 fail-loud 报错为准，本页只做格式校验。',
    }),
    noteBar({
      variant: 'info',
      badge: '三态口径',
      html: '已配置 = 取自该层条目（项目级同键入整体覆盖用户级）；<code>default</code> = 该层显式要求跟随部署默认；未配置（两层均无条目）= 跟随部署默认。来源列据此标注。',
    }),
  ].join('')
  const filebars = `<div class="preset-filebars">${fileCard(presetModels.user)}${fileCard(presetModels.project)}</div>`
  const sectionHead = '<div class="section-head"><h2>合并有效值视图</h2><span class="section-note">10 个已知预设 · 有效值 = 项目级 &gt; 用户级 &gt; 跟随部署默认；点「编辑」就地改两层，分别保存</span></div>'
  const foot = '<div class="panel-foot">状态口径：有效值 = 引擎实际生效的条目；<code>default</code> = 该层显式要求跟随部署默认；两层均无条目 = 跟随部署默认。空值与非法输入在保存时被 422 拒绝，原文件字节不变。两层各自独立编辑、独立保存；项目级同键覆盖用户级是整体替换，不做字段级合并。无 JS 时表格与两分区只读可读，编辑按钮不可用（保存需启用 JavaScript）。</div>'
  return `${notes}${filebars}${sectionHead}${mergedTable(presetModels.merged)}${foot}${editorTemplate()}${dataIsland(presetModels)}`
}