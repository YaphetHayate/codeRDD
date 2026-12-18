import { readdirSync, readFileSync, realpathSync, statSync } from 'node:fs'
import { isAbsolute, join, relative, resolve, sep } from 'node:path'
import { execFileSync } from 'node:child_process'
import { createHash } from 'node:crypto'

export const pathKey = s => process.platform === 'win32' ? s.toLowerCase() : s
export const read = path => JSON.parse(readFileSync(path,'utf8').replace(/^\uFEFF/,''))
const array = a => Array.isArray(a) ? a : []
const validName = s => typeof s === 'string' && /^[\p{L}\p{N}_][\p{L}\p{N}_.-]*$/u.test(s)
const text = s => typeof s === 'string' && s.trim().length > 0
const ext = { node: /\.(mjs|cjs|js)$/, powershell: /\.ps1$/, python: /\.py$/, pytest: /\.py$/ }
const pytestSelector = /^(?:[\p{L}_][\p{L}\p{N}_]*::)*test[\p{L}\p{N}_]*(?:\[[^\r\n\0]+\])?$/u

// Explicit bindings (including manual) always win. Never infer from file:line.
export function pytestRef(codeRef) {
  if (!text(codeRef)) return
  const [file,...parts] = codeRef.split('::')
  const selector = parts.join('::')
  if (ext.pytest.test(file) && pytestSelector.test(selector))
    return {runner:'pytest',file,selector}
}

export function local(root, file) {
  if (!text(file) || isAbsolute(file) || /[:\0]/.test(file)) return null
  const name = relative(root,resolve(root,file))
  return !name || name === '..' || name.startsWith('..'+sep) || isAbsolute(name)
    ? null : name.split(sep).join('/')
}

export function present(root, file) {
  const rel = local(root,file)
  if (!rel) return false
  try {
    const full = realpathSync.native(join(root,rel))
    const base = realpathSync.native(root)
    return !!local(base,relative(base,full)) && statSync(full).isFile()
  } catch { return false }
}

export function validate(root,c) {
  if (!validName(c.id) || !text(c.title) || !['P0','P1','P2'].includes(c.priority)) return '编号、标题或优先级无效'
  if (!text(c.acceptance) || !text(c.expected) || !array(c.steps).length || !c.steps.every(text)) return '缺少验收标准、步骤或预期结果'
  if (!array(c.targets).length || c.targets.some(t => !local(root,t?.file) ||
      (t.symbol !== undefined && !text(t.symbol)))) return '缺少有效的代码映射 targets'
  if (c.cache != null && c.cache !== false) {
    const {inputs,env=[]} = c.cache
    if (!Array.isArray(inputs) || inputs.some(path=>!local(root,path)) ||
        !Array.isArray(env) || env.some(name=>typeof name!=='string' || !/^[A-Za-z_]\w*$/.test(name)) ||
        Object.keys(c.cache).some(k=>!['inputs','env'].includes(k)) || c.execution?.runner==='manual')
      return 'cache 只适用于确定性自动化用例，请明确列出 inputs 相对文件路径和可选 env 变量名'
  }
  if (c.execution?.runner === 'manual') return array(c.steps).length ? null : '手工用例缺少步骤'
  const {runner,file,selector} = c.execution ?? pytestRef(c.codeRef) ?? {}
  const valid = runner==='pytest' ? text(selector) && pytestSelector.test(selector) : validName(selector)
  if (!Object.hasOwn(ext,runner) || !ext[runner].test(file) || !valid) return '需要有效的执行器、文件和独立选择器'
  if (!present(root,file)) return '脚本不存在或超出项目'
  return null
}

function featureFiles(dir,warnings) {
  try { return readdirSync(dir,{withFileTypes:true}).filter(x => x.isDirectory() && validName(x.name)).map(x=>x.name) }
  catch(e) { warnings.push('无法读取 .rdd/tests · '+e.code); return [] }
}

function load(root,file,warnings) {
  if (!present(root,file)) return null
  try { return read(join(root,file)) }
  catch { warnings.push(file+' JSON 格式错误'); return null }
}

function row(root,name,c,related,duplicates) {
  // A legacy feature-wide mapping does not identify the inputs of a single test.
  const cache = c.targets?.length && c.cache || undefined
  const definition = cache ? createHash('sha256').update(JSON.stringify(c)).digest('hex') : undefined
  const inferred = !c.execution && pytestRef(c.codeRef)
  if (inferred) {
    const targets = c.targets ?? (related.length ? related : [inferred.file]).map(file=>({file}))
    c = {...c,execution:inferred,targets}
  }
  const legacy = !c.execution && !c.targets
  const issue = duplicates.has(c.id) ? '重复编号' : legacy ? '未登记执行映射' : validate(root,c)
  const status = c.status === 'deprecated' ? 'deprecated' : issue ? legacy ? 'legacy' : 'invalid'
    : c.execution.runner === 'manual' ? 'manual' : 'ready'
  const targets = legacy ? related.map(file=>({file})) : array(c.targets).filter(t=>text(t?.file))
  return {feature:name,id:c.id,title:c.title,priority:c.priority,acceptance:c.acceptance,
    sourceChange:c.sourceChange,expected:c.expected,steps:array(c.steps),codeRef:c.codeRef,
    targets,execution:c.execution,status,issue,kind:c.type,cache,definition}
}

export function catalog(root) {
  const warnings = [], cases = []
  const index = load(root,'.rdd/tests/index.json',warnings)
  const entries = new Map(array(index?.features).filter(x=>x?.feature).map(x=>[x.feature,x]))
  const names = featureFiles(join(root,'.rdd/tests'),warnings)
  for (const name of names) {
    const lib = load(root,'.rdd/tests/'+name+'/cases.json',warnings)
    if (!lib) {
      if (entries.has(name)) warnings.push(name+' 缺少用例库')
      continue
    }
    if (lib.feature !== name || !Array.isArray(lib.cases)) {
      warnings.push(name+' 功能名或用例列表不符')
      continue
    }
    const entry = entries.get(name)
    if (!entry) warnings.push(name+' 未登记到总索引')
    const related = [...new Set([...array(lib.relatedCode),...array(entry?.relatedCode)].filter(text))]
    const ids = new Set(), duplicates = new Set()
    for (const c of lib.cases) {
      if (ids.has(c?.id)) duplicates.add(c?.id)
      ids.add(c?.id)
    }
    for (const c of lib.cases) {
      if (!c?.id || !['active','deprecated'].includes(c.status)) {
        warnings.push(name+' 存在无编号或状态异常的记录')
        continue
      }
      cases.push(row(root,name,c,related,duplicates))
    }
  }
  for (const name of entries.keys()) if (!names.includes(name)) warnings.push(name+' 索引无对应目录')
  return {root,cases,warnings}
}

export function changes(root) {
  const git = args => execFileSync('git',args,{cwd:root,encoding:'utf8',windowsHide:true,
    stdio:['ignore','pipe','pipe'],maxBuffer:16*1024*1024}).split('\0').filter(Boolean)
  return [...new Set([...git(['diff','--relative','--no-renames','--name-only','-z','HEAD','--','.']),
    ...git(['ls-files','--others','--exclude-standard','-z','--','.'])])]
}

export function select(data, f = {}) {
  const files = new Set(array(f.file).map(value => {
    const rel = local(data.root,value)
    if (!rel) throw Error('需要项目相对路径 '+value)
    return pathKey(rel)
  }))
  const matches = p => text(p) && files.has(pathKey(local(data.root,p) ?? ''))
  const search = String(f.search ?? '').trim().toLowerCase()
  const result = []
  for (const c of data.cases) {
    if (f.status ? f.status !== c.status : c.status === 'deprecated') continue
    if (f.source && f.source !== c.sourceChange || f.feature && f.feature !== c.feature || f.case && f.case !== c.id ||
        f.ac && ![c.acceptance].flat().includes(f.ac) || f.priority && c.priority !== f.priority) continue
    const reasons = []
    for (const t of c.targets) {
      if ((files.size && !matches(t.file)) || (f.symbol && t.symbol !== f.symbol)) continue
      if (files.size || f.symbol) reasons.push((c.status === 'legacy' ? '功能关联 ' : '覆盖 ')+t.file+(t.symbol?'#'+t.symbol:''))
    }
    if (!f.symbol && matches(c.execution?.file)) reasons.push('测试脚本变更 '+c.execution.file)
    if (!f.symbol) for (const file of array(c.cache?.inputs)) {
      if (matches(file)) reasons.push('测试依赖变更 '+file)
    }
    if ((f.changed || files.size || f.symbol) && !reasons.length) continue
    if (search && !JSON.stringify(c).toLowerCase().includes(search)) continue
    if (f.ac) reasons.push('验收 '+f.ac)
    if (f.source) reasons.push('来源需求 '+c.sourceChange)
    if (!reasons.length) reasons.push([c.feature,c.id,c.priority].join(' / '))
    result.push({...c,reasons})
  }
  return result.sort((a,b)=>Number(b.status==='ready')-Number(a.status==='ready') ||
    String(a.priority).localeCompare(String(b.priority)))
}
