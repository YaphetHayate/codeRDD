// Run after build with DSH_CHECKOUT pointing at the pnpm checkout used to build.
// Uses a real browser + the packed client. Only the DSH slot host and transport are mocked.
import { readdirSync } from 'node:fs'
import { join } from 'node:path'
import { fileURLToPath, pathToFileURL } from 'node:url'
import assert from 'node:assert/strict'

const store = join(process.env.DSH_CHECKOUT, 'node_modules', '.pnpm')
const pkg = (name, prefix) => {
  const dir = readdirSync(store).find(d => d.startsWith(name + '@' + prefix))
  if (!dir) throw Error('Missing ' + name + ' ' + prefix + ' in DSH_CHECKOUT')
  return join(store, dir, 'node_modules', name)
}
const { chromium } = await import(pathToFileURL(join(pkg('playwright', '1.'), 'index.mjs')))
const browser = await chromium.launch({ channel: process.env.BROWSER_CHANNEL ?? 'msedge' })
try {
  const page = await browser.newPage({ viewport: { width: 390, height: 640 } })
  page.setDefaultTimeout(4000)
  const errors = []
  page.on('pageerror', error => errors.push(error.message))
  await page.route('http://localhost/', r => r.fulfill({ contentType: 'text/html', body:
    '<div data-slot="sidebar"><div data-sidebar-list-area><div role="tree"><div id="group"></div></div></div><footer style="width:234px;display:flex"><div data-slot="sidebar.footer.action" style="display:contents"><main style="display:contents"></main><div style="width:100%;flex:none">Cordis</div></div></footer></div>' }))
  await page.goto('http://localhost/')
  for (const lib of ['react', 'react-dom']) {
    await page.addScriptTag({ path: join(pkg(lib, '18.'), 'umd', lib + '.development.js') })
  }
  await page.evaluate(() => {
    window.__ModuleLoader__ = { load: def => {
      const jsx = (type, props, key) => React.createElement(type, { ...props, key })
      window.face = def.factory(name => ({
        react: React,
        'react/jsx-runtime': { jsx, jsxs: jsx, Fragment: React.Fragment },
        '@deepseek-ai/dsh-client-ui-primitives': { IconGoalOutlineRegular: () => null },
      })[name])
    } }
  })
  await page.addScriptTag({ path: fileURLToPath(new URL('../lib/client.js', import.meta.url)) })
  await page.evaluate(() => {
    const slots = {}
    let dict
    window.opened = []
    const ctx = {
      effect: fn => fn(), locale: { register: (_, d) => { dict = d.zh } },
      slots: { inject: (_, fn) => fn(), register: (def, component) => { slots[def.name] = component } },
      sidebarRightTabs: { register() {} }, uiWorkspace: { openSession: id => opened.push(id) },
    }
    face.apply(ctx)
    const slot = 'sidebar.footer.action'
    if (slots[slot]) throw Error('Web got a duplicate sidebar')
    document.documentElement.dataset.platform = 'win32'
    face.apply(ctx)
    const ids = ['ux', 'plain', 'qa', 'pm', 'worker', 'other', 'archive', 'x', 'y', 'stray', 'self']
    const byId = Object.fromEntries(ids.map(id => [id, { id, title: id, retainedBy: {} }]))
    byId.pm.projectionValues = {agentPreset: 'rdd-pm'}
    byId.ux.parentId = 'pm'
    byId.qa.parentSessionId = 'ux'
    const links = { worker: {root:'pm'}, other: {root:'pm'}, archive: {root:'pm'},
      x: {root:'y'}, y: {root:'x'}, stray: {root:'absent'}, self: {root:'self'} }
    window.fetch = async url => ({ ok:true, json:async () => ({sessions:url.includes('lineage') ? {...links} : {}}) })
    const root = ReactDOM.createRoot(document.querySelector('main'))
    const host = ReactDOM.createRoot(document.querySelector('#group'))
    const h = React.createElement
    window.renderList = (ids, more = false, native = false) => {
      host.render(h(React.Fragment, null, h('div', { 'data-row-key':'workspace:a' }, 'Workspace'),
        ...ids.map(id => h('span', {key:id, style:{display:'block'}},
          h('div', {role:'treeitem', 'data-row-key':'session:'+id, onClick:() => opened.push(id),
            style:{display:'flex',height:32,alignItems:'center',...(native ? {'--dsh-workspace-indent':'0px'} : {})}},
            h('span',{style:{width:16}},id.slice(0,1)),h('span',null,id),
            h('span',null,h('button',{'aria-expanded':false},'…'))))),
        more ? h('button',{'data-row-key':'overflow:a'},'more') : null))
    }
    window.show = wide => root.render(h(slots[slot], {
      wide, t: key => dict[key], useSessions: fn => fn({ids,byId}),
      useWorkspaces: fn => fn({items:[{sessionIds:ids.filter(id => id !== 'other')},{sessionIds:['other']}],
        archivedSessionIds:['archive'],pinnedSessionIds:[]}),
    }))
    renderList(['ux','plain','qa'],true)
    show(true)
  })
  const toggle = id => page.locator('[data-rdgt-toggle="'+id+'"]')
  const row = id => page.locator('[data-row-key="session:'+id+'"]')
  const pos = async el => (await el.boundingBox()).y
  const more = page.getByText('more',{exact:true})
  const proxy = page.locator('[data-rdgt-head]')
  await toggle('pm').waitFor()
  assert.equal(await page.locator('footer button').count(),0)
  assert.ok(await pos(proxy)<await pos(row('ux')))
  assert.ok(await pos(row('ux'))<await pos(row('qa')))
  assert.ok(await pos(row('qa'))<await pos(row('plain')))
  assert.ok(await pos(row('plain'))<await pos(more))
  assert.equal(await row('qa').evaluate(el=>getComputedStyle(el).paddingInlineStart),'40px')
  await row('qa').evaluate(el=>{el.className='selected'})
  assert.equal(await row('qa').evaluate(el=>getComputedStyle(el).paddingInlineStart),'40px')
  await proxy.click()
  await toggle('pm').click()
  assert.equal(await row('ux').isVisible(),false)
  assert.equal(await row('qa').isVisible(),false)
  assert.equal(await row('plain').isVisible(),true)
  await page.evaluate(()=>renderList(['ux','plain','qa','pm','worker','archive','other','self','stray','x','y']))
  await proxy.waitFor({state:'detached'})
  assert.equal(await toggle('pm').count(),1)
  assert.equal(await toggle('pm').getAttribute('aria-expanded'),'false')
  assert.equal(await row('worker').isVisible(),false)
  for(const id of ['other','archive','stray','self','x','y']) assert.equal(await row(id).isVisible(),true)
  await toggle('pm').press('Enter')
  await row('worker').click()
  await toggle('ux').click()
  assert.deepEqual(await page.evaluate(()=>opened),['pm','worker'])
  assert.equal(await row('qa').isVisible(),false)
  await page.evaluate(()=>show(false))
  await toggle('ux').waitFor({state:'detached'})
  assert.equal(await row('qa').isVisible(),true)
  await page.evaluate(()=>show(true))
  await toggle('ux').waitFor()
  assert.equal(await row('qa').isVisible(),false)
  await page.evaluate(()=>renderList([]))
  await toggle('pm').waitFor({state:'detached'})
  await page.evaluate(()=>renderList(['pm','ux'],false,true))
  await row('pm').waitFor()
  assert.equal(await toggle('pm').count(),0)
  assert.deepEqual(errors,[])
  console.log('[session-groups] inline order, paging, navigation, folds, cleanup, archive, cycles, Web and native guard OK')
} finally { await browser.close() }
