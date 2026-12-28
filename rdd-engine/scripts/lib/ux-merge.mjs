// Mutations run under the project mutex. Readers reject a pending publication.
import fs from 'node:fs'
import path from 'node:path'
import {randomUUID} from 'node:crypto'
import {guard,hash,key,mergePage,compose,checkRegions} from './ux-html.mjs'
import {buildReplica} from './ux-replica.mjs'
import {render,layoutDifference,browserWarnings} from './ux-browser.mjs'
import {validatePlan,schedule,boundaries,handoffText,integrate} from './ux-plan.mjs'
const input=JSON.parse(fs.readFileSync(0,'utf8').replace(/^\uFEFF/,''))
const root=fs.realpathSync(input.root)
const now=()=>new Date().toISOString()
function safe(...segments){
  const file=path.resolve(root,...segments)
  const rel=path.relative(root,file)
  guard(rel && !rel.startsWith('..') && !path.isAbsolute(rel),'PATH','Path outside project')
  let p=root
  for(const s of rel.split(path.sep)){
    p=path.join(p,s)
    guard(!fs.lstatSync(p,{throwIfNoEntry:false})?.isSymbolicLink(),'PATH','Linked path '+p)
  }
  return file
}
const exists=fs.existsSync
const read=p=>fs.readFileSync(p,'utf8').replace(/^\uFEFF/,'')
const get=p=>JSON.parse(read(p))
function put(file,value){
  fs.mkdirSync(path.dirname(file),{recursive:true})
  const temp=file+'.'+randomUUID()+'.tmp'
  try{
    fs.writeFileSync(temp,typeof value==='string'?value:JSON.stringify(value,null,2),{flag:'wx'})
    fs.renameSync(temp,file)
  }finally{ if(exists(temp)) fs.unlinkSync(temp) }
}
const base='.rdd/visual-base'
const current=safe(base,'current.json')
const journal=safe(base,'publishing.json')
const finalFile='design/mockups/final.html'
const planFile='design/ux-plan.json'
const devFile='design/dev-handoff.md'
const indexFile='design/mockups/final-index.json'
const receiptFile='design/base_merge_receipt.json'
const revisionDir=id=>{
  guard(/^P[1-9]\d*$/.test(id),'BASE_INVALID','Invalid revision')
  return safe(base,'revisions',id)
}
function loadRevision(id){
  if(id==='P0')return {pages:{},revision:id}
  const dir=revisionDir(id)
  const record=get(safe(dir,'release.json'))
  const {seal,...data}=record
  guard(seal===hash(data) && record.revision===id && hash(read(safe(dir,'final.html')))===record.receipt.content_sha256,'BASE_INVALID','Published snapshot changed')
  return record
}
function head(){
  if(!exists(current)){
    guard(!exists(safe(base,'revisions')) || !fs.readdirSync(safe(base,'revisions')).some(s=>/^P\d+$/.test(s)),'BASE_INVALID','Missing project pointer')
    return loadRevision('P0')
  }
  const pointer=get(current), record=loadRevision(pointer.revision)
  guard(record.seal && pointer.seal===record.seal,'BASE_INVALID','Invalid project pointer')
  return record
}
function unique(archive){
  function scan(dir){
    if(!exists(dir))return
    for(const el of fs.readdirSync(dir,{withFileTypes:true})){
      const p=safe(dir,el.name)
      if(el.isDirectory())scan(p)
      else if(/(^|[-_.])final([-_.].*)?\.html?$|^final-index.*\.json$/i.test(el.name)){
        guard([safe(archive,finalFile),safe(archive,indexFile)].includes(p),'FINAL_ENTRY_INVALID','Duplicate delivery entry: '+p)
      }
    }
  }
  scan(safe(archive,'design'))
}
function archiveRelease(archive){
  unique(archive)
  const file=safe(archive,receiptFile)
  if(!exists(file)){
    guard(!exists(safe(archive,finalFile)) && !exists(safe(archive,indexFile)),'FINAL_ENTRY_INVALID','Unmanaged final or index. Preserve legacy archive and start a new delivery.')
    return null
  }
  const r=get(file), record=loadRevision(r.base_after)
  guard(r.handoff_eligible===true && r.archive===archive && hash(record.receipt)===hash(r) && hash(get(safe(archive,indexFile)))===hash(record.index) && hash(read(safe(archive,finalFile)))===r.content_sha256,'FINAL_ENTRY_INVALID','Release, index or archive content mismatch')
  if(record.graph)guard(hash(read(safe(archive,devFile)))===r.handoff_sha256,'BOUNDARY','DEV handoff changed')
  let cursor=head()
  while(cursor.revision!==r.base_after && cursor.revision!=='P0'){
    guard(Number(cursor.receipt.base_before.slice(1))<Number(cursor.revision.slice(1)),'BASE_INVALID','Invalid history')
    const parent=loadRevision(cursor.receipt.base_before)
    guard(parent.seal===cursor.parent,'BASE_INVALID','Broken revision chain')
    cursor=parent
  }
  guard(cursor.seal===record.seal,'FINAL_NOT_MERGED','Revision not in project history')
  return record
}
function taskBinding(archive,id){
  const t=get(safe(archive,'task.json')).tasks.find(t=>Number(t.id)===id)
  guard(t && Number.isSafeInteger(id) && id>0,'TASK','Missing task '+id)
  function evidence(rel){
    const file=safe(archive,rel)
    guard(path.relative(archive,file).split(path.sep)[0]!=='..','PATH','Outside archive')
    return [rel,exists(file)?hash(read(file)):null]
  }
  const docs=(t.designDocs||[]).filter(d=>/-ux\.md$/i.test(d.path)).map(d=>evidence(d.path))
  const version=hash([id,t.title,t.requirement?evidence(t.requirement):null,docs,t.ux_generation||0])
  return {version,docs}
}
function verify(archive,id){
  guard(exists(safe(archive,receiptFile)),'FINAL_NOT_MERGED','Project merge receipt is required')
  const record=archiveRelease(archive)
  const target=record.index.targets.find(t=>t.task===id&&t.version===taskBinding(archive,id).version)
  guard(record.graph && record.index.boundaries.some(r=>r.task===id),'BOUNDARY','Publish the task through a module plan')
  const overview=safe(archive,'requirements/overview.md')
  if(record.state.plan.modules.some(m=>m.task===id) && (input.action==='verify'||get(safe(archive,planFile)).workspace===record.state.id)){
    guard(hash(get(safe(archive,planFile)))===hash(record.state.plan)&&record.receipt.overview===(exists(overview)?hash(read(overview)):null),'BOUNDARY','Plan or overview changed after approval')
  }
  guard(target && target.version===taskBinding(archive,id).version,'FINAL_NOT_MERGED','Task is missing or changed since approval: '+id)
  guard(record.receipt.approval.digest===record.receipt.candidate && ['user','auto'].includes(record.receipt.approval.mode),'MERGE_SIGNOFF_REQUIRED','Invalid approval')
  guard(!exists(journal)&&get(safe(archive,receiptFile)).candidate===record.receipt.candidate,'PUBLISH_PENDING','Retry after publication')
  return record.receipt
}
function workspace(id){return safe('.rdd/visual-workspaces',key(id))}
// The journal carries a full immutable candidate. A reader never accepts a
// partially materialized release. Recovery repeats the exact signed transaction.
function complete(release){
  const {seal,...data}=release
  guard(hash(data)===seal,'BASE_INVALID','Corrupt publication journal')
  const {receipt,index,pages,revision,state}=release
  const {archive}=receipt
  const dir=revisionDir(revision)
  const {final}=compose(pages,index.targets,release.graph)
  const handoff=handoffText(index.boundaries,revision)
  guard(hash(handoff)===receipt.handoff_sha256,'BOUNDARY','Unexpected DEV handoff')
  guard(hash(final)===receipt.content_sha256,'BASE_INVALID','Candidate differs from approved bytes')
  const pointer=exists(current)?get(current):{revision:'P0'}
  guard(pointer.revision===receipt.base_before && pointer.seal===release.parent || pointer.revision===revision && pointer.seal===seal,'MERGE_BASE_STALE','Project pointer changed')
  if(exists(safe(dir,'release.json')))guard(get(safe(dir,'release.json')).seal===seal,'BASE_INVALID','Revision already allocated')
  put(safe(dir,'final.html'),final)
  put(safe(dir,'release.json'),release)
  put(safe(archive,finalFile),final)
  put(safe(archive,indexFile),index)
  put(safe(archive,devFile),handoff)
  put(safe(archive,receiptFile),receipt)
  put(safe(workspace(state.id),'workspace.json'),state)
  put(safe(archive,'signoff','ux-'+revision+'.json'),receipt.approval)
  put(current,{revision,seal,final_file:base+'/revisions/'+revision+'/final.html',content_sha256:receipt.content_sha256})
  fs.unlinkSync(journal)
  return {receipt}
}
function livePlan(archive){
  guard(exists(safe(archive,planFile)),'PLAN_REQUIRED','Create design/ux-plan.json before opening a UX batch')
  const tasks=get(safe(archive,'task.json')).tasks
  return {tasks,plan:validatePlan(get(safe(archive,planFile)),tasks)}
}

function validateReviews(plan,project,auto){
  if(!plan.reviewScenarios)return
  guard(!auto,'MERGE_SIGNOFF_REQUIRED','Inherited visual changes require a manual workspace')
  for(const {id} of plan.reviewScenarios){
    guard(project.graph?.tests.some(t=>t.id===id)&&[1440,390].every(width=>
      project.state?.candidate?.evidence?.['test/'+id+'@'+width]?.startsWith('dom-v1:')),
      'SCENARIO','No published DOM baseline for '+id)
  }
}

// Replay only the affected baseline cases. A replay can explain a stored hash
// only if it reproduces it exactly. Never infer the terminal page from start.
async function explain(changes,app,tests,current){
  const wanted=new Set(changes.map(c=>c.name.split('@')[0]))
  const views=Object.fromEntries(Object.entries(app.views).filter(([view])=>wanted.has('page/'+view)))
  const before=new Map()
  let evidence
  try{
    evidence=await render({...app,views},tests.filter(t=>wanted.has('test/'+t.id)),
      (key,layout,route)=>before.set(key,{layout,route}))
  }catch(e){
    // A diagnostic failure must not hide the conflict or authorize a review.
    for(const c of changes)c.replay=e.code||'baseline-unavailable'
    return
  }
  for(const c of changes){
    if(evidence[c.name]!==c.before){c.replay='baseline-mismatch';continue}
    const old=before.get(c.name)
    c.previousRoute=old.route
    c.difference=layoutDifference(old.layout,current.get(c.name).layout)
  }
}

async function run(){
  const {action,task,branch,verdict,nonce}=input
  if(exists(journal)){
    const pending=get(journal)
    guard(action==='commit' && pending.state.id===input.workspace,'PUBLISH_PENDING','Retry commit for '+pending.state.id)
    guard(pending.state.mode.run===input.run && (!input.archive||safe(input.archive)===pending.receipt.archive),'RUN_MISMATCH','Wrong run or archive')
    return complete(pending)
  }
  if(action==='verify')return verify(safe(input.archive),task)
  if(action==='handoff'){
    const archive=safe(input.archive)
    const receipt=verify(archive,task)
    const release=loadRevision(receipt.base_after)
    return {...release.index.boundaries.find(r=>r.task===task),file:devFile,final:finalFile,revision:receipt.base_after}
  }
  const project=head()
  const id=key(input.workspace),dir=workspace(id),file=safe(dir,'workspace.json')
  const save=()=>put(file,w)
  let w=exists(file)?get(file):null
  if(action==='init' && !w){
    const archive=safe(input.archive)
    guard(exists(safe(archive,'task.json')),'ARCHIVE_REQUIRED','Use a project archive with task.json')
    archiveRelease(archive)
    const {plan}=livePlan(archive)
    validateReviews(plan,project,input.auto)
    guard(plan.workspace===id,'WORKSPACE_INVALID','Use the planned workspace '+plan.workspace)
    guard(!input.boundArchive||safe(input.boundArchive)===archive,'ARCHIVE_MISMATCH','Wrong session archive')
    for(const {id:view,replica:r} of plan.modules){
      if(!r)continue
      if(project.pages[view])checkRegions(project.pages[view],project.pages[view],r.editable)
      guard(r.source!=='new'||!project.pages[view],'REPLICA_EXISTS','Reuse confirmed module '+view)
      if(r.source==='new'&&!view.startsWith('shared/')&&Object.keys(project.pages).length){
        guard(r.from,'BASE_REQUIRED','Choose replica.from in reuse for '+view+' or replicate the actual page from code/runtime')
      }
      if(r.from){
        guard(project.pages[r.from]||plan.modules.find(m=>m.id===view).dependsOn.includes(r.from),'BASE_REQUIRED','Declare the unpublished source as a dependency: '+r.from)
        if(project.pages[r.from])checkRegions(project.pages[r.from],project.pages[r.from],r.editable)
      }
      guard(r.source!=='shared'||project.pages[view],'REPLICA_MISSING','No confirmed module '+view)
      for(const ref of r.reuse)guard(project.pages[ref]||plan.modules.some(m=>m.id===ref),'REPLICA_MISSING','Unknown context '+ref)
    }
    const mode={enabled:input.auto===true,by:input.actor,at:now(),run:input.run,scope:id,reason:input.reason||'explicit init'}
    w={id,archive,mode,plan,revision:0,base:project.revision,pages:project.pages,branches:[],generation:randomUUID()}
    put(safe(dir,'mode.json'),mode)
    save()
  }
  guard(w && w.id===id && hash(w.mode)===hash(get(safe(dir,'mode.json'))),'WORKSPACE_INVALID','Initialize workspace or check mode snapshot')
  const archive=safe(w.archive)
  guard(!input.archive || safe(input.archive)===archive,'ARCHIVE_MISMATCH','Workspace bound to another archive')
  guard(!input.boundArchive || safe(input.boundArchive)===archive,'ARCHIVE_MISMATCH','Wrong session archive')
  guard(w.mode.run===input.run && (!input.run||w.mode.enabled===input.auto),'RUN_MISMATCH','Wrong run')
  if(action==='init')guard(w.mode.enabled===input.auto,'MODE_MISMATCH','Cannot change mode on re-init')
  const review=safe(dir,'review.html')
  const scope=(view,row)=>{
    const replica=w.plan?.modules.find(m=>m.id===view)?.replica
    const reuse=replica?.reuse||[]
    const seeded=row?!!row.seed:w.branches.some(b=>b.view===view&&b.status==='draft'&&b.seed)
    return {view,replica,needs_replica:!seeded&&!w.pages[view]&&replica?.source!=='new',
      available:reuse.filter(k=>w.pages[k]),missing:reuse.filter(k=>!w.pages[k])}
  }
  const summary=()=>({workspace:id,replicas:w.plan?.modules.filter(m=>m.replica).map(m=>scope(m.id)),schedule:w.plan?schedule(w.plan,w.branches):null,archive,base:w.base,project:project.revision,revision:w.revision,mode:w.mode,views:Object.keys(w.pages),conflicts:w.conflicts||[],branches:w.branches.map(({id,task,view,status})=>({id,task,view,status})),candidate:w.candidate,receipt:w.receipt})
  if(['init','status'].includes(action))return summary()
  if(action==='commit' && w.receipt){
    guard(archiveRelease(archive)?.seal===loadRevision(w.receipt.base_after).seal,'MERGE_BASE_STALE','Archive moved on')
    return {receipt:w.receipt,duplicate:true}
  }
  guard(!w.receipt,'WORKSPACE_CLOSED','Use a new workspace for the next delivery')
  const previous=archiveRelease(archive)
  const {plan,tasks}=livePlan(archive)
  guard(w.plan&&hash(plan)===hash(w.plan),'PLAN_CHANGED','Use a fresh workspace for a revised plan')
  const origin=loadRevision(w.base)
  const map=boundaries(plan,tasks,path.basename(archive))
  const owner=view=>plan.modules.find(m=>m.id===view)
  const pendingFor=view=>schedule(plan,w.branches).find(m=>m.id===view)?.waiting||[]
  const preview=(pages,focus)=>{
    const graph=integrate(plan,origin.graph,origin.graph,pages,true)
    if(focus){
      const hosts=new Set([focus])
      for(let i=0;i<graph.links.length;i++){
        for(const l of graph.links)if(l.kind==='mount'&&hosts.has(l.to)&&pages[l.from]?.includes('<!-- shared:'+l.to.split('/')[1]+' -->'))hosts.add(l.from)
      }
      graph.entry=[...hosts].find(k=>pages[k]&&!k.startsWith('shared/'))
      guard(graph.entry,'DEPENDENCY','Missing host page for '+focus)
    }
    if(!pages[graph.entry])graph.entry=Object.keys(pages).find(id=>!id.startsWith('shared/'))
    guard(graph.entry,'DEPENDENCY','Submit the host page before its contents')
    return compose(pages,[],graph,true)
  }
  const change=()=>{w.revision++;delete w.candidate;delete w.approval;save()}
  const b=w.branches.find(v=>v.id===branch)
  const proposal=name=>safe(archive,'design/mockups/branches',id,key(name),'proposal.html')
  function sourceOf(name){
    const source=safe(path.dirname(proposal(name)),'source.json')
    return exists(source)?get(source):null
  }
  if(action==='rebase'){
    guard(!w.branches.some(b=>b.status==='draft'),'MERGE_SCOPE_INCOMPLETE','Finish or withdraw draft changes before rebasing')
    if(project.revision===w.base)return summary()
    const pages={...project.pages}, conflicts=[]
    for(const row of w.branches.filter(b=>b.status==='merged')){
      const v=row.view, before=origin.pages[v]||'',latest=project.pages[v]||''
      guard(hash(w.pages[v])===row.mergedSha,'MERGE_CANDIDATE_STALE','Changed module '+v)
      try{
        pages[v]=mergePage(before,latest,w.pages[v],'PROJECT',v)
        row.mergedSha=hash(pages[v])
      }
      catch(e){
        if(e.code!=='UX_MERGE_PROJECT_CONFLICT')throw e
        const folder=safe(dir,'conflicts',project.revision,row.id)
        put(safe(folder,'before.html'),before)
        put(safe(folder,'incoming.html'),w.pages[v])
        put(safe(folder,'latest.html'),latest)
        row.status='conflict'
        conflicts.push({task:row.task,view:v,folder,area:e.details.area})
      }
    }
    integrate(structuredClone(plan),origin.graph,project.graph,pages,true)
    w.base=project.revision
    w.pages=pages
    w.conflicts=conflicts
    change()
    return {...summary(),conflicts}
  }
  const seedFile=()=>safe(path.dirname(proposal(branch)),'replica.html')
  const reportFile=()=>safe(path.dirname(proposal(branch)),'replica-report.json')
  const baseFile=()=>safe(path.dirname(proposal(branch)),'base.json')
  const contextFile=()=>safe(path.dirname(proposal(branch)),'context.html')
  // Store one private, content-addressed copy per distinct workspace snapshot.
  // Parallel UX drafts never pick up another task's changes mid-comparison.
  function snapshot(row,html){
    const r=owner(row.view).replica
    const pages={...w.pages}
    if(html)pages[row.view]=html
    const sha=hash(pages)
    const file=safe(dir,'snapshots',sha+'.json')
    if(!exists(file))put(file,pages)
    const source=row.baseHtml?(w.branches.some(v=>v.view===row.view&&v.status==='merged')?'workspace':'project'):
      row.seed?.source||r?.source||'legacy'
    const base={schema:'ux-base-snapshot/v1',workspace:id,task:row.task,branch,view:row.view,
      revision:w.base,start:row.start,source,from:row.seed?.from,sha:hash(html),pages:sha}
    if(Object.keys(pages).some(k=>!k.startsWith('shared/'))){
      const focus=html&&!row.view.startsWith('shared/')?row.view:undefined
      put(contextFile(),preview(pages,focus).final)
    }
    put(baseFile(),base)
    row.snapshot=hash(base)
    delete row.adopted
    delete row.shell
  }
  function frozen(row){
    const base=get(baseFile())
    guard(hash(base)===row.snapshot,'REPLICA_CHANGED','Branch base metadata changed')
    const pages=get(safe(dir,'snapshots',base.pages+'.json'))
    guard(hash(pages)===base.pages,'REPLICA_CHANGED','Branch snapshot changed')
    return pages
  }
  function initial(row){
    const r=owner(row.view).replica
    if(!row.baseHtml&&r?.from){
      const html=w.pages[r.from]
      guard(html,'BASE_REQUIRED','Missing parent page '+r.from)
      checkRegions(html,html,r.editable)
      row.seed={source:'copy',from:r.from,sha:hash(html),comparison:null,pendingStates:r.states,pendingInteractions:r.interactions}
      put(seedFile(),html)
      put(reportFile(),row.seed)
    }
    const html=row.seed?read(seedFile()):row.baseHtml
    guard(!row.seed||hash(html)===row.seed.sha,'REPLICA_CHANGED','Initial replica was modified')
    snapshot(row,html)
    put(proposal(branch),html)
  }
  function validateEdit(row,html){
    const r=owner(row.view).replica
    if(r){
      guard(row.baseHtml||row.seed||r.source==='new'&&!r.from&&(w.base==='P0'||row.view.startsWith('shared/')),
        'REPLICA_REQUIRED','Use the project copy or run replica before editing')
      const baseline=row.seed?read(seedFile()):row.baseHtml
      guard(!row.seed||hash(baseline)===row.seed.sha,'REPLICA_CHANGED','Initial replica was modified')
      checkRegions(baseline,html,r.editable)
    }
    guard(!/\sdata-ux-(?:annotation|review|debug|note|state-panel)(?=[\s=>/])/i.test(html),
      'REVIEW_MARKUP','Keep review notes outside the page. Use the supplement or manifest.')
  }
  const describe=row=>{
    const context=safe(path.dirname(proposal(branch)),'context.html')
    return {...scope(row.view,row),proposal:proposal(branch),context:exists(context)?context:null,status:row.status,
      base:exists(baseFile())?get(baseFile()):null,
      ...(row.seed?{report:reportFile(),seed:seedFile()}:{}),boundary:map.find(m=>m.task===row.task)}
  }
  if(action==='replica'){
    guard(b&&task===b.task&&b.status==='draft','BRANCH','Use your active draft and TaskId')
    const r=owner(b.view).replica
    guard(!b.baseHtml&&!w.pages[b.view]&&['runtime','code'].includes(r?.source),'REPLICA_SOURCE','Only seed missing runtime or code modules')
    if(b.seed)return describe(b)
    const p=proposal(branch)
    guard(!read(p).trim(),'REPLICA_EDITED','Keep the edited proposal. Open a fresh branch to replicate.')
    if(r.source==='code')guard(exists(seedFile()),'REPLICA_SOURCE','Create the initial code replica at '+seedFile())
    const result=r.source==='runtime'?await buildReplica(b.view,r):{html:read(seedFile()),comparison:null}
    guard(result.html.trim(),'REPLICA_SOURCE','Empty replica')
    checkRegions(result.html,result.html,r.editable)
    if(!b.view.startsWith('shared/'))compose({...w.pages,[b.view]:result.html},[],{entry:b.view},true)
    guard(!read(p).trim(),'REPLICA_EDITED','Proposal changed while building')
    b.seed={sha:hash(result.html),source:r.source,route:r.route,comparison:result.comparison,
      pendingStates:r.states,pendingInteractions:r.interactions}
    if(r.source==='runtime')put(seedFile(),result.html)
    put(reportFile(),b.seed)
    snapshot(b,result.html)
    guard(!read(p).trim(),'REPLICA_EDITED','Proposal changed before initialization')
    put(p,result.html)
    change()
    return describe(b)
  }
  if(action==='open'){
    key(branch)
    taskBinding(archive,task)
    const view=key(input.page)+'/'+key(input.state||'default')
    guard(owner(view)?.task===task,'OWNERSHIP','Out of scope '+view,{owner:owner(view)?.task})
    guard(!pendingFor(view).length,'DEPENDENCY','Await upstream design',pendingFor(view))
    const p=proposal(branch)
    if(b){
      guard(b.view===view && b.task===task,'BRANCH_EXISTS','Use a unique branch ID')
      return describe(b)
    }
    guard(!exists(p),'BRANCH_EXISTS','Proposal already exists')
    const row={id:branch,task,view,usesDrafts:!!owner(view).replica,baseHtml:w.pages[view]||'',status:'draft',start:w.revision}
    initial(row)
    w.branches.push(row)
    change()
    return describe(row)
  }
  if(action==='draft'||action==='adopt'||input.draftId){
    guard(['draft','preview','adopt'].includes(action),'ACTION','DraftId only applies to draft, preview and adopt')
    guard(b&&b.status==='draft'&&b.task===task,'BRANCH','Use your active draft and TaskId')
    guard(b.snapshot,'BASE_REQUIRED','Refresh this legacy branch before creating drafts')
    const name=key(input.draftId)
    guard((!name.startsWith('prototype')||/^prototype(?:-[ab])?$/.test(name))&&!/(^|[-_])final($|[-_])|^index(?:-|$)|^(?:proposal|context|preview|replica)$/.test(name),'INVALID_ID','Reserved draft name')
    const pages=frozen(b)
    const p=proposal(branch)
    const current=read(p)
    validateEdit(b,current)
    guard(current.trim(),'BASE_REQUIRED','Establish the initial app shell or component in proposal.html first')
    const baseline=b.adopted?.source||b.seed?.sha||(b.baseHtml?hash(b.baseHtml):b.shell)
    guard(!baseline||baseline===hash(current),'DRAFT_STALE','Edit the draft source, not the branch parent')
    const folder=safe(path.dirname(p),'drafts')
    const source=safe(folder,name+'.html')
    const meta=safe(folder,name+'.json')
    const parent={snapshot:b.snapshot,proposal:hash(current)}
    if(action==='draft'&&!exists(meta)){
      guard(!exists(source),'BRANCH_EXISTS','Keep existing file and choose a new DraftId')
      put(source,current)
      put(meta,parent)
    }
    guard(exists(meta)&&exists(source)&&hash(get(meta))===hash(parent),'DRAFT_STALE','Start another draft from the current proposal')
    if(action==='draft'){
      if(!b.usesDrafts||!baseline){
        b.usesDrafts=true
        if(!baseline)b.shell=parent.proposal
        save()
      }
      return {source,base:get(baseFile()),context:exists(contextFile())?contextFile():null}
    }
    const html=read(source)
    guard(html.trim(),'BRANCH_CONFIRMATION','Empty draft')
    validateEdit(b,html)
    const prototype=/^prototype(?:-[ab])?$/.test(name)
    let output
    if(prototype){
      const slug=t=>path.posix.basename((t.requirement||'').replaceAll('\\','/'),'.md')
      const stem=slug(tasks.find(t=>Number(t.id)===task))
      const filename=stem+name.slice('prototype'.length)
      guard(stem&&!/^[. ]|[. ]$|[\\/:*?"<>|\x00-\x1f]|(?:^|[-_.])final(?:$|[-_.])/i.test(stem)&&
        !tasks.some(t=>Number(t.id)!==task&&slug(t)&&['','-a','-b'].some(s=>(slug(t)+s).toLowerCase()===filename.toLowerCase())),
        'OWNERSHIP','Use a unique requirement filename for the prototype')
      output=safe(archive,'design/prototypes',filename+'.html')
    }else{
      output=safe(archive,'design/mockups',...(tasks.length>1?['tasks',String(task)]:[]),name+'.html')
    }
    const app=preview({...pages,[b.view]:html},b.view)
    const record=safe(folder,name+'.preview.json')
    const proof={...parent,source:hash(html),preview:hash(app.final)}
    if(action==='preview'){
      guard(!exists(output)||exists(record)&&get(record).preview===hash(read(output)),
        'DRAFT_EXISTS','Preserve the existing preview. Choose another ID or archive the old preview first.')
      put(output,app.final)
      put(record,proof)
      return {preview:output,source,sha:proof.source}
    }
    guard(!name.startsWith('control-')&&!name.endsWith('-control'),'DRAFT_CONTROL','Comparison-only variant')
    guard(exists(record)&&exists(output)&&hash(get(record))===hash(proof)&&hash(read(output))===proof.preview,
      'DRAFT_STALE','Preview the current draft before adoption')
    put(safe(folder,name+'.previous.html'),current)
    put(p,html)
    b.adopted={id:name,...proof}
    change()
    return describe(b)
  }
  if(['submit','withdraw','refresh','preview'].includes(action)){
    guard(b && (!task||b.task===task) && b.status==='draft','BRANCH','Expected active draft')
    if(action==='withdraw'){
      guard(verdict?.trim(),'DECISION_REQUIRED','Record withdrawal reason')
      b.status='withdrawn'; b.reason=verdict
    }else if(action==='refresh'){
      const p=proposal(branch)
      put(safe(path.dirname(p),'previous-'+w.revision+'.html'),read(p))
      b.baseHtml=w.pages[b.view]||''
      if(b.baseHtml)delete b.seed
      b.start=w.revision
      initial(b)
    }else{
      guard(!pendingFor(b.view).length,'DEPENDENCY','Await upstream design',pendingFor(b.view))
      const html=read(proposal(branch))
      guard(html.trim() && (action==='preview'||w.mode.enabled || verdict?.trim()),'BRANCH_CONFIRMATION','Require HTML and local decision')
      validateEdit(b,html)
      if(b.snapshot)frozen(b)
      if(action==='submit'&&(b.usesDrafts||b.adopted)){
        guard(b.adopted,'DRAFT_STAGE','Preview and adopt a visual draft before submission')
        guard(!/^prototype(?:-[ab])?$/.test(b.adopted.id),'DRAFT_STAGE','Create and adopt the visual design after interaction confirmation')
        guard(b.adopted.source===hash(html),'DRAFT_STALE','Preview and adopt edits in another draft before submission')
      }
      const merged=mergePage(b.baseHtml,w.pages[b.view]||'',html,'REQUIREMENT',b.view)
      const pages={...w.pages,[b.view]:merged}
      const draft=safe(path.dirname(proposal(branch)),'preview.html')
      const app=preview(pages)
      put(draft,app.final)
      if(action==='preview')return {preview:draft,sha:hash(html)}
      const previousBranch=w.branches.find(t=>t.view===b.view&&t.status==='merged')
      if(previousBranch){
        guard(b.baseHtml===w.pages[b.view],'MERGE_REQUIREMENT_CONFLICT','Refresh on the confirmed module before editing')
        previousBranch.status='superseded'
      }
      const ready=new Set([...w.branches.filter(t=>t.status==='merged').map(t=>t.view),b.view])
      const local=plan.tests.filter(t=>t.module===b.view&&t.steps.every(s=>!s.link||plan.links.some(l=>l.id===s.link&&ready.has(l.from)&&ready.has(l.to)))&&ready.has(plan.entry))
      b.evidence=await render(app,local)
      b.previewSha=hash(app.final)
      b.source=sourceOf(branch)
      b.generation=tasks.find(t=>Number(t.id)===b.task).ux_generation||0
      w.conflicts=(w.conflicts||[]).filter(c=>c.view!==b.view)
      w.pages=pages
      Object.assign(b,{status:'merged',sha:hash(html),mergedSha:hash(merged),decision:verdict||'auto',at:now()})
    }
    change()
    return summary()
  }

  guard(['prepare','check','sign','commit'].includes(action),'ACTION','Unknown ux-merge action')
  validateReviews(plan,project,w.mode.enabled)
  const pending=w.branches.filter(b=>b.status==='draft')
  const active=w.branches.filter(b=>b.status==='merged')
  guard(!pending.length && active.length,'MERGE_SCOPE_INCOMPLETE','Submit or withdraw remaining drafts',pending.map(b=>b.id))
  guard(!schedule(plan,w.branches).length,'MERGE_SCOPE_INCOMPLETE','Unsubmitted modules',schedule(plan,w.branches))
  const pages={...project.pages}
  for(const {view,mergedSha,task} of active){
    guard(owner(view)?.task===task&&hash(w.pages[view])===mergedSha,'OWNERSHIP','Unverified module '+view)
    pages[view]=mergePage(origin.pages[view]||'',pages[view]||'',w.pages[view],'PROJECT',view)
  }
  const covered=new Set(map.map(m=>m.task))
  const targets=(previous?.index.targets||[]).filter(t=>!covered.has(t.task))
  const rows=[...(previous?.index.boundaries||[]).filter(r=>!covered.has(r.task)),...map]
  const overview=safe(archive,'requirements/overview.md')
  const decisions=()=>exists(overview)?hash(read(overview)):null
  const requirement=decisions()
  for(const row of active){
    guard(hash(sourceOf(row.id))===hash(row.source)&&hash(read(proposal(row.id)))===row.sha,'MERGE_CANDIDATE_STALE','Submitted proposal changed. Start a new branch.')
    const binding=taskBinding(archive,row.task)
    guard(row.generation===(tasks.find(t=>Number(t.id)===row.task).ux_generation||0),'MERGE_CANDIDATE_STALE','Task reopened. Resubmit '+row.view)
    guard(binding.docs.every(d=>d[1]),'SPEC_MISSING','Missing registered UX spec')
    const target={task:row.task,view:row.view,branch:row.id,source:row.source,...binding}
    if(row.seed)target.replica={source:row.seed.source,from:row.seed.from,sha:row.seed.sha,comparison:row.seed.comparison}
    if(row.adopted)target.draft=row.adopted
    const i=targets.findIndex(t=>t.task===row.task && t.view===row.view)
    if(i<0) targets.push(target)
    else targets[i]=target
  }
  const graph=integrate(structuredClone(plan),origin.graph,project.graph,pages)
  for(const test of graph.tests){
    if(!test.start)test.start=plan.entry
  }
  const app=compose(pages,targets,graph)
  const {final}=app
  const sha=hash(final)
  const revision='P'+(Number(project.revision.slice(1))+1)
  const handoff=handoffText(rows,revision)
  const index={format_version:4,boundaries:rows,release:revision,mockups:[{file:finalFile,status:'定稿'}],targets}
  const binding={id,archive,workspace:w.revision,generation:w.generation,base:w.base,project:project.revision,parent:project.seal,previous:previous?.seal,mode:w.mode,branches:w.branches,pages:hash(pages),sha,index,plan,graph,requirement,handoff:hash(handoff)}
  const fingerprint=hash(['dom-v1',binding])
  const digestOf=(evidence,reviews)=>hash([fingerprint,evidence,...(plan.reviewScenarios?[reviews]:[])])
  if(action==='prepare'||action==='check'){
    const current=new Map()
    const baselines=[...active.map(b=>b.evidence),project.state?.candidate?.evidence]
    const evidence=await render(app,graph.tests,(key,layout,route)=>{
      if(baselines.some(before=>before?.[key]?.startsWith?.('dom-v1:')))current.set(key,{layout,route})
    })
    const changes=[]
    function compare(before,source,applies){
      // v2 arrays and unversioned image hashes are not DOM baselines.
      if(!before||Array.isArray(before)||typeof before!=='object')return
      for(const [name,prior] of Object.entries(before)){
        if(!/^(page|test)\//.test(name)||typeof prior!=='string'||!prior.startsWith('dom-v1:'))continue
        if(applies(name)&&evidence[name]!==prior)changes.push({source,name,route:current.get(name)?.route,before:prior,after:evidence[name]})
      }
    }
    for(const row of active)compare(row.evidence,row.id,n=>n.startsWith('test/')||n.startsWith('page/'+row.view+'@'))
    compare(project.state?.candidate?.evidence,project.revision,n=>n.startsWith('test/')?
      !plan.tests.some(t=>n.startsWith('test/'+t.id+'@')):!plan.modules.some(m=>n.startsWith('page/'+m.id+'@')))
    // Branch evidence is always protected, including in manual review mode.
    // Use the submitted preview only when its content is still authenticated.
    if(action==='check')for(const row of active){
      const affected=changes.filter(c=>c.source===row.id&&c.route)
      if(!affected.length||!row.previewSha)continue
      const file=safe(path.dirname(proposal(row.id)),'preview.html')
      if(!exists(file))continue
      const final=read(file)
      if(hash(final)===row.previewSha)await explain(affected,{...app,final,links:preview(w.pages).links},plan.tests,current)
    }
    const inherited=changes.filter(c=>c.source===project.revision&&c.route)
    const requested=c=>plan.reviewScenarios?.find(r=>c.name.startsWith('test/'+r.id+'@')&&r.view===c.route)
    const replay=inherited.filter(c=>action==='check'||requested(c))
    if(replay.length&&project.graph){
      await explain(replay,compose(project.pages,project.index?.targets||[],project.graph),project.graph.tests,current)
    }
    const reviews=inherited.filter(c=>requested(c)&&c.previousRoute===c.route)
    const blocked=changes.filter(c=>!reviews.includes(c))
    guard(!blocked.length,'VISUAL_CONFLICT','Protected DOM layout, styles or state changed. Use check for baseline diagnostics.',blocked)
    const handoffReview=safe(dir,'dev-handoff.md')
    const digest=digestOf(evidence,reviews)
    const candidate={digest,nonce:digest.slice(0,8),fingerprint,evidence,targets,project:project.revision,ready:true}
    if(plan.reviewScenarios)candidate.reviews=reviews
    if(action==='prepare'){
      put(review,final)
      put(handoffReview,handoff)
      w.candidate=candidate
      delete w.approval
      save()
    }
    return {candidate,handoff:action==='prepare'?handoffReview:null,review:action==='prepare'?review:null,mode:w.mode}
  }
  const c=w.candidate
  guard(c && hash(read(safe(dir,'dev-handoff.md')))===hash(handoff) && c.fingerprint===fingerprint && digestOf(c.evidence,c.reviews)===c.digest && exists(review) && hash(read(review))===sha,'MERGE_CANDIDATE_STALE','Prepare a new review and approval')
  if(action==='sign'){
    guard(nonce===c.digest.slice(0,8) && /^(同意合入|确认合入|批准合入|approve|approved)$/i.test(verdict?.trim()),'MERGE_SIGNOFF_REQUIRED','Provide matching nonce and explicit approval: 同意合入 or approve')
    w.approval={digest:c.digest,mode:'user',verdict,nonce,at:now()}
    save()
    return {signed:true,approval:w.approval}
  }
  const approval=w.approval || (w.mode.enabled===true && {digest:c.digest,mode:'auto',policy:w.mode,at:now()})
  guard(approval && approval.digest===c.digest && (approval.mode==='user' && approval.nonce===c.nonce || approval.mode==='auto' && w.mode.enabled===true),'MERGE_SIGNOFF_REQUIRED','User approval required for this review')
  const actual=await render(app,graph.tests)
  guard(hash(actual)===hash(c.evidence),'MERGE_RENDER_FAILED','DOM or layout changed since prepare',
    Object.keys(c.evidence).filter(name=>actual[name]!==c.evidence[name]))
  guard(head().revision===project.revision && hash(get(file))===hash(w) && hash(read(review))===sha && active.every(b=>hash(sourceOf(b.id))===hash(b.source)&&hash(read(proposal(b.id)))===b.sha) && targets.filter(t=>active.some(b=>b.task===t.task)).every(t=>t.version===taskBinding(archive,t.task).version),'MERGE_CANDIDATE_STALE','Inputs changed during commit')
  unique(archive)
  guard(decisions()===requirement&&hash(read(safe(dir,'dev-handoff.md')))===hash(handoff)&&hash(livePlan(archive).plan)===hash(plan),'PLAN_CHANGED','Plan changed during commit')
  const receipt={overview:requirement,schema:'ux-base-merge-receipt/v3',handoff_sha256:hash(handoff),workspace:id,archive,candidate:c.digest,base_before:project.revision,base_after:revision,final_file:finalFile,content_sha256:sha,requirement_conflicts:'clean',project_conflicts:'clean',render_check:'passed',approval,merged_at:now(),handoff_eligible:true}
  const release={revision,parent:project.seal,receipt,index,pages,graph,state:{...w,pages,receipt}}
  release.seal=hash(release)
  put(journal,release)
  return complete(release)
}
function reply(result){
  if(browserWarnings.length)result.cleanupWarnings=browserWarnings
  console.log(JSON.stringify(result))
}
try{reply({success:true,data:await run()})}
catch(error){
  reply({success:false,error:{code:error.code||'UX_INVALID',message:error.message,details:error.details}})
  process.exitCode=1
}
