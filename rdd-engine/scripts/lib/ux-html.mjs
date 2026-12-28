import {createHash} from 'node:crypto'
export const hash = value => createHash('sha256').update(typeof value==='string'?value:JSON.stringify(value)).digest('hex')
export function guard(ok,code,message,details){
  if(!ok) throw Object.assign(new Error(message),{code:'UX_'+code,details})
}
export function key(value){
  guard(typeof value==='string' && /^[a-z0-9][a-z0-9_-]{0,79}$/.test(value) && !/^(con|prn|aux|nul|com\d|lpt\d|constructor)$/.test(value),'INVALID_ID','Invalid page, region or branch ID: '+value)
  return value
}
function split(html){
  const parts=new Map()
  const shell=html.replace(/<!-- ux:([a-z0-9_-]+) -->([\s\S]*?)<!-- \/ux -->/g,(_,id,body)=>{
    guard(!parts.has(key(id)) && !body.includes('<!-- ux:'),'REGION','Duplicate or nested region '+id)
    parts.set(id,body)
    return '<!-- slot:'+id+' -->'
  })
  guard(!shell.includes('<!-- ux:') && !shell.includes('<!-- /ux -->') && !html.includes('<!-- slot:'),'REGION','Malformed region markers')
  return {shell,parts}
}
export function checkRegions(base,html,editable){
  if(!editable||editable[0]==='whole')return
  const before=split(base),after=split(html)
  for(const id of editable)guard(before.parts.has(id),'REPLICA_REGION','Missing source region '+id)
  guard(before.shell===after.shell,'REPLICA_REGION','Changed page outside editable regions')
  for(const [id,value] of before.parts){
    guard(editable.includes(id)||after.parts.get(id)===value,'REPLICA_REGION','Changed read-only region '+id)
  }
}
export function mergePage(base,current,incoming,level,page){
  if(current===base || current===incoming) return incoming
  if(incoming===base) return current
  const fail=area=>guard(false,'MERGE_'+level+'_CONFLICT','Review competing changes to '+page+'/'+area,{page,area,level,base:hash(base),current:hash(current),incoming:hash(incoming)})
  const [a,b,c]=[base,current,incoming].map(split)
  if(a.shell!==b.shell || a.shell!==c.shell) fail('layout')
  return a.shell.replace(/<!-- slot:([a-z0-9_-]+) -->/g,(_,id)=>{
    const [before,left,right]=[a,b,c].map(v=>v.parts.get(id))
    if(left!==before && right!==before && left!==right) fail(id)
    return '<!-- ux:'+id+' -->'+(right===before?left:right)+'<!-- /ux -->'
  })
}
const policy='<meta http-equiv="Content-Security-Policy" content="default-src &#39;none&#39;; img-src data:; font-src data:; media-src data:; style-src &#39;unsafe-inline&#39;; script-src &#39;unsafe-inline&#39;; base-uri &#39;none&#39;; form-action &#39;none&#39;">'
export function compose(pages,targets,graph={},partial=false){
  const views={}
  const expand=(html,stack)=>html.replace(/<!-- shared:([a-z0-9_-]+) -->/g,(_,id)=>{
    const ref='shared/'+key(id)
    if(partial&&!Object.hasOwn(pages,ref))return '<!-- pending '+ref+' -->'
    guard(Object.hasOwn(pages,ref) && !stack.includes(ref),'DEPENDENCY','Unresolved or circular '+ref)
    return expand(pages[ref],[...stack,ref])
  })
  for(const [id,html] of Object.entries(pages)){
    split(html)
    const expanded=expand(html,[id])
    if(id.startsWith('shared/')) continue
    const urls=[...expanded.matchAll(/(?:\s(?:src|poster|href)\s*=\s*|url\(\s*)["']?([^\s"')>]+)/gi)]
    guard(/<html\b/i.test(html) && /<body\b/i.test(html) && urls.every(m=>/^(data:|#)/i.test(m[1])) && !/@import\b|<(?:iframe|object|embed|base)\b|\ssrcset\s*=/i.test(expanded),'RESOURCE','Use complete self-contained HTML, inline styles and data: assets in '+id)
    const runtime='<script>('+connect.toString()+')('+encode(graph.links?.filter(l=>l.kind!=='mount')||[])+')</script>'
    views[id]='<!doctype html><meta charset="utf-8">'+policy+runtime+expanded.replace(/<!doctype[^>]*>/i,'')
  }
  const entry=graph.entry||targets[0]?.view
  guard(Object.hasOwn(views,entry),'FINAL_ENTRY_INVALID','Missing entry page '+entry)
  const final='<!doctype html><html lang="zh"><meta charset="utf-8"><title>交互原型</title>'+
    '<style>body{margin:0}iframe{display:block;width:100%;height:100vh;border:none}iframe[hidden]{display:none}</style>'+
    '<body><script>('+navigate.toString()+')('+encode(views)+','+encode(entry)+')</script></body></html>'
  return {final,views,links:graph.links||[]}
}

const encode=obj=>JSON.stringify(obj).replaceAll('<','\\u003c')
// Code below is embedded verbatim. Keep the sandbox opaque. Retain each visited
// frame so that a return trip preserves form values, scroll and local state.
function navigate(pages,entry){
  const frames=new Map()
  function show(){
    const route=location.hash.slice(1)
    const id=Object.hasOwn(pages,route)?route:entry
    for(const frame of frames.values())frame.hidden=true
    if(!frames.has(id)){
      const frame=document.createElement('iframe')
      frame.title=id
      frame.sandbox='allow-scripts'
      frame.srcdoc=pages[id]
      frames.set(id,frame)
      document.body.append(frame)
    }
    frames.get(id).hidden=false
    document.body.dataset.route=id
  }
  addEventListener('hashchange',show)
  addEventListener('message',e=>{
    const from=frames.get(document.body.dataset.route)
    if(from?.contentWindow===e.source&&typeof e.data==='string'&&Object.hasOwn(pages,e.data))location.hash=e.data
  })
  show()
}

function connect(links){
  document.addEventListener('click',e=>{
    const source=e.target.closest('[data-ux-emit]')
    if(!source||source.matches(':disabled,[aria-disabled=true]')||e.defaultPrevented)return
    const link=links.find(l=>l.id===source.dataset.uxEmit)
    if(!link)return
    e.preventDefault()
    if(link.kind==='route')parent.postMessage(link.to,'*')
    else{
      const receiver=document.querySelector('[data-ux-on="'+link.id+'"]')
      if(!receiver)throw Error('Missing receiver '+link.id)
      receiver.dispatchEvent(new CustomEvent('ux:'+link.id,{bubbles:true,detail:{source,data:source.dataset}}))
    }
  })
}
