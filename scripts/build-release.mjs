#!/usr/bin/env node
// Build four component tarballs, versioned aliases and the Windows installer.
// node scripts/build-release.mjs [--tag vX.Y.Z] | --check
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'
import { copyFileSync, existsSync, mkdirSync, readdirSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const repoRoot = join(dirname(fileURLToPath(import.meta.url)), '..')
const archive = 'coderdd-dsh-windows.zip'
const checkMode = process.argv.includes('--check')

const fail = msg => { console.error(`✗ ${msg}`); process.exit(1) }

const tagIndex = process.argv.indexOf('--tag')
const releaseTag = tagIndex !== -1 && process.argv[tagIndex + 1] ? process.argv[tagIndex + 1] : 'v' + JSON.parse(readFileSync(join(repoRoot, 'package.json'), 'utf8')).version

/** 四组件构建脚本（顺序即依赖顺序：plugin 构建读 rdd-engine 的 vendored guide 源；goal-tree 独立）。 */
const COMPONENTS = [
  { name: 'engine', script: 'build-engine-package.mjs', dist: join('dist', 'engine'), fixed: 'rdd-engine.tgz', version: () => JSON.parse(readFileSync(join(repoRoot, 'rdd-engine', 'package.json'), 'utf8')).version },
  { name: 'plugin', script: 'build-dsh-plugin.mjs', dist: join('dist', 'plugin'), fixed: 'dsh-rdd-explore.tgz', version: () => JSON.parse(readFileSync(join(repoRoot, 'dsh', 'dsh-rdd-explore', 'package.json'), 'utf8')).version },
  { name: 'skills', script: 'build-skills-package.mjs', dist: join('dist', 'skills'), fixed: 'rdd-skills.tgz', version: () => JSON.parse(readFileSync(join(repoRoot, 'dist', 'skills-staging', 'package.json'), 'utf8')).version },
  {
    name: 'goal-tree',
    script: 'build-dsh-goal-tree.mjs',
    dist: join('dist', 'plugin'),
    fixed: 'dsh-rdd-goal-tree.tgz',
    // 该组件的带版本产物沿用 npm pack 命名（coderrdd-dsh-rdd-goal-tree-<v>.tgz），
    // 与三组件的 `<fixed-stem>-<v>.tgz` 模式不同——override 之。
    versioned: version => `coderrdd-dsh-rdd-goal-tree-${version}.tgz`,
    version: () => JSON.parse(readFileSync(join(repoRoot, 'dsh', 'rdd-goal-tree', 'package.json'), 'utf8')).version,
  },
]

// ---------------------------------------------------------------------------
// 1. 串联四组件构建（--check 委托各组件 --check）
// ---------------------------------------------------------------------------
for (const comp of COMPONENTS) {
  const cmd = `node scripts/${comp.script}${checkMode ? ' --check' : ''}`
  console.log(`--- ${comp.name}: ${cmd}`)
  try {
    execFileSync(cmd, { cwd: repoRoot, stdio: 'inherit', shell: true })
  } catch (err) {
    fail(`组件构建失败: ${comp.script}${checkMode ? ' --check' : ''}（${err.message}）`)
  }
}

if (checkMode) {
  // 附加：dist/release/ 已存在时复核 SHA256SUMS 与实际产物一致（防篡改/过期）
  const releaseDir = join(repoRoot, 'dist', 'release')
  const sumsPath = join(releaseDir, 'SHA256SUMS')
  if (existsSync(sumsPath)) {
    const actual = new Map(readdirSync(releaseDir).filter(f => f.endsWith('.tgz') || f === archive).map(f => [f, sha256Of(join(releaseDir, f))]))
    if (!actual.has(archive)) fail('Missing Windows installer ZIP')
    for (const line of readFileSync(sumsPath, 'utf8').split(/\r?\n/).filter(Boolean)) {
      const [sum, ...rest] = line.split(/\s+/)
      const file = rest.join(' ')
      if (!actual.has(file)) fail(`SHA256SUMS 引用的产物缺失: ${file}（重跑 build-release.mjs）`)
      if (actual.get(file) !== sum) fail(`SHA256SUMS 与产物不一致: ${file}（产物过期或被改动，重跑 build-release.mjs）`)
    }
    for (const file of actual.keys()) {
      if (!readFileSync(sumsPath, 'utf8').includes(file)) fail(`产物未记入 SHA256SUMS: ${file}`)
    }
    console.log('ok - dist/release SHA256SUMS consistent with artifacts')
  }
  console.log('CHECK OK: all four components verified')
  process.exit(0)
}

// ---------------------------------------------------------------------------
// 2. 汇聚产物 + SHA256SUMS + release notes
// ---------------------------------------------------------------------------
const releaseDir = join(repoRoot, 'dist', 'release')
mkdirSync(releaseDir, { recursive: true })
// Fresh-staging semantics：先清场上一次的 staging 产物——带版本名会随版本轮换
// （如 coderrdd-dsh-rdd-goal-tree-0.6.0 → 0.6.1），残留文件会被下方
// readdirSync 的全量 SHA256SUMS 收编并随 gh release create 上传，且 --check
// 从此要求它永远存在。清场让每次 staging 都是可复现的完整快照。
for (const file of readdirSync(releaseDir)) {
  if (file.endsWith('.tgz') || file === 'SHA256SUMS' || file === 'release-notes.md') {
    rmSync(join(releaseDir, file), { force: true })
  }
}
const versioned = []
for (const comp of COMPONENTS) {
  const version = comp.version()
  const versionedName = comp.versioned ? comp.versioned(version) : comp.fixed.replace(/\.tgz$/, `-${version}.tgz`)
  copyFileSync(join(repoRoot, comp.dist, comp.fixed), join(releaseDir, comp.fixed))
  copyFileSync(join(repoRoot, comp.dist, versionedName), join(releaseDir, versionedName))
  versioned.push({ label: comp.name, fixed: comp.fixed, versionedName, version })
}

const sums = readdirSync(releaseDir).filter(f => f.endsWith('.tgz')).sort()
  .map(f => `${sha256Of(join(releaseDir, f))}  ${f}`)
writeFileSync(join(releaseDir, 'SHA256SUMS'), sums.join('\n') + '\n', 'utf8')

const scripts = ['install.cmd', 'install-rdd.ps1', 'install-rdd-engine.ps1', 'install-rdd-skills.ps1']
const archivePath = join(releaseDir, archive)
// The ZIP contains checksums of the payload. Its own checksum is external.
execFileSync('tar.exe', ['-a', '-cf', archivePath,
  '-C', releaseDir, ...COMPONENTS.map(c => c.fixed), 'SHA256SUMS',
  '-C', join(repoRoot, 'scripts'), ...scripts,
  '-C', join(repoRoot, 'docs'), 'dsh-install-llm.md',
  '-C', repoRoot, 'LICENSE'])
sums.push(`${sha256Of(archivePath)}  ${archive}`)
writeFileSync(join(releaseDir, 'SHA256SUMS'), sums.join('\n') + '\n', 'utf8')

const notes = [
  `# codeRDD ${releaseTag}`,
  '',
  'Windows users with DSH Web, pnpm, Node.js 22.19+, tar.exe and PowerShell 5.1+ on PATH',
  '',
  `1. Download **${archive}**, compare its SHA-256 with SHA256SUMS, and extract it.`,
  '2. Run install.cmd for the web profile. For automated setup see dsh-install-llm.md inside the archive.',
  '3. Restart DSH and choose RDD-PLANNER in a new session.',
  '',
  '| component | file | version |',
  '|---|---|---|',
  ...versioned.map(v => `| ${v.label} | ${v.fixed} | ${v.version} |`),
  '',
  'Run from the extracted folder to check the installation or upgrade from this release.',
  '',
  '```powershell',
  'powershell -NoProfile -ExecutionPolicy Bypass -File .\\install-rdd.ps1 -Status',
  'powershell -NoProfile -ExecutionPolicy Bypass -File .\\install-rdd.ps1 -Offline .',
  '```',
].join('\n') + '\n'
writeFileSync(join(releaseDir, 'release-notes.md'), notes, 'utf8')

function sha256Of(path) {
  return createHash('sha256').update(readFileSync(path)).digest('hex')
}

console.log(`release staged: dist/release/ (${releaseTag})`)
for (const v of versioned) console.log(`  ${v.fixed} + ${v.versionedName} (${v.label} v${v.version})`)
console.log('  coderdd-dsh-windows.zip + SHA256SUMS + release-notes.md')
console.log('publish: gh release create <tag> dist/release/*.tgz dist/release/coderdd-dsh-windows.zip dist/release/SHA256SUMS dist/release/release-notes.md --notes-file dist/release/release-notes.md')
