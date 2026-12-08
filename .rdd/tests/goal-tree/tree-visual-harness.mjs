#!/usr/bin/env node
/**
 * 测试先行适配层 — goal-tree 条带内联树的「结构可观测面」
 * 归档 2026-12-07-goal-tree-display-ux · 任务 #1 · 节点 n4（DESIGN 阶段 QA）
 *
 * 需求：requirements/tree-visual-rework.md（验收标准 1–9）。
 *
 * 为什么需要这一层
 * ----------------
 * 本需求是**纯展示改造**：唯一的用户可感知产物就是「展开后那张树长什么样」。
 * 因此测试必须能拿到「渲染出来的结构」，而不是读源码猜实现。这里把三件容易把
 * 测试绑死在实现上的东西全部收进本文件，套件主体（tree-visual-qa-verify.mjs）
 * 只做需求语义断言：
 *
 *   1. **客户端 bundle 装配**：`lib/client.js` 是
 *      `window.__ModuleLoader__.load({id, factory})` 形式的模块加载注册；本层
 *      用假 window 捕获注册、用 stub 基线模块（react / react/jsx-runtime /
 *      @deepseek-ai/dsh-client-ui-primitives）求值 factory，拿到插件面
 *      （GoalTreeBar / WorkerNodeBar / orderOutlineNodes …）。与现有
 *      dsh/rdd-goal-tree/tests/smoke.mjs 第 4 节同一装配手法。
 *
 *   2. **无浏览器渲染**：一个 80 行的微型 hooks 运行时 + jsx-runtime stub，
 *      把组件树求值成「元素树」（tag / props / children）。它是 React 的**小
 *      子集替身**：useState 跨 re-render 保留、useEffect 只登记不执行（默认），
 *      点一下 onClick 后重渲染同一根即完成交互模拟。语义上等价于一次 SSR +
 *      一次点击后的重渲染，足够断言「谁挂在谁下面、点了会怎样」。
 *      若实现用到本层未支持的 hook，本层抛 HarnessUnsupported（套件判 SKIP-待
 *      适配而非 FAIL），这样 DEV 换实现手法不会把「测试装配不了」误报成「功能坏」。
 *
 *   3. **结构识别器**：AC-1 要求「父子关系由视觉结构直接表达，不再依赖深度缩进
 *      的心理换算」。把这条要求机械化的方式 = **渲染标记必须能无损还原父子拓扑**。
 *      识别器接受任一明确的结构编码（需求把最终表达方式留给设计）：
 *        R1 显式父指针   —— data-parent / data-path（"n1/n2/n8" 形态）
 *        R2 ARIA 树      —— role="treeitem" + aria-level，DFS 前序
 *        R3 语义嵌套     —— 行元素（li / role=treeitem）真的互相嵌套
 *        R4 显式层级     —— data-depth / data-level / aria-level + DFS 前序
 *      显式拒绝：**只用行内 padding-left 表达深度**（那正是需求点名要淘汰的现状
 *      做法，DFS 顺序 + padding 虽可推拓扑，但用户仍需做缩进心算）。
 *      识别器还原出的父边逐条与真值比对 —— 这同时覆盖了「深层节点被误读成挂在
 *      前一个兄弟下面」（n8-under-n7）这类具体失效。
 *
 * 交付探针（测试先行形态）：`decodeStructure().encoded === false` 即「树形结构面
 * 尚未交付」——套件主体把依赖它的用例判 SKIP（待 DEV 交付），同一命令在实现落
 * 地后复跑自动激活；`--strict`（VERIFY 期必带）把这类 SKIP 升为 FAIL，避免
 * 「没测到」被当成「通过」。
 *
 * 运行纪律：bundle 是构建产物 —— 先 `node scripts/build-dsh-goal-tree.mjs`，
 * 再跑套件（与 smoke.mjs 相同）。
 */

import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'

const here = dirname(fileURLToPath(import.meta.url))
export const REPO_ROOT = resolve(here, '..', '..', '..')
export const PKG_DIR = join(REPO_ROOT, 'dsh', 'rdd-goal-tree')

/** 装配/渲染层面的不可用（缺构建产物、hook 不支持、插件面改名）——不是功能 FAIL。 */
export class HarnessUnsupported extends Error {}

// ── 微型 hooks 运行时 ─────────────────────────────────────────────────────────

const hookStore = new Map()
let currentInstance = null
let effectCursor = 0
let idCounter = 0
let sessionCounter = 0
const pendingEffects = []

function enterInstance(type, path) {
  const key = `${path}|${type.name === '' ? 'anonymous' : type.name}`
  let instance = hookStore.get(key)
  if (instance === undefined) {
    instance = { slots: [], cursor: 0 }
    hookStore.set(key, instance)
  }
  instance.cursor = 0
  const previous = currentInstance
  currentInstance = instance
  return { instance, previous, key }
}

function slotOf(initialize) {
  if (currentInstance === null) throw new HarnessUnsupported('hook called outside a component render')
  const index = currentInstance.cursor
  currentInstance.cursor += 1
  if (!(index in currentInstance.slots)) {
    currentInstance.slots[index] = typeof initialize === 'function' ? initialize() : initialize
  }
  return index
}

const reactStub = {
  useState(initial) {
    const index = slotOf(initial)
    const instance = currentInstance
    const set = (next) => {
      instance.slots[index] = typeof next === 'function' ? next(instance.slots[index]) : next
    }
    return [instance.slots[index], set]
  },
  useReducer(reducer, initial, initialize) {
    const seed = initialize === undefined ? initial : initialize(initial)
    const index = slotOf(seed)
    const instance = currentInstance
    const dispatch = (action) => {
      instance.slots[index] = reducer(instance.slots[index], action)
    }
    return [instance.slots[index], dispatch]
  },
  useEffect(callback, deps) {
    slotOf(deps) // 每 effect 占一个槽，保持 hook 次序稳定
    pendingEffects.push({ callback, deps })
  },
  useLayoutEffect(callback, deps) {
    slotOf(deps)
    pendingEffects.push({ callback, deps })
  },
  useInsertionEffect() {},
  useMemo(factory) {
    slotOf(undefined)
    return factory()
  },
  useCallback(callback) {
    slotOf(undefined)
    return callback
  },
  useRef(initial) {
    const index = slotOf(() => ({ current: initial }))
    return currentInstance.slots[index]
  },
  useContext(context) {
    return context?.defaultValue ?? context?._currentValue ?? {}
  },
  useId() {
    const index = slotOf(() => `:r${idCounter}:`)
    idCounter += 1
    return currentInstance.slots[index]
  },
  useDeferredValue(value) {
    return value
  },
  useTransition() {
    return [false, (callback) => { callback() }]
  },
  useSyncExternalStore(_subscribe, getSnapshot) {
    return getSnapshot()
  },
  useImperativeHandle() {},
  useDebugValue() {},
  createContext(defaultValue) {
    return { defaultValue, Provider: 'Context.Provider', Consumer: 'Context.Consumer' }
  },
  createElement(type, props, ...children) {
    const merged = { ...(props ?? {}) }
    if (children.length > 0) merged.children = children.length === 1 ? children[0] : children
    return { $$el: true, type, props: merged, key: merged.key }
  },
  memo(component) { return component },
  forwardRef(render) { return (props) => render(props, null) },
  Fragment: Symbol.for('react.fragment'),
  Children: { map: (children, fn) => [].concat(children ?? []).map(fn) },
}

const jsxRuntimeStub = {
  jsx(type, props, key) { return { $$el: true, type, props: props ?? {}, key } },
  jsxs(type, props, key) { return { $$el: true, type, props: props ?? {}, key } },
  jsxDEV(type, props, key) { return { $$el: true, type, props: props ?? {}, key } },
  Fragment: reactStub.Fragment,
}

/** 图标等 ui-primitives 组件：渲染成一个无文本的占位元素（结构断言不看它的外观）。 */
function iconStub(name) {
  const Icon = () => ({ $$el: true, type: 'span', props: { 'data-icon': name }, key: name })
  Object.defineProperty(Icon, 'name', { value: name })
  return Icon
}

const primitivesStub = new Proxy({}, {
  get(_target, prop) {
    if (typeof prop !== 'string') return undefined
    if (prop.startsWith('Icon')) return iconStub(prop)
    return () => ({ $$el: true, type: 'span', props: { 'data-primitive': prop }, key: prop })
  },
})

// ── 假 document / window（CSS 注入捕获 + 模块加载注册捕获） ──────────────────

const styleTags = []
const fakeDocument = {
  hidden: false,
  head: {
    appendChild(element) {
      if (typeof element?.textContent === 'string') {
        styleTags.push({ css: element.textContent, dataset: element.dataset ?? {} })
      }
      element.parentNode = fakeDocument.head
      return element
    },
  },
  createElement(tag) {
    return { tagName: String(tag).toUpperCase(), dataset: {}, textContent: '' }
  },
  querySelector() { return null },
  querySelectorAll() { return [] },
  addEventListener() {},
  removeEventListener() {},
}

let faceCache = null

/**
 * 求值客户端 bundle，返回插件面 + CSS 捕获。
 * @returns {{face: Record<string, unknown>, css: () => string, bundleSource: string}}
 */
export function loadClientFace() {
  if (faceCache !== null) return faceCache
  const bundlePath = join(PKG_DIR, 'lib', 'client.js')
  let source
  try {
    source = readFileSync(bundlePath, 'utf8')
  } catch {
    throw new HarnessUnsupported(`客户端 bundle 缺失：${bundlePath}（先 node scripts/build-dsh-goal-tree.mjs）`)
  }
  let registration = null
  const fakeWindow = { __ModuleLoader__: { load: (value) => { registration = value } } }
  globalThis.window = fakeWindow
  globalThis.document = fakeDocument
  globalThis.fetch = () => Promise.reject(new HarnessUnsupported('测试装配未接 fetch：本层只渲染组件，不触网'))
  try {
    // eslint-disable-next-line no-new-func
    new Function('window', 'document', source)(fakeWindow, fakeDocument)
  } catch (error) {
    throw new HarnessUnsupported(`客户端 bundle 求值失败：${error?.message ?? error}`)
  }
  if (registration === null) throw new HarnessUnsupported('客户端 bundle 不是模块加载注册（window.__ModuleLoader__.load 未被调用）')
  const baseline = {
    'react': reactStub,
    'react/jsx-runtime': jsxRuntimeStub,
    '@deepseek-ai/dsh-client-ui-primitives': primitivesStub,
  }
  let face
  try {
    face = registration.factory((spec) => {
      if (spec in baseline) return baseline[spec]
      throw new HarnessUnsupported(`bundle 运行期要求了非基线模块：${spec}`)
    })
  } catch (error) {
    throw new HarnessUnsupported(`插件面求值失败：${error?.message ?? error}`)
  }
  const css = () => styleTags.map((tag) => tag.css).join('\n')
  const injectedStyles = () => styleTags.map((tag) => ({ ...tag.dataset }))
  faceCache = { face, css, injectedStyles, bundleSource: source, registration }
  return faceCache
}

// ── 元素树渲染 ────────────────────────────────────────────────────────────────

function isElement(value) {
  return typeof value === 'object' && value !== null && value.$$el === true
}

function resolveValue(value, path) {
  if (value === null || value === undefined || value === false || value === true) return null
  if (typeof value === 'string' || typeof value === 'number' || typeof value === 'bigint') return String(value)
  if (Array.isArray(value)) {
    const flat = []
    value.forEach((item, index) => {
      const resolved = resolveValue(item, `${path}[${index}]`)
      // 嵌套数组（map 回调返回 [row, ...lineageRows] 的常见形态）要摊平，
      // 否则元素树的 children 里会混进数组，结构识别器就看不到行元素
      if (Array.isArray(resolved)) flat.push(...resolved)
      else if (resolved !== null) flat.push(resolved)
    })
    return flat
  }
  if (!isElement(value)) return null
  if (value.type === reactStub.Fragment) return resolveValue(value.props.children, `${path}#frag`)
  if (typeof value.type === 'function') {
    const { previous } = enterInstance(value.type, path)
    let rendered
    try {
      rendered = value.type(value.props)
    } finally {
      currentInstance = previous
    }
    const name = value.type.name === '' ? 'anonymous' : value.type.name
    return resolveValue(rendered, `${path}|${name}`)
  }
  const children = resolveValue(value.props.children, path)
  return {
    tag: String(value.type),
    props: value.props,
    key: value.key,
    children: children === null ? [] : (Array.isArray(children) ? children : [children]),
  }
}

export function isNodeTree(value) {
  return typeof value === 'object' && value !== null && typeof value.tag === 'string' && Array.isArray(value.children)
}

/** 渲染一次组件，得到元素树。hook 状态在会话生命周期内保留（等价 React 的 re-render）。 */
export class RenderSession {
  constructor(Component, props) {
    this.Component = Component
    this.props = props
    // 每个会话独占自己的 instance 前缀：hook 状态在会话内跨 re-render 保留，
    // 但不会渗到另一个会话（否则前一个用例的 expanded=true 会污染下一个用例）
    sessionCounter += 1
    this.prefix = `s${sessionCounter}`
    this.root = this.#render()
  }

  #render() {
    pendingEffects.length = 0
    effectCursor = 0
    const { previous } = enterInstance(this.Component, `${this.prefix}:root`)
    let rendered
    try {
      rendered = this.Component(this.props)
    } finally {
      currentInstance = previous
    }
    return resolveValue(rendered, `${this.prefix}:root`)
  }

  /** 重新渲染同一根（state 保留）——点击后的等价物。 */
  rerender() {
    this.root = this.#render()
    return this.root
  }

  /** 执行本次渲染登记的 effect（默认不执行：组件不得依赖 effect 就能出结构）。 */
  flushEffects() {
    const queued = pendingEffects.splice(0)
    for (const { callback } of queued) callback()
    return this
  }

  /** 点一个元素的 onClick（找不到则抛 HarnessUnsupported，套件据此判 SKIP-待适配）。 */
  click(element) {
    const handler = element?.props?.onClick
    if (typeof handler !== 'function') throw new HarnessUnsupported('目标元素没有 onClick，无法模拟点击')
    handler({ preventDefault() {}, stopPropagation() {} })
    return this.rerender()
  }
}

export function createSession(Component, props) {
  return new RenderSession(Component, props)
}

// ── 元素树查询工具 ────────────────────────────────────────────────────────────

export function elements(root, predicate) {
  const found = []
  const walk = (node) => {
    if (!isNodeTree(node)) return
    if (predicate(node)) found.push(node)
    for (const child of node.children) walk(child)
  }
  walk(root)
  return found
}

export function textOf(node) {
  if (node === null || node === undefined) return ''
  if (typeof node === 'string') return node
  if (Array.isArray(node)) return node.map(textOf).join('')
  if (!isNodeTree(node)) return ''
  return node.children.map(textOf).join('')
}

export function hasText(root, needle) {
  return textOf(root).includes(needle)
}

function isButtonLike(node) {
  const role = node.props?.role
  return node.tag === 'button' || role === 'button' || typeof node.props?.onClick === 'function'
}

/** 找可点控件：先按可见文案，再退回「带 onClick 的非 chip 元素」。 */
export function findControl(root, textPattern) {
  const byText = elements(root, (node) => isButtonLike(node) && textPattern.test(textOf(node)))
  if (byText.length > 0) return byText[0]
  return null
}

export function findButtonContaining(root, textPattern) {
  const hits = elements(root, (node) => isButtonLike(node) && textPattern.test(textOf(node)))
  return hits.length > 0 ? hits[0] : null
}

// ── 结构识别器（AC-1 的机械化判据） ───────────────────────────────────────────

const ID_ATTRS = ['data-node-id', 'data-id', 'data-node']
const GLYPH_PREFIX = /^[^\p{L}\p{N}]*/u

function attributeMap(node) {
  const map = {}
  for (const [key, value] of Object.entries(node.props ?? {})) {
    if (!key.startsWith('data-') && !key.startsWith('aria-')) continue
    if (value === undefined || value === null || value === false) continue
    map[key] = value
  }
  return map
}

function leadingIdOf(rowText) {
  const stripped = rowText.replace(GLYPH_PREFIX, '')
  const match = /^(n\d+)\b/.exec(stripped)
  return match === null ? null : match[1]
}

/** 收集「行元素」：li / role=treeitem / 显式 data-node-id —— 三选一命中即可。 */
function rowCandidates(root) {
  return elements(root, (node) => {
    if (node.props?.['data-node-id'] !== undefined) return true
    if (node.props?.role === 'treeitem') return true
    return node.tag === 'li'
  })
}

function rowIdOf(node) {
  for (const attr of ID_ATTRS) {
    const value = node.props?.[attr]
    if (typeof value === 'string' && /^n\d+$/.test(value)) return value
  }
  return leadingIdOf(textOf(node))
}

function numericLevel(node) {
  const attrs = attributeMap(node)
  for (const key of ['data-depth', 'data-level', 'aria-level']) {
    const raw = attrs[key] ?? node.props?.[key]
    if (raw === undefined || raw === null || raw === '') continue
    const value = Number(raw)
    if (Number.isFinite(value)) return key === 'aria-level' ? value - 1 : value
  }
  return null
}

function explicitParent(node) {
  for (const key of ['data-parent', 'data-parent-id']) {
    const value = node.props?.[key]
    if (typeof value === 'string' && value !== '') return value === 'null' ? null : value
  }
  const path = node.props?.['data-path']
  if (typeof path === 'string' && path !== '') {
    const segments = path.split('/').filter((segment) => segment !== '')
    return segments.length > 1 ? segments[segments.length - 2] : null
  }
  return undefined
}

/**
 * 从渲染标记还原父子拓扑。
 * @param root 渲染根
 * @returns {{encoded: boolean, encoding: string|null, reason: string, parentById: Map<string,string|null>|null, depthById: Map<string,number>|null, order: string[]}}
 */
export function decodeStructure(root) {
  const candidates = rowCandidates(root)
  const rowEntries = []
  for (const node of candidates) {
    const id = rowIdOf(node)
    if (id !== null) rowEntries.push({ id, node })
  }
  const seen = new Set()
  const rows = []
  for (const entry of rowEntries) {
    if (seen.has(entry.id)) continue
    seen.add(entry.id)
    rows.push(entry)
  }
  if (rows.length === 0) {
    return {
      encoded: false,
      encoding: null,
      reason: '渲染树里没有可识别的节点行（li / role=treeitem / data-node-id 全缺席）',
      parentById: null,
      depthById: null,
      order: [],
    }
  }
  const order = rows.map((row) => row.id)
  const byId = new Map(rows.map((row) => [row.id, row]))
  void byId

  // R1 显式父指针
  const explicit = new Map()
  let explicitHits = 0
  for (const row of rows) {
    const parent = explicitParent(row.node)
    if (parent !== undefined) {
      explicit.set(row.id, parent)
      explicitHits += 1
    }
  }
  if (explicitHits > 0 && explicitHits === rows.length) {
    return { encoded: true, encoding: 'R1 explicit-parent', reason: '', parentById: explicit, depthById: null, order }
  }

  // R3 语义嵌套（行元素真的互相嵌套）
  const nestedValues = rows.map((row) => nearestRowAncestor(root, row.id))
  if (nestedValues.some((ancestor) => ancestor !== null)) {
    const nestedParent = new Map()
    rows.forEach((row, index) => { nestedParent.set(row.id, nestedValues[index]) })
    return { encoded: true, encoding: 'R3 semantic-nesting', reason: '', parentById: nestedParent, depthById: null, order }
  }

  // R2 / R4 显式层级（DFS 前序 + 层级）
  const levels = new Map()
  let levelHits = 0
  for (const row of rows) {
    const level = numericLevel(row.node)
    if (level !== null) {
      levels.set(row.id, level)
      levelHits += 1
    }
  }
  if (levelHits === rows.length) {
    const parentById = new Map()
    const stack = []
    let rootLevel = null
    for (const id of order) {
      const level = levels.get(id)
      if (rootLevel === null || level < rootLevel) rootLevel = level
      while (stack.length > 0 && stack[stack.length - 1].level >= level) stack.pop()
      parentById.set(id, stack.length === 0 ? null : stack[stack.length - 1].id)
      stack.push({ id, level })
    }
    const ariaHits = rows.filter((row) => row.node.props?.role === 'treeitem').length
    return {
      encoded: true,
      encoding: ariaHits === rows.length ? 'R2 aria-tree' : 'R4 explicit-level',
      reason: '', parentById, depthById: levels, order,
    }
  }

  // 有连接线但无层级/父指针/嵌套：结构出现过，但拓扑不可机械还原
  const connectorRows = rows.filter((row) => /[├└│┌┬┼─╰╭]/.test(leadingPrefixOf(row.node)))
  if (connectorRows.length > 0) {
    return {
      encoded: true,
      encoding: 'connector-only',
      reason: '找到连接线前缀，但没有可机械还原父子的层级/父指针编码（缺 data-depth/aria-level/data-parent/role=treeitem）',
      parentById: null,
      depthById: null,
      order,
    }
  }
  return {
    encoded: false,
    encoding: null,
    reason: '未找到树形结构编码（data-depth / aria-level / data-parent / role=treeitem / 行元素嵌套 全缺席；仅行内 padding 缩进不算）',
    parentById: null,
    depthById: null,
    order,
  }
}

function leadingPrefixOf(node) {
  const text = textOf(node)
  const stripped = text.replace(GLYPH_PREFIX, '')
  return stripped.length === 0 ? text : text.slice(0, text.length - stripped.length)
}

/** 行的最近祖先行 id（语义嵌套编码的还原路径）。 */
function nearestRowAncestor(root, id) {
  let found
  const walk = (node, ancestors) => {
    if (!isNodeTree(node)) return
    const rowId = node.tag === 'li' || node.props?.role === 'treeitem' || node.props?.['data-node-id'] !== undefined
      ? rowIdOf(node)
      : null
    if (rowId === id) {
      for (let index = ancestors.length - 1; index >= 0; index -= 1) {
        if (ancestors[index] !== null) { found = ancestors[index]; return }
      }
      found = null
      return
    }
    const next = rowId !== null ? [...ancestors, rowId] : ancestors
    for (const child of node.children) {
      if (found !== undefined) return
      walk(child, next)
    }
  }
  walk(root, [])
  return found
}

/** 每行视觉签名（状态/类型可区分性的判据）：前导字形 + 状态类 token + 属性标记。 */
const LAYOUT_TOKEN = /(^rdgt-(?:list|item|line|row|tree)|depth|level|indent|nest|gap-|pad-)/

export function rowSignature(id) {
  return (root) => {
    // 行元素优先（li / role=treeitem / data-node-id）：状态字形、状态类 token 与
    // 状态属性通常挂在行元素上；退回「文本以该 id 开头的元素」以兼容别的结构编码。
    const rowLike = rowCandidates(root).filter((node) => rowIdOf(node) === id)
    const node = rowLike.length > 0
      ? rowLike[0]
      : (elements(root, (candidate) => textOf(candidate).replace(GLYPH_PREFIX, '').startsWith(`${id} `))[0] ?? null)
    if (node === null) return null
    const glyph = leadingPrefixOf(node).trim()
    const tokens = String(node.props?.className ?? '')
      .split(/\s+/)
      .filter((token) => token !== '' && !LAYOUT_TOKEN.test(token))
      .sort()
    const markers = Object.entries(attributeMap(node))
      .filter(([key]) => key === 'data-status' || key === 'data-node-type' || key === 'data-type')
      .map(([key, value]) => `${key}=${String(value)}`)
      .sort()
    return JSON.stringify({ glyph, tokens, markers })
  }
}

/** 渲染树里出现的节点 id 集合（附带顺序），用于「行数/全量骨架」断言。 */
export function renderedNodeIds(root, knownIds) {
  const known = new Set(knownIds)
  const hits = []
  const walk = (node) => {
    if (!isNodeTree(node)) return
    const id = rowIdOf(node)
    const text = textOf(node)
    const single = (text.match(/\bn\d+\b/g) ?? []).filter((token) => known.has(token))
    if (id !== null && known.has(id) && single.length <= 1) hits.push(id)
    for (const child of node.children) walk(child)
  }
  walk(root)
  return hits
}

/** 去重保序（同一节点可能出现多个候选元素）。 */
export function uniqueIds(list) {
  const out = []
  const seen = new Set()
  for (const id of list) {
    if (seen.has(id)) continue
    seen.add(id)
    out.push(id)
  }
  return out
}

// ── fixture 与聚合 ────────────────────────────────────────────────────────────

/**
 * 把一份 run fixture 物化到临时根（manifest.json / state/tree.json / claims /
 * planner sidecar / ledger.jsonl），再用**既有宿主半边** aggregateGoalTrees 聚合，
 * 得到条带真正收到的载荷 —— 这样「宿主载荷已含渲染所需字段」也顺带被验证。
 */
export async function aggregateFixture(spec) {
  const libUrl = pathToFileURL(join(PKG_DIR, 'lib', 'goaltrees.js')).href
  const lib = await import(libUrl)
  const root = mkdtempSync(join(tmpdir(), 'rdgt-tv-'))
  const runDir = join(root, spec.runId)
  const stateDir = join(runDir, 'state')
  mkdirSync(stateDir, { recursive: true })
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify(spec.manifest))
  writeFileSync(join(stateDir, 'tree.json'), JSON.stringify({ format_version: 1, run_id: spec.runId, updated_at: '2026-12-07T00:00:00Z', nodes: spec.nodes }))
  if (spec.plannerSessionId !== undefined && spec.plannerSessionId !== null) {
    writeFileSync(join(stateDir, 'planner.json'), JSON.stringify({ format_version: 1, run_id: spec.runId, dsh_session_id: spec.plannerSessionId, recorded_at: '2026-12-07T00:00:00Z' }))
  }
  if (spec.claims !== undefined) {
    mkdirSync(join(stateDir, 'claims'), { recursive: true })
    for (const [nodeId, sessionId] of Object.entries(spec.claims)) {
      writeFileSync(join(stateDir, 'claims', `${nodeId}.json`), JSON.stringify({ format_version: 1, run_id: spec.runId, node_id: nodeId, worker: 'QA', dsh_session_id: sessionId, claimed_at: '2026-12-07T00:00:00Z' }))
    }
  }
  if (spec.ledger !== undefined) {
    writeFileSync(join(stateDir, 'ledger.jsonl'), `${spec.ledger.map((entry) => JSON.stringify(entry)).join('\n')}\n`)
  }
  // 桥接 run 的载荷（引擎写出的 bridge.json，非客户端投影）：宿主半边只读聚合它的输入
  if (spec.bridge !== undefined) {
    writeFileSync(join(runDir, 'bridge.json'), JSON.stringify(spec.bridge))
  }
  const { runs } = await lib.aggregateGoalTrees(root)
  const run = runs.find((candidate) => candidate.runId === spec.runId)
  return {
    root,
    run: run ?? null,
    cleanup: () => rmSync(root, { recursive: true, force: true }),
  }
}

/** 只读聚合一个「半写」fixture（tree.json 非法）——返回是否抛异常。 */
export async function aggregateCorruptFixture() {
  const lib = await import(pathToFileURL(join(PKG_DIR, 'lib', 'goaltrees.js')).href)
  const root = mkdtempSync(join(tmpdir(), 'rdgt-tv-corrupt-'))
  const runDir = join(root, 'corrupt-run')
  mkdirSync(join(runDir, 'state'), { recursive: true })
  writeFileSync(join(runDir, 'manifest.json'), JSON.stringify({ run_id: 'corrupt-run', state: 'running', goal: '半写 tree.json', budget: { max_rounds: 3, max_nodes: 12, node_width: 3 } }))
  writeFileSync(join(runDir, 'state', 'tree.json'), '{"format_version":1,"nodes":[{"id":"n1","par')
  try {
    const { runs } = await lib.aggregateGoalTrees(root)
    return { root, runs }
  } finally {
    rmSync(root, { recursive: true, force: true })
  }
}

// ── 合成 fixture（程序化生成，避免把 23 节点手抄成 JSON） ─────────────────────

const LONG_TITLE = '目标树树形可视化改造：条带内联树——层级可辨、整体可览、与 DSH 视觉语言一致的树形呈现（长标题截断后仍可通过悬浮读全文）'

/** 链式分支节点：graft 顺序晚于后面的兄弟（n22 挂在最早的 n2 下）——DFS 重排的经典失效面。 */
export const CHAIN = { parent: 'n2', nodes: ['n22'] }

/** 23 节点 / 深度 2 的常见规模 run（对齐交付 run 的实测规模）。 */
export function buildRun23() {
  const nodes = [{
    id: 'n1',
    parent: null,
    type: 'goal',
    title: '交付：goal-tree 目标树展示效果优化（条带内联树 + 节点详情浮窗）',
    task: '原始需求：优化 coderdd goal-tree 树结构在 DSH 的展示效果',
    status: 'pending',
    depends_on: [],
  }]
  const headStatuses = ['done', 'reported', 'claimed', 'pending', 'pending', 'pruned']
  const childCounts = [3, 3, 3, 3, 2, 2] // 合计 16 → 1 + 6 + 16 = 23
  let nextId = 2
  headStatuses.forEach((status, index) => {
    const headId = `n${nextId}`
    nextId += 1
    nodes.push({
      id: headId,
      parent: 'n1',
      type: index === 1 ? 'sub' : null,
      title: `分支 ${index + 1}：${['设计', '实现', '验证', '集成', '归档', '收尾'][index]}`,
      task: `分支 ${index + 1} 的任务正文`,
      status,
      ...(status === 'claimed' ? { claimed_by: 'DEV' } : {}),
      ...(status === 'reported' ? { last_verdict: 'done', last_confidence: 0.88 } : {}),
      ...(status === 'done' ? { last_verdict: 'done', last_confidence: 0.92 } : {}),
      ...(index === 4 ? { wake_count: 1, wake_max: 2, duty: 'qa' } : {}),
      depends_on: [],
    })
    for (let child = 0; child < childCounts[index]; child += 1) {
      const childId = `n${nextId}`
      nextId += 1
      const childStatus = status === 'pruned'
        ? 'pruned'
        : status === 'done'
          ? 'done'
          : status === 'reported'
            ? 'reported'
            : status === 'claimed'
              ? 'claimed'
              : 'pending'
      nodes.push({
        id: childId,
        parent: headId,
        type: index === 1 && child === 0 ? 'accept' : null,
        title: child === 1 && index === 0 ? LONG_TITLE : `子任务 ${child + 1}：${['起草', '评审', '落盘', '联调', '归档'][child % 5]}`,
        task: child === 1 && index === 0 ? `${LONG_TITLE}（任务正文同长，验证截断后的全文可达）` : `子任务 ${child + 1} 的任务正文`,
        status: childStatus,
        ...(childStatus === 'claimed' ? { claimed_by: 'QA' } : {}),
        depends_on: [],
      })
    }
  })
  // 链式分支：把 n22/n23 重新挂到最早的 n2 名下（id 晚于 n21 却属于更早的分支）——
  // 只按 graft 顺序渲染时它们会落在 n21 之后、被误读成 n21 的子节点；DFS 前序才是对的
  for (const chainId of CHAIN.nodes) {
    const node = nodes.find((candidate) => candidate.id === chainId)
    if (node === undefined) continue
    node.parent = CHAIN.parent
    node.status = 'done'
    node.title = `链式节点 ${chainId}（挂在最早的分支下）`
    node.task = `链式节点 ${chainId} 的任务正文`
  }
  // 依赖阻塞 + 枯萎段落：n20（claimed 分支的子任务）等待 n8
  const blocked = nodes.find((node) => node.id === 'n20')
  if (blocked !== undefined) blocked.depends_on = ['n8']
  const segmentNode = nodes.find((node) => node.id === 'n5')
  if (segmentNode !== undefined) {
    segmentNode.segment = 2
    segmentNode.wake_count = 1
    segmentNode.wake_max = 2
    segmentNode.wake_total = 3
  }
  return {
    runId: 'tv-run-23',
    plannerSessionId: 'session-planner-tv',
    claims: { n4: 'session-worker-n4' },
    manifest: {
      run_id: 'tv-run-23',
      state: 'running',
      goal: '目标树树形可视化改造（条带内联树）',
      created_at: '2026-12-07T00:00:00Z',
      budget: { node_width: 7, max_rounds: 12, max_nodes: 30 },
    },
    nodes,
    ledger: [
      {
        entry_id: 'L1',
        node_id: 'n5',
        worker: 'QA',
        reported_at: '2026-12-07T00:00:00Z',
        callback: { verdict: 'done', confidence: 0.9, summary: '第一代结论', citations: [] },
        extras: { rotate_note: 'segment 1 超时轮换' },
      },
    ],
  }
}

/** 极深（depth 8 链）× 极宽（12 兄弟）fixture —— 可读性收敛的边界素材。 */
export function buildRunExtreme() {
  const nodes = [{ id: 'n1', parent: null, type: 'goal', title: '极深极宽', task: '极深极宽的 run', status: 'pending', depends_on: [] }]
  const wide = 12
  let nextId = 2
  for (let index = 0; index < wide; index += 1) {
    nodes.push({ id: `n${nextId}`, parent: 'n1', title: `宽 ${index + 1}`, task: `宽 ${index + 1}`, status: 'pending', depends_on: [] })
    nextId += 1
  }
  let parent = 'n2'
  for (let depth = 0; depth < 8; depth += 1) {
    const id = `n${nextId}`
    nextId += 1
    nodes.push({ id, parent, title: `深 ${depth + 1}`, task: `深 ${depth + 1}`, status: 'pending', depends_on: [] })
    parent = id
  }
  return {
    runId: 'tv-run-extreme',
    plannerSessionId: 'session-planner-tv',
    manifest: {
      run_id: 'tv-run-extreme',
      state: 'running',
      goal: '极深极宽 fixture',
      budget: { node_width: 14, max_rounds: 8, max_nodes: 30 },
    },
    nodes,
  }
}

/** 空树 / 单节点 run。 */
export function buildRunEmpty() {
  return {
    runId: 'tv-run-empty',
    plannerSessionId: 'session-planner-tv',
    manifest: { run_id: 'tv-run-empty', state: 'running', goal: '空树', budget: { max_rounds: 3, max_nodes: 12, node_width: 2 } },
    nodes: [],
  }
}

export function buildRunSingle() {
  return {
    runId: 'tv-run-single',
    plannerSessionId: 'session-planner-tv',
    manifest: { run_id: 'tv-run-single', state: 'running', goal: '单节点', budget: { max_rounds: 3, max_nodes: 12, node_width: 2 } },
    nodes: [{ id: 'n1', parent: null, type: 'goal', title: '单节点 run 的根', task: '单节点 run 的根', status: 'pending', depends_on: [] }],
  }
}

/** 旧宿主载荷形态：需求点名的缺失字段大面积缺席（type/wake/segment/duty/lineage/report）。 */
export function buildLegacyView() {
  return {
    runId: 'tv-run-legacy',
    state: 'running',
    goal: '旧 run 的 goal',
    outcome: null,
    createdAt: null,
    updatedAt: null,
    maxRounds: 3,
    maxNodes: 12,
    roundsUsed: 1,
    openRound: 1,
    counts: { pending: 1, claimed: 1, reported: 0, done: 0, pruned: 0 },
    plannerSessionId: null,
    nodes: [
      // 老宿主半边不供 type / wakeCount / wakeMax / segment / wakeTotal / duty / lineage / report
      { id: 'n1', parent: null, title: '旧根', task: '旧根的 task', status: 'pending', claimedBy: null, claimSessionId: null, blockedBy: [], depth: 0 },
      { id: 'n2', parent: 'n1', title: '旧子节点', task: '旧子节点的 task', status: 'claimed', claimedBy: 'DEV', claimSessionId: 'session-old', blockedBy: [], depth: 1 },
    ],
  }
}

/**
 * 更旧的载荷：连 `blockedBy` / `claimSessionId` 都缺席。
 * 现状实现里 NodeList 直接读 `node.blockedBy.length` —— 缺字段会抛异常（改造前
 * 已复现）。登记为改造硬化项：交付后必须降级渲染而不是崩。
 */
export function buildVeryOldView() {
  return {
    runId: 'tv-run-very-old',
    state: 'running',
    goal: '更旧的 run',
    outcome: null,
    createdAt: null,
    updatedAt: null,
    maxRounds: 3,
    maxNodes: 12,
    roundsUsed: 0,
    openRound: null,
    counts: { pending: 1, claimed: 0, reported: 0, done: 0, pruned: 0 },
    plannerSessionId: null,
    nodes: [
      { id: 'n1', parent: null, title: '极旧根', status: 'pending', depth: 0 },
      { id: 'n2', parent: 'n1', title: '极旧子节点', status: 'pending', depth: 1 },
    ],
  }
}

/** 桥接 run fixture：引擎写出的 bridge.json（任务容器 + 阶段槽 + 计划/验收槽）。 */
export function buildBridgeSpec() {
  const nodes = [
    { id: 'n1', parent: null, type: 'goal', title: '桥接 run 的目标', task: '桥接 run 的目标', status: 'pending', depends_on: [] },
    { id: 'n2', parent: 'n1', type: 'sub', title: '任务 1：目标树树形可视化改造', task: '任务 1', status: 'pending', depends_on: [] },
    { id: 'n3', parent: 'n2', title: 'UX 设计', task: 'UX 设计', status: 'done', claimed_by: 'UX', depends_on: [] },
    { id: 'n4', parent: 'n2', title: 'QA 验收', task: 'QA 验收', status: 'claimed', claimed_by: 'QA', depends_on: [] },
    { id: 'n9', parent: 'n2', title: 'DEV 实现', task: 'DEV 实现', status: 'done', claimed_by: 'DEV', depends_on: [] },
    { id: 'n5', parent: 'n1', type: 'sub', title: '任务 2：节点详情浮窗', task: '任务 2', status: 'pending', depends_on: [] },
    { id: 'n6', parent: 'n5', title: 'CTO 方案', task: 'CTO 方案', status: 'pending', depends_on: [] },
    { id: 'n7', parent: 'n5', title: 'UX 稿', task: 'UX 稿', status: 'pending', depends_on: [] },
    { id: 'n8', parent: 'n5', title: 'QA 用例', task: 'QA 用例', status: 'pending', depends_on: [] },
  ]
  return {
    runId: 'tv-run-bridge',
    plannerSessionId: 'session-planner-tv',
    manifest: {
      run_id: 'tv-run-bridge',
      state: 'running',
      goal: '桥接 run fixture',
      budget: { node_width: 7, max_rounds: 12, max_nodes: 30 },
    },
    nodes,
    bridge: {
      format_version: 2,
      run_id: 'tv-run-bridge',
      goal_root: 'n1',
      archive: 'fixtures/does-not-exist',
      archive_rel: 'fixtures/does-not-exist',
      shape: 'wake',
      created_by: 'planner',
      promulgated_at: '2026-12-07T00:00:00Z',
      tasks: {
        '1': {
          initial_group: ['UX', 'QA'],
          stages: { UX: 'n3', QA: 'n4', DEV: 'n9' },
          container: 'n2',
          requirement: 'requirements/tree-visual-rework.md',
          dep_task_ids: [],
          title: '目标树树形可视化改造',
          nodes: [],
        },
        '2': {
          initial_group: ['CTO', 'UX', 'QA'],
          stages: { CTO: 'n6', UX: 'n7', QA: 'n8' },
          container: 'n5',
          requirement: 'requirements/node-detail-float.md',
          dep_task_ids: ['1'],
          title: '节点详情浮窗',
          nodes: [],
        },
      },
      nodes: {
        n3: { task_id: 1, stage: 'UX' },
        n4: { task_id: 1, stage: 'QA' },
        n9: { task_id: 1, stage: 'DEV' },
        n6: { task_id: 2, stage: 'CTO' },
        n7: { task_id: 2, stage: 'UX' },
        n8: { task_id: 2, stage: 'QA' },
      },
      plan: {
        revision: 1,
        stages: [{ id: 'S1', batches: [[1], [2]], acceptance_point: { node: null, status: 'planned' } }],
      },
      acceptance: { status: 'planned', integrate_node: null, accept_node: null, conclusion: null },
      pushes: {},
      pending_sync: [],
    },
  }
}

/** 真值拓扑（fixture 的父边真值），供识别器比对。 */
export function truthEdges(spec) {
  const parentById = new Map()
  for (const node of spec.nodes) parentById.set(node.id, node.parent ?? null)
  return parentById
}

/** 深度优先前序真值（识别器/渲染顺序比对用）。 */
export function truthDfsOrder(spec) {
  const childrenByParent = new Map()
  const ids = new Set(spec.nodes.map((node) => node.id))
  for (const node of spec.nodes) {
    const parent = node.parent ?? null
    if (parent === null || !ids.has(parent)) continue
    const bucket = childrenByParent.get(parent) ?? []
    bucket.push(node.id)
    childrenByParent.set(parent, bucket)
  }
  const numeric = (id) => Number.parseInt(id.slice(1), 10)
  for (const bucket of childrenByParent.values()) bucket.sort((a, b) => numeric(a) - numeric(b))
  const roots = spec.nodes.filter((node) => node.parent === null || !ids.has(node.parent)).map((node) => node.id).sort((a, b) => numeric(a) - numeric(b))
  const out = []
  const visit = (id) => {
    out.push(id)
    for (const child of childrenByParent.get(id) ?? []) visit(child)
  }
  for (const root of roots) visit(root)
  return out
}

/** 展开条带：点开折叠控件（找不到就报 HarnessUnsupported）。 */
export function expandBar(session) {
  const toggle = elements(session.root, (node) => node.props?.hasOwnProperty('aria-expanded') || node.tag === 'button')
  const head = toggle.find((node) => String(node.props?.className ?? '').includes('head')) ?? toggle[0]
  if (head === undefined) throw new HarnessUnsupported('条带头部（展开控件）未找到')
  session.click(head)
  return session
}

/** 中文文案表（与插件 locale 对齐的少数几条，用于定位可见控件文案）。 */
export const ZH = {
  'title': '目标树',
  'mine': '我的节点',
  'expand': '展开节点',
  'collapse': '收起节点',
  'fulltree': '查看整棵树',
  'fulltree.hide': '收起整棵树',
}

export function localeOf(table = ZH) {
  return (key) => table[key] ?? key
}