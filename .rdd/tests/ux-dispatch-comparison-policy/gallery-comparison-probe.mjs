#!/usr/bin/env node
// gallery-comparison-probe.mjs — 对比页模板「本批对比类型横幅」渲染探针（无浏览器）
//
// 目的：把 rdd-ux/templates/mockup-gallery.html 的渲染脚本在桩 DOM 中真实执行一遍，
// 取回 ① 每张稿卡片的 badge / 正文，② **全部被渲染元素**（id → 文本），供 QA 断言
// 「对比页顶部展示本批对比类型与受控基准」「旧 manifest（无对比字段）不渲染多余标识
// 且不泄漏 null」等行为。
//
// 为什么返回「全部元素」而不是只取某个固定 id：需求只规定「顶部展示」，未规定落在哪个
// DOM 元素（title / hint / 新增横幅条 / gallery 顶部）。探针不预设落点，由 QA 适配层
// 按「显式横幅元素 → 标题/提示行 → gallery 首个卡片之前的文本」三级顺序定位。
//
// 为什么不用无头浏览器：DSH 受限文件沙箱会拒命名管道，headless Chromium 启动即崩
// （tips 20261202T073931Z-QA-0dc5）。本探针只执行模板自身的渲染函数，不涉及网络与命名管道。
//
// 用法：
//   node gallery-comparison-probe.mjs <template.html> <manifest.json> [--json]
// 输出（stdout，单行 JSON）：
//   { ok, error?, htmlLength, cardCount, cards:[{ id, badges:[], text, hasRuntimeLeak }],
//     elements:[{ id, text, htmlLength }], galleryTopText, harnessErrors:[] }
// 退出码：0 = 已成功解析出卡片；1 = 探针自身失败（模板/清单不可读、脚本异常）

import fs from "node:fs";

function fail(message) {
  process.stdout.write(JSON.stringify({ ok: false, error: message, cards: [], elements: [] }));
  process.exit(1);
}

const [templatePath, manifestPath] = process.argv.slice(2);
if (!templatePath || !manifestPath) fail("用法：node gallery-comparison-probe.mjs <template.html> <manifest.json>");
if (!fs.existsSync(templatePath)) fail(`模板不存在：${templatePath}`);
if (!fs.existsSync(manifestPath)) fail(`manifest 不存在：${manifestPath}`);

const template = fs.readFileSync(templatePath, "utf8");
const manifestText = fs.readFileSync(manifestPath, "utf8").replace(/^\uFEFF/, "");

// 取最后一个不含 id 属性的 <script> 块 = 模板渲染脚本（第一个是 <script id="rdd-manifest" type="application/json">）
const scriptBlocks = [...template.matchAll(/<script(?![^>]*\bid=)[^>]*>([\s\S]*?)<\/script>/gi)];
if (scriptBlocks.length === 0) fail("模板中未找到渲染脚本 <script> 块");
const scriptBody = scriptBlocks[scriptBlocks.length - 1][1];
if (!/cardHtml|buildGalleryHtml|variant/i.test(scriptBody)) fail("渲染脚本中未找到卡片渲染函数（cardHtml/buildGalleryHtml）");

function makeEl(id) {
  return {
    id,
    textContent: "",
    innerHTML: "",
    className: "",
    style: {},
    dataset: {},
    classList: { add() {}, remove() {}, toggle() {}, contains() { return false; } },
    addEventListener() {},
    removeEventListener() {},
    setAttribute() {},
    getAttribute() { return null; },
    removeAttribute() {},
    querySelector() { return null; },
    querySelectorAll() { return []; },
    closest() { return null; },
    appendChild() {},
    replaceWith() {},
    insertAdjacentHTML() {},
    focus() {},
    click() {},
  };
}

const registry = new Map();
function getEl(id) {
  if (!registry.has(id)) registry.set(id, makeEl(id));
  return registry.get(id);
}

// 内嵌 manifest（模板默认的内嵌模式）
getEl("rdd-manifest").textContent = manifestText;

const documentStub = {
  readyState: "complete",
  getElementById: getEl,
  createElement: (tag) => makeEl(`<${tag}>`),
  querySelector: () => null,
  querySelectorAll: () => [],
  addEventListener() {},
  documentElement: makeEl("html"),
  body: makeEl("body"),
  head: makeEl("head"),
  fullscreenElement: null,
  exitFullscreen() {},
};

const windowStub = { CSS: { escape: (s) => String(s) }, addEventListener() {} };
const locationStub = { protocol: "file:" };
const fetchStub = () => Promise.reject(new Error("file:// 下 fetch 不可用（探针走内嵌 manifest）"));

const errors = [];
try {
  // eslint-disable-next-line no-new-func
  const runner = new Function("document", "window", "fetch", "location", "console", scriptBody);
  runner(documentStub, windowStub, fetchStub, locationStub, {
    log() {},
    warn(...a) { errors.push(["warn", ...a].join(" ")); },
    error(...a) { errors.push(["error", ...a].join(" ")); },
  });
} catch (e) {
  fail(`模板渲染脚本执行抛错：${e && e.message ? e.message : String(e)}`);
}

// 模板在 Promise.then 中渲染，等微任务/宏任务队列清空
await new Promise((r) => setTimeout(r, 0));
await new Promise((r) => setTimeout(r, 0));

const gallery = getEl("gallery");
const html = String(gallery.innerHTML || "");
if (!html.trim()) fail("渲染后 gallery 为空（模板未渲染任何卡片）");

function unescapeHtml(s) {
  return String(s)
    .replace(/&lt;/g, "<")
    .replace(/&gt;/g, ">")
    .replace(/&quot;/g, '"')
    .replace(/&#39;/g, "'")
    .replace(/&amp;/g, "&");
}

function stripTags(s) {
  return unescapeHtml(String(s).replace(/<[^>]*>/g, " ")).replace(/\s+/g, " ").trim();
}

// 以 <section class="variant"> 为卡片边界切块；data-id 不依赖属性顺序
const sectionRe = /<section\b[^>]*class="[^"]*\bvariant\b[^"]*"[^>]*>/gi;
const marks = [];
for (const m of html.matchAll(sectionRe)) marks.push({ index: m.index, tag: m[0] });
const cards = [];
for (let i = 0; i < marks.length; i++) {
  const from = marks[i].index;
  const to = i + 1 < marks.length ? marks[i + 1].index : html.length;
  const block = html.slice(from, to);
  const idMatch = /\bdata-id="([^"]*)"/i.exec(marks[i].tag);
  const badges = [];
  for (const b of block.matchAll(/<span\b[^>]*class="[^"]*\bbadge\b[^"]*"[^>]*>([\s\S]*?)<\/span>/gi)) {
    badges.push(stripTags(b[1]));
  }
  const text = stripTags(block);
  cards.push({
    id: idMatch ? unescapeHtml(idMatch[1]) : null,
    badges,
    text,
    hasRuntimeLeak: /undefined|null|\[object Object\]|NaN/.test(text),
  });
}

// 全部被渲染元素：文本 = textContent + innerHTML 去标签（两路都取，兼容模板任一写法）
const elements = [];
for (const el of registry.values()) {
  const raw = String(el.textContent || "") + " " + String(el.innerHTML || "");
  const text = stripTags(raw).slice(0, 4000);
  elements.push({ id: el.id, text, htmlLength: String(el.innerHTML || "").length });
}

// gallery 内首个卡片之前的文本（「顶部」兜底判定面）
const galleryTopText = (marks.length > 0 ? stripTags(html.slice(0, marks[0].index)) : stripTags(html)).slice(0, 4000);

process.stdout.write(JSON.stringify({
  ok: cards.length > 0,
  htmlLength: html.length,
  cardCount: cards.length,
  cards,
  elements,
  galleryTopText,
  harnessErrors: errors.slice(0, 10),
}));
process.exit(cards.length > 0 ? 0 : 1);
