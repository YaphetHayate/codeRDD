import assert from 'node:assert/strict'
import fs from 'node:fs'
import path from 'node:path'
import os from 'node:os'
import http from 'node:http'
import {execFile} from 'node:child_process'
import {promisify} from 'node:util'
import {fileURLToPath} from 'node:url'
import {validatePlan} from '../scripts/lib/ux-plan.mjs'
import {checkRegions} from '../scripts/lib/ux-html.mjs'

const root=fs.mkdtempSync(path.join(os.tmpdir(),'ux-replica-'))
const archive=path.join(root,'.rdd/changes/archive/example')
const bridge=fileURLToPath(new URL('../scripts/delivery-bridge.ps1',import.meta.url))
const plan=JSON.parse(fs.readFileSync(new URL('../../rdd-ux/references/ux-replica.example.json',import.meta.url)))
const tasks=[{id:1,title:'details',requirement:'requirements/example.md',currentOwners:['UX'],designDocs:[{path:'design/example-ux.md'}]}]
const fixture='<!doctype html><html><head><style>nav{color:blue}@media(max-width:500px){nav{color:red}}</style></head><body><nav>Home</nav><main id="action-detail"><button id="open" onclick="alert(1)">Open</button><section id="detail" hidden><button id="close">Close</button></section><input name="token" type="hidden" value="private"></main><script>window.loaded=true</script></body></html>'
let mismatch=false
const server=http.createServer((req,res)=>res.end(mismatch?fixture.replace('window.loaded=true','if(innerWidth<500)document.querySelector("nav").textContent="Mobile"'):fixture))
await new Promise(resolve=>server.listen(0,'127.0.0.1',resolve))
const env={...process.env,RDD_PROJECT_ROOT:root,DSH_SESSION_ID:'',RDD_CHILD_PERMIT:'',RDD_UX_ORIGIN:'http://127.0.0.1:'+server.address().port}
async function call(action,code,...extra){
  const args=['-NoProfile','-ExecutionPolicy','Bypass','-File',bridge,'-Command','ux-merge','-Workspace',plan.workspace,'-Action',action,'-Archive',archive,'-TaskId','1','-Branch','details','-Page',plan.entry.split('/')[0],...extra]
  const {stdout}=await promisify(execFile)('powershell',args,{cwd:root,env,timeout:50000}).catch(e=>{if(!e.stdout)throw e;return e})
  const result=JSON.parse(stdout)
  assert.equal(result.error?.code,code,stdout)
  return code?result.error:result.data
}
const read=p=>fs.readFileSync(p,'utf8')
const write=fs.writeFileSync
try{
  fs.mkdirSync(path.join(archive,'design'),{recursive:true})
  write(path.join(archive,'task.json'),JSON.stringify({tasks}))
  write(path.join(archive,'design/example-ux.md'),'Details')
  const save=()=>write(path.join(archive,'design/ux-plan.json'),JSON.stringify(plan))
  save()
  for(const patch of [{states:['unknown']},{interactions:['unknown']},{route:'//example.org'},{editable:[]},{reuse:[plan.entry]}]){
    const copy=structuredClone(plan)
    Object.assign(copy.modules[0].replica,patch)
    assert.throws(()=>validatePlan(copy,tasks),{code:'UX_REPLICA_PLAN'})
  }
  assert.throws(()=>checkRegions('<!-- ux:a -->A<!-- /ux --><!-- ux:b -->B<!-- /ux -->','<!-- ux:a -->A<!-- /ux --><!-- ux:b -->C<!-- /ux -->',['a']),{code:'UX_REPLICA_REGION'})
  await call('init',undefined,'-AutoMode')
  const {proposal,needs_replica}=await call('open')
  const variant=(action,id,code)=>call(action,code,'-DraftId',id)
  await variant('draft','prototype','UX_REPLICA_REQUIRED')
  assert.ok(needs_replica)
  write(proposal,'edited')
  await call('replica','UX_REPLICA_EDITED')
  await call('submit','UX_REPLICA_REQUIRED')
  write(proposal,'')
  env.RDD_UX_ORIGIN='https://example.org'
  await call('replica','UX_REPLICA_ORIGIN')
  env.RDD_UX_ORIGIN='http://127.0.0.1:'+server.address().port
  mismatch=true
  const mismatchResult=await call('replica','UX_REPLICA_MISMATCH')
  assert.equal(mismatchResult.details[0].key,'page/actions/default@390')
  assert.equal(mismatchResult.details[0].field,'text')
  assert.equal(read(proposal),'')
  mismatch=false
  const {report,seed}=await call('replica')
  const initial=read(proposal)
  assert.equal(read(seed),initial)
  assert.match(initial,/<!-- ux:action-detail -->/)
  assert.doesNotMatch(initial,/onclick|private|<script/)
  assert.equal(Object.keys(JSON.parse(read(report)).comparison.offline).length,2)
  assert.equal((await call('open')).needs_replica,false)
  assert.equal((await call('status')).replicas[0].needs_replica,false)
  write(proposal,initial.replace('Home','Other'))
  await call('submit','UX_REPLICA_REGION')
  const draft=initial.replace('<!-- /ux -->','<script>document.querySelector("#open").onclick=()=>detail.hidden=false;document.querySelector("#close").onclick=()=>detail.hidden=true</script><!-- /ux -->')
  write(proposal,draft)
  await call('replica')
  assert.equal(read(proposal),draft)
  await call('submit','UX_DRAFT_STAGE')
  await variant('draft','direction-first','UX_DRAFT_STALE')
  write(proposal,initial)
  const first=await variant('draft','direction-first')
  write(first.source,draft)
  await variant('preview','direction-first')
  await variant('adopt','direction-first')
  await call('submit')
  await call('prepare')
  await call('commit')
  assert.match(read(path.join(archive,'design/dev-handoff.md')),/可改 action-detail/)
  plan.workspace='second'
  plan.modules[0].replica.source='shared'
  save()
  await call('init')
  const reused=await call('open')
  assert.equal(reused.needs_replica,false)
  assert.equal(read(reused.proposal),draft)
  assert.equal(reused.base.revision,'P1')
  const proto=await variant('draft','prototype')
  assert.equal(read(proto.source),draft)
  await call('submit','UX_DRAFT_STAGE','-UserVerdict','approved')
  write(proto.source,draft.replace('Home','Illegal'))
  await variant('preview','prototype','UX_REPLICA_REGION')
  const clickable=draft.replace('>Open<','>Show details<')
  write(proto.source,clickable)
  const low=await variant('preview','prototype')
  assert.ok(low.preview.endsWith(path.join('design','prototypes','example.html')))
  assert.match(read(low.preview),/Home.*Show details/s)
  assert.equal(read(reused.proposal),draft)
  await variant('adopt','prototype')
  await call('submit','UX_DRAFT_STAGE','-UserVerdict','approved')
  const a=await variant('draft','direction-a'),b=await variant('draft','direction-b')
  assert.equal(read(a.source),clickable)
  const picked=clickable.replace('>Show details<','>View details<')
  write(a.source,picked.replace('<button','<button data-ux-note="why"'))
  await variant('preview','direction-a','UX_REVIEW_MARKUP')
  write(a.source,picked)
  assert.equal(read(b.source),clickable)
  await variant('draft','final','UX_INVALID_ID')
  const reviewed=await variant('preview','direction-a')
  write(a.source,clickable)
  await variant('adopt','direction-a','UX_DRAFT_STALE')
  write(a.source,picked)
  const clean=read(reviewed.preview)
  write(reviewed.preview,'changed')
  await variant('adopt','direction-a','UX_DRAFT_STALE')
  write(reviewed.preview,clean)
  await variant('adopt','direction-a')
  assert.equal(read(reused.proposal),picked)
  await variant('preview','direction-b','UX_DRAFT_STALE')
  assert.equal(JSON.parse(read(path.join(root,'.rdd/visual-base/revisions/P1/release.json'))).pages[plan.entry],draft)
  await call('replica','UX_REPLICA_SOURCE')
  write(reused.proposal,draft.replace('Home','Altered'))
  await call('preview','UX_REPLICA_REGION')
  write(reused.proposal,picked)
  await call('submit',undefined,'-UserVerdict','approved')
  assert.equal((await call('prepare')).candidate.targets[0].draft.id,'direction-a')
  plan.workspace='third'
  plan.tests[0].id='other-cycle'
  plan.entry=plan.modules[0].id=plan.tests[0].module='other/default'
  plan.modules[0].replica={...plan.modules[0].replica,source:'code',reuse:['actions/default']}
  save()
  await call('init')
  const coded=await call('open',undefined,'-ViewState','default')
  assert.deepEqual(coded.available,['actions/default'])
  await call('replica','UX_REPLICA_SOURCE')
  write(path.join(path.dirname(coded.proposal),'replica.html'),initial)
  const manualReport=await call('replica')
  assert.equal(JSON.parse(read(manualReport.report)).comparison,null)
  assert.equal(read(coded.proposal),initial)
  write(coded.proposal,initial.replace('Home','Altered'))
  await call('preview','UX_REPLICA_REGION')
  console.log('UX replica passed')
}finally{
  server.close()
  fs.rmSync(root,{recursive:true,force:true})
}
