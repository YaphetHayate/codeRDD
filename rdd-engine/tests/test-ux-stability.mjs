import assert from 'node:assert/strict'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {spawnSync} from 'node:child_process'
import {fileURLToPath} from 'node:url'
import {compose,hash} from '../scripts/lib/ux-html.mjs'
import {cleanupProfile,layoutDifference,render} from '../scripts/lib/ux-browser.mjs'

let attempts=0
const locked=()=>{throw Object.assign(Error('locked'),{code:'EPERM'})}
assert.equal(await cleanupProfile('mock',()=>{if(++attempts===1)locked()}),undefined)
assert.equal(attempts,2)
assert.deepEqual(await cleanupProfile('mock',locked),{code:'EPERM',dir:'mock'})
assert.deepEqual(layoutDifference([['DIV','a',['private']]],[['DIV','a',['new']]]),
  {index:0,tag:'DIV',id:'a',field:'text'})

const view='home/default'
const html=`<html><body><main>Ready</main><div style="height:1150px"></div>
  <button id="save">Save</button><div id="morph" hidden>Closing</div>
  <script>
    let clicks=0
    const button=document.querySelector('button'), layer=document.querySelector('#morph')
    button.addEventListener('click',event=>{
      if(++clicks!==1||!event.isTrusted)throw Error('duplicate or synthetic click')
      button.textContent='Saved'
      layer.hidden=false
      layer.animate([{opacity:1},{opacity:0}],220).onfinish=()=>{
        layer.hidden=true
        button.textContent='Done'
      }
    })
  </script></body></html>`
const test={id:'close',module:view,start:view,scenario:'Save',steps:[{click:'#save'}],expect:'#save'}
const app=compose({[view]:html},[],{entry:view})
const run=()=>render(app,[test],(key,rows,route)=>{
  assert.equal(route,view)
  if(!key.startsWith('test/'))return
  assert.ok(!rows.some(row=>row[1]==='morph'))
  assert.deepEqual(rows.find(row=>row[1]==='save')[2],['Done'])
})
assert.deepEqual(await run(),await run())
console.log('PASS cleanup retry, redacted differences, trusted scroll click, completed exit animation')

// An old scenario starts on a different page. Keep its route and assertions
// untouched when the receiving page is intentionally redesigned.
const root=fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(),'ux-stability-')))
const archive=path.join(root,'.rdd/changes/archive/demo')
const engine=fileURLToPath(new URL('../scripts/lib/ux-merge.mjs',import.meta.url))
const write=(file,obj)=>fs.writeFileSync(file,JSON.stringify(obj))
const start='settings/default'
const graph={entry:start,links:[{id:'back',kind:'route',from:start,to:view}],tests:[
  {id:'return',module:start,start,scenario:'Return',steps:[{click:'button',link:'back'}],expect:'main'}]}
const pages={[start]:'<html><body><button data-ux-emit="back">Return</button></body></html>',
  [view]:'<html><body><main>Home</main></body></html>'}
const old=compose(pages,[],graph)
const plan={entry:view,links:[],modules:[{id:view,task:1,dependsOn:[],scope:'Home',excludes:'Settings',acceptance:'Home'}],
  tests:[{id:'ready',module:view,scenario:'Home',steps:[{visible:'main'}],expect:'main'}]}
const workspaceFile=()=>path.join(root,'.rdd/visual-workspaces',plan.workspace,'workspace.json')
function invoke(action,extra={},failure){
  const input=JSON.stringify({root,archive,workspace:plan.workspace,action,task:1,branch:'change',auto:false,run:'',...extra})
  const result=spawnSync(process.execPath,[engine],{input,cwd:root,encoding:'utf8',timeout:60000})
  assert.ok(result.stdout,result.error?.message||result.stderr)
  const answer=JSON.parse(result.stdout)
  assert.equal(answer.error?.code,failure,result.stdout)
  return failure?answer.error:answer.data
}
try{
  const base=path.join(root,'.rdd/visual-base'),dir=path.join(base,'revisions/P1')
  fs.mkdirSync(dir,{recursive:true})
  fs.mkdirSync(path.join(archive,'design'),{recursive:true})
  const release={revision:'P1',receipt:{content_sha256:hash(old.final)},index:{targets:[]},graph,pages,
    state:{candidate:{evidence:await render(old,graph.tests)}}}
  release.seal=hash(release)
  fs.writeFileSync(path.join(dir,'final.html'),old.final)
  write(path.join(dir,'release.json'),release)
  write(path.join(base,'current.json'),{revision:'P1',seal:release.seal})
  write(path.join(archive,'task.json'),{tasks:[{id:1,title:'Home',currentOwners:['UX']}]})
  function save(workspace){plan.workspace=workspace;write(path.join(archive,'design/ux-plan.json'),plan)}
  function submit(){
    invoke('init')
    const {proposal}=invoke('open',{page:'home'})
    fs.writeFileSync(proposal,pages[view].replace('<main>','<main style="color:red">'))
    invoke('submit',{verdict:'test'})
  }
  save('protected');submit()
  const conflict=invoke('check',{},'UX_VISUAL_CONFLICT')
  assert.equal(conflict.details.length,2)
  assert.equal(conflict.details[0].difference.field,'color')
  assert.equal(conflict.details[0].previousRoute,view)
  plan.reviewScenarios=[{id:'unknown',view}];save('review')
  invoke('init',{},'UX_SCENARIO')
  // Merely requesting review on another planned page must not waive a conflict.
  plan.modules.push({...plan.modules[0],id:start})
  plan.links=[{...graph.links[0],id:'out',from:view,to:start,payload:'go',state:'page',result:'ready',stateOwner:1,integrationOwner:1}]
  plan.tests.push({id:'other',module:start,scenario:'Open',steps:[{click:'button',link:'out'}],expect:'button'})
  plan.reviewScenarios=[{id:'return',view:start}];save('wrong-page')
  invoke('init')
  fs.writeFileSync(invoke('open',{page:'home'}).proposal,
    pages[view].replace('<main>','<button data-ux-emit="out">Next</button><main>'))
  invoke('submit',{verdict:'test'})
  invoke('open',{page:'settings',branch:'other'})
  invoke('submit',{branch:'other',verdict:'test'})
  invoke('prepare',{},'UX_VISUAL_CONFLICT')
  plan.modules.pop();plan.links=[];plan.tests.pop()
  plan.reviewScenarios=[{id:'return',view}];save('review')
  invoke('init',{auto:true},'UX_MERGE_SIGNOFF_REQUIRED')
  submit()
  const {candidate}=invoke('prepare')
  assert.equal(candidate.reviews.length,2)
  invoke('commit',{},'UX_MERGE_SIGNOFF_REQUIRED')
  const initial=JSON.parse(fs.readFileSync(workspaceFile()))
  const sign={nonce:candidate.nonce,verdict:'approve'}
  write(workspaceFile(),{...initial,candidate:{...candidate,reviews:[]}})
  invoke('sign',sign,'UX_MERGE_CANDIDATE_STALE')
  write(workspaceFile(),initial)
  invoke('sign',sign)
  assert.equal(invoke('commit').receipt.base_after,'P2')
  const published=JSON.parse(fs.readFileSync(path.join(base,'revisions/P2/release.json')))
  assert.deepEqual(published.graph.tests[0],graph.tests[0])
  console.log('PASS protected cross-page scenario, diagnostics, manual approval, tamper rejection and commit')
}finally{
  if(path.dirname(root)===fs.realpathSync(os.tmpdir())&&path.basename(root).startsWith('ux-stability-'))fs.rmSync(root,{recursive:true,force:true})
}
