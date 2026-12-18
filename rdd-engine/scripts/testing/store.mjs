import { mkdirSync, readFileSync, writeFileSync, renameSync, unlinkSync, readdirSync, rmdirSync, lstatSync, realpathSync, existsSync } from 'node:fs'
import { randomUUID, createHash } from 'node:crypto'
import { dirname, join } from 'node:path'
import { setTimeout as sleep } from 'node:timers/promises'
import { pathKey, read, validate, pytestRef } from './catalog.mjs'

export const digest = value => createHash('sha256').update(value).digest('hex')
export const projectId = root => digest(pathKey(realpathSync.native(root)))
export const stateDir = userRoot => join(userRoot,'testing')
export const projectDir = (userRoot,root) => join(stateDir(userRoot),projectId(root))

export function atomic(file, data) {
  mkdirSync(dirname(file),{recursive:true})
  const tmp = file+'.'+randomUUID()+'.tmp'
  writeFileSync(tmp,JSON.stringify(data,null,2)+'\n',{flag:'wx'})
  renameSync(tmp,file)
}

// Only an explicit ESRCH proves death. Access denied and PID reuse must not
// evict a live owner. A unique filename makes stale-owner cleanup conditional:
// another contender can never unlink the successor's marker.
export function dead(pid) {
  if (!Number.isSafeInteger(pid) || pid<=0) return false
  try { process.kill(pid,0); return false } catch(e) { return e.code==='ESRCH' }
}

function removeEmpty(dir) {
  try { rmdirSync(dir) }
  catch(e) { if (!['ENOENT','ENOTEMPTY','EEXIST','ENOTDIR'].includes(e.code)) throw e }
}

function reclaim(file) {
  try {
    const info = lstatSync(file)
    if (info.isSymbolicLink()) return false
    if (!info.isDirectory()) {
      if (!info.isFile()) return false
      // Old locks were plain PID files. unlink cannot delete a new directory.
      if (!dead(Number(readFileSync(file,'utf8')))) return false
      unlinkSync(file)
      return true
    }
    const markers = readdirSync(file)
    if (markers.some(name=>!/^\d+-[a-f0-9-]{36}$/.test(name) || !dead(Number(name.split('-')[0])))) return false
    for (const name of markers) unlinkSync(join(file,name))
    removeEmpty(file)
    return true
  } catch(e) {
    if (['ENOENT','EISDIR','ENOTDIR'].includes(e.code)) return true
    if (['EACCES','EPERM','EBUSY'].includes(e.code)) return false
    throw e
  }
}

export function tryLock(file) {
  if (existsSync(file) && !reclaim(file)) return
  const token = randomUUID()
  const staging = file+'.'+token
  const name = process.pid+'-'+token
  mkdirSync(staging)
  try {
    writeFileSync(join(staging,name),'')
    // Publish an already populated directory. rename cannot replace a nonempty one.
    renameSync(staging,file)
  } catch(e) {
    if (existsSync(join(staging,name))) unlinkSync(join(staging,name))
    removeEmpty(staging)
    if (['EEXIST','ENOTEMPTY','EPERM','EACCES','ENOTDIR'].includes(e.code) && existsSync(file)) return
    throw e
  }
  const release = () => {
    try { unlinkSync(join(file,name)) } catch(e) { if(e.code!=='ENOENT') throw e }
    removeEmpty(file)
  }
  release.track = pid => {
    const marker = join(file,pid+'-'+token)
    writeFileSync(marker,'')
    return () => unlinkSync(marker)
  }
  return release
}

export async function lock(file,waitMs=5000) {
  mkdirSync(dirname(file),{recursive:true})
  const end = Date.now()+waitMs
  do {
    const release = tryLock(file)
    if (release) return release
    if (Date.now() >= end) break
    await sleep(60)
  } while (true)
  throw Error('资源繁忙，请检查运行中的进程和锁 '+file)
}

export function history(userRoot,root,warnings=[]) {
  if (!userRoot) return []
  const file = join(projectDir(userRoot,root),'history.jsonl')
  if (!existsSync(file)) return []
  const rows = []
  for (const [i,line] of readFileSync(file,'utf8').split('\n').entries()) {
    if (!line.trim()) continue
    try {
      const row = JSON.parse(line)
      if (![row.feature,row.id,row.at].every(s=>typeof s==='string' && s.trim()) ||
          !['passed','failed','timeout','unconfirmed','error'].includes(row.status)) throw Error()
      rows.push(row)
    } catch { warnings.push('已跳过 history.jsonl 第 '+(i+1)+' 行损坏记录，历史结果可能不完整') }
  }
  return rows.reverse()
}

export async function register(root, input, command='register') {
  const {feature,cases} = input
  if (typeof feature !== 'string' || !/^[\p{L}\p{N}_][\p{L}\p{N}_.-]*$/u.test(feature) ||
      !Array.isArray(cases) || !cases.length) throw Error('需要 feature 和非空 cases 数组')
  const base = join(root,'.rdd','tests')
  const file = join(base,feature,'cases.json')
  const idx = join(base,'index.json')
  const release = await lock(join(base,'.register.lock'))
  try {
    const lib = existsSync(file) ? read(file) : {feature,status:'active',cases:[]}
    const index = existsSync(idx) ? read(idx) : {features:[]}
    if (lib.feature !== feature || !Array.isArray(lib.cases) || !Array.isArray(index.features)) throw Error('原用例库结构异常')
    const ids = new Set()
    for (const item of cases) {
      if (!item?.id || ids.has(item.id)) throw Error('编号缺失或重复 '+item?.id)
      ids.add(item.id)
      const found = lib.cases.filter(c=>c.id===item.id)
      if (command==='register' && found.length) throw Error('已有用例，拒绝覆盖 '+item.id)
      if (command!=='register' && found.length!==1) throw Error('无法唯一定位 '+item.id)
      if (command==='deprecate') {
        if (!item.deprecatedReason?.trim()) throw Error('请提供废弃原因')
        Object.assign(found[0],{status:'deprecated',deprecatedReason:item.deprecatedReason})
        continue
      }
      if (found[0]?.status==='deprecated') throw Error('不能覆盖已废弃编号 '+item.id)
      const c = {...found[0],...item,status:'active'}
      const issue = validate(root,c)
      if (issue) throw Error(c.id+' '+issue)
      if (item.execution || !c.codeRef) c.codeRef = item.codeRef ?? (c.execution.file ? c.execution.file+'::'+c.execution.selector : null)
      if (found.length) Object.assign(found[0],c)
      else lib.cases.push(c)
    }
    const entry = index.features.find(e=>e.feature===feature) ?? {feature}
    const unique = a => [...new Set(a.filter(Boolean))]
    const active = lib.cases.filter(c=>c.status==='active')
    const legacy = active.some(c=>!c.targets || !(c.execution || pytestRef(c.codeRef)))
    lib.relatedCode = unique([...(legacy?entry.relatedCode??[]:[]),...(legacy?lib.relatedCode??[]:[]),
      ...active.flatMap(c=>c.targets?.map(t=>t.file)??[]),...active.flatMap(c=>c.cache?.inputs??[])])
    lib.testCode = unique([...(legacy?entry.testCode??[]:[]),...(legacy?lib.testCode??[]:[]),
      ...active.map(c=>(c.execution ?? pytestRef(c.codeRef))?.file)])
    Object.assign(entry,{relatedCode:lib.relatedCode,testCode:lib.testCode,lastUpdated:new Date().toISOString().slice(0,10),
      activeCount:lib.cases.filter(c=>c.status==='active').length,
      deprecatedCount:lib.cases.filter(c=>c.status==='deprecated').length})
    if (!index.features.includes(entry)) index.features.push(entry)
    atomic(file,lib)
    atomic(idx,index)
    return {feature,[command==='register'?'added':'changed']:[...ids],file}
  } finally { release() }
}
