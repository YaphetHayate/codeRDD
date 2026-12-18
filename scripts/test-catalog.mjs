// Read-only case catalog and scope preview. No suite is executed.
import { readFileSync, readdirSync, statSync } from 'node:fs'
import { join, resolve, relative, isAbsolute, sep } from 'node:path'
import { parseArgs } from 'node:util'
import { readProjectList, resolveUserRoot } from '../rdd-engine/dashboard/lib/project-list.mjs'

const string = { type: 'string' }
const bool = { type: 'boolean' }
const { values: v } = parseArgs({ options: {
  all: bool, json: bool, help: bool, project: { ...string, multiple: true },
  file: { ...string, multiple: true }, feature: string, ac: string, case: string,
  search: string
}})
if (v.help) {
  console.log('node scripts/test-catalog.mjs [--all | --project DIR ...] [--file PATH ...] [--feature NAME] [--ac ID] [--case ID] [--search TEXT] [--json]\n默认当前项目，--all 加入 Dashboard 已登记项目。多个文件取并集，其他条件取交集。仅预览，不启动任何测试。')
  process.exit(0)
}
const norm = s => String(s ?? '').replaceAll('\\','/').replace(/^\.\//,'')
const key = s => process.platform === 'win32' ? norm(s).toLowerCase() : norm(s)
const unique = items => [...new Set(items)]
const list = a => Array.isArray(a) ? a : []
const registry = v.all ? readProjectList(resolveUserRoot()) : { projects: [] }
const roots = new Map()
for (const path of [...(v.project ?? ['.']), ...registry.projects.map(p => p.projectRoot)]) {
  roots.set(key(resolve(path)),resolve(path))
}

function preview(root) {
  const warnings = []
  const dir = join(root,'.rdd','tests')
  function read(file) {
    try { return JSON.parse(readFileSync(file,'utf8').replace(/^\uFEFF/,'')) }
    catch(e) { warnings.push(relative(root,file) + ' ' + (e.code ?? e.message)); return {} }
  }
  const index = new Map(list(read(join(dir,'index.json'))?.features).filter(f => f?.feature).map(f => [f.feature,f]))
  const names = new Set(index.keys())
  try {
    for (const d of readdirSync(dir,{withFileTypes:true})) {
      if (d.isDirectory() && readdirSync(join(dir,d.name)).includes('cases.json')) names.add(d.name)
    }
  } catch(e) { warnings.push('读取用例目录失败 ' + e.code) }
  const files = (v.file ?? []).map(f => key(relative(root,resolve(root,f))))
  const selected = [], affected = [], indexHits = new Set(), groups = new Map()
  let active = 0
  for (const name of names) {
    if (typeof name !== 'string' || !name || /[\\/:]/.test(name) || name === '..' || name === '.') {
      warnings.push('无效功能目录名'); continue
    }
    const entry = index.get(name)
    const lib = read(join(dir,name,'cases.json')) ?? {}
    const cases = list(lib.cases).filter(c => c?.status === 'active')
    active += cases.length
    if (v.feature && name !== v.feature) continue
    const indexed = list(entry?.relatedCode).some(p => files.includes(key(p)))
    if (indexed) for (const p of list(entry.testCode)) indexHits.add(key(p))
    const hits = unique([...list(entry?.relatedCode),...list(lib.relatedCode)].filter(p => files.includes(key(p))))
    if (files.length && !hits.length) continue
    affected.push(name)
    if (!entry) warnings.push(name + ' 未收录在 index.json')
    else if (['relatedCode','testCode'].some(field => JSON.stringify(unique(list(entry[field]).map(key)).sort()) !== JSON.stringify(unique(list(lib[field]).map(key)).sort()))) {
      warnings.push(name + ' 的索引与用例库文件映射不一致')
    }
    for (const c of cases) {
      // A reference locates source only. Class::method is not necessarily an executable filter.
      const ref = typeof c.codeRef === 'string' ? norm(c.codeRef).split('::')[0].replace(/:\d+(?:-\d+)?$/,'').trim() : ''
      const path = resolve(root,ref)
      const rel = relative(root,path)
      let suite = null
      if (ref && !isAbsolute(ref) && !isAbsolute(rel) && rel !== '..' && !rel.startsWith('..'+sep)) {
        try { if (statSync(path).isFile()) suite = norm(rel) } catch {}
      }
      if (suite) groups.set(key(suite),(groups.get(key(suite)) ?? 0)+1)
      if (v.case && c.id !== v.case) continue
      if (v.ac && ![c.acceptance].flat().includes(v.ac)) continue
      if (v.search && ![name,c.id,c.title,c.acceptance,c.expected,c.codeRef].join(' ').toLowerCase().includes(v.search.toLowerCase())) continue
      selected.push({feature:name,id:c.id,title:c.title,priority:c.priority,acceptance:c.acceptance,
        codeRef:c.codeRef,suite, matchedFiles:hits})
    }
  }
  const suites = new Map()
  for (const c of selected) {
    if (!c.suite) continue
    const k = key(c.suite)
    if (!suites.has(k)) suites.set(k,{path:c.suite,selected:0,linkedInScope:groups.get(k),exactSelection:'unknown'})
    suites.get(k).selected++
  }
  const gaps = selected.filter(c => !c.suite).length
  const blocks = []
  if (!selected.length) blocks.push('无匹配，请检查映射或筛选条件')
  if (gaps) blocks.push(gaps+' 条用例缺少可定位的文件')
  return {root,features:names.size,active,affected,indexScriptCount:files.length?indexHits.size:null,
    matched:selected.length,suites:[...suites.values()],gaps,blocks,warnings,cases:selected}
}
const projects = [...roots.values()].map(preview)
if (v.json) console.log(JSON.stringify({mode:'preview',registryError:registry.error ?? null,projects},null,2))
else {
  if (registry.error) console.error(registry.error)
  for (const p of projects) {
    console.log('\n'+p.root+'  '+p.features+' 个功能 / '+p.active+' 条 active')
    console.log('范围内功能 '+p.affected.length+' · 匹配 '+p.matched+' 条 · 定位到 '+p.suites.length+' 个文件 · 未定位 '+p.gaps+' 条')
    if (p.indexScriptCount !== null) console.log('按文件查总索引命中 '+p.indexScriptCount+' 个测试文件')
    for (const c of p.cases.slice(0,8)) console.log('  '+[c.feature,c.id,c.priority,c.acceptance,c.title,c.codeRef].join('  '))
    if (p.matched > 8) console.log('  … 用 --json 查看全部')
    for (const s of p.suites.slice(0,6)) console.log('  '+s.path+'  选中 '+s.selected+' / 范围内关联 '+s.linkedInScope)
    for (const b of p.blocks) console.log('待处理  '+b)
    for (const w of p.warnings.slice(0,5)) console.log('注意  '+w)
  }
  console.log('\n仅预览，文件定位不代表可单跑，未执行测试。')
}
