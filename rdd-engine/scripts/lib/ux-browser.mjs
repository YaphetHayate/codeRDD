// Exercise the actual self-contained delivery, including its sandbox and router.
import fs from 'node:fs'
import path from 'node:path'
import {spawn} from 'node:child_process'
import {tmpdir} from 'node:os'
import {pathToFileURL} from 'node:url'
import {setTimeout as sleep} from 'node:timers/promises'
import {guard,hash} from './ux-html.mjs'

export async function until(fn,ms=3000){
  const deadline=Date.now()+ms
  do{
    const value=await fn()
    if(value)return value
    await sleep(40)
  }while(Date.now()<deadline)
  throw Error('Browser did not reach the requested state')
}

async function connect(dir,child){
  let error
  child.on('error',e=>{error=e})
  const file=path.join(dir,'DevToolsActivePort')
  const target=await until(async()=>{
    if(error||child.exitCode!=null)throw error||Error('Browser exited')
    if(!fs.existsSync(file))return
    const port=Number(fs.readFileSync(file,'utf8').split('\n')[0])
    if(!port)return
    try{
      const res=await fetch('http://127.0.0.1:'+port+'/json/list',{signal:AbortSignal.timeout(1000)})
      return (await res.json()).find(t=>t.type==='page')
    }catch{}
  },12000)
  const ws=new WebSocket(target.webSocketDebuggerUrl)
  await new Promise((resolve,reject)=>{ws.onopen=resolve;ws.onerror=()=>reject(Error('Browser connection failed'))})
  let seq=0
  const pending=new Map(),errors=[],sessions=new Map()
  const events=new Map()
  ws.onmessage=e=>{
    const {id,result,error,method,params}=JSON.parse(e.data)
    events.get(method)?.(params)
    if(method==='Target.attachedToTarget'&&params.targetInfo.type==='iframe'){
      sessions.set(params.targetInfo.targetId,params.sessionId)
      send('Runtime.enable',{},params.sessionId).catch(()=>{})
    }
    if(method==='Target.detachedFromTarget'){
      for(const [frame,id] of sessions)if(id===params.sessionId)sessions.delete(frame)
    }
    if(method==='Runtime.exceptionThrown')errors.push(params.exceptionDetails.exception?.description||params.exceptionDetails.text)
    if(id)pending.get(id)?.(error,result)
  }
  function send(method,params={},sessionId){
    return new Promise((resolve,reject)=>{
      const id=++seq
      const timeout=setTimeout(()=>{pending.delete(id);reject(Error('Timeout '+method))},8000)
      pending.set(id,(err,result)=>{
        clearTimeout(timeout);pending.delete(id)
        if(err)reject(Error(err.message))
        else resolve(result)
      })
      ws.send(JSON.stringify({id,method,params,sessionId}))
    })
  }
  await send('Page.enable')
  await send('Runtime.enable')
  await send('Target.setAutoAttach',{autoAttach:true,flatten:true,waitForDebuggerOnStart:false})
  async function evaluate(expression,contextId){
    const r=await send('Runtime.evaluate',{expression,contextId:contextId?.id,returnByValue:true,awaitPromise:true},contextId?.session)
    if(r.exceptionDetails)throw Error(r.exceptionDetails.exception?.description||r.exceptionDetails.text)
    return r.result.value
  }
  return {send,evaluate,errors,sessions,events,close:()=>ws.close()}
}

// Only include visible layout and presentation. Scripts, hidden mounts and
// event wiring may legitimately change while a sibling module is integrated.
const properties=['display','color','backgroundColor','backgroundImage','opacity','fontFamily','fontSize',
  'fontWeight','lineHeight','letterSpacing','textAlign','border','borderRadius','boxShadow','fill','stroke','transform']
function inspect(properties){
  const issues=[]
  if(!innerWidth||!innerHeight)issues.push('zero viewport')
  if(!document.body.innerText.trim()&&!document.querySelector('svg,img,canvas,input,video'))issues.push('empty')
  if(document.documentElement.scrollWidth>innerWidth+1)issues.push('horizontal overflow')
  for(const img of document.images)if(!img.naturalWidth)issues.push('missing image')
  const modal=document.querySelector('dialog[open],[role=dialog]:not([hidden])')
  for(const el of (modal||document).querySelectorAll('button,a[href],input,select,textarea,[data-ux-check]')){
    const r=el.getBoundingClientRect()
    if(!el.checkVisibility({visibilityProperty:true,opacityProperty:true})||!r.width||!r.height||el.closest('[inert],[hidden],[aria-hidden=true]'))continue
    if(el.scrollWidth>el.clientWidth+2&&el.clientWidth&&!el.matches('input,textarea'))issues.push('clipped '+el.tagName)
    const x=r.left+r.width/2,y=r.top+r.height/2
    if(y>=0&&y<innerHeight&&x>=0&&x<innerWidth&&!el.contains(document.elementFromPoint(x,y)))issues.push('obscured '+el.tagName+' '+el.id)
  }
  const layout=[]
  for(const el of [document.body,...document.body.querySelectorAll('*')]){
    if(!el.checkVisibility({visibilityProperty:true,opacityProperty:true}))continue
    const r=el.getBoundingClientRect()
    if(!r.width||!r.height)continue
    const style=getComputedStyle(el)
    const text=Array.from(el.childNodes).filter(n=>n.nodeType===3).map(n=>n.textContent.trim()).filter(Boolean)
    layout.push([el.tagName,el.id,text,el.value,el.checked,el.disabled,el.getAttribute('aria-expanded'),
      ...[r.x,r.y,r.width,r.height].map(Math.round),...properties.map(p=>style[p])])
  }
  return {issues,width:innerWidth,height:innerHeight,layout}
}

export const layoutFields=['tag','id','text','value','checked','disabled','aria-expanded','x','y','width','height',
  ...properties]
export const inspectPage='('+inspect.toString()+')('+JSON.stringify(properties)+')'

// Keep diagnostics small. Never echo page content, form values or asset URLs.
export function layoutDifference(before,after){
  for(let i=0;i<Math.max(before.length,after.length);i++){
    const a=before[i],b=after[i]
    if(JSON.stringify(a)===JSON.stringify(b))continue
    const index=!a||!b?-1:a.findIndex((v,j)=>JSON.stringify(v)!==JSON.stringify(b[j]))
    const field=layoutFields[index]||'element'
    const diff={index:i,tag:(a||b)[0],id:(a||b)[1],field}
    if(['x','y','width','height','opacity','borderRadius','transform','color','backgroundColor','display'].includes(field)){
      diff.expected=a[index];diff.actual=b[index]
    }
    return diff
  }
}

// Run in the target document. A finished animation may start another one in
// onfinish, or remove an overlay on the following frame. Never freeze the app.
async function settle(){
  const deadline=performance.now()+3000
  let quiet=0
  while(quiet<2){
    await new Promise(resolve=>requestAnimationFrame(resolve))
    const active=document.getAnimations().find(a=>a.playState==='running'&&
      a.playbackRate!==0&&Number.isFinite(a.effect?.getComputedTiming().endTime))
    if(performance.now()>deadline)return {target:active?.effect?.target?.id||active?.animationName||'document'}
    quiet=active?0:quiet+1
  }
  return true
}

function locate(selector,step,scroll=true,hover=false){
  const el=document.querySelector(selector)
  if(!el||!el.checkVisibility({visibilityProperty:true,opacityProperty:true}))return null
  if(step.hidden)return true
  if(scroll&&(step.click||step.fill))el.scrollIntoView({block:'center',behavior:'instant'})
  const r=el.getBoundingClientRect()
  if(!r.width||!r.height)return null
  const x=r.left+r.width/2,y=r.top+r.height/2
  if(step.click||step.fill){
    if(el.matches(':disabled,[aria-disabled=true]')||!el.contains(document.elementFromPoint(x,y)))return null
    if(hover&&!el.matches(':hover'))return null
    if(step.link&&el.closest('[data-ux-emit]')?.dataset.uxEmit!==step.link)return null
    if(step.fill){
      el.focus()
      el.value=step.value
      el.dispatchEvent(new Event('input',{bubbles:true}))
      el.dispatchEvent(new Event('change',{bubbles:true}))
    }
  }
  if(step.equals!==undefined&&(el.value??el.innerText)!==step.equals)return null
  return {x,y}
}

async function exercise(browser,file,views,tests,record,links){
  const {evaluate,send,errors}=browser
  let width,height,counter=0
  const call=(fn,...args)=>'('+fn.toString()+')(...'+JSON.stringify(args)+')'
  async function frame(){
    try{return await readFrame()}catch(e){
      // During a frame process switch the old context can disappear. Retry
      // only discovery within until()'s deadline, never clicks or assertions.
      if(/No frame for given id|Cannot find context|Execution context was destroyed|Session with given id not found|Cannot find default execution context/.test(e.message))return
      throw e
    }
  }
  async function readFrame(){
    // Fetch the frame and its title in one document read. A navigation can
    // invalidate node IDs between querySelector and describeNode.
    const {root}=await send('DOM.getDocument',{depth:3})
    const body=root.children?.find(n=>n.nodeName==='HTML')?.children?.find(n=>n.nodeName==='BODY')
    const node=body?.children?.find(n=>n.nodeName==='IFRAME'&&!n.attributes.some((v,i)=>i%2===0&&v==='hidden'))
    if(!node?.frameId)return
    const info=node.attributes[node.attributes.indexOf('title')+1]
    const session=browser.sessions.get(node.frameId)
    if(!session&&!node.contentDocument)return
    const ctx=session?{session}:{id:(await send('Page.createIsolatedWorld',{frameId:node.frameId,worldName:'ux-layout'})).executionContextId}
    if(!await evaluate('location.href==="about:srcdoc" && document.readyState==="complete" && innerWidth>0',ctx))return
    return {ctx,info}
  }
  async function visit(id){
    const url=pathToFileURL(file).href+'?case='+ ++counter+(id?'#'+id:'')
    await send('Page.navigate',{url})
    await until(async()=>{
      if(await evaluate('location.href')!==url)return
      const f=await frame()
      return f&&(!id||f.info===id)
    })
  }
  async function settled(ctx){
    const result=await evaluate(call(settle),ctx)
    guard(result===true,'MERGE_RENDER_FAILED','Animation did not settle within 3s',result)
  }
  async function checkLayout(id){
    const {ctx,info}=await until(frame)
    await evaluate('document.fonts.ready.then(()=>true)',ctx)
    await evaluate('document.activeElement?.blur();void 0',ctx)
    // Two matching observations catch JS-driven motion and late layout shifts
    // without dropping any visible fields from the dom-v1 contract.
    let last,stable,change
    const deadline=Date.now()+3000
    do{
      await settled(ctx)
      const current=await evaluate(inspectPage,ctx)
      if(last&&hash(last)===hash(current)){stable=current;break}
      if(last)change=layoutDifference(last.layout,current.layout)
      last=current
    }while(Date.now()<deadline)
    guard(stable,'MERGE_RENDER_FAILED','Unstable layout in '+info,{id,width,change})
    const {layout,...metrics}=stable
    guard(!errors.length&&!metrics.issues.length&&metrics.width===width&&metrics.height===height,
      'MERGE_RENDER_FAILED','Layout or script error in '+info,{id,width,height,metrics,errors})
    record(id,width,'dom-v1:'+hash([info,metrics,layout]),layout,info)
  }
  for([width,height] of [[1440,900],[390,844]]){
    await send('Emulation.setDeviceMetricsOverride',{width,height,deviceScaleFactor:1,mobile:false})
    for(const id of Object.keys(views)){
      await visit(id)
      guard((await until(frame)).info===id,'MERGE_RENDER_FAILED','Missing route '+id)
      await checkLayout('page/'+id)
    }
    for(const t of tests){
      let step
      try{
        await visit(t.start)
        for(step of [...t.steps,{visible:t.expect}]){
          const selector=step.click||step.fill||step.visible||step.hidden
          const point=await until(async()=>{
            const f=await frame()
            if(!f||step.route&&f.info!==step.route)return
            let found=await evaluate(call(locate,selector,step),f.ctx)
            if(found&&step.click){
              // Let scroll and animation finish in this iframe, then hit-test
              // again. Only discovery is retried, never a dispatched click.
              await settled(f.ctx)
              // The parent compositor also needs to publish the iframe's new
              // hit-test region before top-level CDP input can be dispatched.
              await settled()
              found=await evaluate(call(locate,selector,step,false),f.ctx)
              if(!found)return
              await send('Input.dispatchMouseEvent',{type:'mouseMoved',...found,button:'none'})
              // Renderer hit-testing can lag a scroll. Confirm the real pointer
              // landed on the target, including after any hover style changes.
              const hit=await evaluate(call(locate,selector,step,false,true),f.ctx)
              if(!hit||hit.x!==found.x||hit.y!==found.y)return
            }
            return step.hidden?!found:found
          })
          if(step.click){
            for(const type of ['mousePressed','mouseReleased'])await send('Input.dispatchMouseEvent',{type,...point,button:'left',buttons:type==='mousePressed'?1:0,clickCount:1})
            const route=links.find(l=>l.kind==='route'&&l.id===step.link)
            if(route)await until(async()=> (await frame())?.info===route.to)
          }

        }
        await checkLayout('test/'+t.id)
      }catch(e){
        guard(false,'INTERACTION','Scenario failed '+t.id,{module:t.module,width,step,reason:e.message,details:e.details})
      }
    }
  }
}

async function waitForExit(child,ms){
  if(child.exitCode!==null||child.signalCode!==null)return
  await new Promise(resolve=>{
    const done=()=>{clearTimeout(timer);child.off('exit',done);resolve()}
    const timer=setTimeout(done,ms)
    child.once('exit',done)
  })
}

// A Windows profile can stay locked by browser helpers after the main process
// exits. Retry transient errors only. Never replace the result of the run.
export async function cleanupProfile(dir,remove=fs.promises.rm){
  for(let attempt=0;;attempt++){
    try{await remove(dir,{recursive:true,force:true});return}
    catch(e){
      if(attempt===5||!['EPERM','EACCES','ENOTEMPTY','EBUSY'].includes(e.code)){
        return {code:e.code||'CLEANUP',dir}
      }
      await sleep(100*2**attempt)
    }
  }
}

export const browserWarnings=[]
export async function withBrowser(run){
  const browser=[process.env.RDD_UX_BROWSER,...[process.env['ProgramFiles(x86)'],process.env.ProgramFiles,process.env.LOCALAPPDATA].filter(Boolean).flatMap(dir=>['Microsoft/Edge/Application/msedge.exe','Google/Chrome/Application/chrome.exe'].map(f=>path.join(dir,f))),'/usr/bin/chromium','/usr/bin/google-chrome'].find(p=>p&&fs.existsSync(p))
  guard(browser,'MERGE_RENDER_FAILED','Set RDD_UX_BROWSER to Edge or Chrome')
  const dir=fs.mkdtempSync(path.join(tmpdir(),'rdd-ux-'))
  const file=path.join(dir,'prototype.html')
  let session,child
  try{
    // Keep both emulated viewports inside the headless window's input surface.
    child=spawn(browser,['--headless','--window-size=1600,1100','--no-first-run','--disable-gpu',
      '--disable-features=Translate,msEdgeTranslate','--disable-background-networking',
      '--remote-debugging-port=0','--user-data-dir='+dir,'about:blank'],{stdio:'ignore',windowsHide:true})
    session=await connect(dir,child)
    return await run(session,file)
  }catch(e){
    if(e.code?.startsWith('UX_'))throw e
    guard(false,'MERGE_RENDER_FAILED',e.message)
  }finally{
    if(session){
      await session.send('Browser.close').catch(()=>{})
      session.close()
    }
    if(child?.pid&&child.exitCode===null){
      await waitForExit(child,1500)
      if(child.exitCode===null&&child.signalCode===null){
        try{child.kill()}catch(e){browserWarnings.push({code:e.code,dir})}
        await waitForExit(child,1500)
      }
    }
    const warning=await cleanupProfile(dir)
    if(warning)browserWarnings.push(warning)
  }
}

export async function render({views,final,links=[]},tests=[],inspectLayout){
  return withBrowser(async(session,file)=>{
    fs.writeFileSync(file,final)
    const evidence={}
    await exercise(session,file,views,tests,(id,w,sha,layout,route)=>{
      const key=id+'@'+w
      evidence[key]=sha
      inspectLayout?.(key,layout,route)
    },links)
    return evidence
  })
}
