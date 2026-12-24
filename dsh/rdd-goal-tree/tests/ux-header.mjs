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
  await page.setContent('<header style="container-type:inline-size;overflow:hidden;height:28px;text-align:right"></header><main></main><form hidden><label><input type="radio" name="pick">B</label><textarea></textarea></form>')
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
    let zh
    window.dockT = key => zh[key]
    window.opened = []
    window.requests = 0
    window.showDetail = () => {
      const shell = document.body.appendChild(document.createElement('aside'))
      shell.style.cssText = 'width:220px;height:200px'
      ReactDOM.createRoot(shell).render(React.createElement(face.NodeDetailPanel, {
        view: { id: 'n9', status: 'done', title: 'long'.repeat(80), settledNote: '结论'.repeat(360),
          docs: { stage: 'UX', mockups: [], designs: [], requirement: null } },
        runId: 'demo', updatedAt: Date.now(), session: { kind: 'open', title: 'UX'.repeat(60) },
        t: key => zh[key],
      }))
    }
    window.face.apply({
      effect: fn => fn(), locale: { register: (_, dict) => { zh = dict.zh } },
      slots: { inject: (_, fn) => fn(), register: (def, component) => { slots[def.name] = component } },
      sidebarRightTabs: { register: () => {} },
      sidebarRight: { openResource: address => window.opened.push(address) },
    })
    window.fetch = async url => {
      window.requests++
      const nodes = ['ux1', 'ux2', 'dev'].map((id, i) => ({
        id: 'n' + i, title: 'Task ' + id, status: 'claimed', claimSessionId: id,
        docs: {
          stage: i === 2 ? 'DEV' : 'UX', requirement: null, designs: [], goal: 'current task',
          mockups: ['A', 'B'].map(label => ({
            label: id + label, rel: label + '.html', abs: 'D:/UX demo/' + id + label + '.html',
            exists: true, kind: 'variant',
          })),
        },
      }))
      if (window.many) {
        const docs = nodes[1].docs
        docs.mockups.unshift({ kind: 'gallery', exists: true, rel: 'index.html', abs: 'D:/UX demo/index.html' })
        docs.mockups.push({ kind: 'flow', label: 'X'.repeat(120), exists: true, rel: 'flow.svg', abs: 'D:/UX demo/flow.svg' })
        docs.designs.push({ exists: false, rel: 'design/notes-ux.md', abs: 'D:/UX demo/design/notes-ux.md' })
      }
      const detail = !window.slim || url.includes('&run=')
      if (url.includes('&run=')) window.fetchedDetail = true
      if (!detail) for (const node of nodes) { node.role = node.docs.stage; delete node.docs }
      return { ok: true, json: async () => ({ runs: [{ runId: 'demo', detail, nodes }] }) }
    }
    const header = ReactDOM.createRoot(document.querySelector('header'))
    const dock = ReactDOM.createRoot(document.querySelector('main'))
    window.showSession = (sessionId, asking) => {
      const props = { sessionId, useSessions: fn => fn({ byId: { [sessionId]: { cwd: 'D:/UX demo' } } }), t: key => zh[key] }
      header.render(React.createElement(slots['conversation.session.header.utilities'], props))
      dock.render(asking ? null : React.createElement(slots['conversation.input.dock'], props))
      document.querySelector('form').hidden = !asking
    }
    window.showSession('ux1', false)
  })
  await page.getByText('ux1A', { exact: true }).first().waitFor({ state: 'attached' })
  await page.locator('main').getByText('ux1A').waitFor()
  assert.equal(await page.evaluate(() => window.requests), 1)
  await page.evaluate(() => window.showSession('ux1', true))
  await page.getByRole('radio').check()
  await page.locator('textarea').fill('选 B，保留 A 的侧栏')
  const trigger = page.getByRole('button', { name: '设计稿 · 2' })
  for (const label of ['A', 'B']) {
    await trigger.click()
    const dialog = page.getByRole('dialog')
    const rect = await dialog.boundingBox()
    assert.ok(rect.x >= 0 && rect.x + rect.width <= 390)
    await dialog.getByText('ux1' + label).click()
    await dialog.waitFor({ state: 'hidden' })
    assert.equal(await page.locator('textarea').inputValue(), '选 B，保留 A 的侧栏')
    assert.ok(await page.getByRole('radio').isChecked())
  }
  assert.deepEqual(await page.evaluate(() => window.opened), ['A', 'B'].map(label =>
    'dsh-resource://file/session/ux1/D:/UX%20demo/ux1' + label + '.html'))
  await trigger.click()
  await page.evaluate(() => window.showSession('ux2', true))
  await page.getByRole('dialog').waitFor({ state: 'hidden' })
  await trigger.click()
  await page.getByRole('dialog').getByText('ux2B').waitFor()
  assert.equal(await page.getByText('ux1A').count(), 0)
  await page.keyboard.press('Escape')
  await page.getByRole('dialog').waitFor({ state: 'hidden' })
  await trigger.click()
  await trigger.click()
  await page.getByRole('dialog').waitFor({ state: 'hidden' })
  await page.evaluate(() => window.showSession('dev', true))
  await trigger.waitFor({ state: 'hidden' })
  await page.evaluate(() => { window.slim = true; window.showSession('ux2', true) })
  await trigger.click()
  await page.getByRole('dialog').getByText('ux2A').waitFor()
  await page.waitForFunction(() => window.fetchedDetail)
  await page.getByRole('dialog').getByText('ux2A').click()
  assert.match(await page.evaluate(() => window.opened.at(-1)), /session\/ux2\/.*ux2A\.html$/)
  // Narrow DSH title row, keyboard opening, native close and live resize.
  await page.evaluate(() => { window.many = true })
  await trigger.focus()
  await page.keyboard.press('Enter')
  const dialog = page.locator('.rdgt-designPopup')
  await dialog.getByText('方案对比').waitFor()
  assert.equal(await page.locator('.rdgt-designTrigger').getAttribute('aria-expanded'), 'true')
  assert.ok(await page.locator('.rdgt-designLabel').isHidden())
  await page.setViewportSize({ width: 280, height: 260 })
  await page.waitForFunction(() => {
    const box = document.querySelector('.rdgt-designPopup').getBoundingClientRect()
    return box.left >= 8 && box.right <= innerWidth - 8 && box.bottom <= innerHeight - 8
  })
  await dialog.locator('summary').click()
  assert.ok(await dialog.getByRole('button', { name: /notes-ux/ }).isDisabled())
  assert.ok(await dialog.locator('.rdgt-designs').evaluate(el => el.scrollHeight > el.clientHeight && el.scrollWidth <= el.clientWidth))
  await dialog.getByRole('button', { name: '关闭设计稿' }).click()
  await dialog.waitFor({ state: 'hidden' })
  assert.equal(await page.locator('.rdgt-designTrigger').getAttribute('aria-expanded'), 'false')
  await page.evaluate(() => window.showDetail())
  await page.getByText('当前节点还没有可预览的设计稿').waitFor()
  assert.ok(await page.locator('.rdgt-ndBody').evaluate(el => {
    const footer = document.querySelector('.rdgt-ndFooter')
    const before = footer.getBoundingClientRect().top
    el.scrollTop = el.scrollHeight
    return el.clientHeight > 0 && el.scrollTop > 0 && el.scrollWidth <= el.clientWidth &&
      footer.getBoundingClientRect().top === before && el.querySelector('blockquote').textContent.length === 720
  }))
  // A dock lives inside the composer, so resize its container independently of the viewport.
  await page.setViewportSize({ width: 1280, height: 800 })
  await page.evaluate(() => {
    const slot = document.body.appendChild(document.createElement('div'))
    slot.id = 'worker'
    slot.style.cssText = '--dsh-composer-card-max-width:100%;width:912px'
    const root = ReactDOM.createRoot(slot)
    const doc = (rel, kind) => ({ rel, kind, abs: 'D:/docs/' + rel, exists: true })
    window.showWorker = stage => {
      const ux = stage === 'UX'
      const docs = {
        stage, goal: '同步工作台与列表页筛选条件', requirement: doc('requirements/nav.md'),
        designs: [doc('design/' + 'long'.repeat(30) + '.md'), doc('design/dev.md')],
        mockups: ux ? [doc('A.html', 'variant'), doc('index.html', 'gallery'), doc('B.html', 'variant'),
          doc('flow.svg', 'flow'), doc('prototype.html', 'prototype'), doc('preview.html', 'branch')]
          : [doc('design/mockups/final.html')],
      }
      const node = { id: 'n2', title: '筛选条件联动'.repeat(20), claimedBy: 'worker-01',
        type: 'work', status: ux ? 'claimed' : 'reported', docs, depth: 0, blockedBy: [],
        report: ux ? null : { summary: '联动验证通过', verdict: 'done', verification: '页面跳转',
          fullReport: doc('report.md'), citations: [doc('checks.md')], reworkReports: [] } }
      const run = { runId: 'demo', goal: '工作台改版', roundsUsed: 2, maxRounds: 8,
        counts: { pending: 32, done: 5, reported: 1, claimed: 2, pruned: 0 },
        nodes: Array.from({ length: 40 }, (_, i) => ({ ...node, id: 'n' + i })) }
      root.render(React.createElement(face.WorkerNodeBar, { key: stage, run, node,
        t: window.dockT, openDoc: abs => window.opened.push(abs) }))
    }
    window.showWorker('UX')
  })
  const worker = page.locator('#worker')
  const action = name => worker.locator('[data-panel=' + name + ']')
  const resize = width => worker.evaluate((el, w) => { el.style.width = w + 'px' }, width)
  const checkCompact = async () => {
    for (const width of [1200, 912, 712, 520, 390, 320]) {
      await resize(width)
      assert.ok(await worker.locator('.rdgt-card').evaluate(card =>
        card.offsetHeight <= 72 && card.scrollWidth <= card.clientWidth &&
        [...card.querySelectorAll('.rdgt-toolbar,.rdgt-context')].every(row => row.scrollWidth <= row.clientWidth)
      ), 'compact dock at ' + width)
    }
    await resize(912)
  }
  await action('command').waitFor()
  await checkCompact()
  assert.equal(await action('files').locator('b').textContent(), '6')
  assert.deepEqual(await worker.locator('.rdgt-quickFile:visible').evaluateAll(ns => ns.map(n => n.title)),
    ['index.html', 'A.html', 'B.html'])
  await resize(1200)
  assert.equal(await worker.locator('.rdgt-quickFile:visible').count(), 5)
  await worker.locator('.rdgt-progress').waitFor()
  await resize(912)
  await worker.getByTitle('A.html').click()
  assert.equal(await page.evaluate(() => window.opened.at(-1)), 'D:/docs/A.html')
  await action('files').click()
  const files = worker.locator('.rdgt-fileGroup .rdgt-file')
  assert.equal(await files.count(), 6)
  assert.equal(await files.evaluateAll(ns => new Set(ns.map(n => n.offsetTop)).size), 2)
  await worker.locator('summary').click()
  await worker.getByTitle('design/dev.md').waitFor()
  await action('command').click()
  assert.equal(await worker.locator('.rdgt-designs').count(), 0)
  await worker.locator('.rdgt-command').waitFor()
  await action('tree').click()
  assert.equal(await worker.locator('.rdgt-command').count(), 0)
  assert.ok(await worker.locator('.rdgt-tree').evaluate(el =>
    el.clientHeight <= 0.4 * innerHeight && el.scrollHeight > el.clientHeight))
  await page.evaluate(() => window.showWorker('DEV'))
  await action('report').waitFor()
  await checkCompact()
  await worker.getByText('final.html').click()
  assert.equal(await page.evaluate(() => window.opened.at(-1)), 'D:/docs/design/mockups/final.html')
  await action('report').press('Enter')
  assert.equal(await action('report').getAttribute('aria-expanded'), 'true')
  assert.equal((await worker.innerText()).split('联动验证通过').length, 2)
  await worker.getByText('checks.md').click()
  assert.equal(await page.evaluate(() => window.opened.at(-1)), 'D:/docs/checks.md')
  await action('tree').click()
  assert.equal(await worker.locator('.rdgt-reportBody').count(), 0)
  await action('tree').click()
  await checkCompact()
  await worker.evaluate(el => {
    const slot = el.appendChild(document.createElement('div'))
    const direct = Array.from({ length: 20 }, (_, i) => ({
      id: 'job' + i, status: i < 3 ? 'done' : 'running', delivered: i === 1, role: 'DEV', result: 'result ' + i,
    }))
    const run = { runId: 'many', goal: '工作台改版', state: 'running', roundsUsed: 2, maxRounds: 8,
      maxNodes: 30, openRound: null, counts: { reported: 1, claimed: 3, pending: 0, done: 4 },
      waiting: ['n1', 'n2'], direct, nodes: [] }
    ReactDOM.createRoot(slot).render(React.createElement(face.GoalTreeBar, { run, isPlanner: true, t: window.dockT }))
  })
  const planner = worker.locator('[data-view=planner]')
  await planner.getByText('直交 20 · 待回调 2').waitFor()
  assert.ok(await planner.locator('.rdgt-card').evaluate(el => el.offsetHeight <= 72))
  await planner.locator('.rdgt-planHead').click()
  assert.equal(await planner.locator('.rdgt-directList>div').count(), 20)
  assert.ok(await planner.locator('.rdgt-directList').evaluate(el => el.scrollHeight > el.clientHeight))
  assert.deepEqual(errors, [])
  console.log('[ux-header] shared poll, hidden dock, answer retention, sidebar routing, session switch and responsive worker/planner docks OK')
} finally {
  await browser.close()
}
