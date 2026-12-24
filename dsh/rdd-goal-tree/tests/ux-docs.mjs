import assert from 'node:assert/strict'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { tmpdir } from 'node:os'
import { dirname, join } from 'node:path'
import { aggregateGoalTrees, buildNodeDetailView, setRunCacheTtlForTests, RUN_CACHE_TTL_MS } from '../lib/goaltrees.js'

const root = mkdtempSync(join(tmpdir(), 'rdd-ux-docs-'))
const trees = join(root, '.rdd', 'goal-trees')
const run = join(trees, 'deliver-demo')
const archive = join(root, '.rdd', 'changes', 'archive', 'demo')
const design = join(archive, 'design')
const drafts = join(design, 'mockups')
const write = (path, data = 'html') => {
  mkdirSync(dirname(path), { recursive: true })
  writeFileSync(path, typeof data === 'string' ? data : JSON.stringify(data))
}
const node = (id, slug, stage = 'UX') => ({
  id, status: 'claimed', role: stage,
  task: '目标：完成「' + slug + '」的 ' + stage + ' 阶段。需求文档：requirements/' + slug +
    '.md；设计文档：design/detail-ux.md、design/detail-a-ux.md；归档：demo。',
})
const tasks = ['detail', 'detail-a'].map((slug, i) => ({
  id: i + 1, requirement: 'requirements/' + slug + '.md',
  designDocs: ['ux', 'cto'].map(role => ({ path: 'design/' + slug + '-' + role + '.md' })),
}))
const nodes = [node('n1', 'detail-a'), node('n2', 'detail-a'), node('n3', 'unknown'), node('n4', 'detail', 'DEV')]
const get = async () => (await aggregateGoalTrees(trees)).runs[0]
const links = docs => docs.mockups.map(d => d.rel.replace(/^design\/(mockups|prototypes)\//, ''))
const docs = (run, id) => run.nodes.find(n => n.id === id).docs
try {
  setRunCacheTtlForTests(0)
  write(join(run, 'manifest.json'), { run_id: 'deliver-demo' })
  write(join(run, 'state', 'tree.json'), { nodes })
  write(join(run, 'bridge.json'), { archive, nodes: { n1: { task_id: 1 }, n4: { task_id: 1 } } })
  write(join(archive, 'task.json'), { tasks })
  for (const name of ['index.html', 'final.html', 'loose.html', 'ref.png']) write(join(drafts, name))
  write(join(drafts, 'final-index.json'), { targets: [{ task: 1 }] })
  const before = await get()
  assert.deepEqual(links(docs(before, 'n1')), [])
  assert.deepEqual(links(docs(before, 'n4')), ['final.html'])
  assert.equal(await get(), before)
  write(join(design, 'prototypes', 'detail-a.html'))
  write(join(design, 'prototypes', 'detail-b.html'))
  write(join(design, 'prototypes', 'detail-supplement.md'))
  write(join(drafts, 'index-detail.html'))
  write(join(drafts, 'manifest-detail.json'), '\uFEFF' + JSON.stringify({
    variants: ['one.html', '../secret.html', 'final.html', 'index-detail-a.html', 'mockup-detail-a.html',
      'file:///tmp/secret.html', 'one.html', 'ref.png'].map(src => ({ src, name: 'A' })),
  }))
  for (const name of ['one.html', 'two.html', 'index-detail-a.html', 'mockup-detail-a.html']) write(join(drafts, name))
  write(join(design, 'secret.html'))
  write(join(design, 'ux-plan.json'), { workspace: 'batch' })
  const state = join(root, '.rdd', 'visual-workspaces', 'batch', 'workspace.json')
  const branches = ['merged', 'draft', 'superseded', 'withdrawn', 'merged'].map((status, i) => ({
    id: 'b' + i, task: i === 1 ? 2 : 1, status, view: 'view' + i, generation: i === 4 ? 1 : 0,
  }))
  for (const b of branches) write(join(drafts, 'branches', 'batch', b.id, 'preview.html'))
  write(state, { archive, branches })
  const after = await get()
  const own = docs(after, 'n1')
  assert.equal(own.requirement.rel, tasks[0].requirement)
  assert.deepEqual(own.designs.map(d => d.rel), ['design/detail-ux.md', 'design/prototypes/detail-supplement.md'])
  assert.deepEqual(links(own), ['index-detail.html', 'one.html', 'detail-b.html', 'branches/batch/b0/preview.html'])
  assert.deepEqual(links(docs(after, 'n2')), ['index-detail-a.html', 'mockup-detail-a.html', 'detail-a.html', 'branches/batch/b1/preview.html'])
  assert.deepEqual(links(docs(after, 'n3')), [])
  assert.deepEqual((await buildNodeDetailView(root, 'deliver-demo', 'n1')).docs, own)
  // No tree write. Changes to manifest content and workspace status must invalidate the cache.
  write(join(drafts, 'manifest-detail.json'), { variants: [{ src: 'two.html' }] })
  write(state, { archive: root, branches })
  assert.deepEqual(links(docs(await get(), 'n1')), ['index-detail.html', 'two.html', 'detail-b.html'])
  for (const name of ['index.html', 'one.html', 'context.html', 'final.html']) write(join(drafts, 'tasks', '1', name))
  assert.deepEqual(links(docs(await get(), 'n1')), ['tasks/1/index.html', 'tasks/1/one.html', 'detail-b.html'])
  write(join(drafts, 'tasks', '1', 'manifest.json'), { variants: [{ src: 'one.html' }] })
  assert.deepEqual(links(docs(await get(), 'n1')), ['tasks/1/index.html', 'tasks/1/one.html', 'detail-b.html'])
  write(join(drafts, 'taskindex-detail-a.json'), { mockups: [
    { spec: 'design/detail-a-ux.md', file: 'design/mockups/two.html' },
    { spec: 'design/detail-ux.md', file: 'design/mockups/one.html' },
  ] })
  assert.deepEqual(links(docs(await get(), 'n2')), ['index-detail-a.html', 'mockup-detail-a.html', 'two.html', 'detail-a.html'])
  console.log('[ux-docs] task ownership, prototype collisions, branch filtering and cache refresh OK')
} finally {
  setRunCacheTtlForTests(RUN_CACHE_TTL_MS)
  rmSync(root, { recursive: true, force: true })
}
