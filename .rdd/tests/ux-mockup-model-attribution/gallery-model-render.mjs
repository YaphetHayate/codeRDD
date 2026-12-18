#!/usr/bin/env node
// gallery-model-render.mjs — 对比页模板「卡片可见标注」渲染探针（无浏览器）
//
// 目的：把 rdd-ux/templates/mockup-gallery.html 的渲染脚本在桩 DOM 中真实执行一遍，
// 取回每张稿卡片实际渲染出的 badge 文本与卡片正文，供 QA 断言「每张卡片可见模型标注」
// 「多稿各标各自模型（不张冠李戴）」「缺模型时不崩/不泄漏 null」等行为。
//
// 为什么不用无头浏览器：DSH 受限文件沙箱会拒命名管道，headless Chromium 启动即崩
// （tips 20261202T073931Z-QA-0dc5）。本探针只执行模板自身的渲染函数，不涉及网络与命名管道。
//
// 用法：
//   node gallery-model-render.mjs <template.html> <manifest.json> [--json]
// 输出（stdout，单行 JSON）：
//   { ok, error?, htmlLength, cards:[{ id, badges:[], text, hasControlBadge }] }
// 退出码：0 = 已成功解析出卡片；1 = 探针自身失败（模板/清单不可读、脚本异常）

import fs from "node:fs";
import path from "node:path";

function fail(message) {
  process.stdout.write(JSON.stringify({ ok: false, error: message, cards: [] }));
  process.exit(1);
}

const [templatePath, manifestPath] = process.argv.slice(2);
if (!templatePath || !manifestPath) fail("用法：node gallery-model-render.mjs <template.html> <manifest.json>");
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
  const el = {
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
    focus() {},
    click() {},
  };
  return el;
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
    hasControlBadge: badges.some((b) => /对照/.test(b)),
    hasUnknownMarker: /未知/.test(text),
    hasRuntimeLeak: /undefined|null|\[object Object\]|NaN/.test(text),
  });
}

process.stdout.write(JSON.stringify({
  ok: cards.length > 0,
  htmlLength: html.length,
  cardCount: cards.length,
  cards,
  harnessErrors: errors.slice(0, 10),
}));
process.exit(cards.length > 0 ? 0 : 1);
