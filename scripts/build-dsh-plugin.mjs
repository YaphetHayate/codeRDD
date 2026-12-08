#!/usr/bin/env node
/**
 * 构建 @coderrdd/dsh-rdd-explore 独立分发包（rdd-explore-plugin 需求 1）。
 *
 * 管线（真相源 = codeRDD dsh/dsh-rdd-explore/，git 追踪；零 DSH-checkout 改动）：
 *   1. 同步 vendored guide：rdd-engine/references/exploration-guide.md
 *      → dsh/dsh-rdd-explore/assets/rdd-engine/references/exploration-guide.md
 *   1b. 同步 vendored 预设模型解析器（preset-default-model 单源）：
 *      dsh/shared/preset-models.ts → dsh/dsh-rdd-explore/src/_vendor/preset-models.ts
 *      （与 rdd-goal-tree 的副本同源；改副本会在下次构建被覆盖）
 *   2. 生成 tsconfig.gen.json：把 tsconfig.json 里 `paths` 的
 *      `../../../dsh/deepseek-harness-master/` 前缀重定根到 DSH checkout
 *      （`@deepseek-ai/*` 的类型从 checkout 的 lib/types 解析，运行时导入
 *      仍是裸 peer 说明符，由 profile 的安装解析）
 *   3. tsc -p tsconfig.gen.json（真相源目录内）→ lib/
 *   4. npm pack（真相源目录，预构建 lib/ 进包）→ 双产物：
 *        dist/plugin/dsh-rdd-explore.tgz               # 固定名（Release latest 直链）
 *        dist/plugin/dsh-rdd-explore-<version>.tgz     # 带版本名归档
 *
 * 校验：
 *   C1 vendored guide 与 rdd-engine 真相源逐字节一致（漂移即失败）
 *   C1b vendored preset-models.ts 与 dsh/shared 单源逐字节一致（漂移即失败）
 *   C2 tarball 文件名与 package.json name/version 推导一致
 *   C3 包内契约成员：package.json + cordis.patch.yml + lib/index.js +
 *      assets/rdd-engine/references/exploration-guide.md + lib/_vendor/preset-models.js
 *   C4 包内条目全部位于 package/ 前缀下
 *
 * --check（CI）：只跑 C1 + C1b + manifest 不变量（dsh.bundle 声明 / peers 规格 /
 * files 清单 / patch 行），不构建、不落盘。
 *
 * 环境约束（DSH 沙箱）：node 子进程禁止管道 stdio（EPERM），故 npm 经 shell 以
 * stdio:inherit 运行，产物名从输出目录发现（不捕获 stdout）。
 *
 * DSH checkout 定位（依序）：环境变量 RDD_DSH_CHECKOUT → codeRDD 仓的
 * ../dsh/deepseek-harness-master（兄弟布局，0.2.x 目标树）。未命中时 fail-loud
 * 并给出设置指引。
 *
 * 用法:
 *   node scripts/build-dsh-plugin.mjs            # 全管线 → dist/plugin/
 *   node scripts/build-dsh-plugin.mjs --check    # CI 一致性校验
 * 零依赖：node:fs / node:path / node:child_process / node:os / node:zlib。
 * @module coderrdd/build-dsh-plugin
 */

import { execFileSync, spawnSync } from 'node:child_process'
import {
  copyFileSync, existsSync, mkdirSync, mkdtempSync,
  readFileSync, readdirSync, rmSync, statSync, writeFileSync,
} from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join, resolve } from 'node:path'
import { gunzipSync } from 'node:zlib'
import { fileURLToPath } from 'node:url'

const repoRoot = join(dirname(fileURLToPath(import.meta.url)), '..')
const pluginDir = join(repoRoot, 'dsh', 'dsh-rdd-explore')
const outDir = join(repoRoot, 'dist', 'plugin')
const checkMode = process.argv.includes('--check')

const toPosix = p => p.split('\\').join('/')
const fail = msg => { console.error(`✗ ${msg}`); process.exit(1) }

// --- manifest（真相源） ---
const pkgPath = join(pluginDir, 'package.json')
if (!existsSync(pkgPath)) fail('dsh/dsh-rdd-explore/package.json not found — 插件真相源缺失')
const pkg = JSON.parse(readFileSync(pkgPath, 'utf8'))
if (pkg.name !== '@coderrdd/dsh-rdd-explore') fail(`unexpected package name: ${pkg.name}`)
const expectedTarName = pkg.name.replace(/^@/, '').replace('/', '-') + `-${pkg.version}.tgz`

const guideSrc = join(repoRoot, 'rdd-engine', 'references', 'exploration-guide.md')
const guideDst = join(pluginDir, 'assets', 'rdd-engine', 'references', 'exploration-guide.md')
const patchPath = join(pluginDir, 'cordis.patch.yml')

// ---------------------------------------------------------------------------
// C1 vendored guide 同步（普通模式）/ 漂移校验（CI 模式）
// ---------------------------------------------------------------------------
if (!existsSync(guideSrc)) fail(`rdd-engine guide not found: ${guideSrc}`)
if (checkMode) {
  if (!existsSync(guideDst)) fail(`vendored guide missing: ${guideDst}（运行 node scripts/build-dsh-plugin.mjs 同步）`)
  if (!readFileSync(guideSrc).equals(readFileSync(guideDst))) {
    fail(`vendored guide drifted from rdd-engine truth source: ${toPosix(guideDst)}（运行 node scripts/build-dsh-plugin.mjs 同步）`)
  }
  console.log('ok - vendored exploration-guide in sync with rdd-engine truth source')
} else {
  mkdirSync(dirname(guideDst), { recursive: true })
  copyFileSync(guideSrc, guideDst)
  console.log('ok - vendored exploration-guide synced from rdd-engine')
}

// ---------------------------------------------------------------------------
// C1b vendored preset-models 同步（普通模式）/ 漂移校验（CI 模式）
// preset-default-model：解析器只有 dsh/shared/preset-models.ts 一份源码，两个
// 插件各持一份逐字节一致的副本（rdd-goal-tree 由 build-dsh-goal-tree.mjs 同步）。
// ---------------------------------------------------------------------------
const presetModelsSrc = join(repoRoot, 'dsh', 'shared', 'preset-models.ts')
const presetModelsDst = join(pluginDir, 'src', '_vendor', 'preset-models.ts')
if (!existsSync(presetModelsSrc)) fail(`preset-models single source not found: ${presetModelsSrc}`)
if (checkMode) {
  if (!existsSync(presetModelsDst)) fail(`vendored preset-models missing: ${toPosix(presetModelsDst)}（运行 node scripts/build-dsh-plugin.mjs 同步）`)
  if (!readFileSync(presetModelsSrc).equals(readFileSync(presetModelsDst))) {
    fail(`vendored preset-models drifted from dsh/shared single source: ${toPosix(presetModelsDst)}（改单源后运行 node scripts/build-dsh-plugin.mjs 同步；勿手改副本）`)
  }
  console.log('ok - vendored preset-models in sync with dsh/shared single source')
} else {
  mkdirSync(dirname(presetModelsDst), { recursive: true })
  copyFileSync(presetModelsSrc, presetModelsDst)
  console.log('ok - vendored preset-models synced from dsh/shared')
}

// ---------------------------------------------------------------------------
// manifest 不变量（两种模式都校验）
// ---------------------------------------------------------------------------
{
  const peers = pkg.peerDependencies ?? {}
  for (const dep of [
    '@deepseek-ai/cordis', '@deepseek-ai/dsh-tools', '@deepseek-ai/dsh-subagent',
    '@deepseek-ai/dsh-agent-preset-registry',
    '@deepseek-ai/dsh-llm', '@deepseek-ai/dsh-sandbox-policy', '@deepseek-ai/schemastery',
  ]) {
    if (peers[dep] !== '*') fail(`peerDependencies 缺失或规格非 '*': ${dep}（实际: ${peers[dep] ?? 'absent'}）`)
  }
  if (pkg.dependencies !== undefined && Object.keys(pkg.dependencies).length > 0) {
    fail(`package.json 仍携带 dependencies: ${Object.keys(pkg.dependencies).join(', ')}（7 个 @deepseek-ai/* 必须只以 peers 声明）`)
  }
  if (pkg.dsh?.bundle?.patch !== './cordis.patch.yml') fail('package.json 缺少 dsh.bundle 声明（{ dsh: { bundle: { patch: "./cordis.patch.yml" } } }）')
  for (const entry of ['lib/', 'cordis.patch.yml', 'assets/']) {
    if (!pkg.files?.includes(entry)) fail(`package.json files 清单缺少: ${entry}`)
  }
  if (pkg.private === true) fail('package.json 仍是 private —— 分发包必须可发布')
  if (!existsSync(patchPath)) fail(`bundle patch missing: ${patchPath}`)
  const patch = readFileSync(patchPath, 'utf8')
  if (!patch.includes(`name: '@coderrdd/dsh-rdd-explore'`)) fail('cordis.patch.yml 未插入本包插件行（name）')
  // dsh 0.2.x：worker 的最小权限由 Agent Preset 组合承载（插件的内置只读
  // preset），patch 行通过 agentPreset 指向它——四读工具的裁剪在
  // src/index.ts workerPresetDefinition 里，这里校验的是 patch 的指向。
  if (!/^\s*agentPreset:\s*rdd-explore-worker\s*$/m.test(patch)) {
    fail('cordis.patch.yml 缺少 `agentPreset: rdd-explore-worker`（worker 最小权限基线 = 内置只读 preset）')
  }
  if (/toolFilter:/.test(patch)) fail('cordis.patch.yml 仍携带 toolFilter（dsh 0.2.x 已移除；改用 agentPreset）')
  console.log('ok - manifest invariants (bundle declaration / peers * / files / agentPreset baseline)')
}

if (checkMode) {
  console.log('CHECK OK: dsh-rdd-explore manifest + vendored guide consistent')
  process.exit(0)
}

// ---------------------------------------------------------------------------
// DSH checkout 定位 + 生成的 tsconfig（paths 重定根）
// ---------------------------------------------------------------------------
function findDshCheckout() {
  const candidates = [
    process.env.RDD_DSH_CHECKOUT,
    resolve(repoRoot, '..', 'dsh', 'deepseek-harness-master'),
  ].filter(Boolean)
  return candidates.find(root => existsSync(join(root, 'pnpm-workspace.yaml')))
}

const dshRoot = findDshCheckout()
if (dshRoot === undefined) {
  fail('DSH checkout 未定位（需要 pnpm-workspace.yaml）。设置环境变量 RDD_DSH_CHECKOUT=<dsh checkout 根> 后重试。')
}
const dshRootPosix = toPosix(dshRoot)

/** tsconfig.json 的 paths 以 `../../../dsh/deepseek-harness-master/` 为默认前缀；这里整体换到选中的 checkout。 */
function writeGeneratedTsconfig() {
  const base = readFileSync(join(pluginDir, 'tsconfig.json'), 'utf8')
  const prefix = /\.\.\/\.\.\/\.\.\/dsh\/deepseek-harness[^/]*\//g
  const hits = base.match(prefix)?.length ?? 0
  if (hits === 0) fail('tsconfig.json paths 没有 ../../../*/deepseek-harness*/ 前缀可重定根（类型入口应指向 DSH checkout 的 lib/types）')
  const generated = base.replaceAll(prefix, `${dshRootPosix}/`)
  writeFileSync(join(pluginDir, 'tsconfig.gen.json'), generated)
  console.log(`ok - tsconfig.gen.json: ${hits} path entries -> ${dshRootPosix}`)
}

/** 定位 tsc：插件本地 → 仓库 → checkout。 */
function findTsc() {
  const candidates = [
    join(pluginDir, 'node_modules', 'typescript', 'bin', 'tsc'),
    join(repoRoot, 'node_modules', 'typescript', 'bin', 'tsc'),
    join(dshRoot, 'node_modules', 'typescript', 'bin', 'tsc'),
  ]
  const found = candidates.find(existsSync)
  if (found === undefined) fail(`tsc 未找到（尝试: ${candidates.join('; ')}）`)
  return found
}

// ---------------------------------------------------------------------------
// tsc（真相源目录内）
// ---------------------------------------------------------------------------
writeGeneratedTsconfig()
{
  const result = spawnSync(process.execPath, [findTsc(), '-p', 'tsconfig.gen.json'], { cwd: pluginDir, stdio: 'inherit' })
  if (result.status !== 0) fail(`tsc -p tsconfig.gen.json 失败 (exit ${result.status})`)
}
const libIndex = join(pluginDir, 'lib', 'index.js')
if (!existsSync(libIndex)) fail(`build output missing: ${toPosix(libIndex)}`)
console.log('ok - plugin built (lib/ fresh)')

// ---------------------------------------------------------------------------
// npm pack → 双产物 + 包内校验
// ---------------------------------------------------------------------------
const tmp = mkdtempSync(join(tmpdir(), 'rdd-plugin-pack-'))
const npmCache = join(tmp, 'npm-cache')
mkdirSync(npmCache, { recursive: true })
try {
  const q = p => (/\s/.test(p) ? `"${p}"` : p)
  try {
    execFileSync(`npm.cmd pack --pack-destination ${q(tmp)}`, {
      cwd: pluginDir,
      stdio: 'inherit',
      shell: true,
      env: { ...process.env, npm_config_cache: npmCache, npm_config_update_notifier: 'false' },
    })
  } catch (err) {
    fail(`npm pack 失败: ${err.message}`)
  }
  const produced = readdirSync(tmp).filter(f => f.endsWith('.tgz'))
  if (produced.length !== 1) fail(`npm pack 产物数量异常（${produced.length} 个 .tgz）: ${produced.join(', ')}`)
  if (produced[0] !== expectedTarName) fail(`tarball 文件名 '${produced[0]}' 与清单推导不符（预期 '${expectedTarName}'）`)
  const tarPath = join(tmp, produced[0])

  // 纯 node 解析 tar 成员（ustar 512 字节头遍历）
  const buf = gunzipSync(readFileSync(tarPath))
  const members = []
  {
    let off = 0
    while (off + 512 <= buf.length) {
      const header = buf.subarray(off, off + 512)
      if (header.every(b => b === 0)) break
      const name = header.subarray(0, 100).toString('utf8').replace(/\0.*/, '')
      const sizeField = header.subarray(124, 136).toString('utf8').replace(/[\0 ]/g, '')
      const size = parseInt(sizeField, 8) || 0
      const typeflag = String.fromCharCode(header[156] || 0x30)
      if (typeflag === '0' || typeflag === '\0') members.push(name)
      off += 512 + Math.ceil(size / 512) * 512
    }
  }
  for (const line of members) {
    if (!line.startsWith('package/') || line.endsWith('/')) fail(`tarball 条目越界或为目录: ${line}`)
  }
  // 只看文件成员（目录条目已排除）
  const files = members.filter(l => l !== '' && !l.endsWith('/'))
  for (const required of [
    'package/package.json', 'package/cordis.patch.yml', 'package/lib/index.js',
    'package/assets/rdd-engine/references/exploration-guide.md',
    'package/lib/_vendor/preset-models.js',
  ]) {
    if (!files.includes(required)) fail(`tarball 缺少分发契约成员: ${required}`)
  }
  for (const libMember of ['lib/cache.js', 'lib/dispatch.js', 'lib/recallers/lexical.js']) {
    if (!files.includes(`package/${libMember}`)) fail(`tarball 缺少 lib 构建产物: ${libMember}——files 清单或构建输出不完整`)
  }
  for (const stray of files.filter(f => f.endsWith('.gen.json'))) {
    fail(`tarball 混入生成文件: ${stray}（files 清单应为 lib/ + cordis.patch.yml + assets/）`)
  }

  mkdirSync(outDir, { recursive: true })
  copyFileSync(tarPath, join(outDir, 'dsh-rdd-explore.tgz'))
  copyFileSync(tarPath, join(outDir, `dsh-rdd-explore-${pkg.version}.tgz`))
  const kb = Math.round(statSync(tarPath).size / 1024)
  console.log(`built: dist/plugin/dsh-rdd-explore.tgz + dsh-rdd-explore-${pkg.version}.tgz (${kb} kB, checkout: ${dshRootPosix})`)
}
finally {
  rmSync(tmp, { recursive: true, force: true })
}
