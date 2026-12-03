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
import { DEFAULT_SENTINEL, PRESET_CUSTOM_SENTINEL } from '../preset-models.mjs'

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

/** The four enum+custom fields, in DOM order. */
const PICK_FIELDS = ['provider', 'model', 'fallback.provider', 'fallback.model']

/** Source key → display label (the candidates payload carries the same labels). */
const SOURCE_LABELS = { dsh: 'DSH', opencode: 'OpenCode', claude: 'Claude Code' }

/** Per-source "已读取" detail clause (which whitelisted shape produced the ids). */
const SOURCE_READ_NOTES = {
  dsh: 'patch 层 settings 段；DSH_HOME 解析出的 profile 为 web',
  opencode: 'provider.&lt;id&gt;.models.&lt;modelId&gt;',
  claude: 'env.ANTHROPIC_DEFAULT_HAIKU_MODEL / SONNET / OPUS；provider 为推断值 anthropic',
}

/** Total model count of one source (for the「已读取 N 个 provider / M 个模型」line). */
function modelCountOf(source) {
  return source.providers.reduce((total, provider) => total + provider.models.length, 0)
}

/** Status badge of one candidate source (colour dot + wording, never colour alone). */
function sourceStatusBadge(source) {
  const dot = source.status === 'ok' ? 'dot-success' : source.status === 'empty' ? 'dot-warn' : source.status === 'missing' ? 'dot-neutral' : 'dot-error'
  const label = source.status === 'ok' ? '已读取' : source.status === 'empty' ? '文件存在 · 无候选' : source.status === 'missing' ? '文件不存在' : '读取或解析失败'
  return `<span class="badge badge-neutral"><span class="dot ${dot}" aria-hidden="true"></span>${esc(label)}</span>`
}

/** The one-sentence detail of a source row (four states never impersonate). */
function sourceDetail(source) {
  if (source.status === 'ok') {
    const note = SOURCE_READ_NOTES[source.key] === undefined ? '' : `（${SOURCE_READ_NOTES[source.key]}）`
    return `已读取 ${source.providers.length} 个 provider · ${modelCountOf(source)} 个模型${note}。`
  }
  if (source.status === 'empty') {
    return source.note === ''
      ? '文件存在 · 无候选（文件已读取，但没有可枚举的 provider）。'
      : `文件存在 · 无候选 —— ${source.note}。`
  }
  if (source.status === 'missing') {
    return '文件不存在（工具未安装或尚未配置）。该来源不可用，编辑器照常可用（自定义手输）。'
  }
  return `读取或解析失败（${source.reason ?? 'error'}）：该来源不可用；错误信息只含路径与解析错误类型，不含文件内容片段。`
}

/**
 * The candidate-source strip (SSR, readable without JavaScript). Every row shows
 * label + absolute path + status word + detail, so an operator can tell「patch
 * 层为空」from「文件不存在」from「解析失败」at a glance.
 */
function sourcesStrip(candidates) {
  const rows = candidates.sources
    .map((source) => `<li class="preset-source" data-source-key="${esc(source.key)}">
      <div class="preset-source-line"><span class="preset-source-name">${esc(source.label)}</span>${sourceStatusBadge(source)}<code class="preset-source-path">${esc(source.path)}</code></div>
      <div class="preset-source-detail">${sourceDetail(source)}</div>
    </li>`)
    .join('')
  return `<section class="preset-sources" aria-labelledby="preset-sources-title">
  <div class="preset-sources-head"><h3 class="preset-sources-title" id="preset-sources-title">模型候选来源</h3><span class="preset-hint">只读 · 枚举候选取自本机 agent 静态配置文件；本页不写入这些文件</span></div>
  <ul class="preset-source-list">${rows}</ul>
  <div class="preset-sources-foot">来源缺失、无权限或解析失败时，该来源标为不可用，编辑器照常可用（退化为「自定义」手输），不阻断保存；非 DSH 路由 id 的候选可选择、可保存，拉起时以引擎校验为准。同一 provider / model 出现在多个来源时合并为一项并列出全部来源。</div>
</section>`
}

/** Label of one source key (fallback: the key itself). */
function sourceLabelOf(key) {
  return SOURCE_LABELS[key] ?? key
}

/** One source's provider `<option>` list for the enum control. */
function providerOptionsOfSource(candidates, source) {
  if (source.status !== 'ok') {
    const hint = source.status === 'empty'
      ? `（文件存在 · 无候选${source.note === '' ? '' : `：${source.note}`}）`
      : source.status === 'missing'
        ? '（文件不存在，该来源不可用）'
        : `（读取或解析失败：${source.reason ?? 'error'}）`
    return `<option value="" disabled>${esc(hint)}</option>`
  }
  const options = []
  for (const provider of candidates.providers) {
    if (provider.sources[0] !== source.key) continue
    const alsoSeen = provider.sources.length > 1
      ? `（亦见于 ${provider.sources.slice(1).map(sourceLabelOf).join(' / ')}）`
      : ''
    const nonDsh = provider.nonDsh ? ' data-non-dsh="1"' : ''
    const inferred = provider.inferredProvider ? ' data-inferred="1"' : ''
    options.push(`<option value="${esc(provider.id)}" data-sources="${esc(provider.sources.join(','))}"${nonDsh}${inferred}>${esc(provider.id)}${esc(alsoSeen)}</option>`)
  }
  return options.join('')
}

/** The provider enum's SSR options (client rebuilds the identical list). */
function providerOptionsHtml(candidates) {
  const groups = []
  for (const source of candidates.sources) {
    const options = providerOptionsOfSource(candidates, source)
    if (options === '') continue
    groups.push(`<optgroup label="${esc(source.label)}">${options}</optgroup>`)
  }
  groups.push(`<option value="${PRESET_CUSTOM_SENTINEL}" data-custom>自定义…（手输任意值，仅格式校验）</option>`)
  return groups.join('')
}

/** The model enum's SSR options (per-provider options are a client concern). */
function modelOptionsHtml(placeholder) {
  return `<option value="">${esc(placeholder)}</option><option value="${PRESET_CUSTOM_SENTINEL}" data-custom>自定义…（手输任意值，仅格式校验）</option>`
}

/**
 * One「枚举 + 自定义」field: a native grouped `<select>` (always present, so a
 * custom value can be switched back to a candidate) plus the existing
 * `[data-f]` text input the client reveals in custom mode. `reasoningEffort`
 * stays a plain text field — it is not in this requirement's enum scope.
 */
function pickFieldHtml(field, label, hint, optionsHtml) {
  return `<div class="config-field preset-pick">
  <label class="config-label" data-f-label="${esc(field)}">${esc(label)}</label>
  <div class="preset-pick-controls">
    <select class="config-input preset-pick-select" data-f-select="${esc(field)}">${optionsHtml}</select>
    <input class="config-input preset-pick-custom" data-f="${esc(field)}" data-custom-input placeholder="手输 ${esc(label)}" spellcheck="false" hidden>
  </div>
  <span class="preset-pick-src" data-enum-hint="${esc(field)}"></span>
  <span class="preset-hint">${esc(hint)}</span>
</div>`
}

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
    return '无法安全解析本层文件，条目表与行内编辑入口不渲染；用「修复原文」就地修复后刷新恢复。'
  }
  const unknownIds = layer.entries.filter((entry) => !entry.known).length
  const unknownFields = layer.entries.reduce((total, entry) => total + entry.unknownKeys.length, 0)
  const clauses = [`该层共 ${layer.entries.length} 条`]
  if (unknownIds > 0) clauses.push(`${unknownIds} 个未知预设 id 被引擎忽略`)
  if (unknownFields > 0) clauses.push(`${unknownFields} 个未知字段保存时原样保留`)
  return `${clauses.join('，')}。`
}

/** The raw-editor entry label, by that layer's current file state. */
function rawEntryLabel(layer) {
  if (layer.status === 'invalid') return '修复原文'
  if (layer.status === 'missing') return '新建原文'
  return '编辑原文'
}

/** One equal file card (用户级 / 项目级). */
function fileCard(layer) {
  const scope = layer.layer === 'user' ? '影响本机所有项目' : '仅当前数据根'
  let body
  if (layer.status === 'invalid') {
    body = noteBar({
      variant: 'error',
      badge: '文件状态',
      html: `文件非法（JSON 解析失败或已知字段不合法）：<code>${esc(layer.path)}</code> —— ${esc(layer.error)}。引擎拉起时会拒绝，页面不把它当空配置静默展示；行内编辑仍只读，可用「修复原文」就地修复（应用时校验，非法不落盘）。`,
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
  <div class="preset-filebar-head"><span class="preset-filebar-title">${layer.layer === 'user' ? '用户级' : '项目级'}</span><span class="badge badge-info">${scope}</span>${fileStatusBadge(layer)}<button type="button" class="btn btn-ghost preset-raw-btn" data-act="toggle-raw" data-layer-raw="${esc(layer.layer)}" disabled>${rawEntryLabel(layer)}</button></div>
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
function editorTemplate(candidates) {
  const providerOptions = providerOptionsHtml(candidates)
  const layerBlock = (layer, label) => `<fieldset class="preset-layer-edit" data-layer-edit="${layer}">
<legend class="preset-legend"><span class="preset-layer-name">${label}</span><code class="preset-legend-id"></code></legend>
<div class="preset-layer-file"><code class="preset-layer-path"></code><span class="preset-layer-status badge badge-neutral"></span></div>
<div class="preset-mode" role="radiogroup" aria-label="${label}取值方式"><label class="preset-radio"><input type="radio" value="route" data-mode-input> 指定路由</label><label class="preset-radio"><input type="radio" value="default" data-mode-input> 跟随部署默认（"default"）</label></div>
<div class="preset-route-fields" data-route-fields>
  ${pickFieldHtml('provider', 'provider', '选择候选即回填；不在候选中的现值保留为「自定义…」手输（仅格式校验）。', providerOptions)}
  ${pickFieldHtml('model', 'model', '随 provider 联动：只列该 provider 的候选模型；provider 为自定义时自动切为手输。', modelOptionsHtml('选择 model…'))}
  <div class="config-field"><label class="config-label">reasoningEffort</label><input class="config-input" data-f="reasoningEffort" spellcheck="false"><span class="preset-hint">可选；填写后须非空（本需求不改其取值方式）</span></div>
  <div class="preset-fallback"><span class="preset-fallback-title">兜底 fallback（可选，主路由不可用时引擎按它拉起）</span>
    ${pickFieldHtml('fallback.provider', 'fallback.provider', '填写则 provider + model 需成对；候选与主路由取自同一组来源。', providerOptions)}
    ${pickFieldHtml('fallback.model', 'fallback.model', '随 fallback.provider 联动；provider 为自定义时自动切为手输。', modelOptionsHtml('选择 model…'))}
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

/** The raw-editor shell (cloned per open; `data-layer-raw` is set by the client). */
function rawEditorTemplate() {
  return `<template id="preset-raw-template">
<form class="preset-raw" data-raw data-layer-raw="" novalidate>
  <div class="preset-raw-head">
    <span class="preset-raw-title">编辑原文 · <span class="preset-raw-layer-name"></span></span>
    <span class="badge badge-info preset-raw-scope"></span>
    <span class="badge badge-neutral preset-raw-status"></span>
    <button type="button" class="btn btn-ghost preset-raw-close" data-act="raw-close">收起</button>
  </div>
  <div class="preset-raw-meta"><code class="preset-raw-path"></code><span class="preset-hint preset-raw-effect"></span></div>
  <div class="preset-raw-tools">
    <span class="preset-hint">应用时依次校验 JSON 语法 → 引擎单源解析器语义；错误拒绝落盘（原文件字节不变），警告不阻断但应用前可见。写入格式 2 空格缩进 + 尾换行，仅写本文件。</span>
    <button type="button" class="btn" data-act="raw-reload">重新载入磁盘原文</button>
  </div>
  <div class="preset-raw-editor">
    <pre class="preset-raw-gutter" aria-hidden="true"></pre>
    <textarea class="preset-raw-text" data-raw-input spellcheck="false" wrap="off" aria-label="preset-models.json 原文"></textarea>
  </div>
  <div class="preset-raw-feedback" data-raw-note aria-live="polite">
    <div data-raw-errors></div>
    <div data-raw-warnings></div>
  </div>
  <div class="preset-raw-actions">
    <button type="button" class="btn" data-act="raw-validate">校验</button>
    <button type="button" class="btn btn-primary" data-act="raw-apply">应用</button>
    <button type="button" class="btn btn-ghost" data-act="raw-cancel">取消</button>
    <span class="preset-hint">应用成功后会整页刷新；文件在编辑期间被改（行内保存 / 另一标签页）会拒绝并提示重新加载。内容上限 8 KB。</span>
  </div>
  <div class="preset-raw-warn-actions" data-raw-warn-actions hidden>
    <button type="button" class="btn btn-primary" data-act="raw-apply-confirm">仍然应用</button>
    <button type="button" class="btn" data-act="raw-warn-back">返回编辑</button>
    <span class="preset-hint">警告不阻断应用；确认后按提交内容写入，引擎会忽略这些键。</span>
  </div>
</form>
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
    // Enum candidates (read-only projection) + the raw editor's prefill/baseline.
    candidates: presetModels.candidates,
    raw: presetModels.raw,
  }
  const json = JSON.stringify(payload).replace(/</g, '\\u003c')
  return `<script type="application/json" id="preset-models-data">${json}</script>`
}

/**
 * Render the whole module body (called by views/config.mjs moduleExtras).
 * @param {{knownPresetIds: string[], candidates: object, raw: object, user: object, project: object, merged: object}} presetModels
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
  const rawSlot = '<div class="preset-raw-slot" id="preset-raw-slot" hidden></div>'
  const sectionHead = '<div class="section-head"><h2>合并有效值视图</h2><span class="section-note">10 个已知预设 · 有效值 = 项目级 &gt; 用户级 &gt; 跟随部署默认；点「编辑」逐条改（枚举选择、无需手输），或在上方文件卡「编辑原文」整份改</span></div>'
  const foot = '<div class="panel-foot">状态口径：有效值 = 引擎实际生效的条目；<code>default</code> = 该层显式要求跟随部署默认；两层均无条目 = 跟随部署默认。空值与非法输入在保存时被 422 拒绝，原文件字节不变。两层各自独立编辑、独立保存；项目级同键覆盖用户级是整体替换，不做字段级合并。原文编辑器与行内编辑共用同一解析器镜像校验；行内保存后整页刷新，原文编辑器随刷新重载。无 JS 时表格与两分区只读可读，编辑与原文入口不可用（保存需启用 JavaScript）。</div>'
  return `${notes}${filebars}${rawSlot}${sourcesStrip(presetModels.candidates)}${sectionHead}${mergedTable(presetModels.merged)}${foot}${editorTemplate(presetModels.candidates)}${rawEditorTemplate()}${dataIsland(presetModels)}`
}
