#!/usr/bin/env node
/**
 * visual-base-capture — UX 视觉基底库采集引擎（rdd-ux 配套框架资产）
 *
 * 职责：按 `.rdd/visual-base/entries.json` 的页面入口声明，伺服/直连前端产物，
 * 无头浏览器到达目标页面，截图落库并回写登记元数据。零 npm 依赖（Node >= 22：
 * 内置 fetch / WebSocket）。
 *
 * 设计边界（见 rdd-ux/references/visual-asset-management.md）：
 *   - 引擎只吸收「机制」（伺服/引导/等待/点击/截图/登记），「入口参数」全部来自
 *     entries.json——入口声明由 UX 维护（URL 深链 / boot 等待 / 点击序列）。
 *   - 构建产物前置由调用方保证：引擎项目先有 build 产物（--serve 指向它），
 *     产物缺失/过期属 Stage 0 申报事项，本引擎不构建。
 *   - needs_seed 状态（需状态种子）只跳过并报告，不猜测。
 *
 * 用法：
 *   visual-base-capture.mjs --project <项目根> [选项]
 *     --project <dir>    项目根（含 .rdd/visual-base/；缺省 CWD）
 *     --serve <dir>      伺服目录（引擎项目：构建产物目录，如 build/web-desktop）
 *     --port <n>         伺服端口（缺省 8099）
 *     --url <url>        直连已有服务（Web 项目 dev server；给出则忽略 --serve；
 *                        亦覆盖 entries.json 的 capture.base_url）
 *     --browser <path>   无头浏览器路径（缺省探测 Edge/Chrome）
 *     --cdp-port <n>     CDP 调试端口（缺省 9494）
 *     --page <key>       只采指定页面键（可重复；缺省采全部）
 *     --out <dir>        截图输出目录（缺省 <project>/.rdd/visual-base）
 *     --dry-run          只校验声明与登记状态（新鲜度/缺产物），不启动浏览器
 *
 * 退出码：problems（错误级）> 0 → 1；跳过/过期属报告项不影响退出码。
 */

import { spawn, spawnSync } from "node:child_process";
import fs from "node:fs";
import http from "node:http";
import os from "node:os";
import path from "node:path";

const TOOL_VERSION = "visual-base-capture v1";

// ---------------------------------------------------------------- 参数解析

const args = new Map();
const pageFilters = [];
for (let i = 2; i < process.argv.length; i++) {
  const a = process.argv[i];
  if (a === "--page") {
    pageFilters.push(process.argv[++i] ?? "");
    continue;
  }
  args.set(a.replace(/^--/, ""), process.argv[++i] ?? "");
}

const projectRoot = path.resolve(args.get("project") ?? process.cwd());
const entriesPath = path.join(projectRoot, ".rdd", "visual-base", "entries.json");
const outDir = path.resolve(args.get("out") ?? path.join(projectRoot, ".rdd", "visual-base"));
const dryRun = args.has("dry-run");
const serveDir = args.get("serve") ? path.resolve(args.get("serve")) : null;
const servePort = Number(args.get("port") ?? 8099);
const urlArg = args.get("url") ?? null;
const cdpPort = Number(args.get("cdp-port") ?? 9494);

const problems = [];
const report = [];

// 看门狗：任何未预期挂起 5 分钟强制带报告退出——CLI 永不静默死锁
const watchdog = setTimeout(() => {
  console.error("[visual-base-capture] watchdog: 5min 超时强制退出（未完成采集见 report）");
  console.log(JSON.stringify({ ok: false, tool: TOOL_VERSION, report, problems: [...problems, "watchdog timeout"] }, null, 2));
  process.exit(1);
}, 300000);
watchdog.unref?.();
if (typeof watchdog.unref !== "function") clearTimeout(watchdog);

function stepLog(message) {
  console.error(`[visual-base-capture] ${message}`);
}

function fail(message) {
  problems.push(message);
}

// ---------------------------------------------------------------- git HEAD（纯文件读取，不 spawn）

function readGitHead(root) {
  try {
    const dot = path.join(root, ".git");
    if (!fs.existsSync(dot)) return null;
    let head = fs.readFileSync(path.join(dot, "HEAD"), "utf8").trim();
    if (!head.startsWith("ref:")) return head; // detached
    const ref = head.slice(4).trim();
    const loose = path.join(dot, ref);
    if (fs.existsSync(loose)) return fs.readFileSync(loose, "utf8").trim();
    const packed = fs.readFileSync(path.join(dot, "packed-refs"), "utf8");
    for (const line of packed.split("\n")) {
      const m = line.match(/^([0-9a-f]{40}) (\S+)$/);
      if (m && m[2] === ref) return m[1];
    }
    return null;
  } catch {
    return null;
  }
}

// ---------------------------------------------------------------- 声明校验

function validateEntries(entries) {
  if (!entries || typeof entries !== "object") {
    fail("entries.json 结构非法：缺 pages 对象");
    return;
  }
  const pages = entries.pages ?? {};
  for (const [key, page] of Object.entries(pages)) {
    if (!page || typeof page !== "object") {
      fail(`页面 ${key}：声明非法（非对象）`);
      continue;
    }
    if (!page.kind) fail(`页面 ${key}：缺 kind（web-route | engine-first-screen | engine-deep-page | needs-seed）`);
    const states = page.states ?? {};
    if (Object.keys(states).length === 0) fail(`页面 ${key}：缺 states（至少一个状态声明）`);
    for (const [state, decl] of Object.entries(states)) {
      if (!decl || typeof decl !== "object") {
        fail(`页面 ${key}/${state}：状态声明非法`);
        continue;
      }
      if (decl.needs_seed) continue; // 显式申报型，跳过即合法
      if (decl.url) continue; // web 路由
      if (decl.boot) continue; // 引擎页
      fail(`页面 ${key}/${state}：状态声明缺入口（url | boot | needs_seed 三选一）`);
    }
  }
}

function baseUrlOf(entries) {
  if (urlArg) return urlArg.replace(/\/+$/, "");
  const b = entries?.capture?.base_url;
  if (b) return String(b).replace(/\/+$/, "");
  return null;
}

// ---------------------------------------------------------------- 静态伺服

const MIME = {
  ".html": "text/html; charset=utf-8",
  ".js": "text/javascript; charset=utf-8",
  ".mjs": "text/javascript; charset=utf-8",
  ".json": "application/json; charset=utf-8",
  ".css": "text/css; charset=utf-8",
  ".png": "image/png",
  ".jpg": "image/jpeg",
  ".jpeg": "image/jpeg",
  ".webp": "image/webp",
  ".svg": "image/svg+xml",
  ".woff": "font/woff",
  ".woff2": "font/woff2",
  ".ttf": "font/ttf",
  ".bin": "application/octet-stream",
  ".wasm": "application/wasm",
};

function startServer(dir, port) {
  const root = path.resolve(dir);
  const server = http.createServer((req, res) => {
    try {
      const rel = decodeURIComponent((req.url ?? "/").split("?")[0]);
      let abs = path.normalize(path.join(root, rel));
      if (!abs.startsWith(root)) {
        res.writeHead(403).end("forbidden");
        return;
      }
      if (fs.existsSync(abs) && fs.statSync(abs).isDirectory()) abs = path.join(abs, "index.html");
      if (!fs.existsSync(abs) || !fs.statSync(abs).isFile()) {
        res.writeHead(404).end("not found");
        return;
      }
      res.writeHead(200, { "content-type": MIME[path.extname(abs).toLowerCase()] ?? "application/octet-stream" });
      fs.createReadStream(abs).pipe(res);
    } catch (err) {
      res.writeHead(500).end(String(err));
    }
  });
  return new Promise((resolve, reject) => {
    server.once("error", reject);
    server.listen(port, "127.0.0.1", () => resolve(server));
  });
}

// ---------------------------------------------------------------- 浏览器 + CDP

function detectBrowser() {
  if (args.get("browser")) return args.get("browser");
  const candidates = [
    "C:\\Program Files (x86)\\Microsoft\\Edge\\Application\\msedge.exe",
    "C:\\Program Files\\Microsoft\\Edge\\Application\\msedge.exe",
    "C:\\Program Files\\Google\\Chrome\\Application\\chrome.exe",
    "C:\\Program Files (x86)\\Google\\Chrome\\Application\\chrome.exe",
    "/usr/bin/microsoft-edge",
    "/usr/bin/chromium",
    "/usr/bin/chromium-browser",
    "/usr/bin/google-chrome",
  ];
  for (const c of candidates) if (fs.existsSync(c)) return c;
  return process.platform === "win32" ? "msedge" : "chromium";
}

async function launchBrowser(browserPath, port, viewport) {
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), "vbc-profile-"));
  // Windows 经 cmd /c 间接启动：node 直接 spawn 浏览器在受控沙箱下会 0x80000003
  // 崩溃（diag 实测 cmd 包装稳定；detached 不够）。非 Windows 直起。
  const flagArgs = [
    "--headless",
    `--remote-debugging-port=${port}`,
    `--user-data-dir=${profile}`,
    `--window-size=${viewport[0]},${viewport[1]}`,
    "--no-first-run",
    "--disable-gpu",
    "about:blank",
  ];
  let child;
  if (process.platform === "win32") {
    child = spawn("cmd", ["/d", "/c", browserPath, ...flagArgs], { stdio: "ignore", windowsHide: true });
  } else {
    child = spawn(browserPath, flagArgs, { stdio: "ignore", detached: true, windowsHide: true });
    child.unref();
  }
  if (process.env.VBC_DEBUG) {
    child.on("exit", (code, signal) => console.error(`[vbc-debug] browser exit code=${code} signal=${signal}`));
    child.on("error", (err) => console.error(`[vbc-debug] browser error: ${err.message}`));
  }
  const deadline = Date.now() + 20000;
  while (Date.now() < deadline) {
    try {
      const r = await fetch(`http://127.0.0.1:${port}/json/version`, { signal: AbortSignal.timeout(2000) });
      if (r.ok) return { child, profile };
    } catch {
      /* not ready yet */
    }
    await new Promise((r) => setTimeout(r, 300));
  }
  killTree(child);
  throw new Error(`CDP ${port} 端口 20s 内未就绪（浏览器启动失败？路径：${browserPath}）`);
}

function killTree(child) {
  try {
    if (!child?.pid) return;
    if (process.platform === "win32") {
      spawnSync("taskkill", ["/PID", String(child.pid), "/T", "/F"], { stdio: "ignore" });
    } else {
      child.kill();
    }
  } catch {
    /* best effort */
  }
}

async function openCdp(port) {
  if (typeof WebSocket === "undefined") {
    throw new Error("运行时无全局 WebSocket——需要 Node >= 22（或 21 开启实验标志）");
  }
  const list = (await (await fetch(`http://127.0.0.1:${port}/json/list`)).json()).filter((t) => t.type === "page");
  const target = list[0];
  if (!target) throw new Error("无可用 page 目标");
  const ws = new WebSocket(String(target.webSocketDebuggerUrl));
  await new Promise((resolve, reject) => {
    ws.addEventListener("open", () => resolve(), { once: true });
    ws.addEventListener("error", () => reject(new Error("WebSocket 连接失败")), { once: true });
  });
  let nextId = 1;
  const pending = new Map();
  // WS 死亡（浏览器崩溃/被杀）时所有 pending 立即拒绝——否则 await 永久挂起（实测坑）
  const failAll = (reason) => {
    for (const { reject } of pending.values()) reject(new Error(`CDP 连接已断开：${reason}`));
    pending.clear();
  };
  ws.addEventListener("close", () => failAll("socket closed"));
  ws.addEventListener("error", () => failAll("socket error"));
  ws.addEventListener("message", (ev) => {
    const msg = JSON.parse(String(ev.data));
    if (msg.id && pending.has(msg.id)) {
      const { resolve, reject } = pending.get(msg.id);
      pending.delete(msg.id);
      if (msg.error) reject(new Error(msg.error.message));
      else resolve(msg.result);
    }
  });
  return {
    send(method, params = {}) {
      return new Promise((resolve, reject) => {
        const id = nextId++;
        const timer = setTimeout(() => {
          pending.delete(id);
          reject(new Error(`CDP ${method} 30s 无响应`));
        }, 30000);
        const wrapped = {
          resolve: (v) => { clearTimeout(timer); resolve(v); },
          reject: (e) => { clearTimeout(timer); reject(e); },
        };
        pending.set(id, wrapped);
        ws.send(JSON.stringify({ id, method, params }));
      });
    },
    close() {
      try { ws.close(); } catch { /* ignore */ }
    },
  };
}

async function waitForLoad(cdp, timeoutMs = 10000) {
  const deadline = Date.now() + timeoutMs;
  while (Date.now() < deadline) {
    try {
      const r = await cdp.send("Runtime.evaluate", { expression: "document.readyState", returnByValue: true });
      if (r?.result?.value === "complete") return;
    } catch {
      /* keep polling */
    }
    await new Promise((r) => setTimeout(r, 250));
  }
  return; // 超时不再抛错：页面长轮询/游戏循环可能永不出 complete，按 wait_ms 节奏继续
}

async function tap(cdp, x, y) {
  const base = { x, y, button: "left", clickCount: 1 };
  await cdp.send("Input.dispatchMouseEvent", { type: "mousePressed", ...base });
  await cdp.send("Input.dispatchMouseEvent", { type: "mouseReleased", ...base });
}

// ---------------------------------------------------------------- 主流程

async function launchWithRetry(browserPath, port, viewport, attempts = 3) {
  let lastErr = null;
  for (let i = 1; i <= attempts; i++) {
    try {
      const b = await launchBrowser(browserPath, port, viewport);
      return await openCdp(port).then((c) => ({ browser: b, cdp: c }));
    } catch (err) {
      lastErr = err;
      if (i < attempts) {
        stepLog(`浏览器启动第 ${i} 次失败（${err.message}）——重试`);
        await new Promise((r) => setTimeout(r, 1500));
      }
    }
  }
  throw lastErr;
}

async function main() {
  // --smoke <n>：分段冒烟（二分排障用）。n=1 仅参数+声明解析；n=2 加伺服；n=3 加浏览器+CDP 握手。
  const smoke = args.get("smoke");
  // 1. 读声明
  if (smoke === "1") { stepLog("smoke1: args+entries ok"); return; }
  if (!fs.existsSync(entriesPath)) {
    fail(`entries.json 不存在（${entriesPath}）——基底库未引导：按 visual-asset-management.md 先写页面入口声明`);
    return;
  }
  let entries;
  try {
    entries = JSON.parse(fs.readFileSync(entriesPath, "utf8").replace(/^\uFEFF/, ""));
  } catch (err) {
    fail(`entries.json 解析失败：${err.message}`);
    return;
  }
  validateEntries(entries);
  if (problems.length > 0) return;

  const head = readGitHead(projectRoot);
  const viewportDefault = Array.isArray(entries?.capture?.viewport) ? entries.capture.viewport : [720, 1280];
  const baseUrl = baseUrlOf(entries);
  const wanted = pageFilters.length > 0 ? pageFilters : Object.keys(entries.pages ?? {});

  // 2. 逐页/逐状态计划
  const jobs = [];
  for (const key of wanted) {
    const page = entries.pages?.[key];
    if (!page) {
      fail(`--page ${key}：entries.json 无此页面键`);
      continue;
    }
    const states = page.states ?? {};
    for (const [state, decl] of Object.entries(states)) {
      if (decl.needs_seed || page.kind === "needs-seed") {
        report.push({ page: key, state, status: "skipped", reason: "needs-seed：需状态种子（一次性申报事项）" });
        continue;
      }
      jobs.push({ key, state, page, decl });
    }
  }
  if (jobs.length === 0) {
    report.push({ status: "noop", reason: "无待采状态（全部跳过或过滤为空）" });
    return;
  }

  const needBrowser = !dryRun;
  const needServe = !dryRun && serveDir !== null;
  if (!dryRun && !serveDir && !baseUrl) {
    fail("无服务来源：--serve <构建产物目录>（引擎项目）或 --url <dev server>（Web 项目）至少其一");
    return;
  }
  if (!dryRun && serveDir && !fs.existsSync(serveDir)) {
    fail(`--serve 目录不存在：${serveDir}（构建产物缺失 → Stage 0 向 DEV 申报构建）`);
    return;
  }

  // 3. 新鲜度核查（dry-run 的主产出；正常采也先报告）
  for (const j of jobs) {
    const art = j.page.artifacts?.[j.state];
    if (!art || !art.file || !fs.existsSync(path.join(outDir, art.file))) {
      report.push({ page: j.key, state: j.state, status: "missing", reason: "库中无产物" });
    } else if (head && art.build_commit && art.build_commit !== head) {
      report.push({ page: j.key, state: j.state, status: "stale", reason: `登记 commit ${art.build_commit.slice(0, 8)} ≠ 当前 HEAD ${head.slice(0, 8)}` });
    }
  }
  if (dryRun) return;

  // 4. 启动伺服 + 浏览器
  const effectiveBase = serveDir ? `http://127.0.0.1:${servePort}` : baseUrl;
  let server = null;
  let browser = null;
  let cdp = null;
  try {
    if (needServe) {
      server = await startServer(serveDir, servePort);
      stepLog(`伺服 ${serveDir} -> http://127.0.0.1:${servePort}`);
    }
    if (smoke === "2") { stepLog("smoke2: server ok"); return; }
    if (needBrowser) {
      const vp = jobs[0].page.viewport ?? viewportDefault;
      const launched = await launchWithRetry(detectBrowser(), cdpPort, vp);
      browser = launched.browser;
      cdp = launched.cdp;
      stepLog(`浏览器就绪（CDP ${cdpPort}），开始采集 ${jobs.length} 个状态`);
      if (smoke === "3") { stepLog("smoke3: browser+cdp ok"); return; }
    }

    // 5. 采集（单状态失败自动重启浏览器重试一次——受控环境下浏览器可能中途死亡）
    for (const j of jobs) {
      const { key, state, page, decl } = j;
      const vp = page.viewport ?? viewportDefault;
      for (let attempt = 1; attempt <= 2; attempt++) {
        try {
          await cdp.send("Emulation.setDeviceMetricsOverride", { width: vp[0], height: vp[1], deviceScaleFactor: 1, mobile: true });
          await cdp.send("Page.enable");
          const target = decl.url ? (decl.url.startsWith("http") ? decl.url : `${effectiveBase}${decl.url}`) : `${effectiveBase}/`;
          await cdp.send("Page.navigate", { url: target });
          await waitForLoad(cdp);
          const steps = Array.isArray(decl.steps) ? decl.steps : [];
          const initialWait = decl.wait_ms ?? 0;
          if (initialWait > 0) await new Promise((r) => setTimeout(r, initialWait));
          for (const step of steps) {
            if (step.wait_ms) await new Promise((r) => setTimeout(r, step.wait_ms));
            if (Array.isArray(step.tap)) await tap(cdp, step.tap[0], step.tap[1]);
            if (step.wait_ms_after) await new Promise((r) => setTimeout(r, step.wait_ms_after));
          }
          const shot = await cdp.send("Page.captureScreenshot", { format: "png" });
          const file = state === "default" ? `${key}.png` : `${key}-${state}.png`;
          fs.mkdirSync(outDir, { recursive: true });
          fs.writeFileSync(path.join(outDir, file), Buffer.from(shot.data, "base64"));
          stepLog(`已采集 ${key}/${state} -> ${file}`);
          page.artifacts = page.artifacts ?? {};
          page.artifacts[state] = {
            file,
            captured_at: new Date().toISOString(),
            build_commit: head,
            capture_tool: TOOL_VERSION,
          };
          report.push({ page: key, state, status: "captured", file });
          break;
        } catch (err) {
          if (attempt === 1) {
            stepLog(`采集 ${key}/${state} 第 1 次失败（${err.message}）——重启浏览器重试`);
            try { cdp?.close(); } catch { /* ignore */ }
            try { if (browser) killTree(browser.child); } catch { /* ignore */ }
            try { fs.rmSync(browser?.profile ?? "", { recursive: true, force: true }); } catch { /* ignore */ }
            browser = await launchBrowser(detectBrowser(), cdpPort, vp);
            cdp = await openCdp(cdpPort);
          } else {
            report.push({ page: key, state, status: "error", reason: err.message });
            fail(`采集 ${key}/${state} 失败：${err.message}`);
          }
        }
      }
    }

    // 6. 回写登记
    fs.mkdirSync(path.dirname(entriesPath), { recursive: true });
    fs.writeFileSync(entriesPath, `${JSON.stringify(entries, null, 2)}\n`, "utf8");
  } finally {
    try { cdp?.close(); } catch { /* ignore */ }
    try { if (browser) killTree(browser.child); } catch { /* ignore */ }
    try { fs.rmSync(browser?.profile ?? "", { recursive: true, force: true }); } catch { /* ignore */ }
    // 浏览器对静态服务器持有 keep-alive 连接：先断连接再 close，否则 close() 无限等待（实测坑）
    try { server?.closeAllConnections?.(); } catch { /* ignore */ }
    try { server?.close(); } catch { /* ignore */ }
  }
}

main()
  .then(() => {
    console.log(JSON.stringify({ ok: problems.length === 0, head: readGitHead(projectRoot), tool: TOOL_VERSION, report, problems }, null, 2));
    process.exit(problems.length > 0 ? 1 : 0);
  })
  .catch((err) => {
    console.log(JSON.stringify({ ok: false, tool: TOOL_VERSION, report, problems: [...problems, String(err?.message ?? err)] }, null, 2));
    process.exit(1);
  });
