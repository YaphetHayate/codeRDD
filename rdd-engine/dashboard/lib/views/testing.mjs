import { basename, dirname } from 'node:path'
import { renderLayout } from '../layout.mjs'
import { esc, num, dateTime, percent } from '../format.mjs'
import { catalog, select, pathKey } from '../../../scripts/testing/catalog.mjs'
import { history } from '../../../scripts/testing/store.mjs'

const statuses = {ready:'已绑定',manual:'手工',legacy:'未绑定',invalid:'映射异常',deprecated:'已废弃'}
const outcomes = {passed:'通过',failed:'失败',timeout:'超时',error:'运行错误',unconfirmed:'未确认'}
const pageSize = 25
const badge = (text,kind='')=>'<span class="tc-tag '+esc(kind)+'">'+esc(text)+'</span>'

function filters(q) {
  function field(name,label,placeholder) {
    return '<label>'+label+'<input name="'+name+'" placeholder="'+placeholder+'" value="'+esc(q.get(name))+'"></label>'
  }
  function dropdown(name,label,items) {
    return '<label>'+label+'<select name="'+name+'">'+Object.entries(items).map(([k,v])=>
      '<option value="'+esc(k)+'"'+(q.get(name)===k?' selected':'')+'>'+esc(v)+'</option>').join('')+'</select></label>'
  }
  return '<form class="tc-form" action="/testing">'+
    '<input type="hidden" name="view" value="catalog"><input type="hidden" name="scope" value="'+(q.get('scope')==='all'?'all':'')+'">'+
    field('search','关键词','编号、标题、功能或预期结果')+
    dropdown('status','用例状态',{'':'全部有效',...statuses})+
    dropdown('priority','优先级',{'':'不限',P0:'P0',P1:'P1',P2:'P2'})+
    field('file','变更文件','项目相对路径')+field('symbol','函数或类','精确名称')+
    field('ac','验收标准','例如 OD-AC-1')+
    '<div><button class="btn btn-primary" type="submit">查询用例</button> <a href="/testing?view=catalog'+(q.get('scope')==='all'?'&amp;scope=all':'')+'">重置</a></div></form>'
}

function details(c) {
  const e = c.execution
  const line = (title,v) => !v ? '' : '<dt>'+title+'</dt><dd>'+esc(v)+'</dd>'
  const cmd = c.status==='ready' ? 'rdd-test run --feature '+c.feature+' --case '+c.id : ''
  return '<details class="tc-case"><summary><span>'+badge(c.priority)+' <code>'+esc(c.id)+'</code></span>'+
    '<span><b>'+esc(c.title)+'</b><small>'+esc([basename(c.root),c.feature,c.acceptance].filter(Boolean).join('  /  '))+'</small></span>'+
    badge(statuses[c.status],c.status)+(c.last?badge(outcomes[c.last.status],c.last.status):badge('未运行'))+'</summary>'+
    '<dl>'+line('项目',c.root)+line('选中依据',c.reasons.join(' · '))+line('关联代码',c.targets.map(t=>[t.file,t.symbol].filter(Boolean).join('#')).join(' · '))+
    line('操作步骤',c.steps.join('\n'))+line('预期结果',c.expected)+line('来源变更',c.sourceChange)+
    line('执行入口',e?[e.runner,e.file,e.selector].filter(Boolean).join(' · '):c.codeRef)+line('诊断',c.issue)+
    line('在项目根目录运行',cmd)+line('最近一次',c.last && c.last.at+' · '+c.last.ms+' ms')+
    line('缓存来源回执',c.last?.cachedFrom)+line('失败摘要',c.last?.detail)+'</dl></details>'
}

function queryProjects(input,listed,q) {
  const home = listed.path ? dirname(dirname(listed.path)) : null
  const roots = new Map([[pathKey(input.projectRoot),input.projectRoot]])
  if (q.get('scope')==='all') for (const {projectRoot} of listed.projects) roots.set(pathKey(projectRoot),projectRoot)
  const warnings = listed.error?[listed.error]:[], rows=[], runs=[]
  const filter = Object.fromEntries(q)
  filter.file = q.get('file')?[q.get('file')]:[]
  delete filter.changed
  for (const root of roots.values()) {
    try {
      const data = catalog(root)
      warnings.push(...data.warnings.map(w=>basename(root)+' · '+w))
      const titles = new Map(data.cases.map(c=>[c.feature+'/'+c.id,c.title]))
      const latest = new Map()
      try {
        for (const r of history(home,root,warnings)) {
          const k = r.feature+'/'+r.id
          if (!latest.has(k)) latest.set(k,r)
          runs.push({...r,root,title:r.title||titles.get(k)})
        }
      } catch { warnings.push(basename(root)+' · 无法读取运行历史') }
      for (const c of select(data,filter)) rows.push({...c,root,last:latest.get(c.feature+'/'+c.id)})
    } catch(e) { warnings.push(basename(root)+' · '+e.message) }
  }
  return {rows,runs,warnings,count:roots.size}
}

function url(q,changes) {
  const params = new URLSearchParams(q)
  for (const [key,value] of Object.entries(changes)) {
    if (value) params.set(key,value)
    else params.delete(key)
  }
  return '/testing?'+esc(params)
}

function choices(q,key,items,reset={}) {
  return '<div class="tc-choices">'+Object.entries(items).map(([value,label])=>
    '<a href="'+url(q,{...reset,[key]:value})+'"'+((q.get(key)||'')===value?' aria-current="true"':'')+'>'+esc(label)+'</a>'
  ).join('')+'</div>'
}

function paginate(q,key,items,size,render,empty) {
  const total = Math.max(1,Math.ceil(items.length/size))
  const page = Math.min(total,Math.max(1,parseInt(q.get(key),10)||1))
  const link = (n,label)=>n<1||n>total?'':'<a class="btn" href="'+url(q,{[key]:n})+'">'+label+'</a>'
  const nav = total>1?'<nav class="tc-pages">'+link(page-1,'上一页')+page+' / '+total+link(page+1,'下一页')+'</nav>':''
  return (items.slice((page-1)*size,page*size).map(render).join('') || '<p class="tc-empty">'+empty+'</p>')+nav
}

function duration(ms) {
  if (!Number.isFinite(ms) || ms<0) return '—'
  return ms<1000 ? num(ms)+' ms' : ms<60000 ? num(Math.round(ms/10)/100)+' 秒' :
    num(Math.floor(ms/60000))+' 分 '+Math.floor(ms%60000/1000)+' 秒'
}

const reused = r=>Boolean(r.cachedFrom) && r.status==='passed'
const who = r=>typeof r.scope==='string' ? r.scope.split('/').at(-1) : '本地'
const keyOf = (r,receipt)=>JSON.stringify([r.root,receipt,r.feature,r.id])

// Count selection once per complete batch, even if it contains many cached rows.
function summarize(runs) {
  const batches = new Map()
  let hits=0, savedMs=0, timed=0, failed=0
  for (const r of runs) {
    if (reused(r)) {
      hits++
      if (Number.isFinite(r.source?.ms) && r.source.ms>=0) {
        savedMs+=r.source.ms
        timed++
      }
    }
    if (r.status!=='passed') failed++
    if (!r.receipt) continue
    const key=JSON.stringify([r.root,r.receipt])
    if (!batches.has(key)) batches.set(key,[])
    batches.get(key).push(r)
  }
  let eligible=0, selected=0, measured=0, lineBatches=0, skippedLines=0
  for (const rows of batches.values()) {
    const s=rows[0].selection
    if (!Number.isSafeInteger(s?.eligible) || s.selected!==rows.length || s.eligible<s.selected ||
        rows.some(r=>r.selection?.eligible!==s.eligible || r.selection?.selected!==s.selected)) continue
    eligible+=s.eligible
    selected+=s.selected
    measured++
    if (Number.isSafeInteger(s.skippedLines) && s.skippedLines>=0 &&
        rows.every(r=>r.selection.skippedLines===s.skippedLines)) {
      skippedLines+=s.skippedLines
      lineBatches++
    }
  }
  return {hits,savedMs,timed,failed,eligible,selected,measured,lineBatches,skippedLines}
}

function benefits(runs,stats) {
  const {hits,savedMs,timed,failed,eligible,selected,measured,lineBatches,skippedLines}=stats
  const card=(label,value,sub,tone,bar)=>'<div class="tc-stat '+tone+'"><span>'+label+'</span><strong>'+value+
    '</strong><small>'+sub+'</small>'+(bar===undefined?'':'<progress aria-label="'+label+'占比" max="1" value="'+bar+'"></progress>')+'</div>'
  const actual=runs.length-hits
  const ratio=(n,d)=>d?percent(100*n/d):'—'
  return '<section class="panel tc-stats" aria-label="测试收益">'+
    card('实际执行',num(actual)+' 次',num(actual-failed)+' 通过 · '+num(failed)+' 未通过','real',runs.length?actual/runs.length:0)+
    card('直接复用',num(hits)+' 次','复用率 '+ratio(hits,runs.length)+(timed?' · 约省 '+duration(savedMs):''),'reuse',runs.length?hits/runs.length:0)+
    card('精准检索少跑的测试代码',lineBatches?'约 '+num(skippedLines)+' 行':'—',measured?
      '筛掉 '+num(eligible-selected)+' 条用例 · 占 '+ratio(eligible-selected,eligible):'暂无带检索范围的批次',
      'recall',measured?1-selected/eligible:0)+'</section>'+
    '<details class="tc-method"><summary>统计口径 · '+num(measured)+' 个检索批次中有 '+num(lineBatches)+' 个可估算行数</summary>'+
    '<p>按批次累加测试源码非空行。整份未选脚本只计一次，共用脚本只计可识别且未命中的独立函数。复用的用例也算命中。旧记录或无法定位代码的批次只统计用例条数。进度条表示筛掉的用例比例。</p>'+
    '<p>每条用例每批计一次。复用率按复用次数占全部结果的比例计算。估算耗时累加 '+num(timed)+' 条可追溯的原始实跑耗时，并行执行时与实际等待时间有差异。</p>'+
    '<p>按文件、符号、验收项或来源需求检索时，用同范围可执行数减去命中数，逐批累加。命中数含复用。手选编号、失败重跑、无基线或记录不完整的批次不计入检索收益。</p></details>'
}

function activity(r) {
  const cached=reused(r)
  const line=(title,value)=>value?'<dt>'+title+'</dt><dd>'+esc(value)+'</dd>':''
  const origin=r.source
  const s=r.selection
  const stamp=dateTime(r.at)+':'+r.at.slice(17,19)
  const sourceLabel=origin ? who(origin)+' · '+dateTime(origin.at)+' UTC · '+duration(origin.ms) : ''
  return '<details class="tc-case tc-run"><summary>'+
    '<span class="tc-name"><b>'+esc(r.title||r.id)+'</b><small>'+esc([r.id,r.feature,basename(r.root),who(r)].join(' · '))+'</small></span>'+
    '<span class="tc-how">'+badge(cached?'直接复用':'实跑',cached?'reuse':'real')+'</span>'+
    badge(outcomes[r.status],r.status)+
    '<span class="tc-cost">'+(cached?(origin?'约省 '+duration(origin.ms):'免执行'):duration(r.ms))+'</span>'+
    '<time title="'+esc(stamp)+' UTC">'+esc(stamp.slice(5))+'</time></summary><dl>'+
    line('项目',r.root)+line('节点',r.scope)+line('选中依据',Array.isArray(r.reasons)?r.reasons.join(' · '):'')+
    line('本批检索',Number.isSafeInteger(s?.eligible)&&Number.isSafeInteger(s.selected)&&s.eligible>=s.selected?
      num(s.eligible)+' 条可执行 → '+num(s.selected)+' 条命中'+
      (Number.isSafeInteger(s.skippedLines)&&s.skippedLines>=0?' · 估计少跑 '+num(s.skippedLines)+' 行测试代码':' · 行数未知'):'')+
    line('原始实跑',sourceLabel)+line('复用来源回执',r.cachedFrom)+line('本次回执',r.receipt)+
    line('执行入口',[r.execution?.file,r.execution?.selector].filter(Boolean).join(' · '))+line('失败摘要',r.detail)+
    '</dl></details>'
}

function timeline(q,runs,now) {
  const days=q.get('period')==='all'?0:q.get('period')==='month'?30:7
  const cutoff=Date.parse(now||new Date().toISOString())-days*86400000
  const sources=new Map()
  for (const r of runs) if (r.receipt && !r.cachedFrom && r.status==='passed') sources.set(keyOf(r,r.receipt),r)
  const recent=runs.filter(r=>!days || Date.parse(r.at)>=cutoff).sort((a,b)=>b.at.localeCompare(a.at))
  for (const r of recent) if (reused(r)) r.source=sources.get(keyOf(r,r.cachedFrom))
  const stats=summarize(recent)
  const mode=q.get('show')
  const shown=recent.filter(r=>mode==='cached'?reused(r):mode==='real'?!reused(r):mode==='failed'?r.status!=='passed':true)
  const tabs=choices(q,'show',{'':'全部 '+num(recent.length),real:'实跑 '+num(recent.length-stats.hits),
    cached:'复用 '+num(stats.hits),failed:'未通过 '+num(stats.failed)},{historyPage:null})
  const empty=!runs.length?'还没有运行记录。通过 rdd-test run 执行后，这里会显示每条用例的结果。':
    !recent.length?'这段时间没有运行记录。<a href="'+url(q,{period:'all',historyPage:null})+'">查看全部时间</a>':'没有符合当前筛选的记录。'
  return benefits(recent,stats)+'<section class="panel tc-list"><div class="tc-head"><h2>近期运行</h2>'+tabs+'</div>'+
    (shown.length?'<div class="tc-columns"><span>用例 / 项目 / 角色</span><span>方式</span><span>结果</span><span>耗时</span><span>完成时间 · UTC</span></div>':'')+
    paginate(q,'historyPage',shown,12,activity,empty)+'</section>'
}

export function renderTesting(input,listed,q) {
  const {rows,runs,warnings,count} = queryProjects(input,listed,q)
  const directory=q.get('view')==='catalog'||['search','status','priority','file','symbol','ac','page','feature','case'].some(k=>q.get(k))
  const options=choices(q,'scope',{'':'当前项目',all:'本机所有项目'},{page:null,historyPage:null})
  const tab=(label,active,target)=>'<a href="'+target+'"'+(active?' aria-current="page"':'')+'>'+label+'</a>'
  const base=q.get('scope')==='all'?'/testing?scope=all':'/testing'
  const top='<header class="domain-head"><div class="tc-toolbar"><h1>测试中心</h1>'+options+'</div></header>'+
    '<div class="tc-toolbar"><nav class="tc-tabs">'+tab('运行与收益',!directory,base)+
    tab('用例目录',directory,base+(base.includes('?')?'&amp;':'?')+'view=catalog')+'</nav>'+
    (directory?'':choices(q,'period',{'':'近 7 天',month:'近 30 天',all:'全部时间'},{historyPage:null}))+'</div>'
  const library=()=>filters(q)+'<section class="panel tc-list"><div class="tc-head"><h2>用例目录</h2><span>'+
    num(count)+' 个项目 · '+num(rows.length)+' 条匹配 · '+num(rows.filter(c=>c.status==='ready').length)+' 条可执行 · '+
    num(rows.filter(c=>c.last && c.last.status!=='passed').length)+' 条最近未通过</span></div>'+
    paginate(q,'page',rows,pageSize,details,'没有匹配用例。检查筛选条件，或用 rdd-test register 登记首批用例。')+'</section>'
  const body='<div class="tc">'+top+(directory?library():timeline(q,runs,input.generatedAt))+
    (warnings.length?'<details class="panel tc-note"><summary>数据提示 · '+warnings.length+'</summary><ul>'+warnings.map(w=>'<li>'+esc(w)+'</li>').join('')+'</ul></details>':'')+'</div>'
  return renderLayout({title:'测试中心',activeKey:'testing',counts:input.counts,options:input,body})
}
