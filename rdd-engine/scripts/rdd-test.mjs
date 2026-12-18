import { parseArgs } from 'node:util'
import { resolve } from 'node:path'
import { readProjectList, resolveUserRoot } from '../dashboard/lib/project-list.mjs'
import { catalog, select, changes, read, pathKey } from './testing/catalog.mjs'
import { history, register } from './testing/store.mjs'
import { plan, run, resolveScope, identity } from './testing/runner.mjs'
import { changeSet } from './change-set.mjs'
import { selectionLines } from './testing/selection-lines.mjs'

const string = {type:'string'}, bool = {type:'boolean'}, multiple = {...string,multiple:true}
const usage = [
  'rdd-test list | plan | run | history | register/update/deprecate --input FILE',
  '  --project DIR  --all (list/history)  --json',
  '  --changed  --file PATH  --symbol NAME  --feature NAME  --case ID  --ac ID  --source ARCHIVE',
  '  --priority P0  --search TEXT  --failed  --status ready|manual|legacy|invalid|deprecated',
  '  --no-cache (plan/run)  强制实跑并刷新结果',
  '  --run RUN_ID --node NODE_ID --max-parallel N'
].join('\n')
const home = resolveUserRoot()
async function handle(cmd,root,f) {
  if (['register','update','deprecate'].includes(cmd)) {
    if (!f.input) throw Error('请传入 --input 文件')
    return register(root,read(f.input),cmd)
  }
  const warnings = []
  if (cmd==='history') return {root,warnings,history:history(home,root,warnings).filter(r=>
    (!f.feature || f.feature===r.feature) && (!f.case || f.case===r.id) && (!f.failed || r.status!=='passed'))}
  if (['plan','run'].includes(cmd)) resolveScope(root,f)
  const data = catalog(root)
  let scope
  if (['plan','run'].includes(cmd) && (f.run || f.node)) {
    if (!f.run || !f.node) throw Error('需要 --run 和 --node')
    if (f.changed) throw Error('--changed 读取整个工作区，仅限非节点调用')
    const {events,...summary} = changeSet(root,f.run,f.node)
    const automatic = !f.case && !f.ac && !f.feature && !f.source && !f.file
    scope = {...summary,automatic}
    data.warnings.push(...scope.warnings)
    if (automatic) {
      f.incomplete = scope.incomplete
      f.file = scope.files
      if (!f.file.length) data.warnings.push('无任务变更，使用 rdd-changes record 登记或显式指定 --file / --case / --ac')
    }
  }
  if (f.changed) f.file = [...new Set([...(f.file??[]),...changes(root)])]
  let cases = scope?.automatic && !f.file.length ? [] : select(data,f)
  if (f.failed) {
    const latest = new Map()
    const claim = scope && identity(root,f)
    for (const r of history(home,root,warnings).reverse()) {
      if (claim && (r.scope!==claim.scope || r.claimId!==claim.claimId)) continue
      latest.set(r.feature+'/'+r.id,r.status)
    }
    data.warnings.push(...warnings)
    if (warnings.length) f.incomplete = true
    cases = cases.filter(c=>latest.has(c.feature+'/'+c.id) && latest.get(c.feature+'/'+c.id)!=='passed')
  }
  const info = {root,matched:cases.length,warnings:data.warnings,changeSet:scope}
  if (cmd==='list') return {...info,cases}
  if (cmd==='plan') return {...info,...plan(home,root,cases,f),cases}
  if (!scope && !f.case && !f.ac && !f.file?.length && !f.feature && !f.failed && !f.priority && !f.symbol && !f.source)
    throw Error('run 需要明确范围，先用 plan 预览')
  // Compare against the same runnable pool before applying precise selectors.
  // Explicit IDs and retries do not measure the benefit of recall.
  const precise = !f.case && !f.failed && (f.file?.length || f.symbol || f.ac || f.source)
  const pool = precise ? select(data,{feature:f.feature,priority:f.priority,search:f.search,status:'ready'}) : null
  const selection = pool ? {eligible:pool.length,skippedLines:selectionLines(root,pool,cases)} : undefined
  const result = await run(home,root,cases,f,scope,selection)
  if (!result.ok) process.exitCode = 1
  return {...info,...result}
}

function print(p) {
  if (p.added || p.changed) return console.log(p.file,(p.added??p.changed).join(', '))
  console.log(p.root)
  if (p.error) return console.error(p.error)
  if (p.changeSet?.automatic) console.log('任务变更范围',p.changeSet.files.join(', ') || '空')
  if (p.matched !== undefined) console.log('匹配 '+p.matched+' 条')
  if (p.limits) console.log('计划实跑 '+p.toExecute+' 条 · 缓存命中 '+p.cacheHits+' 条 · 并行上限 '+p.limits.parallel)
  for (const c of (p.cases??[]).slice(0,40)) console.log(c.feature,c.id,c.priority,c.status,c.title,c.reasons.slice(0,2).join(', '),c.issue??'')
  if (p.cases?.length>40) console.log('仅显示前 40 条，可按 --feature / --ac 筛选或用 --json 查看全部')
  for (const r of p.history??p.results??[]) console.log(r.at,r.feature,r.id,r.status,r.ms+'ms',r.cachedFrom?'缓存来源 '+r.cachedFrom:r.detail)
  for (const w of [...(p.warnings??[]),...(p.blocks??[])]) console.log('提示 '+w)
  if (p.unverified?.length) console.log('未自动验证 '+p.unverified.join(', '))
  if (p.file) console.log('回执 '+p.id+' · 实跑 '+p.executed+' 条 · 缓存命中 '+p.cacheHits+' 条 · '+p.ms+' ms · '+p.file)
}
async function main() {
  const {values:f,positionals} = parseArgs({allowPositionals:true,options:{
    all:bool,json:bool,changed:bool,failed:bool,'no-cache':bool,help:bool,input:string,project:multiple,file:multiple,
    run:string,node:string,case:string,ac:string,source:string,feature:string,symbol:string,priority:string,
    status:string,search:string,'max-parallel':string
  }})
  if (f.help) return console.log(usage)
  const cmd = positionals[0]??'list'
  if (!['list','plan','run','history','register','update','deprecate'].includes(cmd) || positionals.length>1) throw Error(usage)
  if ((f.all || f.project?.length>1) && !['list','history'].includes(cmd)) throw Error('一次只处理一个项目')
  const registry = f.all ? readProjectList(home) : {projects:[]}
  const roots = new Map()
  for (const path of [...(f.project??['.']),...registry.projects.map(r=>r.projectRoot)]) roots.set(pathKey(resolve(path)),resolve(path))
  const projects = []
  for (const root of roots.values()) {
    try { projects.push(await handle(cmd,root,{...f})) }
    catch(e) {
      if (!f.all) throw e
      projects.push({root,error:e.message})
      process.exitCode=1
    }
  }
  if (f.json) console.log(JSON.stringify({command:cmd,registryError:registry.error,projects},null,2))
  else {
    if (registry.error) console.error(registry.error)
    projects.forEach(print)
  }
}
main().catch(e=>{
  if (process.argv.includes('--json')) console.log(JSON.stringify({ok:false,error:e.message}))
  else console.error(e.message)
  process.exitCode=2
})
