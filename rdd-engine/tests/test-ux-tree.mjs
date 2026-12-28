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

const graph=JSON.parse(read(fileURLToPath(new URL('../../rdd-ux/references/ux-plan.example.json',import.meta.url))))
const json=(p,v)=>write(p,JSON.stringify(v))
try{
  fs.mkdirSync(path.join(archive,'design'),{recursive:true})
  fs.mkdirSync(path.join(archive,'requirements'))
  json(path.join(archive,'design/ux-plan.json'),graph)
  const ids=[1,2,3]
  const tasks=ids.map(id=>({id,title:'UX '+id,requirement:'requirements/r'+id+'.md',currentOwners:['UX'],phase:'DESIGN',lifecycle:'active',designDocs:[],currentWorker:[]}))
  for(const t of tasks)write(path.join(archive,t.requirement),'# UX '+t.id+'\n\n- **描述**：验收\n- **验收标准**：见 overview.md\n')
  write(path.join(archive,'requirements/overview.md'),'# Test\n\n## 整体验收判据\n\n无整体判据（理由：测试归档）\n')
  json(taskFile,{version:1,archive:'demo',tasks})
  const plan=path.join(root,'plan.json')
  json(plan,{planned_at:new Date().toISOString(),planner:'test',stages:[{id:'S1',goal:'UX',milestone:'delivery',task_ids:ids,batches:[ids],acceptance_point:{criteria_items:['smoke'],slice:'test'}}],risks:[]})
  const call=(action,...args)=>cli('delivery-bridge','-Command',action,...args)
  const run=['-RunId','deliver-demo']
  const conventions=path.join(root,'conventions.md')
  write(conventions,'# Architecture conventions\n\nOne module per task.\n')
  const start=call('promulgate','-TaskJson',taskFile,'-PlanFile',plan,'-NoPush','-ConventionsFile',conventions)
  assert.ok(start.success,JSON.stringify(start).slice(-650))
  const tree=JSON.parse(read(path.join(root,'.rdd/goal-trees/deliver-demo/bridge.json')))
  const ux=id=>[...run,'-NodeId',tree.tasks[id].stages.UX]
  const claim=id=>call('claim',...ux(id),'-Role','UX')
  assert.equal(claim(3).error?.code,'UX_DEPENDENCY')
  env.DSH_SESSION_ID='ux-test-session'
  const active=claim(2)
  assert.ok(active.success,JSON.stringify(active))
  assert.equal(active.data.ux.modules[0].id,'wizard/default')
  const worker=['-Workspace','intake',...ux(2),'-ClaimId',active.data.claim_id]
  const init=call('ux-merge','-Action','init',...worker)
  assert.ok(init.success,JSON.stringify(init))
  assert.equal(call('ux-merge','-Action','open',...worker,'-TaskId','1','-Branch','a','-Page','directory').error.code,'CLAIM_REQUIRED')
  const opened=call('ux-merge','-Action','open',...worker,'-Branch','w','-Page','wizard')
  assert.ok(opened.success,JSON.stringify(opened))
  assert.equal(opened.data.boundary.task,2)
  console.log('PASS TREE dependency gate, UX claim and isolation')
}finally{
  if(path.dirname(root)===os.tmpdir() && path.basename(root).startsWith('ux-delivery-'))fs.rmSync(root,{recursive:true,force:true})
}
