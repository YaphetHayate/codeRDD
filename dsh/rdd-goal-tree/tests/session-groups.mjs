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
    '<footer style="width:234px;display:flex"><div data-slot="sidebar.footer.action" style="display:contents"><main style="display:contents"></main><div style="width:100%;flex:none">Cordis</div></div></footer>' }))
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
    const ids = ['ux', 'archived', 'blank', 'bot', 'side', 'foreign', 'pm', 'other', 'qa', 'orphan', 'self', 'new']
    const byId = Object.fromEntries(ids.map((id, updatedAt) => [id, {
      id, updatedAt, title: id, retainedBy: {}, blank: id === 'blank',
      origin: id === 'bot' ? 'subagent' : id === 'side' ? 'side' : undefined,
    }]))
    byId.ux.title = '设计稿'.repeat(20)
    byId.ux.projectionValues = { agentPreset: 'rdd-ux' }
    byId.ux.retainedBy.mainView = 1
    const links = Object.fromEntries(ids.map(id => [id, { root: 'pm' }]))
    delete links.new
    Object.assign(links, { pm: { root: 'other' }, other: { root: 'pm' }, self: { root: 'self' },
      orphan: { root: 'missing' }, qa: { root: 'other' } })
    window.fetch = async url => ({ ok: true, json: async () => ({ sessions: url.includes('lineage') ? { ...links } : {} }) })
    const root = ReactDOM.createRoot(document.querySelector('main'))
    window.show = wide => root.render(React.createElement(slots[slot], {
      wide, t: key => dict[key], useSessions: fn => fn({ ids, byId }),
      useWorkspaces: fn => fn({ items: [{ title: 'Project', sessionIds: ids.filter(id => id !== 'foreign') },
        { title: 'Elsewhere', sessionIds: ['foreign'] }], archivedSessionIds: ['archived'], pinnedSessionIds: ['pm'] }),
    }))
    window.dispatch = () => {
      links.new = { root: 'pm' }
      document.dispatchEvent(new Event('visibilitychange'))
    }
    show(true)
  })
  const toggle = page.locator('.rdgt-groupToggle')
  await toggle.click()
  const groups = page.locator('.rdgt-group')
  assert.equal(await groups.count(), 2)
  const head = groups.first().getByRole('button', { name: 'pm (2)' })
  assert.equal(await head.getAttribute('aria-expanded'), 'true')
  assert.equal(await page.locator('footer').evaluate(el => el.scrollWidth <= el.clientWidth), true)
  await page.locator('[aria-current="page"]').click()
  assert.deepEqual(await page.evaluate(() => opened), ['ux'])
  await head.click()
  await page.getByRole('searchbox').fill('UX')
  assert.equal(await groups.count(), 1)
  assert.equal(await page.locator('[aria-current="page"]').count(), 1)
  await page.getByRole('searchbox').fill('')
  assert.equal(await head.getAttribute('aria-expanded'), 'false')
  await page.evaluate(() => show(false))
  await toggle.waitFor({ state: 'detached' })
  await page.evaluate(() => show(true))
  assert.equal(await head.getAttribute('aria-expanded'), 'false')
  await page.evaluate(() => dispatch())
  await page.getByRole('button', { name: 'pm (3)' }).click()
  await page.getByText('new', { exact: true }).click()
  assert.deepEqual(await page.evaluate(() => opened), ['ux', 'new'])
  assert.deepEqual(errors, [])
  console.log('[session-groups] desktop, Web, pagination, filtering, overlapping groups, search, persistence and navigation OK')
} finally {
  await browser.close()
}
