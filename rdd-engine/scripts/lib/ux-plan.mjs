import {guard,hash,key} from './ux-html.mjs'

const text=x=>typeof x==='string' && x.trim() && !/^(?:todo|tbd|待定|待补|[-?]+)$/i.test(x.trim())
const list=x=>Array.isArray(x) && x.length>0
const unique=xs=>new Set(xs).size===xs.length
function validateReplica(m,tests){
  const r=m.replica
  const check=(ok,message)=>guard(ok,'REPLICA_PLAN',m.id+' '+message)
  check(r && ['runtime','code','new','shared'].includes(r.source) && r.visualScope==='full-page','declare source and full-page scope')
  for(const name of ['editable','reuse','states','interactions']){
    const ids=r[name]
    check(Array.isArray(ids)&&unique(ids),'declare unique '+name)
    for(const id of ids){
      if(name==='reuse'){
        check(typeof id==='string' && id!==m.id && id.split('/').length===2,'invalid reuse module')
        id.split('/').forEach(key)
      }else key(id)
    }
  }
  check(list(r.editable)&&(!r.editable.includes('whole')||r.editable.length===1),'use whole or named regions')
  if(r.from!==undefined)check(r.source==='new'&&!m.id.startsWith('shared/')&&r.reuse.includes(r.from)&&!r.from.startsWith('shared/'),'from must name a page in reuse for a new page')
  else check(r.source!=='new'||r.editable[0]==='whole','named regions require a source page')
  if(r.source==='runtime'){
    check(!m.id.startsWith('shared/') && typeof r.route==='string' && /^\/(?!\/)[^\\?#\s]*$/.test(r.route),'use a local page path')
    check(r.ready===undefined||text(r.ready),'invalid ready selector')
    check(r.selectors===undefined||r.selectors&&typeof r.selectors==='object'&&!Array.isArray(r.selectors)&&Object.entries(r.selectors).every(([id,s])=>id!=='whole'&&r.editable.includes(id)&&text(s)),'invalid region selectors')
  }
  const steps=tests.filter(t=>t.module===m.id).flatMap(t=>t.steps)
  check(list(r.states)&&r.states.every(id=>steps.some(s=>s.state===id&&(s.visible||s.hidden))),'each state needs a visible/hidden assertion in this module')
  check(r.interactions.every(id=>steps.some(s=>s.interaction===id&&(s.click||s.fill))),'each interaction needs a click/fill in this module')
  for(const s of steps){
    check(s.state===undefined||r.states.includes(s.state)&&(s.visible||s.hidden),'unexpected state marker')
    check(s.interaction===undefined||r.interactions.includes(s.interaction)&&(s.click||s.fill),'unexpected interaction marker')
  }
}
export function validatePlan(plan,tasks){
  key(plan.workspace)
  const {modules,entry,links,tests}=plan
  guard(list(modules)&&list(tests)&&Array.isArray(links),'PLAN','Declare modules, links and tests')
  const owners=tasks.filter(t=>(t.lifecycle||'active')==='active' && t.currentOwners?.some(r=>r.toUpperCase()==='UX')).map(t=>Number(t.id))
  const keys=modules.map(m=>m.id)
  guard(unique(keys),'OWNERSHIP','Each module needs exactly one owner')
  guard(owners.length && owners.every(id=>modules.some(m=>m.task===id)) && modules.every(m=>owners.includes(m.task)),
    'MERGE_SCOPE_INCOMPLETE','Plan must cover all active UX tasks',owners)
  const index=new Map(modules.map(m=>[m.id,m]))
  guard(index.has(entry) && !entry.startsWith('shared/'),'PLAN','Entry must be a page')
  for(const m of modules){
    guard(typeof m.id==='string' && m.id.split('/').length===2,'PLAN','Use page/state or shared/name')
    m.id.split('/').forEach(key)
    guard(text(m.scope)&&text(m.excludes)&&text(m.acceptance)&&Array.isArray(m.dependsOn)&&unique(m.dependsOn),
      'BOUNDARY','Declare scope, excludes, acceptance and dependsOn for '+m.id)
    guard(m.dependsOn.every(id=>index.has(id)),'DEPENDENCY','Unknown dependency for '+m.id)
  }
  const visited=new Set()
  function walk(id,stack){
    guard(!stack.includes(id),'DEPENDENCY','Circular design dependency',[...stack,id])
    if(visited.has(id))return
    for(const next of index.get(id).dependsOn)walk(next,[...stack,id])
    visited.add(id)
  }
  for(const id of keys)walk(id,[])
  // Scheduling is by task. A module DAG can still deadlock if two tasks wait on each other.
  const remaining=new Set(owners)
  while(remaining.size){
    const free=[...remaining].filter(t=>modules.filter(m=>m.task===t).every(m=>m.dependsOn.every(d=>{
      const owner=index.get(d).task
      return owner===t || !remaining.has(owner)
    })))
    guard(free.length,'DEPENDENCY','Circular task scheduling',[...remaining])
    for(const t of free)remaining.delete(t)
  }
  guard(unique(links.map(l=>l.id))&&unique(tests.map(t=>t.id)),'PLAN','Duplicate event or scenario')
  // An inherited scenario keeps its original owner, entry, links and assertions.
  // Only its final presentation on a named page can go to manual review.
  if(plan.reviewScenarios!==undefined){
    const rows=plan.reviewScenarios
    guard(list(rows)&&unique(rows.map(r=>r?.id)),'PLAN','List unique inherited scenarios for review')
    for(const row of rows){
      guard(row&&index.has(row.view)&&!row.view.startsWith('shared/')&&!tests.some(t=>t.id===row.id),
        'PLAN','Review only inherited scenarios on an in-scope page')
      key(row.id)
    }
  }
  for(const l of links){
    key(l.id)
    const a=index.get(l.from),b=index.get(l.to)
    guard(a&&b&&['route','event','mount'].includes(l.kind)&&text(l.payload)&&text(l.result)&&text(l.state),
      'BOUNDARY','Incomplete endpoints, data, state or result for '+l.id)
    guard([l.stateOwner,l.integrationOwner].every(n=>[a.task,b.task].includes(n)),
      'BOUNDARY','Assign state and integration to an endpoint task for '+l.id)
    guard((l.kind!=='route'||!l.to.startsWith('shared/'))&&(l.kind!=='mount'||l.to.startsWith('shared/')),
      'BOUNDARY','Invalid route or mount '+l.id)
  }
  for(const test of tests){
    key(test.id)
    guard(!test.start || test.start===entry,'SCENARIO','Start at the business entry')
    guard(list(test.steps)&&index.has(test.module)&&text(test.expect)&&text(test.scenario),
      'SCENARIO','Declare scenario, module, steps and expected selector for '+test.id)
    for(const step of test.steps){
      const ops=['click','fill','visible','hidden'].filter(k=>Object.hasOwn(step,k))
      guard(ops.length===1 && text(step[ops[0]]) && (!step.fill||typeof step.value==='string') &&
        (!step.link||step.click&&links.some(l=>l.id===step.link)), 'SCENARIO','Invalid step in '+test.id)
    }
  }
  for(const m of modules){
    guard(tests.some(t=>t.module===m.id),'SCENARIO','No acceptance scenario for '+m.id)
    if(modules.some(v=>Object.hasOwn(v,'replica')))validateReplica(m,tests)
    if(m.id!==entry)guard(links.some(l=>l.to===m.id&&['mount','route'].includes(l.kind)),'UNREACHABLE','Missing route or mount for '+m.id)
  }
  for(const l of links)if(l.kind!=='mount'){
    guard(tests.some(t=>t.steps.some(s=>s.link===l.id)),'SCENARIO','Exercise link '+l.id+' in a click step')
  }
  return plan
}

export function schedule(plan,branches){
  const done=new Set(branches.filter(b=>b.status==='merged').map(b=>b.view))
  return plan.modules.filter(m=>!done.has(m.id)).map(m=>({
    id:m.id,task:m.task,waiting:m.dependsOn.filter(d=>!done.has(d))
  }))
}

export function boundaries(plan,tasks,archive){
  const owner=id=>plan.modules.find(m=>m.id===id).task
  const links=plan.links.map(l=>({...l,triggerOwner:owner(l.from),receiverOwner:owner(l.to)}))
  return [...new Set(plan.modules.map(m=>m.task))].map(task=>{
    const modules=plan.modules.filter(m=>m.task===task)
    const related=links.filter(l=>[l.triggerOwner,l.receiverOwner].includes(task))
    return {task,title:tasks.find(t=>Number(t.id)===task).title,archive,entry:plan.entry,modules,links:related,
      scenarios:plan.tests.filter(t=>owner(t.module)===task||t.steps.some(s=>related.some(l=>l.id===s.link))).map(t=>({id:t.id,scenario:t.scenario,expect:t.expect}))}
  })
}

export function handoffText(rows,revision){
  const out=['# DEV 开发边界 · '+revision,'','交互入口见 [final.html](mockups/final.html)。任务编号对应本归档 task.json，其他模块由各自任务负责。']
  for(const row of rows){
    out.push('','## #'+row.task+' '+row.title,'')
    for(const m of row.modules){
      out.push('### '+m.id,'','- 负责 '+m.scope,'- 不含 '+m.excludes,'- 依赖 '+(m.dependsOn.join('、')||'无'),'- 验收 '+m.acceptance,'')
      const r=m.replica
      if(r)out.push('- 可改 '+(r.editable[0]==='whole'?'本模块整体':r.editable.join('、')),'- 只读复用 '+(r.reuse.join('、')||'无'),
        '- 状态 '+r.states.join('、'),'- 交互 '+(r.interactions.join('、')||'无'),'')
    }
    for(const l of row.links)out.push('### '+l.id+' · '+l.kind,'',
      '- #'+l.triggerOwner+' 触发 '+l.from+' → #'+l.receiverOwner+' 接收 '+l.to,
      '- 传递 '+l.payload,'- #'+l.stateOwner+' 维护 '+l.state,'- #'+l.integrationOwner+' 负责联调验收，预期 '+l.result,'')
    for(const t of row.scenarios)out.push('- '+t.id+' · '+t.scenario+' → `'+t.expect+'`')
  }
  return out.join('\n')+'\n'
}

// Merge contracts independently from HTML. A competing change to a route or
// scenario cannot silently overwrite a newer project contract.
export function integrate(plan,origin,current,pages,partial=false){
  const result={entry:plan.entry,links:[],tests:[]}
  for(const field of ['links','tests']){
    const merged=new Map((current?.[field]||[]).map(v=>[v.id,v]))
    for(const item of plan[field]){
      const v=field==='tests'?{...item,start:plan.entry}:item
      const old=origin?.[field]?.find(r=>r.id===v.id),latest=merged.get(v.id)
      guard(!latest||field!=='tests'||v.module===latest.module,'OWNERSHIP','Cannot reassign the test of another module '+v.id)
      guard(!latest||field!=='links'||v.from===latest.from,'OWNERSHIP','Cannot reassign the trigger of another module '+v.id)
      const digest=x=>hash(x??null)
      if(digest(latest)!==digest(old)&&digest(latest)!==digest(v)){
        guard(false,'MERGE_PROJECT_CONFLICT','Changed '+field+' '+v.id,{prior:old,current:latest,incoming:v})
      }
      merged.set(v.id,v)
    }
    result[field]=[...merged.values()]
  }
  if(partial)return result
  const reached=new Set([plan.entry])
  for(let i=0;i<plan.modules.length;i++){
    for(const l of plan.links)if(reached.has(l.from)&&l.kind!=='event')reached.add(l.to)
  }
  for(const m of plan.modules)guard(reached.has(m.id),'UNREACHABLE','No path from entry to '+m.id)
  for(const l of result.links){
    const src=pages[l.from],dst=pages[l.to]
    const attr=(html,name)=>new RegExp('data-ux-'+name+'=["\\x27]'+l.id+'["\\x27]').test(html)
    guard(src&&dst&&(l.kind==='mount'?src.includes('<!-- shared:'+l.to.split('/')[1]+' -->'):
      attr(src,'emit')&&(l.kind==='route'||attr(dst,'on'))),'LINK','Missing trigger or receiver for '+l.id,l)
  }
  for(const m of plan.modules){
    for(const [,id] of pages[m.id].matchAll(/<!-- shared:([a-z0-9_-]+) -->/g)){
      guard(result.links.some(l=>l.kind==='mount'&&l.from===m.id&&l.to==='shared/'+id),'BOUNDARY','Undeclared mount '+id)
    }
    for(const [,id] of pages[m.id].matchAll(/data-ux-emit=["']([^"']+)["']/g)){
      guard(result.links.some(l=>l.kind!=='mount'&&l.from===m.id&&l.id===id),'BOUNDARY','Undeclared trigger '+id)
    }
  }
  return result
}
