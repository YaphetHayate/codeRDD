// Dashboard behaviours. Everything visible is rendered server-side; this file
// only adds interaction: theme, hero collapse, refresh, shortcuts, path copy,
// row navigation and the miss-query detail filter (UX §6).
//
// Loaded as a module (layout.mjs) so this top level is the script scope: no
// wrapper IIFE is needed and nothing leaks onto `window`.
var THEME_KEY = 'ops-dashboard:theme'
var HERO_KEY = 'ops-dashboard:hero-collapsed'
var REFRESH_HIGHLIGHT_MS = 600
var SHORTCUT_ROUTES = ['/', '/requirements', '/exploration', '/hit-rate', '/quality', '/tips', '/goal-trees', '/config']

function readStorage(key) {
  try {
    return window.localStorage.getItem(key)
  } catch (error) {
    return null
  }
}

function writeStorage(key, value) {
  try {
    window.localStorage.setItem(key, value)
  } catch (error) {
    /* private mode: remembering is a nicety, not a requirement */
  }
}

// ── theme ────────────────────────────────────────────────────────────
function currentTheme() {
  return document.documentElement.getAttribute('data-theme') === 'dark' ? 'dark' : 'light'
}

function applyTheme(theme) {
  document.documentElement.setAttribute('data-theme', theme)
  var button = document.getElementById('ops-theme')
  if (button !== null) {
    button.setAttribute('aria-pressed', theme === 'dark' ? 'true' : 'false')
    var label = button.querySelector('.btn-text')
    if (label !== null) label.textContent = theme === 'dark' ? '浅色' : '深色'
  }
}

function setupTheme() {
  var stored = readStorage(THEME_KEY)
  applyTheme(stored === 'dark' || stored === 'light' ? stored : currentTheme())
  var button = document.getElementById('ops-theme')
  if (button === null) return
  button.addEventListener('click', function () {
    var next = currentTheme() === 'dark' ? 'light' : 'dark'
    applyTheme(next)
    writeStorage(THEME_KEY, next)
  })
}

// ── hero collapse (remembered) ───────────────────────────────────────
function applyHeroCollapsed(collapsed) {
  var hero = document.getElementById('ops-hero')
  var toggle = document.getElementById('ops-hero-toggle')
  if (hero === null) return
  hero.classList.toggle('is-collapsed', collapsed)
  if (toggle !== null) toggle.setAttribute('aria-expanded', collapsed ? 'false' : 'true')
}

function setupHero() {
  applyHeroCollapsed(readStorage(HERO_KEY) === '1')
  var toggle = document.getElementById('ops-hero-toggle')
  if (toggle === null) return
  toggle.addEventListener('click', function () {
    var hero = document.getElementById('ops-hero')
    var collapsed = hero !== null && !hero.classList.contains('is-collapsed')
    applyHeroCollapsed(collapsed)
    writeStorage(HERO_KEY, collapsed ? '1' : '0')
  })
}

// ── sidebar collapse (session only) ──────────────────────────────────
function toggleSidebar() {
  var app = document.getElementById('ops-app')
  if (app !== null) app.classList.toggle('is-sidebar-collapsed')
}

// ── refresh: re-fetch this view, swap <main>, flash freshness ────────
function flashFreshness() {
  var freshness = document.getElementById('ops-freshness')
  if (freshness === null) return
  freshness.classList.add('is-flash')
  window.setTimeout(function () {
    freshness.classList.remove('is-flash')
  }, REFRESH_HIGHLIGHT_MS)
}

/** Swap the freshly fetched <main> and freshness strip into the live document. */
function swapRefreshedContent(html) {
  var parser = new window.DOMParser()
  var next = parser.parseFromString(html, 'text/html')
  var main = document.getElementById('ops-main')
  var incoming = next.getElementById('ops-main')
  if (main !== null && incoming !== null) {
    main.innerHTML = incoming.innerHTML
    bindContent(main)
  }
  var nextFresh = next.getElementById('ops-freshness')
  var freshness = document.getElementById('ops-freshness')
  if (nextFresh !== null && freshness !== null) {
    freshness.innerHTML = nextFresh.innerHTML
    freshness.setAttribute('data-at', nextFresh.getAttribute('data-at') || '')
  }
  flashFreshness()
}

/** Loading state of the refresh button (start = true, finish = false). */
function setRefreshBusy(button, label, busy) {
  button.disabled = busy
  if (busy) {
    button.setAttribute('aria-busy', 'true')
    button.classList.add('is-loading')
  } else {
    button.removeAttribute('aria-busy')
    button.classList.remove('is-loading')
  }
  if (label !== null) label.textContent = busy ? '刷新中' : '刷新'
}

function refreshView() {
  var button = document.getElementById('ops-refresh')
  if (button === null || button.disabled) return
  var label = button.querySelector('.btn-text')
  setRefreshBusy(button, label, true)
  window
    .fetch(window.location.pathname + window.location.search, { cache: 'no-store' })
    .then(function (response) {
      if (!response.ok) throw new Error('HTTP ' + response.status)
      return response.text()
    })
    .then(swapRefreshedContent)
    .catch(function (error) {
      showRefreshError(error.message)
    })
    .then(function () {
      setRefreshBusy(button, label, false)
    })
}

function showRefreshError(detail) {
  var main = document.getElementById('ops-main')
  if (main === null) return
  var bar = document.createElement('div')
  bar.className = 'note-bar note-error'
  var text = document.createElement('span')
  text.className = 'note-text'
  text.textContent = '无法连接到看板服务或取数失败（' + detail + '）。其余数据域不受影响。'
  var retry = document.createElement('button')
  retry.type = 'button'
  retry.className = 'btn'
  retry.textContent = '重试'
  retry.addEventListener('click', function () {
    bar.remove()
    refreshView()
  })
  bar.appendChild(text)
  bar.appendChild(retry)
  main.insertBefore(bar, main.firstChild)
}

function setupRefresh() {
  var button = document.getElementById('ops-refresh')
  if (button !== null) button.addEventListener('click', refreshView)
}

// ── project switcher (runtime data-root switch, UX §3.3) ─────────────
var SWITCH_FLASH_KEY = 'ops-dashboard:switch-flash'
var SWITCH_RELOAD_MS = 800
var SWITCH_LANDING_ROUTE = '/overview'
var isPickDegraded = false // a failed dialog keeps the browse button off until reload
var isSwitcherBusy = false // single-flight: at most one switch action in flight

function readSession(key) {
  try {
    return window.sessionStorage.getItem(key)
  } catch (error) {
    return null
  }
}

function writeSession(key, value) {
  try {
    window.sessionStorage.setItem(key, value)
  } catch (error) {
    /* the flash is a nicety: reload still lands on the new root */
  }
}

function switcherEls() {
  return {
    toggle: document.getElementById('ops-project-switch'),
    panel: document.getElementById('ops-project-panel'),
    list: document.getElementById('ops-project-list'),
    pick: document.getElementById('ops-project-pick'),
    path: document.getElementById('ops-project-path'),
    apply: document.getElementById('ops-project-apply'),
    note: document.getElementById('ops-project-note'),
    close: document.getElementById('ops-project-close'),
  }
}

/** Home feedback/entry elements — same functions, different note/pick ids. */
function homeEls() {
  return {
    toggle: null,
    panel: null,
    list: null,
    pick: document.getElementById('ops-home-pick'),
    path: null,
    apply: null,
    note: document.getElementById('ops-home-note'),
    close: null,
  }
}

/** Full current-root path as the server rendered it (panel chip or topbar chip). */
function currentRootText(els) {
  if (els.panel !== null) {
    var chip = els.panel.querySelector('.switcher-current code')
    if (chip !== null && chip !== undefined) return chip.textContent
  }
  var root = document.querySelector('.root-chip code')
  return root === null || root === undefined ? '' : root.textContent
}

function focusEl(element) {
  if (element !== null && element !== undefined && typeof element.focus === 'function') element.focus()
}

function setBtnLabel(button, text) {
  var label = button === null ? null : button.querySelector('.btn-text')
  if (label !== null && label !== undefined) label.textContent = text
}

/** Panel note area: at most one note, replaced in place; text only via textContent. */
function showSwitcherNote(els, kind, text) {
  if (els.note === null) return
  els.note.textContent = ''
  var bar = document.createElement('div')
  bar.className = 'note-bar note-' + kind + ' switcher-note'
  var span = document.createElement('span')
  span.className = 'note-text'
  var cut = text.indexOf('。')
  if (cut > 0) {
    var lead = document.createElement('b')
    lead.textContent = text.slice(0, cut + 1)
    span.appendChild(lead)
    span.appendChild(document.createTextNode(text.slice(cut + 1)))
  } else {
    span.textContent = text
  }
  bar.appendChild(span)
  els.note.appendChild(bar)
}

/** Busy lock: every switch control disabled while a switch action is in flight. */
function setSwitcherBusy(els, busy, pickLabel) {
  if (els.pick !== null) {
    els.pick.disabled = busy || isPickDegraded
    if (busy) els.pick.setAttribute('aria-busy', 'true')
    else els.pick.removeAttribute('aria-busy')
    setBtnLabel(els.pick, busy ? pickLabel : '浏览目录选择…')
  }
  if (els.path !== null) els.path.disabled = busy
  if (els.apply !== null) {
    els.apply.disabled = busy
    if (busy) els.apply.setAttribute('aria-busy', 'true')
    else els.apply.removeAttribute('aria-busy')
    setBtnLabel(els.apply, busy ? '校验中…' : '校验并切换')
  }
  // Project rows/cards are switches too (single flight): disable every reachable
  // [data-project-path] button; unreachable ones stay disabled after the release.
  var projectButtons = document.querySelectorAll('button[data-project-path]')
  for (var index = 0; index < projectButtons.length; index += 1) {
    var button = projectButtons[index]
    button.disabled = busy || button.getAttribute('aria-disabled') === 'true'
  }
}

/** Unpack a control-plane response body into { status, payload } for handlers. */
function readControlResponse(response) {
  return response.json().then(function (payload) {
    return { status: response.status, payload: payload }
  })
}

/** Submit one candidate path — the paste fallback shares this exact channel. */
function submitSwitchPath(els, path) {
  isSwitcherBusy = true
  setSwitcherBusy(els, true, '校验中…')
  window
    .fetch('/api/project/switch', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ path: path }),
    })
    .then(readControlResponse)
    .then(function (result) {
      handleSwitchResult(els, result)
    })
    .catch(function (error) {
      isSwitcherBusy = false
      setSwitcherBusy(els, false)
      showSwitcherNote(els, 'error', '请求失败（' + error.message + '）。数据根保持不变，可重试或改用手动输入路径。')
    })
}

function handleSwitchResult(els, result) {
  var payload = result.payload
  if (payload !== null && payload !== undefined && payload.ok === true) {
    showSwitcherNote(els, 'success', '校验通过，已切换到 ' + payload.projectRoot + '，正在进入该项目的六域总览…')
    writeSession(SWITCH_FLASH_KEY, JSON.stringify({ from: payload.previousRoot, to: payload.projectRoot }))
    window.setTimeout(function () {
      window.location.href = SWITCH_LANDING_ROUTE
    }, SWITCH_RELOAD_MS)
    return
  }
  isSwitcherBusy = false
  setSwitcherBusy(els, false)
  var message =
    payload !== null && payload !== undefined && typeof payload.message === 'string'
      ? payload.message
      : '切换失败（HTTP ' + result.status + '）。数据根保持不变。'
  showSwitcherNote(els, 'error', message)
}

/** Browse: ask the server to open the native Windows directory dialog. */
function startPick(els) {
  if (isSwitcherBusy || isPickDegraded) return
  isSwitcherBusy = true
  setSwitcherBusy(els, true, '等待选择…')
  showSwitcherNote(els, 'info', '已在桌面弹出目录选择窗口。请切换到该窗口选定项目目录；直接关闭弹窗即取消，数据根不变。')
  window
    .fetch('/api/project/pick', { method: 'POST' })
    .then(readControlResponse)
    .then(function (result) {
      handlePickResult(els, result)
    })
    .catch(function (error) {
      degradePick(els, '网络或服务错误：' + error.message)
    })
}

function handlePickResult(els, result) {
  var payload = result.payload
  if (payload !== null && payload !== undefined && payload.ok === true && typeof payload.path === 'string' && payload.path !== '') {
    submitSwitchPath(els, payload.path) // seamless hand-off: picking → validating
    return
  }
  var code = payload === null || payload === undefined ? '' : payload.code
  var note = payload !== null && payload !== undefined && typeof payload.message === 'string' ? payload.message : ''
  if (code === 'canceled') {
    isSwitcherBusy = false
    setSwitcherBusy(els, false)
    showSwitcherNote(els, 'info', '已取消选择，数据根未变：' + currentRootText(els) + '。可重新浏览或粘贴路径。')
    return
  }
  if (code === 'busy') {
    isSwitcherBusy = false
    setSwitcherBusy(els, false)
    showSwitcherNote(els, 'info', note || '另一个目录选择正在进行中，请稍候。')
    return
  }
  degradePick(els, note || '失败（HTTP ' + result.status + '）')
}

/** Dialog failed / timed out / no desktop session: browse off, guide to manual input. */
function degradePick(els, reason) {
  isSwitcherBusy = false
  isPickDegraded = true
  setSwitcherBusy(els, false)
  showSwitcherNote(
    els,
    'error',
    '无法弹出目录选择窗口（' + reason + '）。可改用手动输入路径：顶栏「切换」→ 手动输入路径；校验规则与弹窗选择完全一致。'
  )
  focusEl(els.path)
}

/** Manual paste path: trim first; an empty value stays local (C15, no request). */
function submitManualPath(els) {
  if (isSwitcherBusy) return
  var value = els.path === null ? '' : String(els.path.value || '').trim()
  if (value === '') {
    showSwitcherNote(els, 'error', '请先输入项目路径（例如 D:\\work\\other-rdd-project）。')
    focusEl(els.path)
    return
  }
  submitSwitchPath(els, value)
}

/** First reachable project row in the panel (null when the list is empty). */
function firstProjectButton(list) {
  if (list === null || list === undefined) return null
  var buttons = list.querySelectorAll('button[data-project-path]')
  for (var index = 0; index < buttons.length; index += 1) {
    if (buttons[index].disabled !== true) return buttons[index]
  }
  return null
}

/** Opening the panel only reveals the list — it never asks for a directory. */
function openSwitcherPanel(els) {
  if (els.panel === null) return
  els.panel.hidden = false
  if (els.toggle !== null) els.toggle.setAttribute('aria-expanded', 'true')
  if (els.note !== null) els.note.textContent = ''
  var first = firstProjectButton(els.list)
  if (first !== null) focusEl(first)
  else if (isPickDegraded) focusEl(els.path)
  else focusEl(els.pick !== null ? els.pick : els.path)
}

function closeSwitcherPanel(els) {
  if (els.panel === null || els.panel.hidden) return
  els.panel.hidden = true
  if (els.toggle !== null) els.toggle.setAttribute('aria-expanded', 'false')
  focusEl(els.toggle)
}

function toggleSwitcherPanel(els) {
  if (els.panel === null) return
  if (els.panel.hidden) openSwitcherPanel(els)
  else closeSwitcherPanel(els)
}

function isSwitcherOpen() {
  var panel = document.getElementById('ops-project-panel')
  return panel !== null && !panel.hidden
}

/** Clicks outside the panel and its toggle collapse the panel. */
function switcherLightDismiss(target) {
  if (!isSwitcherOpen() || target === null) return
  var panel = document.getElementById('ops-project-panel')
  var toggle = document.getElementById('ops-project-switch')
  var inPanel = panel !== null && typeof panel.contains === 'function' && panel.contains(target)
  var inToggle = toggle !== null && typeof toggle.contains === 'function' && toggle.contains(target)
  if (!inPanel && !inToggle) closeSwitcherPanel(switcherEls())
}

function appendFlashCode(parent, value) {
  var code = document.createElement('code')
  code.textContent = value === undefined || value === null || value === '' ? '（未知）' : value
  parent.appendChild(code)
}

/** One-shot success flash after navigation (consumed from sessionStorage, UX C18). */
function renderSwitchFlash(slot, data) {
  var bar = document.createElement('div')
  bar.className = 'note-bar note-success switch-flash'
  bar.innerHTML =
    '<svg class="btn-icon" viewBox="0 0 24 24" width="16" height="16" fill="currentColor" aria-hidden="true"><path d="M9 16.2 4.8 12l-1.4 1.4L9 19 21 7l-1.4-1.4z"/></svg>'
  var text = document.createElement('span')
  text.className = 'note-text'
  text.appendChild(document.createTextNode('已切换项目：'))
  appendFlashCode(text, data.from)
  text.appendChild(document.createTextNode(' → '))
  appendFlashCode(text, data.to)
  text.appendChild(document.createTextNode('。正在进入该项目的六域总览。'))
  var close = document.createElement('button')
  close.type = 'button'
  close.className = 'btn'
  close.textContent = '关闭'
  close.addEventListener('click', function () {
    slot.hidden = true
    slot.textContent = ''
  })
  bar.appendChild(text)
  bar.appendChild(close)
  slot.textContent = ''
  slot.appendChild(bar)
  slot.hidden = false
}

function consumeSwitchFlash() {
  var slot = document.getElementById('ops-flash-slot')
  if (slot === null) return
  var raw = readSession(SWITCH_FLASH_KEY)
  if (raw === null) return
  try {
    window.sessionStorage.removeItem(SWITCH_FLASH_KEY)
  } catch (error) {
    /* best effort: a stale key only breaks the "once" promise, not the page */
  }
  var data = null
  try {
    data = JSON.parse(raw)
  } catch (error) {
    data = null
  }
  if (data === null || typeof data.to !== 'string') return
  renderSwitchFlash(slot, data)
}

/** Visible project name for busy notes (rows and cards share this). */
function projectNameOf(element, fallbackPath) {
  var nameEl = element.querySelector('.sr-name, .project-name')
  var text = nameEl === null || nameEl === undefined ? '' : String(nameEl.textContent || '')
  text = text.replace(/当前/g, '').replace(/不可达/g, '').trim()
  return text === '' ? fallbackPath : text
}

/** Activate one panel row: current row = enter overview, other row = switch. */
function activateProjectRow(els, row) {
  if (isSwitcherBusy || row.disabled === true) return
  var path = row.getAttribute('data-project-path')
  if (!path) return
  if (row.getAttribute('aria-current') === 'true') {
    window.location.href = SWITCH_LANDING_ROUTE
    return
  }
  showSwitcherNote(els, 'info', '正在切换到 ' + projectNameOf(row, path) + '…')
  submitSwitchPath(els, path)
}

/** Panel rows are bound once (the panel lives outside the refreshed <main>). */
function bindProjectList(els) {
  if (els.list === null) return
  var rows = els.list.querySelectorAll('button[data-project-path]')
  for (var index = 0; index < rows.length; index += 1) {
    bindProjectRow(els, rows[index])
  }
}

/** Bind one panel row (IIFE keeps the per-row element in its own closure). */
function bindProjectRow(els, row) {
  row.addEventListener('click', function () {
    activateProjectRow(els, row)
  })
}

/** Bind one home switch card (reachable non-current projects only). */
function bindSwitchCard(card) {
  if (card.getAttribute('data-bound') === '1') return
  card.setAttribute('data-bound', '1')
  card.addEventListener('click', function () {
    if (isSwitcherBusy || card.disabled === true) return
    var path = card.getAttribute('data-project-path')
    if (!path) return
    var els = homeEls()
    showSwitcherNote(els, 'info', '正在切换到 ' + projectNameOf(card, path) + '…')
    submitSwitchPath(els, path)
  })
}

/** Home bindings: the empty-state browse button + every switch card. */
function bindHome(scope) {
  if (scope === null || scope === undefined || typeof scope.querySelector !== 'function') return
  var pick = scope.querySelector('#ops-home-pick')
  if (pick !== null && pick !== undefined && pick.getAttribute('data-bound') !== '1') {
    pick.setAttribute('data-bound', '1')
    pick.addEventListener('click', function () {
      startPick(homeEls())
    })
  }
  var cards = typeof scope.querySelectorAll === 'function' ? scope.querySelectorAll('button.project-card[data-project-path]') : []
  for (var index = 0; index < cards.length; index += 1) {
    bindSwitchCard(cards[index])
  }
}

function setupProjectSwitcher() {
  var els = switcherEls()
  if (els.toggle === null || els.panel === null) return
  els.toggle.addEventListener('click', function () {
    toggleSwitcherPanel(els)
  })
  if (els.close !== null) {
    els.close.addEventListener('click', function () {
      closeSwitcherPanel(els)
    })
  }
  if (els.pick !== null) {
    els.pick.addEventListener('click', function () {
      startPick(els)
    })
  }
  if (els.apply !== null) {
    els.apply.addEventListener('click', function () {
      submitManualPath(els)
    })
  }
  if (els.path !== null) {
    els.path.addEventListener('keydown', function (event) {
      if (event.key === 'Enter') {
        event.preventDefault()
        submitManualPath(els)
      }
    })
  }
  bindProjectList(els)
  document.addEventListener('click', function (event) {
    switcherLightDismiss(event.target)
  })
}


// ── config form (/config) — the single writable surface ───────────────
var CONFIG_SAVE_ENDPOINT = '/api/config/search-config'
var CONFIG_RELOAD_MS = 800
var CONFIG_NUMERIC_RE = /^[+-]?(\d+\.?\d*|\.\d+)([eE][+-]?\d+)?$/
var isConfigSaveBusy = false // single-flight: one save in flight at a time

/** Config-form controls inside a scope (null when the page has no form). */
function configEls(scope) {
  var form = scope.querySelector('#ops-config-form')
  if (form === null || form === undefined) return null
  return {
    form: form,
    save: form.querySelector('#ops-config-save'),
    nojs: form.querySelector('#ops-config-nojs'),
    note: form.querySelector('#ops-config-note'),
  }
}

/** Build the per-field error list (shared by the config and UX editors). */
function buildFieldErrorList(fieldErrors) {
  var list = document.createElement('ul')
  list.className = 'config-error-list'
  Array.prototype.forEach.call(fieldErrors, function (error) {
    var item = document.createElement('li')
    var path = document.createElement('code')
    path.textContent = error.path
    item.appendChild(path)
    item.appendChild(document.createTextNode('：' + (error.reason || '不合法')))
    if (error.value !== undefined && error.value !== null && error.value !== '') {
      item.appendChild(document.createTextNode('（当前值：' + error.value + '）'))
    }
    list.appendChild(item)
  })
  return list
}

/** Note area under the form: one note-bar, replaced in place; textContent only. */
function showConfigNote(els, kind, text, fieldErrors) {
  if (els.note === null || els.note === undefined) return
  els.note.textContent = ''
  var bar = document.createElement('div')
  bar.className = 'note-bar note-' + kind + ' config-note-bar'
  var span = document.createElement('span')
  span.className = 'note-text'
  span.textContent = text
  bar.appendChild(span)
  if (fieldErrors !== null && fieldErrors !== undefined && fieldErrors.length > 0) {
    bar.appendChild(buildFieldErrorList(fieldErrors))
  }
  els.note.appendChild(bar)
}

/** Collect the 14 fields; types come from data-config-type, not a hardcoded list. */
function collectConfigValues(form) {
  var config = {}
  var fields = form.querySelectorAll('[data-config-field]')
  Array.prototype.forEach.call(fields, function (field) {
    var name = field.getAttribute('name') || ''
    if (name === '') return
    var type = field.getAttribute('data-config-type') || 'string'
    var raw = String(field.value !== undefined ? field.value : '')
    if (type === 'enabled') {
      config[name] = raw === 'true' ? true : raw === 'false' ? false : 'auto'
      return
    }
    if (type === 'number') {
      var trimmed = raw.trim()
      if (CONFIG_NUMERIC_RE.test(trimmed)) {
        config[name] = Number(trimmed)
        return
      }
      // Non-numeric input travels verbatim: the server's predicate rejection
      // names the exact requirement, which beats a client-side guess.
    }
    config[name] = raw
  })
  return config
}

function setConfigBusy(els, busy) {
  if (els.save === null || els.save === undefined) return
  els.save.disabled = busy
  if (busy) els.save.setAttribute('aria-busy', 'true')
  else els.save.removeAttribute('aria-busy')
  els.save.textContent = busy ? '校验并保存中…' : '校验并保存'
}

function handleConfigResult(els, result) {
  var payload = result.payload
  if (payload !== null && payload !== undefined && payload.ok === true) {
    var readiness = payload.vectorReadiness
    var readyText =
      readiness !== null && readiness !== undefined && readiness.ready
        ? '就绪'
        : '缺失 ' + (readiness !== null && readiness !== undefined ? readiness.missing.join('、') : '未知')
    var impactText = ''
    if (payload.impact !== null && payload.impact !== undefined && payload.impact.crossModuleFields !== undefined && payload.impact.crossModuleFields.length > 0) {
      impactText = ' · 影响面：检索召回 + 缓存向量化'
    }
    showConfigNote(els, 'success', '已保存' + impactText + ' · ' + payload.bytes + ' 字节 · 向量路：' + readyText + '。正在刷新页面…')
    window.setTimeout(function () {
      window.location.reload()
    }, CONFIG_RELOAD_MS)
    return
  }
  isConfigSaveBusy = false
  setConfigBusy(els, false)
  var code = payload === null || payload === undefined ? '' : payload.code
  var message =
    payload !== null && payload !== undefined && typeof payload.message === 'string'
      ? payload.message
      : '保存失败（HTTP ' + result.status + '）。原文件保持不变。'
  var errors = payload !== null && payload !== undefined ? payload.fieldErrors : null
  showConfigNote(els, 'error', message, code === 'invalid-field' || code === 'unknown-field' ? errors : null)
}

/** The cross-module vector fields whose value differs from the SSR original (r2 §4.2 ②). */
function crossModuleTouches(form) {
  var touched = []
  var fields = form.querySelectorAll('[data-cross-module="1"]')
  Array.prototype.forEach.call(fields, function (field) {
    var original = field.getAttribute('data-original')
    if (original === null) original = ''
    var current = String(field.value !== undefined ? field.value : '')
    if (current !== original) {
      var name = field.getAttribute('name') || ''
      if (name !== '') touched.push(name)
    }
  })
  return touched
}

function submitConfigForm(els) {
  if (isConfigSaveBusy) return
  var touched = crossModuleTouches(els.form)
  if (touched.length > 0) {
    var confirmed = window.confirm(
      '本次修改涉及向量路配置（' + touched.join('、') + '）：同时影响检索召回（rdd explore 搜索的向量路）与探索缓存向量化（register/embed-backfill 的向量写入）。确认保存？'
    )
    if (!confirmed) return // 取消 = 不发请求，表单状态保留
  }
  isConfigSaveBusy = true
  setConfigBusy(els, true)
  window
    .fetch(CONFIG_SAVE_ENDPOINT, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ config: collectConfigValues(els.form) }),
    })
    .then(readControlResponse)
    .then(function (result) {
      handleConfigResult(els, result)
    })
    .catch(function (error) {
      isConfigSaveBusy = false
      setConfigBusy(els, false)
      showConfigNote(els, 'error', '请求失败（' + error.message + '）。原文件保持不变，可重试。')
    })
}

/** Wire the config form: enable the save button, hide the no-JS caveat. */
function bindConfigForm(scope) {
  var els = configEls(scope)
  if (els === null || els.form.getAttribute('data-bound') === '1') return
  els.form.setAttribute('data-bound', '1')
  els.form.addEventListener('submit', function (event) {
    event.preventDefault()
  })
  if (els.nojs !== null && els.nojs !== undefined) els.nojs.hidden = true
  if (els.save !== null && els.save !== undefined) {
    els.save.removeAttribute('disabled')
    els.save.addEventListener('click', function () {
      submitConfigForm(els)
    })
  }
}

// ── ux subagent editor (/config · UX module, ops-config-panel-r2 §5) ──
var UX_SAVE_ENDPOINT = '/api/config/ux-subagents'
var UX_SYNC_ENDPOINT = '/api/config/ux-subagents/sync'
var UX_RELOAD_MS = 800
var isUxBusy = false // single-flight: one save or sync in flight at a time

/** UX editor controls (the form plus the sync button outside it). */
function uxEls(scope) {
  var form = scope.querySelector('#ops-ux-form')
  if (form === null || form === undefined) return null
  return {
    form: form,
    save: form.querySelector('#ops-ux-save'),
    add: form.querySelector('#ops-ux-add'),
    nojs: form.querySelector('#ops-ux-nojs'),
    note: form.querySelector('#ops-ux-note'),
    sync: scope.querySelector('#ops-ux-sync'),
    syncNojs: scope.querySelector('#ops-ux-sync-nojs'),
  }
}

/** One appended note bar (the UX panel may stack saved + sync notes). */
function addUxNote(els, kind, text) {
  var bar = document.createElement('div')
  bar.className = 'note-bar note-' + kind + ' config-note-bar'
  var span = document.createElement('span')
  span.className = 'note-text'
  span.textContent = text
  bar.appendChild(span)
  els.note.appendChild(bar)
}

/** Replace the UX note area: [kind, text] entries, optional fieldErrors list. */
function showUxNotes(els, entries, fieldErrors) {
  if (els.note === null || els.note === undefined) return
  els.note.textContent = ''
  Array.prototype.forEach.call(entries, function (entry) {
    addUxNote(els, entry[0], entry[1])
  })
  if (fieldErrors !== null && fieldErrors !== undefined && fieldErrors.length > 0) {
    var bar = document.createElement('div')
    bar.className = 'note-bar note-error config-note-bar'
    bar.appendChild(buildFieldErrorList(fieldErrors))
    els.note.appendChild(bar)
  }
}

/** Collect the full agents array (full-replacement semantics, r2 §6.2). */
function collectUxAgents(form) {
  var agents = []
  var blocks = form.querySelectorAll('[data-ux-agent]')
  Array.prototype.forEach.call(blocks, function (block) {
    var agent = {}
    var sawField = false
    Array.prototype.forEach.call(block.querySelectorAll('[data-ux-field]'), function (field) {
      var key = field.getAttribute('data-ux-field') || ''
      if (key === '') return
      var raw = String(field.value !== undefined ? field.value : '')
      if (key === 'temperature') {
        var trimmed = raw.trim()
        agent.temperature = CONFIG_NUMERIC_RE.test(trimmed) ? Number(trimmed) : raw
        sawField = true
        return
      }
      agent[key] = raw
      sawField = true
    })
    if (sawField) agents.push(agent)
  })
  return agents
}

function setUxBusy(els, busy) {
  if (els.save !== null && els.save !== undefined) {
    els.save.disabled = busy
    if (busy) els.save.setAttribute('aria-busy', 'true')
    else els.save.removeAttribute('aria-busy')
    els.save.textContent = busy ? '校验并保存中…' : '校验并保存（全量替换）'
  }
  if (els.sync !== null && els.sync !== undefined) {
    els.sync.disabled = busy
    if (busy) els.sync.setAttribute('aria-busy', 'true')
    else els.sync.removeAttribute('aria-busy')
  }
}

/** The note entries for one sync outcome; restart reminder mirrors the script. */
function uxSyncNotes(sync) {
  if (sync === null || sync === undefined) return []
  if (sync.status === 'ok') {
    if (sync.changed === true) {
      var detail = sync.changes !== undefined && sync.changes.length > 0 ? '（' + sync.changes.join('；') + '）' : ''
      return [['success', '已同步 .opencode/agent/ —— 需重启 opencode 才能生效。' + detail]]
    }
    return [['info', '同步完成：无变更，.opencode/agent/ 已是最新。']]
  }
  var reason =
    sync.status === 'timeout'
      ? '同步超时（' + sync.durationMs + 'ms，已终止脚本）'
      : '同步失败（exit ' + sync.exitCode + (sync.stderr !== undefined && sync.stderr !== '' ? '：' + String(sync.stderr).slice(0, 200) : '') + '）'
  return [['warn', reason + '——.opencode/agent/ 尚未更新。点击「运行同步」重试，或手工运行 rdd-engine/scripts/sync-ux-subagents.cmd。']]
}

function handleUxResult(els, result) {
  var payload = result.payload
  if (payload !== null && payload !== undefined && payload.ok === true) {
    var entries = [['success', '文件已保存（' + payload.path + ' · ' + payload.bytes + ' 字节）。']]
    var sync = payload.sync
    var syncNotes = uxSyncNotes(sync)
    Array.prototype.forEach.call(syncNotes, function (entry) {
      entries.push(entry)
    })
    showUxNotes(els, entries)
    if (sync !== null && sync !== undefined && sync.status === 'ok') {
      window.setTimeout(function () {
        window.location.reload()
      }, UX_RELOAD_MS)
      return
    }
    // sync failed/timeout: keep the failure guidance visible — no auto reload
    isUxBusy = false
    setUxBusy(els, false)
    return
  }
  isUxBusy = false
  setUxBusy(els, false)
  var code = payload === null || payload === undefined ? '' : payload.code
  var message =
    payload !== null && payload !== undefined && typeof payload.message === 'string'
      ? payload.message
      : '保存失败（HTTP ' + result.status + '）。原文件保持不变。'
  showUxNotes(els, [['error', message]], code === 'invalid-field' || code === 'unknown-field' ? (payload ? payload.fieldErrors : null) : null)
}

function submitUxForm(els) {
  if (isUxBusy) return
  isUxBusy = true
  setUxBusy(els, true)
  window
    .fetch(UX_SAVE_ENDPOINT, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ agents: collectUxAgents(els.form) }),
    })
    .then(readControlResponse)
    .then(function (result) {
      handleUxResult(els, result)
    })
    .catch(function (error) {
      isUxBusy = false
      setUxBusy(els, false)
      showUxNotes(els, [['error', '请求失败（' + error.message + '）。原文件保持不变，可重试。']])
    })
}

/** The standalone sync button — retry path after a failed sync (r2 §5.4). */
function runUxSyncNow(els) {
  if (isUxBusy) return
  isUxBusy = true
  setUxBusy(els, true)
  window
    .fetch(UX_SYNC_ENDPOINT, { method: 'POST' })
    .then(readControlResponse)
    .then(function (result) {
      var payload = result.payload
      if (payload !== null && payload !== undefined && payload.ok === true) {
        showUxNotes(els, uxSyncNotes(payload.sync))
        if (payload.sync !== null && payload.sync !== undefined && payload.sync.status === 'ok') {
          window.setTimeout(function () {
            window.location.reload()
          }, UX_RELOAD_MS)
          return
        }
        isUxBusy = false
        setUxBusy(els, false)
        return
      }
      isUxBusy = false
      setUxBusy(els, false)
      showUxNotes(els, [['error', '同步请求失败（HTTP ' + result.status + '）。']])
    })
    .catch(function (error) {
      isUxBusy = false
      setUxBusy(els, false)
      showUxNotes(els, [['error', '同步请求失败（' + error.message + '）。']])
    })
}

/** Clone a fresh agent block from the SSR template (JS-gated, r2 §7). */
function addUxAgentRow(els) {
  var template = document.getElementById('ops-ux-agent-template')
  var anchor = els.form.querySelector('.config-actions')
  if (template !== null && template.content !== null && template.content !== undefined) {
    var node = template.content.firstElementChild !== null && template.content.firstElementChild !== undefined ? template.content.firstElementChild.cloneNode(true) : null
    if (node !== null) {
      els.form.insertBefore(node, anchor)
      var name = node.querySelector('[data-ux-field="name"]')
      if (name !== null && name !== undefined && typeof name.focus === 'function') name.focus()
      return
    }
  }
  var first = els.form.querySelector('[data-ux-agent]')
  if (first === null || first === undefined) return
  var clone = first.cloneNode(true)
  Array.prototype.forEach.call(clone.querySelectorAll('[data-ux-field]'), function (field) {
    field.value = ''
    field.readOnly = false
  })
  els.form.insertBefore(clone, anchor)
}

function bindUxForm(scope) {
  var els = uxEls(scope)
  if (els === null || els.form.getAttribute('data-bound') === '1') return
  els.form.setAttribute('data-bound', '1')
  els.form.addEventListener('submit', function (event) {
    event.preventDefault()
  })
  if (els.nojs !== null && els.nojs !== undefined) els.nojs.hidden = true
  if (els.syncNojs !== null && els.syncNojs !== undefined) els.syncNojs.hidden = true
  if (els.save !== null && els.save !== undefined) {
    els.save.removeAttribute('disabled')
    els.save.addEventListener('click', function () {
      submitUxForm(els)
    })
  }
  if (els.add !== null && els.add !== undefined) {
    els.add.addEventListener('click', function () {
      addUxAgentRow(els)
    })
  }
  if (els.sync !== null && els.sync !== undefined) {
    els.sync.removeAttribute('disabled')
    els.sync.addEventListener('click', function () {
      runUxSyncNow(els)
    })
  }
}

// ── preset default models editor (/config · preset module) ────────────
// Row editors are generated on demand from #preset-editor-template + the
// #preset-models-data island (no-JS face = disabled button, no fake entry).
// Because the fieldset DOM does not exist at bind time, every action is wired
// through document-level delegation (click/change/input/keydown).
var PRESET_SAVE_ENDPOINT = '/api/config/preset-models'
var PRESET_RELOAD_MS = 800
var isPresetBusy = false // single-flight: one layer save at a time
var presetDelegationBound = false
var presetLastTrigger = null

function presetClosest(node, selector) {
  while (node !== null && node !== undefined && node.nodeType === 1) {
    if (node.matches && node.matches(selector)) return node
    node = node.parentNode
  }
  return null
}

function presetIsland() {
  var element = document.getElementById('preset-models-data')
  if (element === null) return { files: {}, presets: [] }
  try {
    return JSON.parse(element.textContent || '{}')
  } catch (error) {
    return { files: {}, presets: [] }
  }
}

function presetDataOf(presetId) {
  var found = null
  Array.prototype.forEach.call(presetIsland().presets || [], function (item) {
    if (item.id === presetId) found = item
  })
  return found
}

/** Clear field-error decoration inside one layer fieldset. */
function presetClearFieldErrors(scope) {
  Array.prototype.forEach.call(scope.querySelectorAll('.is-invalid'), function (field) {
    field.classList.remove('is-invalid')
    field.removeAttribute('aria-invalid')
  })
  Array.prototype.forEach.call(scope.querySelectorAll('.preset-field-error'), function (note) {
    if (note.parentNode) note.parentNode.removeChild(note)
  })
}

/** Mark one input invalid + attach its field-level message (never colour alone). */
function presetMarkField(scope, field, message) {
  var input = scope.querySelector('[data-f="' + field + '"]')
  if (input === null || input === undefined) return
  input.classList.add('is-invalid')
  input.setAttribute('aria-invalid', 'true')
  var note = document.createElement('span')
  note.className = 'preset-field-error'
  note.textContent = message
  input.parentNode.appendChild(note)
}

/** Replace the layer feedback area: one note-bar + optional error list. */
function presetShowNote(scope, kind, text, errors) {
  var host = scope.querySelector('[data-note]')
  if (host === null || host === undefined) return
  host.textContent = ''
  var bar = document.createElement('div')
  bar.className = 'note-bar note-' + kind
  var span = document.createElement('span')
  span.className = 'note-text'
  span.textContent = text
  bar.appendChild(span)
  if (errors !== null && errors !== undefined && errors.length > 0) bar.appendChild(buildFieldErrorList(errors))
  host.appendChild(bar)
}

/** One input's trimmed value inside the layer scope. */
function presetFieldValue(scope, field) {
  var input = scope.querySelector('[data-f="' + field + '"]')
  return input === null || input === undefined ? '' : String(input.value || '').trim()
}

/** Serialise the edited value: `"default"` or a route built from known fields only. */
function presetLayerValue(scope) {
  var mode = scope.querySelector('[data-mode-input]:checked')
  if (mode !== null && mode !== undefined && mode.value === 'default') return 'default'
  var value = { provider: presetFieldValue(scope, 'provider'), model: presetFieldValue(scope, 'model') }
  var effort = presetFieldValue(scope, 'reasoningEffort')
  if (effort !== '') value.reasoningEffort = effort
  var fallbackProvider = presetFieldValue(scope, 'fallback.provider')
  var fallbackModel = presetFieldValue(scope, 'fallback.model')
  if (fallbackProvider !== '' && fallbackModel !== '') {
    value.fallback = { provider: fallbackProvider, model: fallbackModel }
    var fallbackEffort = presetFieldValue(scope, 'fallback.reasoningEffort')
    if (fallbackEffort !== '') value.fallback.reasoningEffort = fallbackEffort
  }
  return value
}

/** Canonical JSON (sorted keys) for the client dirty check. */
function presetCanonical(value) {
  if (value === null || value === undefined) return 'null'
  if (typeof value !== 'object') return JSON.stringify(value)
  var parts = []
  Array.prototype.forEach.call(Object.keys(value).sort(), function (key) {
    parts.push(JSON.stringify(key) + ':' + presetCanonical(value[key]))
  })
  return '{' + parts.join(',') + '}'
}

function presetOriginalValue(scope) {
  try {
    return JSON.parse(scope.getAttribute('data-original') || 'null')
  } catch (error) {
    return null
  }
}

/** Enable/disable one layer's actions while a request is in flight. */
function presetSetBusy(scope, busy) {
  var save = scope.querySelector('[data-act="save-layer"]')
  var remove = scope.querySelector('[data-act="remove-entry"]')
  var layer = scope.getAttribute('data-layer-edit') === 'user' ? '用户级' : '项目级'
  if (save !== null && save !== undefined) {
    save.disabled = busy
    if (busy) save.setAttribute('aria-busy', 'true')
    else save.removeAttribute('aria-busy')
    save.textContent = busy ? '保存中…' : '保存' + layer
  }
  if (remove !== null && remove !== undefined) remove.disabled = busy
}

/** Prefill one layer fieldset from the data island (status + current value). */
function presetFillLayer(scope, layer, presetId, value, file) {
  var current = value === null || value === undefined ? undefined : value
  scope.setAttribute('data-preset', presetId)
  scope.setAttribute('data-path', file.path || '')
  scope.setAttribute('data-original', JSON.stringify(current === undefined ? null : current))
  var legendId = scope.querySelector('.preset-legend-id')
  if (legendId !== null) legendId.textContent = presetId
  var path = scope.querySelector('.preset-layer-path')
  if (path !== null) path.textContent = file.path || ''
  var status = scope.querySelector('.preset-layer-status')
  if (status !== null) {
    status.textContent = ''
    var dot = document.createElement('span')
    dot.className = 'dot ' + (file.state === 'present' ? 'dot-success' : file.state === 'invalid' ? 'dot-error' : 'dot-neutral')
    dot.setAttribute('aria-hidden', 'true')
    status.appendChild(dot)
    status.appendChild(document.createTextNode(
      file.state === 'present' ? '文件存在 · ' + file.count + ' 条' : file.state === 'invalid' ? '文件非法 · 本层只读' : '文件不存在 · 未配置'
    ))
  }
  var isDefault = current === 'default'
  var route = current !== undefined && current !== 'default' && typeof current === 'object' ? current : {}
  var radios = scope.querySelectorAll('[data-mode-input]')
  Array.prototype.forEach.call(radios, function (radio) {
    radio.name = 'preset-mode-' + presetId + '-' + layer
    radio.checked = radio.value === (isDefault ? 'default' : 'route')
  })
  var routeFields = scope.querySelector('[data-route-fields]')
  if (routeFields !== null) routeFields.hidden = isDefault
  Array.prototype.forEach.call(scope.querySelectorAll('[data-f]'), function (input) {
    var key = input.getAttribute('data-f') || ''
    var fieldValue = key.indexOf('fallback.') === 0
      ? (route.fallback ? route.fallback[key.slice(9)] : '')
      : route[key]
    input.value = fieldValue === null || fieldValue === undefined ? '' : String(fieldValue)
    input.id = 'preset-' + presetId + '-' + layer + '-' + key.replace('.', '-')
    var label = input.parentNode.querySelector('.config-label')
    if (label !== null) label.setAttribute('for', input.id)
  })
  var remove = scope.querySelector('[data-act="remove-entry"]')
  if (remove !== null) remove.hidden = current === undefined
  if (file.state === 'invalid') {
    // An unparseable layer cannot be edited without destroying unknown keys.
    var save = scope.querySelector('[data-act="save-layer"]')
    if (save !== null) save.disabled = true
    if (remove !== null) remove.hidden = true
  }
}

/** Clone the template + fill both layers for one preset (once per row). */
function presetBuildEditor(presetId) {
  var data = presetDataOf(presetId)
  var template = document.getElementById('preset-editor-template')
  if (data === null || template === null || template.content === undefined || template.content === null) return null
  var root = template.content.firstElementChild.cloneNode(true)
  root.querySelector('.preset-edit-id').textContent = presetId
  root.querySelector('.preset-edit-role').textContent = data.role || ''
  var files = presetIsland().files || {}
  presetFillLayer(root.querySelector('[data-layer-edit="user"]'), 'user', presetId, data.user, files.user || {})
  presetFillLayer(root.querySelector('[data-layer-edit="project"]'), 'project', presetId, data.project, files.project || {})
  return root
}

/** Collapse every open editor (single-open semantics). */
function presetCloseAll() {
  Array.prototype.forEach.call(document.querySelectorAll('tr.preset-editor'), function (row) {
    row.setAttribute('hidden', '')
  })
  Array.prototype.forEach.call(document.querySelectorAll('[data-act="toggle-editor"]'), function (button) {
    button.setAttribute('aria-expanded', 'false')
    button.textContent = button.getAttribute('data-label') || '编辑'
  })
}

function presetToggleEditor(button) {
  var row = document.getElementById(button.getAttribute('data-editor') || '')
  if (row === null) return
  var willOpen = row.hasAttribute('hidden')
  presetCloseAll()
  presetLastTrigger = button
  if (!willOpen) return
  if (row.getAttribute('data-built') !== '1') {
    var cell = row.querySelector('td')
    var editor = presetBuildEditor(row.getAttribute('data-preset') || '')
    if (editor === null || cell === null) return
    cell.textContent = ''
    cell.appendChild(editor)
    row.setAttribute('data-built', '1')
  }
  row.removeAttribute('hidden')
  button.setAttribute('aria-expanded', 'true')
  button.textContent = '收起'
}

/** Map server fieldError paths onto the editor inputs; returns the display list. */
function presetApplyFieldErrors(scope, fieldErrors) {
  var presetId = scope.getAttribute('data-preset') || ''
  var display = []
  Array.prototype.forEach.call(fieldErrors, function (error) {
    var path = String(error.path === undefined || error.path === null ? '' : error.path)
    if (path.indexOf(presetId + '.') === 0) path = path.slice(presetId.length + 1)
    if (path === presetId) path = '条目'
    presetMarkField(scope, path, error.reason || '不合法')
    display.push({ path: path, reason: error.reason, value: error.value })
  })
  return display
}

/** One save/remove request for one layer fieldset (single-flight). */
function presetSubmit(scope, payload) {
  if (isPresetBusy) return
  isPresetBusy = true
  presetSetBusy(scope, true)
  window
    .fetch(PRESET_SAVE_ENDPOINT, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify(payload),
    })
    .then(readControlResponse)
    .then(function (result) {
      var body = result.payload
      if (body !== null && body !== undefined && body.ok === true) {
        var shownPath = scope.getAttribute('data-path') || body.path
        var text = '已写入 ' + shownPath + '（' + body.bytes + ' 字节 · 未知键与其它条目原样保留） · 下一次 start-role / delivery-bridge / goal-tree 拉起或 rdd_explore 派遣即按新值运行，无需重启 DSH。'
        if (payload.layer === 'user') text += ' 用户级影响本机所有项目。'
        presetShowNote(scope, 'success', text)
        window.setTimeout(function () {
          window.location.reload()
        }, PRESET_RELOAD_MS)
        return
      }
      isPresetBusy = false
      presetSetBusy(scope, false)
      var message =
        body !== null && body !== undefined && typeof body.message === 'string'
          ? body.message
          : '保存失败（HTTP ' + result.status + '）。原文件保持不变。'
      var fieldErrors = body !== null && body !== undefined ? body.fieldErrors : null
      if (fieldErrors === null || fieldErrors === undefined || fieldErrors.length === 0) {
        presetShowNote(scope, 'error', message)
        return
      }
      presetShowNote(scope, 'error', message, presetApplyFieldErrors(scope, fieldErrors))
    })
    .catch(function (error) {
      isPresetBusy = false
      presetSetBusy(scope, false)
      presetShowNote(scope, 'error', '请求失败（' + error.message + '）。原文件保持不变，可重试。')
    })
}

/** Client precheck (server is the single source of truth; this only saves a trip). */
function presetSaveLayer(button) {
  var scope = presetClosest(button, 'fieldset[data-layer-edit]')
  if (scope === null) return
  var layer = scope.getAttribute('data-layer-edit') || ''
  var presetId = scope.getAttribute('data-preset') || ''
  var path = scope.getAttribute('data-path') || ''
  presetClearFieldErrors(scope)
  var problems = []
  var value = presetLayerValue(scope)
  if (value !== 'default') {
    if (value.provider === '') problems.push(['provider', '不能为空（引擎要求非空字符串）'])
    if (value.model === '') problems.push(['model', '不能为空（引擎要求非空字符串）'])
    var fallbackProvider = presetFieldValue(scope, 'fallback.provider')
    var fallbackModel = presetFieldValue(scope, 'fallback.model')
    if ((fallbackProvider !== '' && fallbackModel === '') || (fallbackProvider === '' && fallbackModel !== '')) {
      problems.push(['fallback.provider', 'provider 与 model 必须同时填写（或都留空）'])
    }
  }
  if (problems.length > 0) {
    Array.prototype.forEach.call(problems, function (problem) {
      presetMarkField(scope, problem[0], problem[1])
    })
    presetShowNote(scope, 'error', '未保存：字段校验未通过 · 文件 ' + path + '（原文件字节不变）', problems.map(function (problem) {
      return { path: problem[0], reason: problem[1] }
    }))
    return
  }
  if (presetCanonical(value) === presetCanonical(presetOriginalValue(scope))) {
    presetShowNote(scope, 'info', '未改动：' + presetId + ' 在' + (layer === 'user' ? '用户级' : '项目级') + '的取值与文件一致（文件 ' + path + ' 保持原样）。')
    return
  }
  if (layer === 'user') {
    var confirmed = window.confirm('保存用户级条目会同时影响本机所有项目（文件 ' + path + '）。确认保存？')
    if (!confirmed) return
  }
  var entries = {}
  entries[presetId] = value
  presetSubmit(scope, { layer: layer, entries: entries })
}

/** Remove one entry from one layer (file-level merge keeps everything else). */
function presetRemoveEntry(button) {
  var scope = presetClosest(button, 'fieldset[data-layer-edit]')
  if (scope === null) return
  var presetId = scope.getAttribute('data-preset') || ''
  var path = scope.getAttribute('data-path') || ''
  var layer = scope.getAttribute('data-layer-edit') || ''
  var confirmed = window.confirm('从 ' + path + ' 移除 ' + presetId + ' 条目？文件内其它条目与未知键保持原样。')
  if (!confirmed) return
  presetSubmit(scope, { layer: layer, remove: [presetId] })
}

function bindPresetModels(scope) {
  // Document-level delegation is only needed where the module actually renders
  // (every other page keeps its listener set untouched).
  if (scope.querySelector('#ops-module-preset') === null) return
  Array.prototype.forEach.call(scope.querySelectorAll('[data-act="toggle-editor"][disabled]'), function (button) {
    button.removeAttribute('disabled')
  })
  if (presetDelegationBound) return
  presetDelegationBound = true
  document.addEventListener('click', function (event) {
    var button = presetClosest(event.target, '[data-act]')
    if (button === null) return
    var action = button.getAttribute('data-act')
    if (action === 'toggle-editor') presetToggleEditor(button)
    else if (action === 'save-layer') presetSaveLayer(button)
    else if (action === 'remove-entry') presetRemoveEntry(button)
  })
  document.addEventListener('change', function (event) {
    var input = presetClosest(event.target, '[data-mode-input]')
    if (input === null) return
    var scope = presetClosest(input, 'fieldset[data-layer-edit]')
    var fields = scope === null ? null : scope.querySelector('[data-route-fields]')
    if (fields === null) return
    if (input.value === 'default') fields.setAttribute('hidden', '')
    else fields.removeAttribute('hidden')
  })
  document.addEventListener('input', function (event) {
    var field = presetClosest(event.target, '[data-f]')
    if (field === null) return
    field.classList.remove('is-invalid')
    field.removeAttribute('aria-invalid')
    Array.prototype.forEach.call(field.parentNode.querySelectorAll('.preset-field-error'), function (note) {
      if (note.parentNode) note.parentNode.removeChild(note)
    })
  })
  document.addEventListener('keydown', function (event) {
    if (event.key !== 'Escape') return
    if (document.querySelector('tr.preset-editor:not([hidden])') === null) return
    presetCloseAll()
    if (presetLastTrigger !== null && typeof presetLastTrigger.focus === 'function') presetLastTrigger.focus()
  })
}

// ── pair deletion (/exploration, artifact-deletion #3) ────────────────
var isDeleteBusy = false // single-flight: at most one pair deletion in flight

/** Busy lock: EVERY delete button on the page is disabled while a delete runs. */
function setDeleteBusy(busy) {
  Array.prototype.forEach.call(document.querySelectorAll('[data-delete-pair]'), function (button) {
    button.disabled = busy
    if (busy) button.setAttribute('aria-busy', 'true')
    else button.removeAttribute('aria-busy')
  })
}

/** Inline failure note inside the pair's detail cell (one note, replaced in place). */
function showDeleteError(button, text) {
  var actions = button === null || button === undefined ? null : button.closest('.detail-actions')
  var scope = actions === null || actions === undefined || actions.parentElement === null ? document.getElementById('ops-main') : actions.parentElement
  if (scope === null) return
  var existing = scope.querySelector('.delete-note')
  if (existing !== null && existing !== undefined) existing.remove()
  var bar = document.createElement('div')
  bar.className = 'note-bar note-error delete-note'
  var span = document.createElement('span')
  span.className = 'note-text'
  span.textContent = text
  bar.appendChild(span)
  scope.appendChild(bar)
}

function handleDeleteResult(result, slug, button) {
  var payload = result.payload
  if (payload !== null && payload !== undefined && payload.ok === true) {
    // reuse the refresh pipeline: re-fetch the page, swap <main>; per-request
    // re-read makes the counts land consistent with the new pair set
    window
      .fetch(window.location.pathname + window.location.search, { cache: 'no-store' })
      .then(function (response) {
        if (!response.ok) throw new Error('HTTP ' + response.status)
        return response.text()
      })
      .then(function (html) {
        swapRefreshedContent(html)
        isDeleteBusy = false // the swapped DOM carries fresh, enabled buttons
      })
      .catch(function (error) {
        isDeleteBusy = false
        setDeleteBusy(false)
        showDeleteError(button, '产物对 ' + slug + ' 已删除，但刷新页面失败（' + error.message + '）。请手动刷新查看最新状态。')
      })
    return
  }
  isDeleteBusy = false
  setDeleteBusy(false)
  var message =
    payload !== null && payload !== undefined && typeof payload.message === 'string'
      ? payload.message
      : '删除失败（HTTP ' + result.status + '）。文件与条目保持删除前状态。'
  showDeleteError(button, message)
}

/** Delete one pair: the confirmation gate fires BEFORE any request (AC-1/AC-5). */
function requestPairDelete(slug, button) {
  if (isDeleteBusy) return
  var confirmed = window.confirm('确认删除产物对 ' + slug + '？将同时移除 artifact 与 summary 两个文件，并同步移除 hot.json / index.json 中的对应条目；此操作不可恢复。')
  if (!confirmed) return // 取消二次确认 = 不发任何请求，磁盘零变更
  isDeleteBusy = true
  setDeleteBusy(true)
  // The URL stays a string literal on the fetch call (channel-discoverable).
  window
    .fetch('/api/exploration/pair/delete', {
      method: 'POST',
      headers: { 'Content-Type': 'application/json' },
      body: JSON.stringify({ slug: slug }),
    })
    .then(readControlResponse)
    .then(function (result) {
      handleDeleteResult(result, slug, button)
    })
    .catch(function (error) {
      isDeleteBusy = false
      setDeleteBusy(false)
      showDeleteError(button, '删除请求失败（' + error.message + '）。文件与条目保持删除前状态，可重试。')
    })
}

// ── copy path (inline feedback, no toast) ────────────────────────────
function copyText(button) {
  var value = button.getAttribute('data-copy') || ''
  var hint = button.parentElement === null ? null : button.parentElement.querySelector('.copy-hint')
  var report = function (message) {
    if (hint !== null) {
      hint.textContent = message
      window.setTimeout(function () {
        hint.textContent = ''
      }, 1500)
      return
    }
    // mini copy buttons have no hint container — the label flips briefly (§2.1)
    var label = button.textContent
    button.textContent = message === '已复制' ? '✓' : '×'
    window.setTimeout(function () {
      button.textContent = label
    }, 900)
  }
  if (navigator.clipboard !== undefined && navigator.clipboard.writeText !== undefined) {
    navigator.clipboard.writeText(value).then(
      function () {
        report('已复制')
      },
      function () {
        report('复制失败，请手动选择文本')
      }
    )
    return
  }
  report('复制失败，请手动选择文本')
}

function bindCopy(scope) {
  var buttons = scope.querySelectorAll('.btn-copy')
  Array.prototype.forEach.call(buttons, function (button) {
    if (button.getAttribute('data-bound') === '1') return
    button.setAttribute('data-bound', '1')
    button.addEventListener('click', function () {
      copyText(button)
    })
  })
}

// ── clickable table rows ─────────────────────────────────────────────
function bindRows(scope) {
  var rows = scope.querySelectorAll('tr[data-href]')
  Array.prototype.forEach.call(rows, function (row) {
    if (row.getAttribute('data-bound') === '1') return
    row.setAttribute('data-bound', '1')
    row.addEventListener('click', function (event) {
      var target = event.target
      if (target !== null && target.closest !== undefined && target.closest('a') !== null) return
      var href = row.getAttribute('data-href')
      if (href) window.location.href = href
    })
  })
}

// ── KPI expansion (/exploration): count tiles toggle in-place detail panels ──
// The server renders the pure display shape (no chevron, no tabindex, §6.6);
// this section upgrades the tiles into triggers, hides the flat baseline panel
// and keeps the interactions on document-level delegation (§6.2) so refresh
// re-binding needs no extra work here.
var KPI_CHEVRON_SVG =
  '<svg class="stat-chevron" viewBox="0 0 24 24" width="16" height="16" fill="currentColor" aria-hidden="true"><path d="M7 10l5 5 5-5z"/></svg>'

/** Upgrade the SSR tiles into expandable triggers and hide the flat baseline. */
function enhanceKpiExpansion(scope) {
  var tiles = scope.querySelectorAll('.stat-tile[data-kpi]')
  Array.prototype.forEach.call(tiles, function (tile) {
    if (tile.getAttribute('data-bound') === '1') return
    tile.setAttribute('data-bound', '1')
    tile.classList.add('is-expandable')
    tile.setAttribute('tabindex', '0')
    tile.setAttribute('role', 'button')
    tile.setAttribute('aria-expanded', 'false')
    tile.setAttribute('aria-controls', 'exp-' + tile.getAttribute('data-kpi'))
    tile.insertAdjacentHTML('beforeend', KPI_CHEVRON_SVG)
  })
  var flat = scope.querySelector('#entries-flat')
  if (flat !== null) flat.hidden = true
  var pairsFlat = scope.querySelector('#pairs-flat')
  if (pairsFlat !== null) pairsFlat.hidden = true
}

function setKpiExpanded(zone, open) {
  var tile = document.getElementById('kpi-' + zone)
  var panel = document.getElementById('exp-' + zone)
  if (tile === null || panel === null) return
  tile.setAttribute('aria-expanded', open ? 'true' : 'false')
  tile.classList.toggle('is-open', open)
  panel.hidden = !open
  // Opening must be visible: the panels are DOM-ordered after the KPI row (§5.2),
  // so a short viewport (or a second panel stacked under an open one) can leave
  // the freshly opened panel entirely below the fold — an invisible toggle reads
  // as "clicking the count tile does nothing". Scroll only on open, never on close.
  if (open && typeof panel.scrollIntoView === 'function') panel.scrollIntoView({ block: 'nearest' })
}

/** Collapse one zone and hand focus back to its KPI tile (§6.5). */
function collapseKpiZone(zone) {
  setKpiExpanded(zone, false)
  var tile = document.getElementById('kpi-' + zone)
  if (tile !== null) tile.focus()
}

function toggleEntryRow(row) {
  var detail = document.getElementById(row.getAttribute('aria-controls'))
  if (detail === null) return
  var open = detail.hidden
  detail.hidden = !open
  row.classList.toggle('is-open', open)
  row.setAttribute('aria-expanded', open ? 'true' : 'false')
}

/** The expansion trigger under a click/keyboard target, or null. */
function expansionTarget(target) {
  if (target === null || target === undefined || typeof target.closest !== 'function') return null
  var head = target.closest('.exp-head[data-collapse-zone]')
  if (head !== null) return { kind: 'head', zone: head.getAttribute('data-collapse-zone') }
  var tile = target.closest('.stat-tile.is-expandable[data-kpi]')
  if (tile !== null) return { kind: 'tile', zone: tile.getAttribute('data-kpi'), open: tile.getAttribute('aria-expanded') !== 'true' }
  var row = target.closest('tr[data-entry]') || target.closest('tr[data-pair]')
  if (row !== null) return { kind: 'row', row: row }
  return null
}

function handleExpansionActivate(activate) {
  if (activate.kind === 'head') collapseKpiZone(activate.zone)
  else if (activate.kind === 'tile') setKpiExpanded(activate.zone, activate.open)
  else toggleEntryRow(activate.row)
}

/** Esc with focus inside an open expansion collapses it and refocuses the tile. */
function collapseFocusedExpansion() {
  var active = document.activeElement
  if (active === null || active === undefined || typeof active.closest !== 'function') return false
  var panel = active.closest('.kpi-expansion')
  if (panel === null || panel.hidden || typeof panel.id !== 'string' || panel.id.indexOf('exp-') !== 0) return false
  collapseKpiZone(panel.id.slice(4))
  return true
}

function setupKpiExpansion() {
  document.addEventListener('click', function (event) {
    var target = event.target
    if (target === null || typeof target.closest !== 'function') return
    if (target.closest('a')) return // links keep their native behaviour (vscode:// etc.)
    var deleteButton = target.closest('[data-delete-pair]')
    if (deleteButton !== null) {
      requestPairDelete(deleteButton.getAttribute('data-delete-pair') || '', deleteButton)
      return
    }
    var activate = expansionTarget(target)
    if (activate !== null) handleExpansionActivate(activate)
  })
}

// ── miss-query → detail filter (local, no re-request) ────────────────
function applyFilter(query) {
  var rows = document.querySelectorAll('#ops-main tr[data-query]')
  var matched = 0
  Array.prototype.forEach.call(rows, function (row) {
    var isMatch = query === '' || row.getAttribute('data-query') === query
    row.hidden = !isMatch
    if (isMatch) matched += 1
  })
  var bar = document.getElementById('ops-filter')
  if (bar !== null) {
    bar.hidden = query === ''
    var label = bar.querySelector('[data-filter-value]')
    if (label !== null) label.textContent = query + '（' + matched + ' 条）'
  }
  var sources = document.querySelectorAll('.bar-list-clickable .bar-row')
  Array.prototype.forEach.call(sources, function (row) {
    row.setAttribute('aria-pressed', row.getAttribute('data-query') === query ? 'true' : 'false')
  })
}

function bindFilter(scope) {
  var sources = scope.querySelectorAll('.bar-list-clickable .bar-row[data-query]')
  Array.prototype.forEach.call(sources, function (row) {
    if (row.getAttribute('data-bound') === '1') return
    row.setAttribute('data-bound', '1')
    row.addEventListener('click', function () {
      var query = row.getAttribute('data-query') || ''
      var current = row.getAttribute('aria-pressed') === 'true'
      applyFilter(current ? '' : query)
    })
  })
  var clear = document.getElementById('ops-filter-clear')
  if (clear !== null && clear.getAttribute('data-bound') !== '1') {
    clear.setAttribute('data-bound', '1')
    clear.addEventListener('click', function () {
      applyFilter('')
    })
  }
}

/** Open a collapsed module before the browser scrolls to its anchor or editor. */
function revealConfigAnchor(hash) {
  if (!hash) return
  var target = document.getElementById(hash.slice(1))
  var module = target && target.closest('details.config-module')
  if (module) module.open = true
  return module
}

function syncConfigAnchor() {
  var module = revealConfigAnchor(window.location.hash)
  Array.prototype.forEach.call(document.querySelectorAll('.config-nav-item'), function (link) {
    if (module && link.hash === '#' + module.id) link.setAttribute('aria-current', 'location')
    else link.removeAttribute('aria-current')
  })
}

function bindConfigNavigation(scope) {
  var nav = scope.querySelector('.config-nav')
  if (!nav) return
  syncConfigAnchor()
  Array.prototype.forEach.call(scope.querySelectorAll('.config-nav a, .config-shortcuts a'), function (link) {
    link.addEventListener('click', function (event) {
      if (!event.ctrlKey && !event.metaKey && !event.shiftKey && !event.altKey) revealConfigAnchor(link.hash)
    })
  })
  window.removeEventListener('hashchange', syncConfigAnchor)
  window.addEventListener('hashchange', syncConfigAnchor)
}

/** Re-bind the behaviours that live inside the swapped <main> content. */
function bindContent(scope) {
  enhanceKpiExpansion(scope)
  bindCopy(scope)
  bindRows(scope)
  bindFilter(scope)
  bindConfigNavigation(scope)
  bindConfigForm(scope)
  bindUxForm(scope)
  bindPresetModels(scope)
  bindHome(scope)
}

// ── keyboard shortcuts (all have mouse equivalents) ──────────────────
function isTypingTarget(target) {
  if (target === null) return false
  var tag = target.tagName ? target.tagName.toLowerCase() : ''
  return tag === 'input' || tag === 'textarea' || tag === 'select' || target.isContentEditable === true
}

/** Route for a numeric shortcut key, or null when the digit is not a route. */
function routeForKey(key) {
  var index = Number(key)
  if (Number.isInteger(index) && index >= 1 && index <= SHORTCUT_ROUTES.length) return SHORTCUT_ROUTES[index - 1]
  return null
}

function setupShortcuts() {
  document.addEventListener('keydown', function (event) {
    if (isTypingTarget(event.target) || event.metaKey || event.ctrlKey || event.altKey) return
    if (event.key === 'Enter' || event.key === ' ') {
      var activate = expansionTarget(event.target)
      if (activate !== null) {
        event.preventDefault()
        handleExpansionActivate(activate)
        return
      }
    }
    if (event.key === 'r' || event.key === 'R') {
      event.preventDefault()
      refreshView()
      return
    }
    if (event.key === '[') {
      event.preventDefault()
      toggleSidebar()
      return
    }
    if (event.key === 'p' || event.key === 'P') {
      event.preventDefault()
      toggleSwitcherPanel(switcherEls())
      return
    }
    if (event.key === 'Escape') {
      if (isSwitcherOpen()) {
        event.preventDefault()
        closeSwitcherPanel(switcherEls())
        return
      }
      if (collapseFocusedExpansion()) {
        event.preventDefault()
        return
      }
      if (window.location.pathname.indexOf('/requirements/') === 0) window.history.back()
      return
    }
    var route = routeForKey(event.key)
    if (route !== null) window.location.href = route
  })
}

function init() {
  setupTheme()
  setupHero()
  setupRefresh()
  setupProjectSwitcher()
  setupKpiExpansion()
  consumeSwitchFlash()
  setupShortcuts()
  bindContent(document)
}

if (document.readyState === 'loading') {
  document.addEventListener('DOMContentLoaded', init)
} else {
  init()
}
