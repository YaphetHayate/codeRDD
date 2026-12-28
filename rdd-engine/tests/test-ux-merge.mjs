import {strict as assert} from 'node:assert'
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import path from 'node:path'
import os from 'node:os'
import {fileURLToPath} from 'node:url'
import {mergePage,compose} from '../scripts/lib/ux-html.mjs'
import {render} from '../scripts/lib/ux-browser.mjs'
import {validatePlan,integrate} from '../scripts/lib/ux-plan.mjs'
const root=fs.mkdtempSync(path.join(os.tmpdir(),'ux-delivery-'))
const archive=path.join(root,'.rdd/changes/archive/demo')
const scripts=fileURLToPath(new URL('../scripts/',import.meta.url))
const env={...process.env,RDD_PROJECT_ROOT:root,DSH_SESSION_ID:'',RDD_CHILD_PERMIT:''}
const f=path.join(archive,'design/mockups/final.html')
const taskFile=path.join(archive,'task.json')
const read=p=>fs.readFileSync(p,'utf8')
const write=(p,v)=>fs.writeFileSync(p,v)
function cli(name,...args){
  const r=spawnSync('powershell',['-NoProfile','-ExecutionPolicy','Bypass','-File',path.join(scripts,name+'.ps1'),...args],{encoding:'utf8',cwd:root,env,timeout:65000})
  assert.ok(r.stdout,r.error?.message||r.stderr)
  const result=JSON.parse(r.stdout)
  assert.equal(r.status===0,result.success,r.stdout)
  return result
}
function call(ws,action,...args){return cli('delivery-bridge','-Command','ux-merge','-Workspace',ws,'-Action',action,...args)}
function ok(...args){const r=call(...args);assert.ok(r.success,JSON.stringify(r));return r.data}
function fail(code,...args){const r=call(...args);assert.equal(r.error?.code,'UX_'+code,JSON.stringify(r))}
const route=id=>cli('rdd-flow','-Command','set-route','-Archive',archive,'-TaskId',id,'-To','DEV','-Phase','IMPL')
const plan=JSON.parse(read(fileURLToPath(new URL('../../rdd-ux/references/ux-plan.example.json',import.meta.url))))
const planFile=path.join(archive,'design/ux-plan.json')
const tasks=[1,2,3].map(id=>({id,title:'task'+id,requirement:'requirements/r'+id+'.md',currentOwners:['UX'],phase:'DESIGN',lifecycle:'active',designDocs:[],currentWorker:[]}))
const dir='<html><body><h1>动作目录</h1><button id="start" data-ux-emit="intake">接入</button></body></html>'
const wizard='<html><body><h1>接入向导</h1><input id="parameter"><button id="bind" data-action="demo" data-ux-emit="bind">绑定</button><!-- shared:binding --></body></html>'
const panel='<dialog data-ux-on="bind"><p>绑定</p><button id="close" onclick="this.closest(\'dialog\').close()">关闭</button></dialog><script>document.querySelector("dialog").addEventListener("ux:bind",e=>e.target.showModal())</script>'
const json=(file,value)=>write(file,JSON.stringify(value))
const open=(task,page,branch=page)=>ok('intake','open','-TaskId',String(task),'-Branch',branch,'-Page',page,...(page==='shared'?['-ViewState','binding']:[]))
function selectVisual(ws,task,branch,html){
  const args=['-TaskId',String(task),'-Branch',branch,'-DraftId','direction-'+branch]
  const {source}=ok(ws,'draft',...args)
  if(html)write(source,html)
  ok(ws,'preview',...args)
  ok(ws,'adopt',...args)
}
const submit=branch=>ok('intake','submit','-Branch',branch,'-UserVerdict','approved locally')
try{
  fs.mkdirSync(path.dirname(planFile),{recursive:true})
  fs.mkdirSync(path.join(archive,'requirements'))
  for(const t of tasks)write(path.join(archive,t.requirement),'# Demo\n\n## Acceptance\n- Open')
  json(taskFile,{version:1,archive:'demo',tasks})
  const before=read(taskFile)
  assert.equal(route('1').error.code,'HANDOFF_GATE_REJECTED')
  assert.equal(read(taskFile),before)
  fail('PLAN_REQUIRED','intake','init','-Archive',archive)
  for(const [mutate,code] of [
    [p=>p.modules.pop(),'MERGE_SCOPE_INCOMPLETE'],
    [p=>p.modules.push(p.modules[0]),'OWNERSHIP'],
    [p=>p.links[0].stateOwner=3,'BOUNDARY'],
    [p=>p.modules[1].dependsOn=['shared/binding'],'DEPENDENCY'],
    [p=>p.tests.pop(),'SCENARIO']
  ]){
    const p=structuredClone(plan);mutate(p)
    assert.throws(()=>validatePlan(p,tasks),{code:'UX_'+code})
  }
  json(planFile,plan)
  ok('intake','init','-Archive',archive)
  fail('WORKSPACE_INVALID','other','init','-Archive',archive)
  fail('OWNERSHIP','intake','open','-Branch','wrong','-TaskId','2','-Page','directory')
  assert.equal(cli('rdd-flow','-Command','claim','-Role','UX','-TaskId','3','-Archive',archive).error.code,'UX_DEPENDENCY')
  fail('DEPENDENCY','intake','open','-TaskId','3','-Branch','bind','-Page','shared','-ViewState','binding')
  const a=open(1,'directory'),b=open(2,'wizard'),competing=open(1,'directory','competing')
  write(a.proposal,dir);write(b.proposal,wizard);write(competing.proposal,dir.replace('接入','other'))
  selectVisual('intake',1,'directory')
  selectVisual('intake',1,'competing')
  selectVisual('intake',2,'wizard')
  submit('directory')
  fail('MERGE_REQUIREMENT_CONFLICT','intake','submit','-Branch','competing','-UserVerdict','approved')
  ok('intake','refresh','-Branch','competing')
  assert.equal(read(competing.proposal),dir)
  ok('intake','withdraw','-Branch','competing','-UserVerdict','duplicate')
  submit('wizard')
  fail('MERGE_SCOPE_INCOMPLETE','intake','prepare')
  const c=open(3,'shared','binding')
  assert.match(read(c.context),/data-ux-emit/)
  write(c.proposal,panel)
  const variant=['-TaskId','3','-Branch','binding','-DraftId','direction-b']
  const child=ok('intake','draft',...variant)
  assert.equal(read(child.source),panel)
  write(child.source,'<style>h1{color:red}</style>'+panel)
  const nested=ok('intake','preview',...variant)
  assert.match(read(nested.preview),/接入向导/)
  assert.match(read(nested.preview),/ux:bind/)
  assert.ok(nested.preview.endsWith(path.join('tasks','3','direction-b.html')))
  ok('intake','adopt',...variant)
  submit('binding')
  fail('VISUAL_CONFLICT','intake','prepare')
  const fixed=open(3,'shared','corrected')
  selectVisual('intake',3,'corrected',panel)
  assert.ok(fs.existsSync(ok('intake','preview','-Branch','corrected').preview))
  submit('corrected')
  console.log('PASS ownership, task DAG, independent branches, dependency unlock, requirement conflict')
  assert.ok(!fs.existsSync(path.join(root,'.rdd/visual-base/current.json')))
  const review=ok('intake','prepare')
  assert.equal(Object.keys(review.candidate.evidence).length,10)
  assert.ok(Object.values(review.candidate.evidence).every(value=>/^dom-v1:[a-f0-9]{64}$/.test(value)))
  assert.match(read(review.handoff),/#2 触发 wizard\/default → #3 接收 shared\/binding/)
  assert.ok(!fs.existsSync(f))
  fail('MERGE_SIGNOFF_REQUIRED','intake','commit')
  const sign=['intake','sign','-Nonce',review.candidate.nonce,'-UserVerdict']
  fail('MERGE_SIGNOFF_REQUIRED',...sign,'no')
  ok(...sign,'同意合入')
  for(const file of [review.handoff,review.review,fixed.proposal]){
    const content=read(file);write(file,'changed')
    fail('MERGE_CANDIDATE_STALE','intake','commit')
    write(file,content)
  }
  assert.equal(ok('intake','commit').receipt.approval.mode,'user')
  assert.equal(read(f),read(review.review))
  assert.ok(ok('intake','commit').duplicate)
  const stray=path.join(archive,'design','final-other.html');write(stray,'wrong')
  assert.equal(route('1').error.code,'HANDOFF_GATE_REJECTED');fs.unlinkSync(stray)
  for(const file of [f,path.join(archive,'design/dev-handoff.md')]){
    const content=read(file);write(file,'tampered')
    assert.equal(route('2').error.code,'HANDOFF_GATE_REJECTED');write(file,content)
  }
  for(const id of ['1','2','3'])assert.equal(route(id).success,true)
  const packet=cli('rdd-flow','-Command','handoff','-Role','DEV','-Archive',archive,'-Format','json')
  const ux=packet.data.tasks.find(t=>t.id===3).ux
  assert.equal(ux.links.find(l=>l.id==='bind').integrationOwner,2)
  assert.equal(ux.links.find(l=>l.id==='bind').stateOwner,3)
  assert.equal(ux.modules.length,1)
  assert.equal(ux.modules[0].scope,plan.modules[2].scope)
  const devClaim=cli('rdd-flow','-Command','claim','-Role','DEV','-TaskId','2','-Archive',archive)
  assert.equal(devClaim.data.task.ux.links.find(l=>l.id==='bind').receiverOwner,3)
  assert.ok(!fs.existsSync(path.join(root,'.rdd/visual-base/screens')))
  assert.ok(!fs.existsSync(path.join(root,'.rdd/visual-workspaces/intake/screens')))
  console.log('PASS browser interactions, DOM checks without images, signoff, integrity, DEV packet')
  // A new generation must not reuse the old receipt.
  assert.ok(cli('rdd-flow','-Command','reopen','-TaskId','2','-To','UX','-Archive',archive).success)
  assert.equal(route('2').error.code,'HANDOFF_GATE_REJECTED')
  for(const ws of ['left','right','stale']){
    const other=path.join(root,'.rdd/changes/archive',ws)
    fs.mkdirSync(path.join(other,'design'),{recursive:true})
    json(path.join(other,'task.json'),{version:1,archive:ws,tasks:[{...tasks[0],requirement:null}]})
    const view=ws==='right'?'settings':'directory'
    const p={workspace:ws,entry:view+'/default',modules:[{...plan.modules[0],id:view+'/default'}],links:[],tests:[{...plan.tests[0],module:view+'/default',id:ws==='right'?'settings':'catalog'}]}
    p.modules[0].replica={...p.modules[0].replica,source:ws==='right'?'new':'shared'}
    if(ws==='right'){
      json(path.join(other,'design/ux-plan.json'),p)
      fail('BASE_REQUIRED',ws,'init','-Archive',other,'-AutoMode')
      Object.assign(p.modules[0].replica,{from:'directory/default',reuse:['directory/default']})
    }
    json(path.join(other,'design/ux-plan.json'),p)
    ok(ws,'init','-Archive',other,'-AutoMode')
    const file=ok(ws,'open','-Page',view,'-TaskId','1','-Branch',ws).proposal
    assert.equal(read(file),dir)
    selectVisual(ws,1,ws,ws==='right'?'<html><body><h1 id="start">Settings</h1></body></html>':dir.replace('动作目录',ws))
    ok(ws,'submit','-Branch',ws)
    if(ws!=='stale')ok(ws,'prepare')
  }
  assert.equal(ok('left','commit').receipt.approval.mode,'auto')
  fail('MERGE_PROJECT_CONFLICT','stale','prepare')
  const conflict=ok('stale','rebase').conflicts[0]
  assert.equal(conflict.task,1)
  assert.match(read(path.join(conflict.folder,'latest.html')),/left/)
  fail('MERGE_SCOPE_INCOMPLETE','stale','prepare')
  fail('MERGE_CANDIDATE_STALE','right','commit')
  ok('right','prepare');ok('right','commit')
  const p3=JSON.parse(read(path.join(root,'.rdd/visual-base/revisions/P3/release.json')))
  assert.match(p3.pages['directory/default'],/left/)
  assert.match(p3.pages['settings/default'],/Settings/)
  console.log('PASS automatic mode, stale release, protected project history, rebase and reopening')
  const html=(a,b)=>'<html><body><!-- ux:a -->'+a+'<!-- /ux --><!-- ux:b -->'+b+'<!-- /ux --></body></html>'
  assert.equal(mergePage(html('a','b'),html('a','B'),html('A','b'),'PROJECT','x'),html('A','B'))
  assert.throws(()=>mergePage('a','b','c','PROJECT','x'),{code:'UX_MERGE_PROJECT_CONFLICT'})
  assert.throws(()=>integrate(plan,null,{links:[{...plan.links[0],to:'x'}]},{}),{code:'UX_MERGE_PROJECT_CONFLICT'})
  await assert.rejects(render(compose({'x/default':html('<div style="width:800px">wide</div>','x')},[{view:'x/default'}])),{code:'UX_MERGE_RENDER_FAILED'})
  await assert.rejects(render(compose({'x/default':html('<button id="go">Go</button>','x')},[{view:'x/default'}]),[{id:'dead',steps:[{click:'#go'}],expect:'#missing'}]),{code:'UX_INTERACTION'})
  console.log('PASS three-way merge, project conflict, viewport overflow, dead button')
}finally{
  if(path.dirname(root)===os.tmpdir() && path.basename(root).startsWith('ux-delivery-'))fs.rmSync(root,{recursive:true,force:true})
}
