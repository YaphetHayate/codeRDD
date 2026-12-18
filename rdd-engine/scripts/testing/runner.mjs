import { appendFileSync, existsSync, mkdirSync, readdirSync, openSync, readSync, closeSync, fstatSync } from 'node:fs'
import { join } from 'node:path'
import { commandFor } from './command.mjs'
import { spawn } from 'node:child_process'
import { randomUUID } from 'node:crypto'
import { setTimeout as sleep } from 'node:timers/promises'
import { catalog, read } from './catalog.mjs'
import { cachePlan, caseKey, snapshot } from './cache.mjs'
import { atomic, projectDir, stateDir, lock, tryLock } from './store.mjs'
import { changeSet } from '../change-set.mjs'

function positive(value) {
  const n=Number(value)
  if (!Number.isSafeInteger(n) || n<1) throw Error('并发数和槽位数必须为正整数')
  return n
}

// Resolve before selecting cases, then check again under the project lock.
export function resolveScope(root,f) {
  const session = process.env.DSH_SESSION_ID?.trim()
  if (!session) return
  const base = join(root,'.rdd','goal-trees')
  const matches = []
  for (const run of existsSync(base) ? readdirSync(base,{withFileTypes:true}) : []) {
    if (!run.isDirectory()) continue
    const dir = join(base,run.name)
    const claims = join(dir,'state','claims')
    if (!existsSync(claims)) continue
    const manifest = join(dir,'manifest.json')
    if (existsSync(manifest) && read(manifest).state==='concluded') continue
    for (const file of readdirSync(claims)) {
      if (!/^n\d+\.json$/.test(file)) continue
      const claim=read(join(claims,file))
      if (claim.dsh_session_id!==session) continue
      const id=file.slice(0,-5)
      const tree=read(join(dir,'state','tree.json'))
      const node=tree.nodes.find(n=>n.id===id)
      if (node?.status!=='claimed') continue
      if (claim.run_id!==run.name || claim.node_id!==id || !node.claimed_at ||
          claim.claimed_at!==node.claimed_at || (tree.run_id && tree.run_id!==run.name))
        throw Error('节点认领记录不一致 '+id)
      matches.push({run:run.name,node:id})
    }
  }
  if (f.run || f.node) {
    if (!matches.some(m=>m.run===f.run && m.node===f.node)) throw Error('当前 DSH 会话与节点认领不符')
  } else if (matches.length>1) throw Error('会话认领了多个节点，请指定 --run 和 --node')
  else if (matches.length===1) Object.assign(f,matches[0])
}

export function identity(root,f) {
  if (!f.run && !f.node) return {role:'local',scope:null}
  if (!/^[\w-][\w.-]*$/.test(f.run??'') || !/^n\d+$/.test(f.node??'')) throw Error('需要 --run 和 --node')
  const state = join(root,'.rdd','goal-trees',f.run,'state')
  const tree = read(join(state,'tree.json'))
  const node = tree.nodes.find(n=>n.id===f.node)
  const role = node?.role?.toUpperCase()
  if (!['DEV','QA'].includes(role) || node.status!=='claimed') throw Error('需要已认领的 DEV / QA 节点')
  const sidecar = join(state,'claims',f.node+'.json')
  const claim = existsSync(sidecar) ? read(sidecar) : null
  if (claim && (claim.run_id!==f.run || claim.node_id!==f.node || claim.claimed_at!==node.claimed_at))
    throw Error('节点认领记录不一致')
  return {role,scope:[f.run,f.node,role].join('/'),claimId:claim?.claim_id}
}

function policy(home,role,f) {
  const file = join(stateDir(home),'policy.json')
  const cfg = existsSync(file) ? read(file) : {}
  const slots=Math.min(32,positive(cfg.slots??4))
  const parallel=positive(cfg[role]?.parallel??(role==='QA'?3:2))
  return {slots,parallel:Math.min(slots,parallel,positive(f['max-parallel']??parallel))}
}

export function plan(home,root,cases,f,cache={}) {
  resolveScope(root,f)
  const {scope,role,claimId} = identity(root,f)
  const limits = policy(home,role,f)
  const ready = cases.filter(c=>c.status==='ready')
  Object.assign(cache,cachePlan(home,root,ready,f))
  const blocks = []
  if (f.incomplete) blocks.push('自动选例依据不完整，请修复损坏记录或显式指定用例范围')
  if (!ready.length) blocks.push('没有可执行的独立用例')
  if (cases.some(c=>c.status==='invalid')) blocks.push('请修复无效用例')
  if (f.case && cases.length>1) blocks.push('用例编号重复，请指定 --feature')
  return {role,scope,claimId,limits,blocks,selected:ready.length,
    cacheHits:cache.hits.size,toExecute:ready.length-cache.hits.size,cachedFrom:Object.fromEntries(cache.hits),
    unverified:cases.filter(c=>c.status!=='ready').map(c=>c.feature+'/'+c.id)}
}

async function acquireSlot(home,slots) {
  const dir = stateDir(home)
  while (true) {
    for (let i=0;i<slots;i++) {
      const path = join(dir,'slot-'+i+'.lock')
      const release = tryLock(path)
      if (release) return release
    }
    await sleep(100)
  }
}

function launch(root,c,track) {
  const {selector} = c.execution
  const {cmd,args,cwd,env} = commandFor(root,c)
  return new Promise((done,reject)=>{
    const child = spawn(cmd,args,{cwd,env,windowsHide:true,stdio:['ignore','pipe','pipe'],
      detached:process.platform!=='win32'})
    let stdout='',stderr=''
    if (child.pid) {
      try { track(child.pid) }
      catch (e) {
        child.once('close',()=>reject(e))
        child.kill('SIGKILL')
        return
      }
    }
    child.stdout.setEncoding('utf8').on('data',x=>{stdout=(stdout+x).slice(-4096)})
    child.stderr.setEncoding('utf8').on('data',x=>{stderr=(stderr+x).slice(-2048)})
    child.on('error',reject)
    child.on('close',code=>{
      const acknowledged = stdout.trim().split(/\r?\n/).at(-1) === 'RDD_PASS '+selector
      done({status:code!==0?'failed':acknowledged?'passed':'unconfirmed',
        exitCode:code,detail:code===0 && acknowledged?'':(stdout+'\n'+stderr).trim().slice(-1500)})
    })
  })
}

// Preserve the first good row after an interrupted append.
function separateTail(file) {
  if (!existsSync(file)) return
  const fd = openSync(file,'r')
  try {
    const size = fstatSync(fd).size
    const last = Buffer.alloc(1)
    if (size && readSync(fd,last,0,1,size-1) && last[0]!==10) appendFileSync(file,'\n')
  } finally { closeSync(fd) }
}

async function executeBatch(home,root,cases,p,projectLock,record) {
  async function one(c) {
    const start = Date.now()
    let outcome, release, untrackProject, untrackSlot
    try {
      release = await acquireSlot(home,p.limits.slots)
      outcome = await launch(root,c,pid=>{
        untrackProject = projectLock.track(pid)
        untrackSlot = release.track(pid)
      })
    } catch(e) { outcome={status:'error',detail:e.message} }
    finally {
      try { untrackProject?.() } finally {
        try { untrackSlot?.() } finally { release?.() }
      }
    }
    record(c,{ms:Date.now()-start,...outcome})
  }
  const pending = cases.filter(c=>c.status==='ready' && !p.cachedFrom[caseKey(c)])
  while (pending.length) {
    const group = [pending.shift()]
    while (group[0].execution.isolated===true && pending[0]?.execution.isolated===true &&
        group.length<p.limits.parallel) group.push(pending.shift())
    const batch = await Promise.allSettled(group.map(one))
    const failure = batch.find(x=>x.status==='rejected')
    if (failure) throw failure.reason
  }
}

function recorder(dir,id,p,cache) {
  const file=join(dir,'history.jsonl')
  separateTail(file)
  const results=[],deferred=[]
  function save(row) {
    appendFileSync(file,JSON.stringify({...row,receipt:id,scope:p.scope,claimId:p.claimId})+'\n')
    results.push(row)
  }
  function record(c,outcome) {
    const row={id:c.id,feature:c.feature,title:c.title,selection:p.selection,acceptance:c.acceptance,execution:c.execution,
      reasons:c.reasons,at:new Date().toISOString(),...outcome}
    if (row.status==='passed') row.fingerprint=cache.prints.get(caseKey(c))
    if (row.fingerprint) deferred.push(row)
    else save(row)
  }
  function flush(error) {
    for (const row of deferred) {
      if (error) {
        delete row.fingerprint
        delete row.cachedFrom
        Object.assign(row,{status:'unconfirmed',detail:error.message})
      }
      save(row)
    }
  }
  return {results,record,flush}
}

function checkInputs(root,cases) {
  const expected=new Map(cases.filter(c=>c.status==='ready' && c.cache).map(c=>[caseKey(c),c.definition]))
  if (!expected.size) return
  const actual=catalog(root).cases.filter(c=>expected.has(caseKey(c)))
  if (actual.length!==expected.size || actual.some(c=>c.status!=='ready' || c.definition!==expected.get(caseKey(c))))
    throw Error('测试用例定义已变化，请重新预览并验证')
}

function finishCache(root,cases,cache,record) {
  if (!cache.prints.size) return
  checkInputs(root,cases)
  const after=snapshot(root,cases)
  for (const [name,print] of cache.prints) {
    if (print!==after.get(name)) throw Error(name+' 测试输入发生变化，本批回执无效，请重新验证')
  }
  for (const c of cases) {
    const cachedFrom=cache.hits.get(caseKey(c))
    if (cachedFrom) record(c,{status:'passed',exitCode:0,ms:0,detail:'',cachedFrom})
  }
}

export async function run(home,root,cases,f,scope,selection) {
  const dir = projectDir(home,root)
  mkdirSync(dir,{recursive:true})
  const release = await lock(join(dir,'execution.lock'),30000)
  try {
    checkInputs(root,cases)
    const cache={}
    const p = plan(home,root,cases,f,cache)
    if (!scope && p.scope) p.blocks.push('等待执行期间节点归属已更新，请重新预览')
    if (scope) {
      const current = changeSet(root,f.run,f.node)
      if ((scope.automatic && current.incomplete) || scope.attempt!==current.attempt || scope.task_id!==current.task_id ||
          (scope.automatic && JSON.stringify(scope.files)!==JSON.stringify(current.files)))
        p.blocks.push('等待执行期间认领或变更范围已更新，请重新预览')
    }
    if (p.blocks.length) return {ok:false,...p,results:[]}
    if (selection) p.selection = {...selection,selected:p.selected}
    const id=randomUUID()
    const {results,record,flush}=recorder(dir,id,p,cache)
    const start = Date.now()
    await executeBatch(home,root,cases,p,release,record)
    const ms=Math.max(0,Date.now()-start)
    try { finishCache(root,cases,cache,record) }
    catch (error) { flush(error); throw error }
    flush()
    const file = join(dir,'receipts',id+'.json')
    const receipt = {id,root,scope:p.scope,role:p.role,claimId:p.claimId,changeSet:scope,ms,at:new Date().toISOString(),results,
      cacheHits:p.cacheHits,executed:results.length-p.cacheHits,
      unverified:p.unverified,ok:results.every(r=>r.status==='passed') && !p.unverified.length,file}
    atomic(file,receipt)
    return receipt
  } finally { release() }
}
