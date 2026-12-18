// Exercise the production Windows entry points against a local DSH transport.
import { createServer } from 'node:http'
import { execFile } from 'node:child_process'
import { promisify } from 'node:util'
import assert from 'node:assert/strict'
import { mkdir, mkdtemp, readFile, writeFile, rm } from 'node:fs/promises'
import { tmpdir } from 'node:os'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'

const base = fileURLToPath(new URL('../scripts/', import.meta.url))
const root = await mkdtemp(join(tmpdir(), 'tree-delivery-'))
const run = join(root, '.rdd/goal-trees/run')
const read = async path => JSON.parse(await readFile(join(run, path), 'utf8'))
const prompts = []
const spaces = []
let count = 0
let probe = { direct_guard:true, workspace_verified:true, callback_ready:true }
const host = createServer(async (req, res) => {
  if (req.url.startsWith('/rdd-goal-tree/liveness?')) {
    if (req.url.includes('&direct=')) assert.match(req.url,/direct_probe=2/)
    res.end(JSON.stringify(probe))
    return
  }
  let body = ''
  for await (const chunk of req) body += chunk
  const { payload } = JSON.parse(body)
  let value = {}
  if (req.url === '/api/agentPreset.list') value = { presets: [{ id: 'rdd-dev' }, { id: 'rdd-qa' }] }
  if (req.url === '/api/workspace.create') {
    spaces.push(payload.path)
    value = { workspace: { workspaceId: 'workspace' } }
  }
  if (req.url === '/api/session.create') value = { sessionId: 'worker-' + (++count) }
  if (req.url === '/api/session.prompt') {
    prompts.push(payload)
    if (payload.content[0].text.includes('direct=')) {
      assert((await read('state/direct.json')).jobs.some(job => job.session === payload.sessionId))
    }
  }
  res.writeHead(200, { 'Content-Type': 'application/json' })
  res.end(JSON.stringify({ result: { ok: true, value } }))
})
await new Promise(resolve => host.listen(0, '127.0.0.1', resolve))
const cli = async (sid, tool, ...args) => {
  const env = { ...process.env, RDD_RUNTIME: '', RDD_PROJECT_ROOT: root, DSH_SESSION_ID: sid,
    DSH_WEB_URL: 'http://127.0.0.1:' + host.address().port }
  const index = args.indexOf('-DirectId')
  const cwd = index < 0 ? root : join(run, 'direct', args[index + 1])
  if (index >= 0) delete env.RDD_PROJECT_ROOT
  const cmd = ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', join(base, tool + '.ps1'), ...args]
  const result = await promisify(execFile)('powershell.exe', cmd, { cwd, env }).catch(e => e)
  try { return JSON.parse(result.stdout) } catch { throw Error(result.stdout + result.stderr) }
}
const tree = (sid, action, ...args) => cli(sid, 'goal-tree', '-Command', action, '-RunId', 'run', ...args)
const ok = r => { assert.equal(r.success, true, JSON.stringify(r)); return r.data }
try {
  ok(await tree('owner', 'start', '-Goal', 'test', '-RefRoots', '.'))
  ok(await tree('owner', 'round-start'))
  const tasks = join(root, 'tasks.json')
  await writeFile(tasks, JSON.stringify([{ title: 'T', task: 'test', role: 'dev' }]))
  ok(await tree('owner', 'graft', '-Parent', 'n1', '-TasksFile', tasks))
  const dispatch = () => tree('owner', 'dispatch', '-NodeId', 'n2', '-Role', 'DEV')
  const pair = await Promise.all([dispatch(), dispatch()])
  assert.equal(pair.filter(r => r.success).length, 1, JSON.stringify(pair))
  assert.equal(prompts.length, 1)
  assert.match(prompts[0].content[0].text, /TREE.*run=run node=n2/)
  const d = await read('state/dispatch-n2.json')
  assert.equal(d.session, 'worker-1')
  for (const [action, node] of [['rotate', 'n2'], ['reset', 'n2'], ['prune', 'n1']]) {
    assert.equal((await tree('owner', action, '-NodeId', node, '-Reason', 'racing')).error.code, 'DISPATCH_IN_FLIGHT')
  }
  const claim = ['-Command', 'claim', '-RunId', 'run', '-NodeId', 'n2', '-Worker', 'dev', '-DispatchId', d.id]
  assert.equal((await cli('other', 'goal-tree-leaf', ...claim)).success, false)
  ok(await cli('worker-1', 'goal-tree-leaf', ...claim))
  assert.equal((await tree('owner', 'reset', '-NodeId', 'n2', '-Reason', 'racing')).error.code, 'RECOVER_REQUIRED')
  const before = await read('state/tree.json')
  const brief = join(root, 'brief.txt')
  const direct = () => tree('owner', 'direct', '-Role', 'DEV', '-Kind', 'query', '-BriefFile', brief, '-Independent')
  await writeFile(brief, 'new feature design')
  assert.equal((await direct()).success, false)
  await writeFile(brief, 'Count words in this snapshot')
  const job = ok(await direct())
  assert.equal(job.status, 'sent', JSON.stringify(job))
  assert.equal(prompts.length, 2)
  assert.equal(prompts[1].sessionId, 'worker-2')
  assert.match(prompts[1].content[0].text, /TREE.*direct=d/)
  assert.match(prompts[1].content[0].text, process.platform === 'win32' ? /用 pwsh 原样执行/ : /用 bash 原样执行/)
  assert.equal(spaces[1].replaceAll('\\', '/'), join(run, 'direct', job.id).replaceAll('\\', '/'))
  assert(spaces[1].replaceAll('\\', '/').endsWith('/direct/' + job.id))
  const respond = (sid, ...args) => tree(sid, 'direct', '-DirectId', job.id, ...args)
  assert.equal((await respond('worker-1')).success, false)
  ok(await respond('worker-2'))
  assert.equal((await tree('worker-2', 'reset', '-NodeId', 'n2', '-Reason', 'wrong')).success, false)
  const done = () => respond('worker-2', '-DirectOutcome', 'done', '-Reason', '5 words')
  assert.equal(ok(await done()).status, 'done')
  assert.equal(ok(await done()).result, '5 words')
  assert.equal((await read('state/direct.json')).jobs.length, 1)
  for (const [reply,code] of [
    [{...probe,direct_guard:false},'DIRECT_GUARD'],
    [{...probe,callback_ready:false},'DIRECT_CALLBACK'],
    [{...probe,workspace_verified:false},'DIRECT_WORKSPACE'],
    [{direct_guard:true},'DIRECT_GUARD']
  ]) {
    probe = reply
    const refused = ok(await direct())
    assert.equal(refused.status, 'failed')
    assert.match(refused.result,new RegExp(code))
    assert.equal(prompts.length, 2, 'guard failure must not prompt the worker')
  }
  assert.deepEqual(await read('state/tree.json'), before)
  console.log('tree execution and isolated direct handoff OK')

  const arch = join(root, '.rdd/changes/archive/demo')
  const bridgeRun = 'deliver-demo'
  const project = join(root, '.rdd/goal-trees', bridgeRun)
  const plan = join(root, 'plan.json')
  await mkdir(join(arch, 'requirements'), {recursive: true})
  await writeFile(join(arch, 'requirements/overview.md'), '# Demo\n\n## 整体验收判据\n\n无整体判据（理由：独立测试）\n')
  await writeFile(join(arch, 'requirements/t1.md'), '# Demo\n\n- **描述**：测试\n- **验收标准**：验证\n')
  await writeFile(tasks, JSON.stringify([{title:'Demo', requirement:'requirements/t1.md', currentOwners:['DEV']}]))
  await writeFile(plan, JSON.stringify({planned_at: new Date().toISOString(),planner:'fixture',risks:[], stages:[
    { id:'S1',goal:'deliver',milestone:'M',task_ids:[1],batches:[[1]],acceptance_point:{criteria_items:['ok'],slice:'test'} }
  ]}))
  ok(await cli('', 'rdd-flow', '-Command', 'init', '-Archive', arch, '-TasksFile', tasks))
  const subject = ['-Archive',arch,'-RequirementId','t1','-Topic','rejection-state']
  const decision = join(root,'dev-decision.json')
  const record = async (sid, body, ...args) => {
    await writeFile(decision,JSON.stringify(body))
    return cli(sid,'delivery-bridge','-Command',...args,...subject,'-File',decision)
  }
  const first = ok(await record('pm',{role:'PM',decision:'驳回后开放'},'decide','-Kind','checkpoint'))
  ok(await cli('planner', 'delivery-bridge', '-Command', 'promulgate', '-AutoAdvance', '-TaskJson', join(arch, 'task.json'), '-PlanFile', plan))
  const dev = JSON.parse(await readFile(join(project, 'bridge.json'))).tasks['1'].stages.DEV
  const binding = JSON.parse(await readFile(join(project, 'state', 'dispatch-' + dev + '.json')))
  assert.equal(binding.state, 'sent', JSON.stringify(binding))
  const target = ['-RunId', bridgeRun, '-NodeId', dev]
  assert.equal((await cli('planner', 'delivery-bridge', '-Command', 'dispatch', ...target)).error.code, 'DISPATCH_EXISTS')
  assert.equal(prompts.length, 3)
  const owned = ok(await cli(binding.session, 'delivery-bridge', '-Command', 'claim', ...target, '-Role', 'DEV', '-DispatchId', binding.id))
  assert.match(prompts[2].content[0].text,/【需求裁定 t1】.*驳回后开放/)
  assert.equal(owned.decisions[0].entry_id,first.entry.entry_id)
  assert(!owned.allowed_actions.includes('decide'))
  assert.deepEqual(JSON.parse(await readFile(join(project,'bridge.json'))).pushes[dev].attempts.at(-1).decision_refs,[first.entry.entry_id])
  const rejected = await record(binding.session,{decision:'擅自关闭'},'decide','-Kind','checkpoint')
  assert.equal(rejected.error.code,'PLANNER_REQUIRED')
  const updated = ok(await record('planner',{refEntry:first.entry.entry_id,userVerdict:'保持开放，允许编辑',decision:'仍然开放并可编辑'},
    'decide','-Kind','checkpoint','-RunId',bridgeRun))
  await writeFile(join(arch,'decisions.jsonl'),await readFile(join(arch,'decisions.jsonl'),'utf8') +
    JSON.stringify({kind:'requirement_proposal',entry_id:'D99',topic:'rejection-state',requirement_id:'t1',decision:'旧提案关闭'})+'\n')
  const cb = join(root, 'cb.json')
  await writeFile(cb, JSON.stringify({ node_id: dev, verdict: 'done', confidence: 1, summary: 'delivered',
    citations: [{ref:'.rdd/changes/archive/demo/requirements/t1.md', locator:'L1'}], next_suggestion: '',
    extras: {verification:'ok',quality_scan:{skip:true, reason:'no PowerShell changes'}} }))
  const missing = await cli(binding.session, 'goal-tree-leaf', '-Command', 'report', '-RunId', bridgeRun,
    '-Worker', 'DEV', '-CallbackFile', cb)
  assert.equal(missing.error.code, 'STALE_CLAIM')
  const result = ok(await cli(binding.session, 'goal-tree-leaf', '-Command', 'report', '-RunId', bridgeRun,
    '-Worker','DEV','-ClaimId',owned.claim_id,'-CallbackFile',cb))
  assert.equal(result.advance.notice,'quiet', JSON.stringify(result.advance))
  assert.equal(prompts.length, 4)
  assert.match(prompts[3].content[0].text, /TREE.*QA run=deliver-demo/)
  const qa = JSON.parse(await readFile(join(project, 'bridge.json'))).tasks['1'].stages.QA
  const qaPush = JSON.parse(await readFile(join(project, 'state', 'dispatch-' + qa + '.json')))
  const qaTarget = ['-RunId',bridgeRun,'-NodeId',qa]
  const tester = ok(await cli(qaPush.session,'delivery-bridge','-Command','claim',...qaTarget,'-Role','QA','-DispatchId',qaPush.id))
  const qaText = prompts[3].content[0].text
  assert.match(qaText,/仍然开放并可编辑/)
  assert.doesNotMatch(qaText,/旧提案关闭|驳回后开放/)
  assert.equal(tester.decisions[0].entry_id,updated.entry.entry_id)
  const failed = JSON.parse(await readFile(cb))
  failed.node_id = qa
  failed.verdict = 'failed'
  failed.summary = 'unexpected closure'
  failed.extras = { verification:'reproduced', blocked:true }
  await writeFile(cb,JSON.stringify(failed))
  ok(await cli(qaPush.session,'goal-tree-leaf','-Command','report','-RunId',bridgeRun,
    '-Worker','QA','-ClaimId',tester.claim_id,'-CallbackFile',cb))
  assert.equal((await cli('planner','delivery-bridge','-Command','rollback',...qaTarget,'-To','DEV','-Phase','IMPL',
    '-Reason','stale','-RefEntry',first.entry.entry_id)).error.code,'DECISION_REF_INVALID')
  ok(await cli('planner2', 'delivery-bridge', '-Command', 'lease', '-RunId', bridgeRun, '-Acquire','-Takeover'))
  assert.equal((await cli('planner', 'delivery-bridge', '-Command','recover', ...target, '-Reason','old')).error.code,'PLANNER_MISMATCH')
  console.log('bridge push deduplication, quiet progression and takeover OK')
} finally {
  host.close()
  await rm(root, { recursive: true, force: true })
}
