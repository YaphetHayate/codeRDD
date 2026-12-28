// Exercise a published v2 baseline in isolation. An optional path supplies
// a read-only copy of P2 in place of the synthetic 24-entry fixture.
import assert from 'node:assert/strict'
import {spawnSync} from 'node:child_process'
import fs from 'node:fs'
import os from 'node:os'
import path from 'node:path'
import {fileURLToPath} from 'node:url'
import {hash} from '../scripts/lib/ux-html.mjs'

const engine=fileURLToPath(new URL('../scripts/lib/ux-merge.mjs',import.meta.url))
const root=fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(),'ux-legacy-')))
const base=path.join(root,'.rdd/visual-base')
const archive=path.join(root,'.rdd/changes/archive/upgrade')
const workspace='upgrade'
const json=(p,value)=>fs.writeFileSync(p,JSON.stringify(value))
const read=p=>JSON.parse(fs.readFileSync(p,'utf8').replace(/^\uFEFF/,''))
function invoke(action,props={}){
  const input=JSON.stringify({root,archive,workspace,action,auto:false,run:'',...props})
  const result=spawnSync(process.execPath,[engine],{input,encoding:'utf8',cwd:root,timeout:60000})
  assert.equal(result.status,0,result.error?.message||result.stderr||result.stdout)
  return JSON.parse(result.stdout).data
}
try{
  const dir=path.join(base,'revisions/P2')
  fs.mkdirSync(dir,{recursive:true})
  fs.mkdirSync(path.join(archive,'design'),{recursive:true})
  if(process.argv[2]){
    for(const file of ['final.html','release.json'])fs.copyFileSync(path.join(process.argv[2],file),path.join(dir,file))
  }else{
    const html='<html><body>Old page</body></html>'
    const release={revision:'P2',receipt:{schema:'ux-base-merge-receipt/v2',content_sha256:hash(html)},
      pages:{'old/default':html},state:{candidate:{evidence:Array.from({length:24},(_,i)=>({id:i}))}}}
    release.seal=hash(release)
    json(path.join(dir,'release.json'),release)
    fs.writeFileSync(path.join(dir,'final.html'),html)
  }
  const prior=read(path.join(dir,'release.json'))
  assert.ok(Array.isArray(prior.state.candidate.evidence))
  assert.equal(prior.state.candidate.evidence.length,24)
  json(path.join(base,'current.json'),{revision:'P2',seal:prior.seal})
  const entry='upgrade/default'
  json(path.join(archive,'task.json'),{tasks:[{id:1,title:'Upgrade',currentOwners:['UX']}]})
  json(path.join(archive,'design/ux-plan.json'),{workspace,entry,links:[],
    modules:[{id:entry,task:1,dependsOn:[],scope:'New module',excludes:'Old pages',acceptance:'Ready'}],
    tests:[{id:'ready',module:entry,scenario:'Ready',steps:[{visible:'main'}],expect:'main'}]})
  assert.equal(invoke('init').base,'P2')
  const branch='new-page'
  const {proposal}=invoke('open',{branch,task:1,page:'upgrade'})
  fs.writeFileSync(proposal,'<html><body><main>Ready</main></body></html>')
  invoke('submit',{branch,verdict:'test'})
  // In-flight workspaces may also have unversioned maps from the last engine.
  const file=path.join(root,'.rdd/visual-workspaces',workspace,'workspace.json')
  const w=read(file)
  w.branches[0].evidence={'page/upgrade/default@1440':hash('legacy'),other:'dom-v1:unknown'}
  json(file,w)
  const {candidate}=invoke('prepare')
  assert.equal(Object.keys(candidate.evidence).length,(Object.keys(prior.pages).length+2)*2)
  invoke('sign',{nonce:candidate.nonce,verdict:'approve'})
  assert.equal(invoke('commit').receipt.base_after,'P3')
  const next=read(path.join(base,'revisions/P3/release.json'))
  assert.equal(next.parent,prior.seal)
  for(const [id,page] of Object.entries(prior.pages))assert.equal(next.pages[id],page)
  assert.deepEqual(read(path.join(dir,'release.json')),prior)
  assert.ok(!fs.existsSync(path.join(base,'screens')))
  console.log('PASS P2 v2 → P3, 24 legacy entries,',Object.keys(prior.pages).length,'preserved pages')
}finally{
  if(path.dirname(root)===fs.realpathSync(os.tmpdir())&&path.basename(root).startsWith('ux-legacy-'))fs.rmSync(root,{recursive:true,force:true})
}
