// Shared with the DSH host bundle. Only Node built-ins, no Git or user code.
import { randomUUID } from 'node:crypto'
import { existsSync, lstatSync, mkdirSync, readdirSync, readFileSync, renameSync, writeFileSync } from 'node:fs'
import { isAbsolute, join, relative, resolve, sep } from 'node:path'

const read = file => JSON.parse(readFileSync(file,'utf8').replace(/^\uFEFF/,''))
const optional = file => existsSync(file) ? read(file) : null
const key = file => process.platform === 'win32' ? file.toLowerCase() : file
const validRun = name => /^[a-zA-Z0-9][\w.-]*$/.test(name) && !name.endsWith('.')
const validNode = name => /^n\d+$/.test(name)

// Reject links even for deleted paths. A plugin must never publish outside the project.
function safe(root,...parts) {
  let path = root
  for (const part of parts) {
    path = join(path,part)
    if (lstatSync(path,{throwIfNoEntry:false})?.isSymbolicLink()) throw Error('变更路径不能经过链接 '+path)
  }
  return path
}

export function changePath(root,file) {
  if (typeof file !== 'string' || !file.trim() || isAbsolute(file) || /[:\x00-\x1f]/.test(file))
    throw Error('需要项目相对路径')
  const rel = relative(root,resolve(root,file))
  const parts = rel.split(sep)
  if (!rel || isAbsolute(rel) || parts[0]==='..' || parts.some(part=>/^\.git$/i.test(part)) ||
      /^\.rdd\/(goal-trees(-archive)?|tmp)(\/|$)/i.test(parts.join('/')))
    throw Error('超出项目或属于引擎运行状态 '+file)
  safe(root,...parts)
  return parts.join('/')
}

function runDir(root,run) {
  if (!run || !validRun(run)) throw Error('需要合法的 --run')
  return safe(root,'.rdd','goal-trees',run)
}

export function attempt(node) {
  return [node.claimed_at,node.wake_total ?? node.wake_count ?? 0,node.steal_count ?? 0].join('/')
}

export function binding(root,run,id) {
  if (!validNode(id)) throw Error('需要合法的 --node')
  const dir = runDir(root,run)
  const tree = read(safe(dir,'state','tree.json'))
  const node = tree.nodes.find(n=>n.id===id)
  if (node?.status!=='claimed' || !node.claimed_at || (tree.run_id && tree.run_id!==run))
    throw Error('需要当前已认领的节点 '+id)
  const claim = optional(safe(dir,'state','claims',id+'.json'))
  if (claim && (claim.node_id!==id || claim.run_id!==run || claim.claimed_at!==node.claimed_at))
    throw Error('节点认领记录不一致 '+id)
  const bridge = read(safe(dir,'bridge.json'))
  const task = bridge.nodes?.[id]?.task_id
  if (!Number.isSafeInteger(task) || task<1 || (bridge.run_id && bridge.run_id!==run))
    throw Error('缺少任务映射 '+id)
  if (optional(safe(dir,'manifest.json'))?.state==='concluded') throw Error('运行已结束')
  return {run_id:run,node_id:id,task_id:task,role:node.role.toUpperCase(),
    attempt:attempt(node),session_id:claim?.dsh_session_id ?? null}
}

// One immutable file per publication. No cross-process read/modify/write of a common index.
export function publish(root,owner,changes,source) {
  if (!['dsh.file-tool','cli'].includes(source) || !changes.length) throw Error('缺少有效变更')
  const {run_id:run,node_id:id} = owner
  const current = binding(root,run,id)
  if (Object.keys(current).some(k=>current[k]!==owner[k])) throw Error('认领已变更，拒绝过期事件')
  const dir = safe(runDir(root,run),'state','changes')
  const events = changes.map(c=>{
    if (!['write','edit','delete'].includes(c.operation)) throw Error('操作须为 write、edit 或 delete')
    return {...c,path:changePath(root,c.path)}
  })
  mkdirSync(dir,{recursive:true})
  const at = new Date().toISOString()
  const file = join(dir,randomUUID()+'.json')
  writeFileSync(file+'.tmp',JSON.stringify({version:1,...current,at,source,events})+'\n',{flag:'wx'})
  renameSync(file+'.tmp',file)
  return file
}

export function changeSet(root,run,id) {
  const base = runDir(root,run)
  const dir = safe(base,'state','changes')
  const tree = read(safe(base,'state','tree.json'))
  const nodes = new Map(tree.nodes.map(n=>[n.id,n]))
  const bridge = optional(safe(base,'bridge.json'))
  const task = id && bridge?.nodes?.[id]?.task_id
  if ((tree.run_id && tree.run_id!==run) || (bridge?.run_id && bridge.run_id!==run)) throw Error('运行编号不一致')
  if (id && (!validNode(id) || !nodes.has(id))) throw Error('未知节点 '+id)
  const warnings = [], events = [], owners = new Map()
  const files = new Map()
  let skipped = 0, damaged = 0
  if (id && !task) warnings.push('节点没有关联任务，无法自动召回')
  for (const name of existsSync(dir) ? readdirSync(dir) : []) {
    if (!name.endsWith('.json')) continue
    let entry, items
    try {
      ;({events:items,...entry} = read(safe(dir,name)))
      if (entry.version!==1 || entry.run_id!==run || !validNode(entry.node_id) ||
          typeof entry.at!=='string' || !Number.isFinite(Date.parse(entry.at)) ||
          !Array.isArray(items) || !items.length || !['dsh.file-tool','cli'].includes(entry.source) ||
          typeof entry.attempt!=='string' || typeof entry.role!=='string' ||
          !Number.isSafeInteger(entry.task_id) || entry.task_id<1) throw Error('无效的变更记录')
      items = items.map(item=>{
        if (!['write','edit','delete'].includes(item.operation)) throw Error('无效的变更操作')
        return {...item,path:changePath(root,item.path)}
      })
    } catch {
      damaged++
      warnings.push('已跳过损坏或无效的变更记录 '+name+'，自动召回范围可能不完整')
      continue
    }
    const node = nodes.get(entry.node_id)
    if (!node || entry.attempt!==attempt(node) || !['claimed','reported','done'].includes(node.status) ||
        entry.role!==node.role?.toUpperCase() ||
        entry.task_id!==bridge?.nodes?.[entry.node_id]?.task_id) {
      skipped++
      continue
    }
    for (const item of items) {
      const path = item.path
      const k = key(path)
      if (!owners.has(k)) owners.set(k,{path,tasks:new Set()})
      owners.get(k).tasks.add(entry.task_id)
      if (id && task!==entry.task_id) continue
      events.push({...item,...entry,path})
      // Design artifacts are visible to reviewers but do not widen automatic test selection.
      if (!id || entry.node_id===id || (entry.role==='DEV' && node.status==='done' && nodes.get(id).role?.toUpperCase()==='QA'))
        files.set(k,path)
    }
  }
  const conflicts = []
  for (const {path,tasks} of owners.values()) {
    if (tasks.size<2 || (id && !tasks.has(task))) continue
    const ids = [...tasks].sort((a,b)=>a-b)
    conflicts.push({path,tasks:ids})
    warnings.push('共享文件 '+path+' 涉及任务 '+ids.join(', ')+'，请核对并行改动')
  }
  if (skipped) warnings.push('已排除 '+skipped+' 份旧认领或失效记录')
  return {run_id:run,task_id:task??null,attempt:id ? attempt(nodes.get(id)) : null,files:[...files.values()].sort(),conflicts,warnings,incomplete:damaged>0,
    events:events.sort((a,b)=>a.at.localeCompare(b.at))}
}
