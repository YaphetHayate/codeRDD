// Windows command transport and archive ownership, with a real DSH identity.
import { strict as assert } from 'node:assert'
import { createHash } from 'node:crypto'
import { spawnSync } from 'node:child_process'
import { mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { dirname, join, resolve } from 'node:path'
import { fileURLToPath } from 'node:url'

const scratch = resolve('.rdd/tmp')
mkdirSync(scratch,{recursive:true})
const root = mkdtempSync(join(scratch,'archive decisions-'))
const archive = '.rdd/changes/archive/demo'
const other = '.rdd/changes/archive/other'
const dir = '.rdd/goal-trees/deliver-demo'
const script = fileURLToPath(new URL('../scripts/delivery-bridge.cmd',import.meta.url))
const body = {checkpoint:'布局取舍',decision:'甲 & 乙',options:['甲|A','乙 & B'],reason:'中文\n第二行',background:'100% 可用'}
function put(file,value) {
  mkdirSync(dirname(join(root,file)),{recursive:true})
  writeFileSync(join(root,file),JSON.stringify(value))
}
function invoke(sid,kind,payload,expected='',target=archive,extra='') {
  put('input file.json',payload)
  const args = kind==='escalate'?'escalate':'decide -Kind '+kind
  const cmd = '"'+script+'" -Command '+args+' -Archive "'+target+'" -File "input file.json" '+extra
  const r = spawnSync('cmd.exe',['/d','/s','/c','"'+cmd+'"'],{
    windowsVerbatimArguments:true,cwd:root,encoding:'utf8',timeout:15000,
    env:{...process.env,RDD_PROJECT_ROOT:root,DSH_SESSION_ID:sid,RDD_CHILD_PERMIT:''}
  })
  assert.equal(r.stderr,'',r.stderr)
  const json = JSON.parse(r.stdout)
  assert.equal(json.error?.code??'',expected,r.stdout)
  assert.equal(r.status===0,!expected,r.stdout)
  return json.data?.entry
}
try {
  mkdirSync(join(root,archive),{recursive:true})
  mkdirSync(join(root,other),{recursive:true})
  const row = invoke('pm','checkpoint',{...body,role:'PM'})
  for (const key of Object.keys(body)) assert.deepEqual(row[key],body[key])
  invoke('pm','checkpoint',{...body,decider:'user'},'DECISION_FIELD_INVALID')
  invoke('pm','checkpoint',{...body,options:'A|B'},'DECISION_FIELD_INVALID')
  invoke('pm','checkpoint',body,'DECISION_FILE_CONFLICT',archive,'-Decision test')
  invoke('pm','checkpoint',[body],'DECISION_FILE_INVALID')
  const hash = createHash('sha256').update('flow').digest('hex').toUpperCase().match(/../g).join('-')
  put('.rdd/flow-sessions/'+hash+'.json',{archive:join(root,archive),role:'CTO',task:1})
  assert.equal(invoke('flow','checkpoint',body).role,'CTO')
  invoke('flow','checkpoint',body,'FLOW_TARGET_MISMATCH',other)
  invoke('flow','checkpoint',{...body,role:'QA'},'ROLE_MISMATCH')
  const layout = {requirementId:'header',layoutScope:'structural'}
  invoke('flow','layout_trigger',layout,'ROLE_MISMATCH')
  put(dir+'/bridge.json',{archive:join(root,archive)})
  put(dir+'/state/tree.json',{nodes:[{id:'n1',role:'ux',status:'claimed',claimed_at:'t0'}]})
  put(dir+'/state/claims/n1.json',{run_id:'deliver-demo',node_id:'n1',worker:'UX',dsh_session_id:'ux',claimed_at:'t0'})
  put(dir+'/state/direct.json',{jobs:[{session:'direct',id:'d1'}]})
  put(dir+'/state/planner.json',{dsh_session_id:'planner'})
  assert.equal(invoke('ux','layout_trigger',layout).scope,'structural')
  assert.deepEqual(invoke('ux','layout_decision',{...layout,...body}).options,body.options)
  invoke('ux','checkpoint',body,'CLAIM_SESSION_MISMATCH',other)
  invoke('direct','checkpoint',body,'MODE_MISMATCH')
  invoke('planner','checkpoint',body,'MODE_MISMATCH')
  for (const kind of ['auto','escalate']) invoke('other',kind,{checkpoint:'C',decision:'D'},'CLAIM_SESSION_MISMATCH',archive,'-RunId deliver-demo -NodeId n1')
  put(dir+'/state/recover.json',{nodes:['n1']})
  invoke('ux','layout_trigger',layout,'RECOVERY_PENDING')
  assert.equal(readFileSync(join(root,archive,'decisions.jsonl'),'utf8').trim().split('\n').length,4)
  console.log('RDD_PASS archive decisions (.cmd, UTF-8, FLOW, TREE, isolation)')
} finally { rmSync(root,{recursive:true,force:true}) }
