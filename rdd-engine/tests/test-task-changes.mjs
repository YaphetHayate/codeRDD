import assert from 'node:assert/strict'
import { execFile, spawnSync } from 'node:child_process'
import { copyFileSync, symlinkSync, mkdirSync, mkdtempSync, readFileSync, rmSync, writeFileSync } from 'node:fs'
import { join, resolve } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import { promisify } from 'node:util'
import { binding, changeSet, publish } from '../scripts/change-set.mjs'
import { atomic, register } from '../scripts/testing/store.mjs'

const scratch = resolve('.rdd/tmp')
mkdirSync(scratch,{recursive:true})
const dir = mkdtempSync(join(scratch,'task-changes-'))
const root = join(dir,'project')
const run = join(root,'.rdd/goal-trees/r1')
const tree = join(run,'state/tree.json')
const env = {...process.env,RDD_USER_ROOT:join(dir,'home'),DSH_SESSION_ID:''}
const script = name => fileURLToPath(new URL('../scripts/rdd-'+name+'.mjs',import.meta.url))
const args = (id,extra=[]) => ['--run','r1','--node',id,'--json',...extra]
const nodes = ['dev','dev','qa','cto'].map((role,i)=>({
  role,id:'n'+(i+1),status:'claimed',claimed_at:'t0',wake_total:1
}))
const claims = (session,id) => atomic(join(run,'state/claims',id+'.json'),{
  run_id:'r1',node_id:id,claimed_at:'t0',dsh_session_id:session
})
function call(name,cmd,id,extra=[],status=0) {
  const r = spawnSync(process.execPath,[script(name),cmd,...args(id,extra)],{cwd:root,env,encoding:'utf8',timeout:15000})
  assert.equal(r.status,status,r.stderr+r.stdout)
  const result = JSON.parse(r.stdout)
  return result.projects?.[0] ?? result
}
function init() {
  for (const n of nodes) Object.assign(n,{status:'claimed',wake_total:1})
  atomic(tree,{run_id:'r1',nodes})
  atomic(join(run,'bridge.json'),{run_id:'r1',nodes:{n1:{task_id:1},n2:{task_id:2},n3:{task_id:1},n4:{task_id:1}}})
  for (const {id} of nodes) claims('session-'+id,id)
}
async function parallel() {
  const record = promisify(execFile)
  await Promise.all(['n1','n2','n1','n2'].map((id,i)=>record(process.execPath,[
    script('changes'),'record',...args(id,['--file','file'+i,'--file','src/common.js'])
  ],{cwd:root,env})))
  const result = call('changes','list','n1')
  assert.deepEqual(result.files,['file0','file2','src/common.js'])
  assert.deepEqual(result.conflicts,[{path:'src/common.js',tasks:[1,2]}])
  assert.equal(result.events.length,4)
  assert.ok(result.events.every(e=>e.source==='cli'))
  assert.equal(changeSet(root,'r1').events.length,8)
  for (const path of ['../outside','.rdd/goal-trees/r1/bridge.json','.git/config','sub/.GiT/config'])
    assert.ok(call('changes','record','n1',['--file',path],2).error)
  const owner = binding(root,'r1','n1')
  nodes[0].wake_total++
  atomic(tree,{nodes})
  assert.throws(()=>publish(root,owner,[{path:'x',operation:'edit'}],'cli'),/过期/)
  assert.deepEqual(changeSet(root,'r1','n1').files,[])
  nodes[0].status='done'
  atomic(tree,{nodes})
  assert.ok(call('changes','record','n1',['--file','x'],2).error)
}
async function handoff() {
  writeFileSync(join(root,'check.mjs'),"console.log('RDD_PASS '+process.argv[2])")
  await register(root,{feature:'cart',cases:['cart','other','qa','design'].map(id=>({
    id,title:id,acceptance:'AC-'+id,steps:['run'],expected:'ok',priority:'P0',
    targets:[{file:id+'.js'}],execution:{file:'check.mjs',runner:'node',selector:id,isolated:true}
  }))})
  assert.equal(call('test','plan','n1').matched,0)
  assert.equal(call('test','run','n1',[],1).results.length,0)
  assert.match(call('test','plan','n1',['--changed'],2).error,/整个工作区/)
  for (const [id,path] of [['n1','cart'],['n2','other'],['n4','design']])
    call('changes','record',id,['--file',path+'.js'])
  assert.deepEqual(call('test','plan','n1').cases.map(c=>c.id),['cart'])
  assert.equal(call('test','plan','n3').matched,0)
  nodes[0].status='done'
  atomic(tree,{nodes})
  call('changes','record','n3',['--file','qa.js','--operation','delete'])
  const qa = call('test','run','n3')
  assert.deepEqual(qa.results.map(r=>r.id).sort(),['cart','qa'])
  assert.deepEqual(JSON.parse(readFileSync(qa.file)).changeSet.files,['cart.js','qa.js'])
  assert.equal(call('test','plan','n3',['--file','cart.js']).matched,1)
  call('changes','record','n2',['--file','cart.js'])
  assert.ok(call('test','plan','n3').warnings.some(w=>w.includes('共享文件')))
}
async function host() {
  // Exercise the checked-out source, never a stale build. The real tool pipeline has its own test.
  const {default:ts} = await import('typescript')
  const source = readFileSync(new URL('../../dsh/rdd-goal-tree/src/change-capture.ts',import.meta.url),'utf8')
  const compiled = ts.transpileModule(source,{compilerOptions:{target:ts.ScriptTarget.ES2022,module:ts.ModuleKind.ESNext}})
  mkdirSync(join(dir,'_vendor'))
  copyFileSync(new URL('../scripts/change-set.mjs',import.meta.url),join(dir,'_vendor/change-set.mjs'))
  const file = join(dir,'adapter.mjs')
  writeFileSync(file,compiled.outputText)
  const {captureChanges} = await import(pathToFileURL(file))
  const hooks = {}, warnings=[]
  captureChanges({on:(name,fn)=>hooks[name]=fn,get:()=>({processPath:t=>join(root,t.targetKey)}),
    logger:{warn:w=>warnings.push(w)}})
  const intent=async (id,path,op='edit')=>{
    const actor={agent:{session:{id:'session-'+id,header:{cwd:root}}}}
    const target={targetKey:path}
    await hooks['tools/pre-execute'](actor,async()=>true)
    const guard={version:'v1'}
    assert.equal(await hooks['fs/'+op+'-intent'](target,actor,()=>guard),guard)
    return (observe=true)=>{
      if(observe) hooks['fs/observed'](target,{kind:op==='delete'?'absent':'present',version:'v2'},actor)
      hooks['tools/result'](actor,{isError:!observe})
    }
  }
  const [a,b]=await Promise.all([intent('n1','a.js'),intent('n2','common.js')])
  b()
  a()
  const failed=await intent('n1','failed.js')
  failed(false)
  const shared=await intent('n1','common.js','delete')
  shared()
  assert.ok(warnings.some(w=>w.includes('common.js')))
  const data=changeSet(root,'r1','n1')
  assert.deepEqual(data.files,['a.js','common.js'])
  assert.ok(data.events.every(e=>e.source==='dsh.file-tool' && e.session_id==='session-n1'))
  const stale=await intent('n1','stale.js')
  claims('session-n1','n2')
  const ambiguous=await intent('n1','ambiguous.js')
  ambiguous()
  nodes[0].status='done'
  atomic(tree,{nodes})
  stale()
  const next=await intent('n1','next.js')
  next()
  assert.deepEqual(changeSet(root,'r1','n2').files,['common.js','next.js'])
  assert.deepEqual(changeSet(root,'r1','n1').files,data.files)
  assert.ok(warnings.some(w=>w.includes('多个节点')))
}
async function damaged() {
  const owner = binding(root,'r1','n1')
  const good = publish(root,owner,[{path:'good.js',operation:'edit'}],'cli')
  const dir = join(run,'state','changes')
  const data = JSON.parse(readFileSync(good))
  atomic(join(dir,'partial.json'),{...data,events:[
    {path:'ghost.js',operation:'write'},{path:'sub/.git/config',operation:'edit'}]})
  atomic(join(dir,'bad-date.json'),{...data,at:null})
  writeFileSync(join(dir,'bad.json'),'{')
  const list = call('changes','list','n1')
  assert.deepEqual(list.files,['good.js'])
  assert.equal(list.events.length,1)
  assert.equal(list.incomplete,true)
  assert.equal(list.warnings.length,3)
  assert.ok(call('test','plan','n1').blocks.some(s=>s.includes('不完整')))
  const target = join(root,'real')
  mkdirSync(target)
  symlinkSync(target,join(root,'link'),process.platform==='win32'?'junction':'dir')
  assert.throws(()=>publish(root,owner,[{operation:'delete',path:'link/gone.js'}],'cli'),/链接/)
}
const tests={parallel,handoff,host,damaged}
try {
  for (const name of process.argv[2]?[process.argv[2]]:Object.keys(tests)) {
    init()
    await tests[name]()
    console.log('RDD_PASS '+name)
    rmSync(root,{recursive:true,force:true})
  }
} finally { rmSync(dir,{recursive:true,force:true}) }
