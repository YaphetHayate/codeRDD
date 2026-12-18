import { readFileSync, realpathSync, lstatSync, statSync, readdirSync } from 'node:fs'
import { join, dirname, delimiter, isAbsolute, relative, resolve } from 'node:path'
import { isDeepStrictEqual } from 'node:util'
import { commandFor } from './command.mjs'
import { local, pathKey, present, read } from './catalog.mjs'
import { digest, projectDir, history } from './store.mjs'

export const caseKey = c => c.feature+'/'+c.id
const uuid = /^[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12}$/i
const common = ['.env','.env.test']
const nodeFiles = ['package.json','package-lock.json','pnpm-lock.yaml','yarn.lock','tsconfig.json','node_modules/.package-lock.json']
const pythonFiles = ['conftest.py','pytest.ini','.pytest.ini','pytest.toml','pyproject.toml','tox.ini',
  'setup.cfg','uv.lock','poetry.lock','requirements.txt','.venv/pyvenv.cfg']
const runtimeEnv = ['PATH','TZ','LANG','LC_ALL','NODE_ENV','NODE_OPTIONS','NODE_PATH','VIRTUAL_ENV',
  'PYTHONPATH','PYTHONHOME','PYTHONHASHSEED','PYTEST_PLUGINS','PYTEST_DISABLE_PLUGIN_AUTOLOAD','PSModulePath']

// Do not launch interpreters, plugins or project code during planning or QA verification.
function executable(cmd,cwd) {
  if (isAbsolute(cmd)) return cmd
  if (/[\\/]/.test(cmd)) return resolve(cwd,cmd)
  const dirs=(process.env.PATH??'').split(delimiter)
  if (process.platform==='win32') dirs.unshift(cwd)
  for (const dir of dirs) {
    const path=resolve(cwd,dir,process.platform==='win32' && !/\.exe$/i.test(cmd)?cmd+'.exe':cmd)
    if (statSync(path,{throwIfNoEntry:false})?.isFile()) return path
  }
  throw Error('解释器不可用')
}

function runtime(cmd,cwd,runner) {
  const exe=executable(cmd,cwd)
  const binary=realpathSync.native(exe)
  const stat=statSync(binary,{bigint:true})
  const version=[exe,binary,String(stat.size),String(stat.mtimeNs),String(stat.ctimeNs),process.versions.node]
  if (runner==='python' || runner==='pytest') {
    const prefix=dirname(dirname(exe))
    const paths=new Set([dirname(exe),prefix,dirname(binary),dirname(dirname(binary))])
    for (const path of paths) {
      const cfg=join(path,'pyvenv.cfg')
      if (statSync(cfg,{throwIfNoEntry:false})?.isFile()) version.push(digest(readFileSync(cfg)))
      const lib=join(path,'lib')
      if (!statSync(lib,{throwIfNoEntry:false})?.isDirectory()) continue
      const sites=[join(lib,'site-packages'),...readdirSync(lib).filter(s=>/^python\d+\.\d+$/.test(s))
        .map(s=>join(lib,s,'site-packages'))]
      for (const site of sites) if (statSync(site,{throwIfNoEntry:false})?.isDirectory())
        version.push(site,readdirSync(site).filter(s=>/\.(dist|egg)-info$/i.test(s)).sort())
    }
  }
  return version
}

function inputFiles(root,c) {
  const {runner,file}=c.execution
  const files=new Set([file,...c.targets.map(t=>t.file),...c.cache.inputs])
  const configs=common.concat(runner==='node'?nodeFiles:runner==='powershell'?[]:pythonFiles)
  const dirs=new Set()
  for (const path of files) {
    if (!local(root,path)) throw Error('依赖不可读')
    for (let dir=dirname(resolve(root,path)); !dirs.has(dir); dir=dirname(dir)) {
      dirs.add(dir)
      if (dir===root || dir===dirname(dir)) break
    }
  }
  for (const dir of dirs) for (const name of configs) {
    const path=join(dir,name)
    if (lstatSync(path,{throwIfNoEntry:false})) files.add(relative(root,path))
  }
  return files
}

// Each snapshot has its own memoization. Never reuse file hashes across the run boundary.
export function snapshot(root,cases) {
  const files=new Map(),runtimes=new Map(),prints=new Map()
  const eligible=cases.filter(c=>c.status==='ready' && c.cache && c.definition)
  if (!eligible.length) return prints
  const engine=['cache.mjs','command.mjs','runner.mjs','catalog.mjs','store.mjs','pytest_one.py']
    .map(name=>digest(readFileSync(new URL(name,import.meta.url))))
  for (const c of eligible) {
    try {
      const inputs=[]
      for (const file of inputFiles(root,c)) {
        const rel=local(root,file)
        if (!rel || !present(root,rel)) throw Error('不可用的输入')
        const path=join(root,rel)
        if (!files.has(path)) files.set(path,[realpathSync.native(path),digest(readFileSync(path))])
        inputs.push([rel,...files.get(path)])
      }
      const {cmd,cwd,args,env}=commandFor(root,c)
      const key=JSON.stringify([cmd,cwd,c.execution.runner])
      if (!runtimes.has(key)) runtimes.set(key,runtime(cmd,cwd,c.execution.runner))
      const vars=[...runtimeEnv,...(c.cache.env??[])].map(name=>[name,env[name]])
      const data=[caseKey(c),c.definition,inputs,engine,process.platform,process.arch,runtimes.get(key),cwd,args,vars]
      prints.set(caseKey(c),digest(JSON.stringify(data)))
    } catch { /* Unreadable or ambiguous inputs always require execution. */ }
  }
  return prints
}

// Only the latest real execution can serve as evidence. Never chain cache hits.
export function sources(home,root,rows) {
  const dir=projectDir(home,root)
  const latest=new Map(),receipts=new Map()
  for (const row of rows) {
    if (row.cachedFrom && row.status==='passed') continue
    if (!latest.has(caseKey(row))) latest.set(caseKey(row),row)
  }
  return (c,fingerprint)=>{
    const row=latest.get(caseKey(c))
    if (!fingerprint || row?.fingerprint!==fingerprint || row.status!=='passed' ||
        row.exitCode!==0 || !uuid.test(row.receipt) || row.cachedFrom) return
    try {
      if (!receipts.has(row.receipt)) receipts.set(row.receipt,read(join(dir,'receipts',row.receipt+'.json')))
      const receipt=receipts.get(row.receipt)
      if (receipt.id!==row.receipt || pathKey(receipt.root)!==pathKey(root)) return
      const result=receipt.results.find(r=>caseKey(r)===caseKey(c))
      const evidence={...result,scope:receipt.scope,receipt:receipt.id}
      if (receipt.claimId!==undefined) evidence.claimId=receipt.claimId
      if (result && isDeepStrictEqual(row,evidence)) return row.receipt
    } catch { /* Missing or damaged source receipt. */ }
  }
}

export function cachePlan(home,root,ready,f) {
  const prints=snapshot(root,ready)
  const hits=new Map()
  if (prints.size && !f['no-cache'] && !f.failed) {
    const warnings=[]
    const source=sources(home,root,history(home,root,warnings))
    if (!warnings.length) for (const c of ready) {
      const id=source(c,prints.get(caseKey(c)))
      if (id) hits.set(caseKey(c),id)
    }
  }
  return {prints,hits}
}
