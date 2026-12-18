// Windows integration test. Requires npm run build and scripts/build-release.mjs.
import assert from 'node:assert/strict'
import { spawnSync } from 'node:child_process'
import { existsSync, mkdirSync, mkdtempSync, readFileSync, writeFileSync } from 'node:fs'
import { dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'

const root = dirname(dirname(fileURLToPath(import.meta.url)))
const fixture = mkdtempSync(join(root, 'dist', 'update test '))
const user = join(fixture, 'user')
const project = join(fixture, 'project')
const dsh = join(user, '.dsh-0.2')
const env = { ...process.env, USERPROFILE: user, HOME: user, DSH_HOME: dsh }
delete env.RDD_ENGINE_HOME
const read = file => readFileSync(file, 'utf8').replace(/^\uFEFF/, '')
const save = (file, data) => {
  mkdirSync(dirname(file), { recursive: true })
  writeFileSync(file, data)
}
const run = (args, ok = true) => {
  const result = spawnSync(process.execPath, [join(root, 'bin/coderdd.js'), ...args], { cwd: project, env, encoding: 'utf8' })
  const log = result.stdout + result.stderr
  assert.equal(result.status === 0, ok, log)
  return log
}
mkdirSync(user)
mkdirSync(project)
console.log('Fixture', fixture)
assert.equal(spawnSync('powershell.exe', ['-NoProfile', '-Command', '$HOME'], { env, encoding: 'utf8' }).stdout.trim(), user)
const offline = ['--offline', join(root, 'dist', 'release')]
const manifest = join(project, '.rdd/install.json')
const dev = join(project, '.rdd/skills/rdd-dev/SKILL.md')
const userDev = join(dsh, 'skills/rdd-dev/SKILL.md')
const userQA = join(dsh, 'skills/rdd-qa/SKILL.md')
const ledger = join(user, '.rdd/skills/manifest.json')
const patch = join(dsh, 'cordis.patch.yml')
assert.match(run(['update'], false), /coderdd init/)
run(['init', '--roles', 'dev', '--tools', 'opencode'])
save(dev, 'stale')
run(['update'])
assert.equal(read(dev), read(join(root, 'rdd-dev/SKILL.md')))
assert.ok(!existsSync(dsh))
console.log('PASS project only and no installation')
save(ledger, '\uFEFF' + JSON.stringify({component:'rdd-skills', dshHome:dsh, skillDirs:['rdd-dev', 'rdd-qa'], presetDirs:[], version:'0', installedAt:'0'}))
save(userDev, 'shadowed')
save(userQA, 'stale')
const original = read(manifest)
save(manifest, '{')
assert.match(run(['update'], false), /install.json/)
save(manifest, original)
save(dev, 'stale')
env.DSH_HOME = join(user, 'other')
assert.doesNotMatch(run(['update', '--dry-run']), /rdd-qa/)
delete env.DSH_HOME
const preview = run(['update', '--dry-run'])
assert.match(preview, /rdd-qa/)
assert.equal(read(dev), 'stale')
assert.equal(read(manifest), original)
run(['update', '--project-only'])
assert.equal(read(userQA), 'stale')
save(patch, read(join(root, 'dsh/presets/dsh-agent-presets.patch.yml')).replace('RDD-PLANNER', 'STALE'))
run(['update', ...offline])
assert.equal(read(userDev), 'shadowed')
assert.equal(read(userQA), read(join(root, 'rdd-qa/SKILL.md')))
assert.ok(!existsSync(join(user, '.dsh')))
assert.deepEqual(JSON.parse(read(ledger)).skillDirs, ['rdd-dev', 'rdd-qa'])
assert.equal(read(patch).trim(), read(join(root, 'dsh/presets/dsh-agent-presets.patch.yml')).trim())
assert.ok(!existsSync(join(project, '.rdd/skills/rdd-qa')))
console.log('PASS mixed roles, dry run, generated presets, invalid manifest')
const empty = join(fixture, 'empty')
mkdirSync(empty)
save(join(fixture, 'bad/SHA256SUMS'), 'broken')
save(join(fixture, 'bad/rdd-skills.tgz'), 'broken')
assert.match(run(['update', empty, '--offline', join(fixture, 'bad')], false), /SHA256SUMS mismatch/)
assert.equal(read(userDev), 'shadowed')
run(['update', empty, ...offline])
assert.equal(read(userDev), read(dev))
assert.ok(!existsSync(join(empty, '.rdd')))
console.log('PASS user only and checksum failure')
if (process.argv.includes('--dsh')) {
  const profile = join(dsh, 'profiles/web/package.json')
  const id = '@coderrdd/dsh-rdd-goal-tree'
  mkdirSync(dirname(profile), { recursive: true })
  writeFileSync(join(dirname(profile), 'stale.tgz'), readFileSync(join(root, 'dist/release/dsh-rdd-goal-tree.tgz')))
  save(profile, JSON.stringify({private:true, dependencies:{[id]:'file:stale.tgz'}, dsh:{profile:{bundles:[id]}}}))
  run(['update'])
  const pkg = JSON.parse(read(profile))
  assert.ok(pkg.dependencies[id].includes('dsh-rdd-goal-tree.tgz'))
  assert.ok(!pkg.dependencies['@coderrdd/dsh-rdd-explore'])
  console.log('PASS selective source build and real DSH registration')
}
