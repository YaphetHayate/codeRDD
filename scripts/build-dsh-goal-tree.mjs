#!/usr/bin/env node
/**
 * Build @coderrdd/dsh-rdd-goal-tree into an installable dsh profile bundle.
 *
 * Pipeline (zero DSH-checkout mutation — types resolve through generated
 * tsconfig `paths` and a read-only @types/react junction):
 *   0. sync the vendored preset-models parser (preset-default-model):
 *      dsh/shared/preset-models.ts -> src/_vendor/preset-models.ts, the
 *      byte-identical twin of dsh-rdd-explore's copy (build-dsh-plugin.mjs)
 *   1. ensure node_modules/@types/react (junction into the DSH checkout's
 *      pnpm store — build-time only, never packed)
 *   2. write tsconfig.gen.json / tsconfig.client.gen.json with every `paths`
 *      entry re-rooted onto DSH_CHECKOUT (default: the 0.2.x worktree
 *      ../dsh/deepseek-harness-master)
 *   3. tsc -p tsconfig.gen.json         → lib/          (host half, ESM)
 *   4. tsc -p tsconfig.client.gen.json  → lib/_client/  (browser half, CJS)
 *   5. wrap lib/_client/index.js into lib/client.js — the exact
 *      `window.__ModuleLoader__.load({id, factory})` factory format the web
 *      boot graph expects (mirrors @deepseek-ai client bundles)
 *   6. npm pack → dist/plugin/coderrdd-dsh-rdd-goal-tree-<version>.tgz
 *      copied to the fixed release name dist/plugin/dsh-rdd-goal-tree.tgz
 *
 * `--check` verifies the built artifacts' shapes without rebuilding, plus the
 * vendored preset-models parser's byte-identity with its single source.
 */
import { copyFileSync, cpSync, existsSync, mkdirSync, readFileSync, readdirSync, rmSync, symlinkSync, writeFileSync } from 'node:fs'
import { spawnSync } from 'node:child_process'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const REPO_ROOT = resolve(dirname(fileURLToPath(import.meta.url)), '..')
const PKG_DIR = join(REPO_ROOT, 'dsh', 'rdd-goal-tree')
const CHECKOUT = process.env.DSH_CHECKOUT !== undefined
  ? resolve(process.env.DSH_CHECKOUT)
  : resolve(REPO_ROOT, '..', 'dsh', 'deepseek-harness-master')
const PKG_ID = '@coderrdd/dsh-rdd-goal-tree'
const DIST_DIR = join(REPO_ROOT, 'dist', 'plugin')
const changeSet = join(REPO_ROOT, 'rdd-engine', 'scripts', 'change-set.mjs')

/** Locate a typescript compiler: package-local, sibling plugin, repo, checkout. */
function findTsc() {
  const candidates = [
    join(PKG_DIR, 'node_modules', 'typescript', 'bin', 'tsc'),
    join(REPO_ROOT, 'dsh', 'dsh-rdd-explore', 'node_modules', 'typescript', 'bin', 'tsc'),
    join(REPO_ROOT, 'node_modules', 'typescript', 'bin', 'tsc'),
    join(CHECKOUT, 'node_modules', 'typescript', 'bin', 'tsc'),
  ]
  const found = candidates.find(existsSync)
  if (found === undefined) throw new Error(`build-dsh-goal-tree: no tsc found (tried: ${candidates.join('; ')})`)
  return found
}

/** Ensure node_modules/@types/react points into the checkout's pnpm store. */
function ensureReactTypes() {
  const linkPath = join(PKG_DIR, 'node_modules', '@types', 'react')
  if (existsSync(linkPath)) return
  const pnpmAtTypes = join(CHECKOUT, 'node_modules', '.pnpm')
  if (!existsSync(pnpmAtTypes)) throw new Error(`build-dsh-goal-tree: DSH checkout pnpm store not found at ${pnpmAtTypes} (set DSH_CHECKOUT)`)
  const versions = readdirSync(pnpmAtTypes)
    .filter(name => /^@types\+react@\d/.test(name))
    .sort()
  const latest = versions.at(-1)
  if (latest === undefined) throw new Error('build-dsh-goal-tree: no @types/react in the checkout pnpm store')
  const target = join(pnpmAtTypes, latest, 'node_modules', '@types', 'react')
  if (!existsSync(join(target, 'package.json'))) throw new Error(`build-dsh-goal-tree: @types/react store entry broken at ${target}`)
  mkdirSync(dirname(linkPath), { recursive: true })
  symlinkSync(target, linkPath, 'junction')
  process.stdout.write(`[build] @types/react junction -> ${target}\n`)
}

/**
 * Sync the vendored preset-models parser from its single source
 * (preset-default-model): copy in build mode, byte-compare in --check mode so
 * an edit made to the copy instead of `dsh/shared` fails CI instead of being
 * silently overwritten by the next build.
 */
function syncPresetModels() {
  const src = join(REPO_ROOT, 'dsh', 'shared', 'preset-models.ts')
  const dst = join(PKG_DIR, 'src', '_vendor', 'preset-models.ts')
  if (!existsSync(src)) throw new Error(`build-dsh-goal-tree: preset-models single source missing at ${src}`)
  if (process.argv.includes('--check')) {
    if (!existsSync(dst)) throw new Error(`build-dsh-goal-tree: vendored preset-models missing at ${dst} (run without --check to sync)`)
    if (!readFileSync(src).equals(readFileSync(dst))) {
      throw new Error(`build-dsh-goal-tree: vendored preset-models drifted from dsh/shared single source: ${dst} (edit the single source, then run without --check)`)
    }
    process.stdout.write('[check] vendored preset-models in sync with dsh/shared\n')
    return
  }
  mkdirSync(join(PKG_DIR, 'src', '_vendor'), { recursive: true })
  copyFileSync(src, dst)
  process.stdout.write('[build] vendored preset-models synced from dsh/shared\n')
}

/** Run one tsc project build. */
function runTsc(project) {
  const tsc = findTsc()
  const result = spawnSync(process.execPath, [tsc, '-p', project], { cwd: PKG_DIR, stdio: 'inherit' })
  if (result.status !== 0) throw new Error(`build-dsh-goal-tree: tsc -p ${project} failed (exit ${result.status})`)
}

/**
 * Emit `tsconfig.gen.json` / `tsconfig.client.gen.json`: the checked-in
 * configs carry `paths` relative to the sibling `dsh/deepseek-harness-master`
 * checkout (the 0.2.x tree this plugin targets); the generated copies re-root
 * every `paths` entry onto CHECKOUT so `DSH_CHECKOUT` selects the tree
 * without touching the tracked files.
 */
function writeGeneratedTsconfigs() {
  const checkout = CHECKOUT.replaceAll('\\', '/')
  const prefix = /\.\.\/\.\.\/\.\.\/dsh\/deepseek-harness[^/]*\//g
  for (const [base, generated] of [['tsconfig.json', 'tsconfig.gen.json'], ['tsconfig.client.json', 'tsconfig.client.gen.json']]) {
    const raw = readFileSync(join(PKG_DIR, base), 'utf8')
    const hits = raw.match(prefix)?.length ?? 0
    if (hits === 0) throw new Error(`build-dsh-goal-tree: ${base} paths carry no ../../../*/deepseek-harness*/ prefix to re-root`)
    const out = raw.replaceAll(prefix, `${checkout}/`).replace('"extends": "./tsconfig.json"', '"extends": "./tsconfig.gen.json"')
    writeFileSync(join(PKG_DIR, generated), out)
    process.stdout.write(`[build] ${generated}: ${hits} path entries -> ${checkout}\n`)
  }
}

/** Wrap the compiled CJS client into the module-loader factory registration. */
function wrapClientBundle() {
  const clientDir = join(PKG_DIR, 'lib', '_client')
  const compiled = readFileSync(join(clientDir, 'index.js'), 'utf8')
  // Dependency-free sibling modules compiled alongside the entry get inlined
  // into the same factory scope: the loader's require only resolves baseline
  // packages, so a relative require would break the bundle. Each sibling is a
  // LAZY definition installed before the entry runs, because a sibling may
  // require another sibling at module scope — evaluating them eagerly would
  // call `require` before it exists.
  const siblings = readdirSync(clientDir).filter(name => name.endsWith('.js') && name !== 'index.js').sort()
  const definitions = []
  const cases = []
  for (const name of siblings) {
    const id = name.replace(/\.js$/, '').replace(/[^A-Za-z0-9]/g, '_')
    definitions.push(
      `\t\tvar __def_${id} = function () {`,
      '\t\t\tvar module = { exports: {} };',
      '\t\t\tvar exports = module.exports;',
      readFileSync(join(clientDir, name), 'utf8'),
      '\t\t\treturn module.exports;',
      '\t\t};',
    )
    cases.push(`\t\t\tif (spec === './${name}') { if (!('${name}' in __mods)) __mods['${name}'] = __def_${id}(); return __mods['${name}']; }`)
  }
  const bundled = [
    'window.__ModuleLoader__.load({',
    `\tid: "${PKG_ID}",`,
    '\tfactory: (requireBaseline) => {',
    '\t\tvar __mods = {};',
    ...definitions,
    '\t\tvar require = (spec) => {',
    ...cases,
    '\t\t\treturn requireBaseline(spec);',
    '\t\t};',
    '\t\tvar module = { exports: {} };',
    '\t\tvar exports = module.exports;',
    compiled,
    '\t\treturn module.exports;',
    '\t}',
    '});',
    '',
  ].join('\n')
  writeFileSync(join(PKG_DIR, 'lib', 'client.js'), bundled)
  rmSync(clientDir, { recursive: true, force: true })
}

/** npm pack into dist/plugin and normalize to the fixed release name. */
function pack() {
  const pkg = JSON.parse(readFileSync(join(PKG_DIR, 'package.json'), 'utf8'))
  mkdirSync(DIST_DIR, { recursive: true })
  const result = spawnSync('npm.cmd', ['pack', '--silent', '--pack-destination', DIST_DIR], {
    cwd: PKG_DIR,
    stdio: 'inherit',
    shell: true,
    // Keep npm's cache inside the repo: the build may run under a workspace-scoped
    // sandbox where the user-level npm-cache directory is not writable.
    env: { ...process.env, npm_config_cache: join(REPO_ROOT, '.rdd', 'tmp', 'npm-cache') },
  })
  if (result.status !== 0) throw new Error(`build-dsh-goal-tree: npm pack failed (exit ${result.status})`)
  const versioned = join(DIST_DIR, `coderrdd-dsh-rdd-goal-tree-${pkg.version}.tgz`)
  const fixed = join(DIST_DIR, 'dsh-rdd-goal-tree.tgz')
  cpSync(versioned, fixed, { force: true })
  process.stdout.write(`[build] ${versioned}\n[build] ${fixed} (fixed release name)\n`)
}

function check() {
  const vendor = join(PKG_DIR, 'src', '_vendor', 'change-set.mjs')
  if (!existsSync(vendor) || !readFileSync(changeSet).equals(readFileSync(vendor)))
    throw new Error('check: missing or stale src/_vendor/change-set.mjs, run node scripts/build-dsh-goal-tree.mjs without --check to sync')
  const built = join(PKG_DIR, 'lib', '_vendor', 'change-set.mjs')
  if (!existsSync(built)) throw new Error('check: missing plugin build, run node scripts/build-dsh-goal-tree.mjs without --check')
  const client = readFileSync(join(PKG_DIR, 'lib', 'client.js'), 'utf8')
  if (!client.startsWith('window.__ModuleLoader__.load({')) throw new Error('check: lib/client.js is not a module-loader registration')
  if (!client.includes(`\tid: "${PKG_ID}",`)) throw new Error('check: lib/client.js carries the wrong package id')
  for (const file of ['lib/index.js', 'lib/goaltrees.js', 'lib/client.js', 'lib/_vendor/preset-models.js', 'lib/change-capture.js', 'lib/_vendor/change-set.mjs']) {
    if (!existsSync(join(PKG_DIR, file))) throw new Error(`check: missing build artifact ${file}`)
  }
  const pkg = JSON.parse(readFileSync(join(PKG_DIR, 'package.json'), 'utf8'))
  if (pkg.dsh?.bundle?.patch === undefined) throw new Error('check: package.json declares no dsh.bundle')
  if (pkg.dsh?.client?.platform !== 'web') throw new Error('check: package.json declares no dsh.client web platform')
  if (!existsSync(join(DIST_DIR, 'dsh-rdd-goal-tree.tgz'))) throw new Error('check: dist/plugin/dsh-rdd-goal-tree.tgz missing (run without --check first)')
  process.stdout.write('[check] artifacts OK\n')
}

if (process.argv.includes('--check')) {
  syncPresetModels()
  check()
} else {
  syncPresetModels()
  copyFileSync(changeSet, join(PKG_DIR, 'src', '_vendor', 'change-set.mjs'))
  ensureReactTypes()
  writeGeneratedTsconfigs()
  runTsc('tsconfig.gen.json')
  runTsc('tsconfig.client.gen.json')
  wrapClientBundle()
  pack()
  check()
  process.stdout.write('[build] done\n')
}
