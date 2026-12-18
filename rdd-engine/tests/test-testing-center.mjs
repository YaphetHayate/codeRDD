import assert from 'node:assert/strict'
import { mkdtempSync, mkdirSync, readdirSync, appendFileSync, renameSync, writeFileSync, readFileSync, rmSync, existsSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { spawn, spawnSync } from 'node:child_process'
import { once } from 'node:events'
import { setTimeout as delay } from "node:timers/promises"
import { register, atomic, projectDir, tryLock, dead } from '../scripts/testing/store.mjs'
import { catalog, select } from '../scripts/testing/catalog.mjs'

const scratch = join(process.cwd(),'.rdd','tmp')
mkdirSync(scratch,{recursive:true})
const dir = mkdtempSync(join(scratch,'rdd-center-'))
const root = join(dir,'sample project')
const home = join(dir,'home')
const cli = fileURLToPath(new URL('../scripts/rdd-test.mjs',import.meta.url))
const sample = (id,selector)=>({id,title:'校验 <input> '+id,priority:'P0',steps:['运行样例'],expected:'完成',acceptance:'AC-1',
  targets:[{file:'src/cart.js',symbol:'total'}],execution:{runner:'node',file:'spec.mjs',selector,isolated:true}})
function call(args, expected=0) {
  const child = spawnSync(process.execPath,[cli,...args,'--json'],{
    cwd:root,env:{...process.env,RDD_USER_ROOT:home,DSH_SESSION_ID:''},encoding:'utf8',timeout:15000})
  assert.equal(child.status,expected,child.stderr+child.stdout)
  return JSON.parse(child.stdout).projects[0]
}
async function setup() {
  mkdirSync(root)
  writeFileSync(join(root,'spec.mjs'),"import {appendFileSync} from 'node:fs'\nconst s=process.argv[2];appendFileSync('seen',s+'\\n'); if(s==='ok')console.log('RDD_PASS '+s);if(s==='fail')process.exit(1)")
  const entry={feature:'cart',cases:[sample('TC-1','ok'),sample('TC-2','fail'),sample('TC-3','silent')]}
  atomic(join(root,'new.json'),entry)
  assert.equal(call(['register','--input','new.json']).added.length,3)
  await assert.rejects(register(root,entry),/拒绝覆盖/)
  const invalid=sample('TC-4','missing')
  invalid.execution.file='../other.mjs'
  await assert.rejects(register(root,{feature:'cart',cases:[invalid]}),/超出项目/)
}
async function recall() {
  const data=catalog(root)
  assert.equal(select(data,{file:['src/cart.js'],symbol:'total',ac:'AC-1'}).length,3)
  assert.equal(select(data,{symbol:'unknown'}).length,0)
  assert.equal(select(data,{file:['spec.mjs']}).length,3)
  assert.equal(select(data,{changed:true,file:[]}).length,0)
  assert.equal(call(['plan','--ac','AC-1']).selected,3)
  assert.equal(existsSync(join(root,'seen')),false)
  await register(root,{feature:'cart',cases:[{id:'TC-1',targets:[{file:'src/item.js'}]}]},'update')
  assert.equal(select(catalog(root),{file:['src/item.js']}).length,1)
  await register(root,{feature:'cart',cases:[{id:'TC-1',deprecatedReason:'移除'}]},'deprecate')
  assert.equal(select(catalog(root),{file:['src/item.js']}).length,0)
  assert.equal(select(catalog(root),{status:'deprecated'}).length,1)
  await assert.rejects(register(root,{feature:'cart',cases:[sample('TC-1','ok')]}),/拒绝覆盖/)
}
async function execution() {
  const nodes=['dev','qa'].map((role,i)=>({id:'n'+(i+1),status:'claimed',role}))
  atomic(join(root,'.rdd/goal-trees/r1/state/tree.json'),{nodes})
  const stale={cases:1,suites:1,seconds:1,parallel:2}
  atomic(join(home,'testing','policy.json'),{slots:3,DEV:stale,QA:stale,local:stale})
  const args=['--run','r1','--node','n1','--feature','cart']
  const ready=call(['plan',...args,'--max-parallel','1'])
  assert.deepEqual(ready.limits,{slots:3,parallel:1})
  assert.deepEqual(ready.blocks,[])
  assert.equal(ready.selected,3)
  for (const node of ['n1','n2']) {
    const scope=['--run','r1','--node',node,'--feature','cart']
    const batch=call(['run',...scope],1)
    assert.deepEqual(batch.results.map(r=>r.status).sort(),['failed','passed','unconfirmed'])
    assert.equal(call(['run',...scope,'--case','TC-1']).ok,true)
  }
  assert.equal(call(['list','--failed']).matched,2)
  assert.equal(call(['history']).history.length,8)
  writeFileSync(join(root,'slow.mjs'),"setTimeout(()=>console.log('RDD_PASS slow'),1200)")
  const slow=sample('TC-4','slow')
  slow.execution.file='slow.mjs'
  await register(root,{feature:'cart',cases:[slow]})
  const full=call(['run',...args],1)
  assert.equal(full.results.length,4)
  assert.equal(full.results.find(r=>r.id==='TC-4').status,'passed')
  assert.deepEqual(readdirSync(projectDir(home,root)).sort(),['history.jsonl','receipts'])
}

async function dashboard() {
  const {startServer}=await import('../dashboard/server.mjs')
  const server=startServer({port:0,userRoot:home,quiet:true,context:{projectRoot:root,rddRoot:join(root,'.rdd')}})
  try {
    await once(server,'listening')
    const url='http://127.0.0.1:'+server.address().port
    const page=await (await fetch(url+'/testing?scope=all&search=TC-1')).text()
    assert.match(page,/校验 &lt;input&gt; TC-1/)
    assert.doesNotMatch(page,/校验 &lt;input&gt; TC-2/)
    assert.match(page,/href="\/testing"/)
    assert.equal((await fetch(url+'/static/testing.css')).status,200)
    const view=async query=>(await fetch(url+'/testing'+query)).text()
    assert.match(await view(''),/暂无带检索范围的批次/)
    mkdirSync(join(root,'src'),{recursive:true})
    writeFileSync(join(root,'src','cart.js'),'')
    await register(root,{feature:'cart',cases:[
      {id:'TC-1',cache:{inputs:[]}},
      {id:'TC-3',targets:[{file:'src/other.js'}]}
    ]},'update')
    const first=call(['run','--case','TC-1'])
    assert.equal(first.results[0].selection,undefined)
    const batch=call(['run','--file','src/cart.js'],1)
    assert.equal(batch.cacheHits,1)
    assert.deepEqual(batch.results[0].selection,{eligible:3,selected:2})
    const summary=await view('')
    assert.match(summary,/筛掉 1 条用例 · 占 33.3%/)
    assert.match(summary,/行数未知/)
    assert.match(summary,/复用率 33.3%/)
    const cached=await view('?show=cached')
    assert.ok(cached.includes(first.id))
    assert.match(cached,/校验 &lt;input&gt; TC-1/)
    assert.doesNotMatch(cached,/校验 &lt;input&gt; TC-2/)
    const failed=await view('?show=failed')
    assert.match(failed,/校验 &lt;input&gt; TC-2/)
    assert.doesNotMatch(failed,/校验 &lt;input&gt; TC-1/)
    appendFileSync(join(root,'spec.mjs'),'\nfunction ok() {\n}\nfunction fail() {\n}\nfunction silent() {\n\n  return 42\n}\n')
    const measured=call(['run','--file','src/cart.js'],1)
    assert.equal(measured.results[0].selection.skippedLines,3)
    assert.match(await view(''),/约 3 行/)
    assert.match(await view(''),/2 个检索批次中有 1 个可估算行数/)
    writeFileSync(join(root,'other.mjs'),'// fixture\n\nconst value=42\n')
    const other=id=>({...sample(id,'other'),targets:[{file:'src/other.js'}],
      execution:{runner:'node',file:'other.mjs',selector:id}})
    await register(root,{feature:'other',cases:[other('a'),other('b')]})
    const full=call(['run','--file','src/cart.js'],1)
    assert.equal(full.results[0].selection.skippedLines,5)
    assert.match(await view(''),/约 8 行/)
  } finally { server.close() }
}
async function recovery() {
  const state = join(root,'.rdd/goal-trees/r2/state')
  const book = join(root,'.rdd/goal-trees/r2/bridge.json')
  const work = projectDir(home,root)
  const slot = join(home,'testing/slot-0.lock')
  const other = join(dir,'other')
  mkdirSync(other)
  const spec = "console.log('RDD_PASS ok')"
  writeFileSync(join(other,'spec.mjs'),spec)
  await register(other,{feature:'cart',cases:[sample('TC-1','ok')]})
  atomic(join(home,'testing/policy.json'),{slots:1})
  const nodes = ['n1','n2'].map(id=>({id,role:'dev',claimed_at:'t0',status:'claimed'}))
  atomic(join(state,'tree.json'),{nodes})
  atomic(book,{nodes:{n1:{task_id:1},n2:{task_id:2}}})
  const claim = (id,sid)=>atomic(join(state,'claims',id+'.json'),{
    run_id:'r2',node_id:id,claimed_at:'t0',dsh_session_id:sid
  })
  claim('n1','a')
  claim('n2','b')
  const options = {cwd:root,env:{...process.env,RDD_USER_ROOT:home,DSH_SESSION_ID:'a'},encoding:'utf8'}
  function worker(cmd,extra=[],status=0) {
    const r = spawnSync(process.execPath,[cli,cmd,'--case','TC-1','--json',...extra],{...options,timeout:8000})
    assert.equal(r.status,status,r.stdout+r.stderr)
    const j = JSON.parse(r.stdout)
    return j.projects?.[0] ?? j
  }
  assert.equal(worker('plan').scope,'r2/n1/DEV')
  assert.match(worker('run',['--run','r2','--node','n2'],2).error,/认领不符/)
  claim('n2','a')
  assert.match(worker('plan',[],2).error,/多个节点/)
  claim('n2','b')
  writeFileSync(join(root,'spec.mjs'),"import {writeFileSync} from 'node:fs';writeFileSync('started',String(process.pid));setTimeout(()=>writeFileSync('finished','ok'),2000)")
  const proc = spawn(process.execPath,[cli,'run','--case','TC-1'],{...options,stdio:'ignore'})
  const closed = once(proc,'close')
  try {
    for (let i=0;i<150 && !existsSync(join(root,'started'));i++) await delay(30)
    assert.ok(existsSync(join(root,'started')))
    assert.equal(tryLock(slot),undefined)
  } finally { proc.kill('SIGKILL'); await closed }
  const childPid = Number(readFileSync(join(root,'started'),'utf8'))
  const markers = readdirSync(slot)
  assert.ok(markers.some(s=>s.startsWith(childPid+'-')))
  // Windows may terminate the child together with the runner. Simulate a
  // surviving holder independently so the live-owner check runs on both OSes.
  const holder = join(slot,process.pid+'-'+markers[0].slice(markers[0].indexOf('-')+1))
  writeFileSync(holder,'')
  assert.equal(tryLock(slot),undefined)
  rmSync(holder)
  const survived = !dead(childPid)
  const otherRun = spawnSync(process.execPath,[cli,'run','--case','TC-1','--json'],
    {...options,cwd:other,timeout:8000})
  assert.equal(otherRun.status,0,otherRun.stdout+otherRun.stderr)
  if (survived) assert.ok(existsSync(join(root,'finished')))
  const p = worker('plan')
  assert.deepEqual(p.blocks,[])
  writeFileSync(join(root,'spec.mjs'),spec)
  writeFileSync(slot,String(proc.pid)) // legacy PID lock
  assert.equal(worker('run').ok,true)
  const history = join(work,'history.jsonl')
  appendFileSync(history,'{"interrupted":')
  assert.equal(worker('run').ok,true)
  const rows = call(['history'])
  assert.equal(rows.history.length,2)
  assert.equal(rows.warnings.length,1)
  assert.equal(call(['list','--failed']).warnings.length,1)
  renameSync(history,history+'.bak')
  mkdirSync(history)
  assert.ok(worker('run',[],2).error)
  const after = worker('plan')
  assert.deepEqual(after.blocks,[])
  assert.equal(existsSync(join(work,'execution.lock')),false)
  rmSync(history,{recursive:true})
  assert.equal(worker('run').ok,true)
}
async function pytest() {
  const folder=join(root,'apps/api')
  mkdirSync(folder,{recursive:true})
  writeFileSync(join(folder,'pytest.ini'),'[pytest]\naddopts = --collect-only\n')
  writeFileSync(join(folder,'test_cart.py'),`
import pytest
from pathlib import Path
def test_good():
    assert Path("pytest.ini").exists()
def test_skip():
    pytest.skip("pending")
def test_bad():
    assert False
class TestCart:
    @pytest.mark.parametrize("i", [1, 2])
    def test_item(self, i):
        Path("seen").write_text(str(i))
`)
  const ref = selector=>'apps/api/test_cart.py::'+selector
  const entry = (id,selector)=>({...sample(id,'unused'),execution:undefined,codeRef:ref(selector)})
  const legacy = {...entry('old','test_good'),targets:undefined,status:'active'}
  atomic(join(root,'.rdd/tests/legacy/cases.json'),{feature:'legacy',relatedCode:['app.py'],cases:[legacy]})
  await register(root,{feature:'api',cases:[entry('bad','test_bad'),entry('skip','test_skip'),
    entry('wide','TestCart::test_item'),entry('one','TestCart::test_item[2]'),entry('gone','test_missing')]})
  const preview=call(['plan','--file','app.py','--status','ready'])
  assert.equal(preview.selected,1)
  assert.equal(preview.cases[0].execution.runner,'pytest')
  assert.equal(call(['run','--file','app.py']).ok,true)
  const check=(name,exit=1)=>call(['run','--feature','api','--case',name],exit).results[0]
  assert.equal(check('bad').status,'failed')
  assert.equal(check('skip').status,'unconfirmed')
  assert.equal(check('gone').status,'failed')
  assert.equal(check('wide').status,'failed')
  assert.equal(existsSync(join(folder,'seen')),false)
  assert.equal(check('one',0).status,'passed')
  assert.equal(readFileSync(join(folder,'seen'),'utf8'),'2')
  writeFileSync(join(folder,'cart.py'),'x=1')
  await register(root,{feature:'api',cases:[{...entry('cached','test_good'),
    targets:[{file:'apps/api/cart.py'}],cache:{inputs:[]}}]})
  const first=check('cached',0)
  assert.ok(first.fingerprint)
  assert.ok(check('cached',0).cachedFrom)
  writeFileSync(join(folder,'conftest.py'),'# shared fixture')
  assert.notEqual(check('cached',0).fingerprint,first.fingerprint)
  assert.ok(check('cached',0).cachedFrom)
  appendFileSync(join(folder,'pytest.ini'),'\n')
  assert.equal(check('cached',0).cachedFrom,undefined)
}

async function receipts() {
  const base=join(root,'.rdd/goal-trees/tree')
  const state=join(base,'state')
  const node={id:'n4',status:'claimed',role:'qa',claimed_at:'start'}
  const claim={claim_id:'claim1',run_id:'tree',node_id:'n4',claimed_at:'start'}
  atomic(join(state,'tree.json'),{nodes:[node]})
  atomic(join(state,'claims/n4.json'),claim)
  atomic(join(base,'bridge.json'),{nodes:{n4:{task_id:1,stage:'QA'}}})
  const run=(id,code=0)=>call(['run','--run','tree','--node','n4','--case',id],code)
  const result=run('TC-1')
  const verify=(id,expected)=>{
    const checker=fileURLToPath(new URL('../scripts/testing/verify-qa.mjs',import.meta.url))
    const r=spawnSync(process.execPath,[checker,root,'tree','n4',claim.claim_id,id],
      {env:{...process.env,RDD_USER_ROOT:home},encoding:'utf8'})
    assert.equal(r.status,expected,r.stderr+r.stdout)
  }
  verify(result.id,0)
  verify(call(['run','--case','TC-1']).id,1)
  verify('../other',1)
  atomic(result.file,{...result,results:[]})
  verify(result.id,1)
  atomic(result.file,result)
  node.status='reported'
  atomic(join(state,'tree.json'),{nodes:[node]})
  verify(result.id,0)
  node.status='claimed'
  atomic(join(state,'tree.json'),{nodes:[node]})
  const failed=run('TC-2',1)
  verify(failed.id,1)
  verify(result.id,1)
  writeFileSync(join(root,'spec.mjs'),"console.log('RDD_PASS '+process.argv[2])")
  call(['run','--case','TC-2'])
  const fixed=call(['run','--run','tree','--node','n4','--feature','cart','--failed'])
  assert.deepEqual(fixed.results.map(row=>row.id),['TC-2'])
  verify(fixed.id,0)
  claim.claim_id='claim2'
  atomic(join(state,'claims/n4.json'),claim)
  verify(fixed.id,1)
}
async function cache() {
  mkdirSync(join(root,'src'))
  const file=join(root,'src/cart.js')
  writeFileSync(file,'initial')
  writeFileSync(join(root,'fixture.txt'),'fixture')
  const update=changes=>register(root,{feature:'cart',cases:[{id:'TC-1',...changes}]},'update')
  await assert.rejects(update({cache:{inputs:['../outside']}}),/inputs/)
  const args=['--case','TC-1']
  const run=(...flags)=>call(['run',...args,...flags])
  assert.equal(run().cacheHits,0)
  assert.equal(run().cacheHits,0)
  await update({cache:{inputs:['fixture.txt'],env:['CACHE_TEST_FLAG']}})
  assert.equal(call(['plan','--file','fixture.txt']).selected,1)
  const cold=run()
  assert.ok(cold.results[0].fingerprint)
  assert.equal(run().results[0].cachedFrom,cold.id)
  assert.equal(run().results[0].cachedFrom,cold.id)
  assert.equal(readFileSync(join(root,'seen'),'utf8'),'ok\nok\nok\n')
  const forced=run('--no-cache')
  assert.equal(forced.executed,1)
  assert.equal(run().results[0].cachedFrom,forced.id)
  for (const path of [file,join(root,'fixture.txt'),join(root,'spec.mjs')]) {
    appendFileSync(path,'\n')
    assert.equal(run().executed,1)
    assert.equal(run().cacheHits,1)
  }
  await update({precondition:'new input'})
  assert.equal(run().executed,1)
  const old=process.env.CACHE_TEST_FLAG
  try {
    process.env.CACHE_TEST_FLAG='new-value'
    const changed=run()
    assert.equal(changed.executed,1)
    assert.ok(!JSON.stringify(changed).includes('new-value'))
  } finally {
    if (old===undefined) delete process.env.CACHE_TEST_FLAG
    else process.env.CACHE_TEST_FLAG=old
  }
  rmSync(file)
  assert.equal(run().executed,1)
  assert.equal(run().executed,1)
  writeFileSync(file,'restored')
  await cacheFailures(file,args)
}

async function cacheFailures(file,args) {
  const script=join(root,'spec.mjs')
  const switchFile=join(root,'fail-now')
  writeFileSync(script,"import {existsSync} from 'node:fs'; if(existsSync('fail-now')) process.exit(1); console.log('RDD_PASS ok')")
  const run=['run',...args]
  call(run)
  writeFileSync(switchFile,'')
  assert.equal(call([...run,'--no-cache'],1).results[0].status,'failed')
  assert.equal(call(run,1).executed,1)
  rmSync(switchFile)
  assert.equal(call([...run,'--failed']).executed,1)
  const source=call([...run,'--no-cache'])
  atomic(source.file,{...source,results:[]})
  assert.equal(call(run).executed,1)
  writeFileSync(script,"import {appendFileSync} from 'node:fs';appendFileSync('src/cart.js','x');console.log('RDD_PASS ok')")
  const result=spawnSync(process.execPath,[cli,...run,'--json'],{
    cwd:root,env:{...process.env,RDD_USER_ROOT:home,DSH_SESSION_ID:''},encoding:'utf8'})
  assert.notEqual(result.status,0)
  assert.match(result.stdout,/输入发生变化/)
  assert.equal(readFileSync(file,'utf8'),'restoredx')
  assert.equal(call(['history',...args]).history[0].status,'unconfirmed')
  appendFileSync(join(projectDir(home,root),'history.jsonl'),'broken\n')
  assert.equal(call(['plan',...args]).cacheHits,0)
}

async function cacheHandoff() {
  const base=join(root,'.rdd/goal-trees/tree')
  const state=join(base,'state')
  const nodes=['DEV','QA'].map((role,i)=>({id:'n'+i,role,status:'claimed',claimed_at:'now'}))
  atomic(join(state,'tree.json'),{nodes})
  for (const n of nodes) atomic(join(state,'claims',n.id+'.json'),{
    run_id:'tree',node_id:n.id,claimed_at:'now',claim_id:n.role+'-claim'
  })
  atomic(join(base,'bridge.json'),{nodes:{n0:{task_id:1},n1:{task_id:1}}})
  const args=id=>['--run','tree','--node',id,'--feature','cache']
  const qa=args('n1')
  const a=sample('a','ok'),b=sample('b','ok')
  a.cache=b.cache={inputs:[]}
  b.execution.file='extra.mjs'
  writeFileSync(join(root,'extra.mjs'),"console.log('RDD_PASS ok')")
  mkdirSync(join(root,'src'))
  const target=join(root,'src/cart.js')
  writeFileSync(target,'x')
  await register(root,{feature:'cache',cases:[a,b]})
  const dev=call(['run',...args('n0'),'--case','a'])
  const preview=call(['plan',...qa])
  assert.deepEqual([preview.selected,preview.cacheHits,preview.toExecute],[2,1,1])
  assert.deepEqual(preview.blocks,[])
  const mixed=call(['run',...qa])
  assert.equal(mixed.cacheHits,1)
  assert.equal(mixed.executed,1)
  const warm=call(['run',...qa])
  assert.equal(warm.executed,0)
  assert.equal(warm.cacheHits,2)
  verifyCached({dev,mixed,warm,target})
  assert.equal(call(['run',...qa,'--no-cache']).executed,2)
}

function verifyCached({dev,mixed,warm,target}) {
  const checker=fileURLToPath(new URL('../scripts/testing/verify-qa.mjs',import.meta.url))
  function verify(id,status) {
    const r=spawnSync(process.execPath,[checker,root,'tree','n1','QA-claim',id],
      {env:{...process.env,RDD_USER_ROOT:home},encoding:'utf8'})
    assert.equal(r.status,status,r.stderr+r.stdout)
  }
  verify(dev.id,1)
  verify(mixed.id,0)
  verify(warm.id,0)
  appendFileSync(target,'y')
  verify(warm.id,1)
  writeFileSync(target,'x')
  verify(warm.id,0)
  atomic(dev.file,{...dev,results:[]})
  verify(warm.id,1)
}
const checks={recall,execution,recovery,pytest,receipts,cache,cacheHandoff,dashboard}
try {
  const selector=process.argv[2]
  for(const name of selector?[selector]:Object.keys(checks)) {
    await setup()
    await checks[name]()
    console.log('RDD_PASS '+name)
    if (!selector && name!=='dashboard') {
      rmSync(root,{recursive:true,force:true})
      rmSync(home,{recursive:true,force:true})
    }
  }
} finally { rmSync(dir,{recursive:true,force:true}) }
