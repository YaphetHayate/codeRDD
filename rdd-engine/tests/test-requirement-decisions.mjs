import assert from 'node:assert/strict'
import { spawn } from 'node:child_process'
import { createHash } from 'node:crypto'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const scratch = resolve('.rdd/tmp')
mkdirSync(scratch, { recursive: true })
const root = mkdtempSync(join(scratch, 'requirement decisions-'))
const archive = '.rdd/changes/archive/demo'
const run = 'deliver-demo'
const dir = '.rdd/goal-trees/' + run
const script = fileURLToPath(new URL('../scripts/delivery-bridge.cmd', import.meta.url))
const req = 'skill-versioning'
const topic = 'rejection-state'
let seq = 0
function put(path, value) {
  mkdirSync(dirname(join(root, path)), { recursive: true })
  writeFileSync(join(root, path), JSON.stringify(value))
}
async function call(sid, args, body, expected, requirement = req, key = topic) {
  const opts = ['-RequirementId', requirement, ...(key ? ['-Topic', key] : []), '-Archive', archive, ...args]
  if (body) {
    const file = `payload ${++seq}.json`
    put(file, body)
    opts.push('-File', file)
  }
  return invoke(sid,script,opts,expected)
}
async function invoke(sid,program,opts,expected) {
  const line = [program, ...opts].map(s => `"${s}"`).join(' ')
  return await new Promise((done, fail) => {
    const proc = spawn('cmd.exe', ['/d', '/s', '/c', '"' + line + '"'], {
      cwd: root, windowsVerbatimArguments: true,
      env: { ...process.env, RDD_PROJECT_ROOT: root, DSH_SESSION_ID: sid, RDD_CHILD_PERMIT: '' },
    })
    let stdout = ''
    let stderr = ''
    proc.stdout.setEncoding('utf8').on('data', chunk => { stdout += chunk })
    proc.stderr.setEncoding('utf8').on('data', chunk => { stderr += chunk })
    proc.once('error', fail)
    proc.once('close', code => {
      try {
        assert.equal(stderr, '', stderr)
        const json = JSON.parse(stdout)
        assert.equal(json.error?.code, expected, stdout)
        assert.equal(code === 0, expected === undefined, stdout)
        done(json.data)
      } catch (error) { fail(new Error(stdout + stderr, { cause: error })) }
    })
  })
}
const read = (sid, key = topic) => call(sid, ['-Command', 'decisions'], undefined, undefined, req, key)
try {
  for (const id of [req, 'unrelated']) put(archive + '/requirements/' + id + '.md', id)
  put(archive + '/task.json', {tasks:[{id:1,requirement:`requirements/${req}.md`,currentOwners:['QA'],lifecycle:'active',phase:'VERIFY'}]})
  put(dir+'/bridge.json', { format_version:2, archive:join(root,archive),
    tasks:{1:{requirement:`requirements/${req}.md`}}, nodes:{n3:{task_id:1,stage:'CTO'},n4:{task_id:1,stage:'UX'}} })
  put(dir+'/state/planner.json', {dsh_session_id:'planner'})
  put(dir+'/state/tree.json', {nodes:[
    {id:'n3',role:'CTO',status:'claimed',claimed_at:'t0'},
    {id:'n4',role:'UX',status:'claimed',claimed_at:'t0'},
  ]})
  for (const [node, role] of [['n3','CTO'],['n4','UX']]) {
    put(dir+'/state/claims/'+node+'.json', {run_id:run,node_id:node,worker:role,dsh_session_id:role.toLowerCase(),claimed_at:'t0'})
  }
  put(dir+'/state/direct.json', {jobs:[{session:'direct',id:'d1'}]})
  const hash = createHash('sha256').update('flow').digest('hex').toUpperCase().match(/../g).join('-')
  put('.rdd/flow-sessions/'+hash+'.json', {archive:join(root,archive),role:'QA',task:1})
  assert.equal((await read('ux')).topics.length,0)
  const decide = (sid,body,expected,key=topic,extra=[]) => call(sid,
    ['-Command','decide','-Kind','checkpoint',...extra],body,expected,req,key)
  const planner = (body,expected,key) => decide('planner',body,expected,key,['-RunId',run])
  await decide('pm',{role:'PM',decision:'unbound'},'PLANNER_REQUIRED')
  await decide('flow',{decision:'stale binding'},'PLANNER_REQUIRED')
  await decide('ux',{decision:'worker'},'PLANNER_REQUIRED')
  await decide('ux',{decision:'fake'},'MODE_MISMATCH',topic,['-RunId',run])
  await decide('direct',{decision:'direct'},'MODE_MISMATCH')
  await call('planner',['-Command','decide','-Kind','checkpoint','-RunId',run],{decision:'wrong'},'DECISION_REQUIREMENT_MISMATCH','unrelated')
  putLedger([{entry_id:'D25',kind:'checkpoint',decision:'候选仍开放 | 可以再编辑',decider:'user'}])
  const original = await planner({refEntry:'D25',reason:'已确认适用本需求'})
  assert.equal(original.entry.decision,'候选仍开放 | 可以再编辑')
  assert.equal(original.entry.role,'PLANNER')
  assert.equal(original.entry.decider,'user')
  const refEntry = original.entry.entry_id
  await planner({refEntry,decision:'关闭'},'DECISION_USER_REQUIRED')
  await planner({refEntry:'D25',decision:'关闭',userVerdict:'关闭'},'DECISION_VERSION_STALE')
  const revised = await planner({refEntry,decision:'开放并允许撤回',userVerdict:'允许撤回'})
  assert.equal(revised.entry.supersedes,refEntry)
  const contract = await planner({decision:'client handles retry'},undefined,'retry')
  assert.equal(contract.entry.decider,'planner')
  const current = (await read('ux','')).topics
  assert.equal(current.length,2)
  assert.deepEqual(Object.keys(current[0]).sort(),['decider','decision','entry_id','topic'])
  assert.equal(current[0].decision,revised.entry.decision)
  assert.equal((await read('cto')).topics[0].user_verdict,'允许撤回')
  const legacy = ({kind:'requirement_proposal',topic,requirement_id:req,entry_id:'D29',decision:'关闭'})
  const rows = readFileSync(join(root,archive,'decisions.jsonl'),'utf8').trim().split('\n').map(JSON.parse)
  putLedger([...rows,legacy])
  assert.deepEqual((await read('flow','')).topics,current)
  put(dir+'/manifest.json',{state:'concluded'})
  await planner({decision:'closed'},'RUN_CONCLUDED')
  await call('flow',['-Command','decide','-Kind','checkpoint'],{decision:'outside'},'DECISION_REQUIREMENT_MISMATCH','unrelated')
  const qa = await decide('flow',{decision:'用户确认回归范围'},undefined,'testing')
  assert.equal(qa.entry.role,'QA')
  const finished = await invoke('flow',join(dirname(script),'rdd-flow.cmd'),['-Command','complete','-TaskId','1','-Archive',archive])
  assert.equal(finished.lifecycle,'completed')
  console.log('RDD_PASS Planner ownership, shared checkpoints, scoped rework, legacy audit and FLOW')
} finally {
  rmSync(root,{recursive:true,force:true})
}

function putLedger(rows) {
  writeFileSync(join(root,archive,'decisions.jsonl'),rows.map(e=>JSON.stringify(e)).join('\n')+'\n')
}
