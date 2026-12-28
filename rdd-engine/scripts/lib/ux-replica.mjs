import {compose,guard,hash} from './ux-html.mjs'
import {inspectPage,layoutFields,render,until,withBrowser} from './ux-browser.mjs'

// Executed in a fresh local fixture. Never transfer app scripts, listeners or storage.
function extract({editable,selectors={}}){
  if(document.querySelector('canvas,iframe,object,embed,video,audio,input[type=password],input[type=file]')||
    [...document.querySelectorAll('*')].some(el=>el.shadowRoot)||document.adoptedStyleSheets.length)
    throw Error('Unsupported or private content. Use a sanitized code fixture.')
  const copy=document.documentElement.cloneNode(true)
  const originals=document.documentElement.querySelectorAll('*')
  for(const [i,node] of copy.querySelectorAll('*').entries()){
    const el=originals[i]
    if(el.matches('style,link[rel=stylesheet]')&&el.sheet&&!el.sheet.disabled){
      const style=document.createElement('style')
      style.media=el.media||'all'
      style.textContent=Array.from(el.sheet.cssRules,r=>r.cssText).join('\n')
      node.replaceWith(style)
    }else if(el.matches('script,template,noscript,meta,base,link,style,input[type=hidden]'))node.remove()
    else if(el.matches('input')){
      node.setAttribute('value',el.value)
      node.toggleAttribute('checked',el.checked)
    }else if(el.matches('option'))node.toggleAttribute('selected',el.selected)
    else if(el.matches('textarea'))node.textContent=el.value
  }
  const comments=document.createTreeWalker(copy,NodeFilter.SHOW_COMMENT)
  const remove=[]
  while(comments.nextNode())remove.push(comments.currentNode)
  remove.forEach(c=>c.remove())
  for(const el of [copy,...copy.querySelectorAll('*')]){
    for(const {name,value} of [...el.attributes]){
      if(/^(on|nonce|integrity|srcdoc|action|formaction|ping|autofocus|target)|token|secret|password/i.test(name))el.removeAttribute(name)
      else if(el.matches('a,area')&&name==='href'&&!value.startsWith('#'))el.setAttribute(name,'#')
    }
  }
  const regions=[]
  for(const id of editable){
    if(id==='whole')continue
    const nodes=copy.querySelectorAll(Object.hasOwn(selectors,id)?selectors[id]:'#'+CSS.escape(id))
    const el=nodes[0]
    if(nodes.length!==1||!el.closest('body')||regions.some(n=>n.contains(el)||el.contains(n)))
      throw Error('Expected one non-overlapping body region for '+id)
    regions.push(el)
    el.before(document.createComment(' ux:'+id+' '))
    el.after(document.createComment(' /ux '))
  }
  return '<!doctype html>'+copy.outerHTML
}

export async function buildReplica(view,r){
  const origin=process.env.RDD_UX_ORIGIN
  guard(/^https?:\/\/(?:127\.0\.0\.1|localhost|\[::1\])(?::\d{1,5})?$/i.test(origin),'REPLICA_ORIGIN','Set RDD_UX_ORIGIN to a local test origin')
  const url=new URL(r.route,origin)
  guard(url.origin===new URL(origin).origin,'REPLICA_ORIGIN','Expected a local test route')
  const reference={},layouts={}
  const html=await withBrowser(async({send,evaluate,events,errors})=>{
    const blocked=new Set()
    events.set('Fetch.requestPaused',({requestId,request})=>{
      const target=new URL(request.url)
      const ok=target.protocol==='data:'||target.origin===url.origin&&['GET','HEAD'].includes(request.method)
      if(!ok)blocked.add(target.origin)
      send(ok?'Fetch.continueRequest':'Fetch.failRequest',ok?{requestId}:{requestId,errorReason:'BlockedByClient'}).catch(()=>{})
    })
    await send('Fetch.enable',{patterns:[{urlPattern:'*'}]})
    let seed
    for(const [width,height] of [[1440,900],[390,844]]){
      await send('Emulation.setDeviceMetricsOverride',{width,height,deviceScaleFactor:1,mobile:false})
      await send('Page.navigate',{url:url.href})
      await until(async()=>await evaluate('location.href==='+JSON.stringify(url.href)+'&&document.readyState==="complete"&&!!document.querySelector('+JSON.stringify(r.ready||'body')+')'),8000)
      await evaluate('document.fonts.ready.then(()=>{document.activeElement?.blur();return true})')
      let last
      const metrics=await until(async()=>{
        const result=await evaluate(inspectPage)
        const digest=hash(result)
        if(last===digest)return result
        last=digest
      })
      guard(!blocked.size&&!errors.length&&!metrics.issues.length,'REPLICA_SOURCE','Use a stable, self-contained local test page',{blocked:[...blocked],issues:metrics.issues,errorCount:errors.length})
      const {layout,...rest}=metrics
      layouts['page/'+view+'@'+width]=layout
      reference['page/'+view+'@'+width]='dom-v1:'+hash([view,rest,layout])
      if(!seed)seed=await evaluate('('+extract.toString()+')('+JSON.stringify(r)+')')
    }
    return seed
  })
  const differences=[]
  const offline=await render(compose({[view]:html},[],{entry:view}),[],(key,rows)=>{
    const expected=layouts[key]
    for(let i=0;i<Math.max(rows.length,expected.length);i++){
      const a=expected[i],b=rows[i]
      if(JSON.stringify(a)===JSON.stringify(b))continue
      // Report the first divergence without copying fixture text or form data.
      const field=!a||!b?'element':a.findIndex((v,j)=>JSON.stringify(v)!==JSON.stringify(b[j]))
      differences.push({key,index:i,tag:(a||b)[0],id:(a||b)[1],field:layoutFields[field]||'element',
        ...(field>=7&&field<=10?{expected:a[field],actual:b[field]}:{})})
      break
    }
  })
  guard(Object.keys(reference).every(k=>reference[k]===offline[k]),'REPLICA_MISMATCH','Offline layout differs. Fix the fixture or use a code replica.',differences)
  return {html,comparison:{reference,offline}}
}
