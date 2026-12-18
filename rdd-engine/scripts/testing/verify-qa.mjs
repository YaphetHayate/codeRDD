// Both report and settle call this read-only check. The planner may own the
// current process, so use the accepted claim instead of DSH_SESSION_ID.
import { join, resolve } from 'node:path'
import { isDeepStrictEqual } from 'node:util'
import { resolveUserRoot } from '../../dashboard/lib/project-list.mjs'
import { catalog, read, pathKey } from './catalog.mjs'
import { caseKey as key, snapshot, sources } from './cache.mjs'
import { history, projectDir } from './store.mjs'
import { attempt } from '../change-set.mjs'

const uuid = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i

function checkReceipt(context,id,rows) {
  const {dir,root,scope,claimId,task,version} = context
  const receipt = read(join(dir,'receipts',id+'.json'))
  if (receipt.id!==id || receipt.role!=='QA' || receipt.scope!==scope ||
      receipt.claimId!==claimId || pathKey(receipt.root)!==pathKey(root) ||
      receipt.changeSet?.task_id!==task || receipt.changeSet.attempt!==version)
    throw Error('回执不属于本任务当前 QA 认领')
  if (receipt.ok!==true || !Array.isArray(receipt.results) || !receipt.results.length ||
      !Array.isArray(receipt.unverified) || receipt.unverified.length)
    throw Error('需要本次验收全部通过的回执')
  const batch = rows.filter(row=>row.receipt===id).reverse()
  if (batch.length!==receipt.results.length) throw Error('回执与执行历史数量不符')
  for (const [index,row] of receipt.results.entries()) {
    if (row.status!=='passed' || row.exitCode!==0 ||
        !isDeepStrictEqual(batch[index],{...row,scope,claimId,receipt:id}))
      throw Error('回执与执行历史不符')
    if (row.cachedFrom || row.fingerprint) context.checks.push(row)
  }
}

function checkInputs(context,all,warnings) {
  const {home,root,checks}=context
  if (!checks.length) return
  const names=new Set(checks.map(key))
  const cases=catalog(root).cases.filter(c=>names.has(key(c)))
  const current=snapshot(root,cases)
  const source=sources(home,root,all)
  for (const row of checks) {
    if (!row.fingerprint || row.fingerprint!==current.get(key(row)))
      throw Error(key(row)+' 验收输入已变化，请重新验证')
    if (row.cachedFrom && (warnings.length || source(row,row.fingerprint)!==row.cachedFrom))
      throw Error(key(row)+' 缓存来源已失效，请重新验证')
  }
}

function verify(root,run,nodeId,claimId,ids) {
  if (!/^[\w-][\w.-]*$/.test(run) || !/^n\d+$/.test(nodeId) || !claimId ||
      !ids.length || ids.some(id=>!uuid.test(id))) throw Error('需要有效回执 ID')
  const base = join(root,'.rdd','goal-trees',run)
  const node = read(join(base,'state','tree.json')).nodes.find(n=>n.id===nodeId)
  const task = read(join(base,'bridge.json')).nodes[nodeId].task_id
  const claim = read(join(base,'state','claims',nodeId+'.json'))
  if (!Number.isSafeInteger(task) || node?.role?.toUpperCase()!=='QA' ||
      !['claimed','reported'].includes(node.status) || claim.claim_id!==claimId ||
      claim.node_id!==nodeId || claim.run_id!==run || claim.claimed_at!==node.claimed_at)
    throw Error('QA 认领已变更')
  const home = resolveUserRoot()
  const scope = [run,nodeId,'QA'].join('/')
  const context = {dir:projectDir(home,root),home,root,scope,claimId,task,version:attempt(node),checks:[]}
  const warnings=[]
  const all=history(home,root,warnings)
  const rows = all.filter(row=>row.scope===scope && row.claimId===claimId)
  for (const id of new Set(ids)) checkReceipt(context,id,rows)
  checkInputs(context,all,warnings)
  const latest = new Map()
  for (const row of rows) if (!latest.has(key(row))) latest.set(key(row),row)
  for (const [name,row] of latest) {
    if (row.status!=='passed') throw Error(name+' 最新结果未通过，请定向复验')
  }
}

try {
  const [root,run,node,claim,...ids] = process.argv.slice(2)
  verify(resolve(root),run,node,claim,ids)
  console.log('OK')
} catch (error) {
  console.log(error.code==='ENOENT' ? '缺少本机执行记录或回执' : error.message)
  process.exitCode=1
}
