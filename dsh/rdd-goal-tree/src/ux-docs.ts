import { readdir, readFile, realpath } from 'node:fs/promises'
import { basename, dirname, join, relative, resolve } from 'node:path'
import type { GoalTreeDocLink, GoalTreeNodeDocs, ParsedNodeTask } from './goaltrees.js'

type Row = Record<string, unknown>
const rows = (value: unknown): Row[] => Array.isArray(value)
  ? value.filter(row => row && typeof row === 'object') : []
const segment = (name: unknown): name is string =>
  typeof name === 'string' && !/[\\/:*?"<>|\x00-\x1f]/.test(name) && !/^[. ]|[. ]$/.test(name) && name !== ''
const localDoc = (name: unknown): name is string =>
  typeof name === 'string' && name.split('/').every(segment)

/** One run's read-only document index. Keep missing dependencies too, so a
 * first draft can appear without another claim or tree write. */
export class ArchiveDocs {
  private readonly jsonCache = new Map<string, Promise<Row | undefined>>()
  private readonly directories = new Map<string, Promise<Set<string>>>()
  constructor(readonly repo: string, private readonly watch: (path: string) => Promise<string>) {}

  private json(file: string): Promise<Row | undefined> {
    let result = this.jsonCache.get(file)
    if (!result) {
      result = this.watch(file).then(() => readFile(file, 'utf8')).then(text => JSON.parse(text.replace(/^\uFEFF/, '')) as Row).catch(() => undefined)
      this.jsonCache.set(file, result)
    }
    return result
  }

  async tasks(root: string): Promise<Row[]> {
    return rows((await this.json(join(root, 'task.json')))?.tasks)
  }

  private files(dir: string): Promise<Set<string>> {
    let result = this.directories.get(dir)
    if (!result) {
      result = this.watch(dir).then(() => readdir(dir, { withFileTypes: true })).then(entries =>
        new Set(entries.filter(e => e.isFile()).map(e => e.name))).catch(() => new Set<string>())
      this.directories.set(dir, result)
    }
    return result
  }

  async forNode(root: string, parsed: ParsedNodeTask, id: number | undefined, single: boolean): Promise<GoalTreeNodeDocs> {
    const tasks = await this.tasks(root)
    const matches = tasks.filter(t => id !== undefined ? t.id === id : parsed.reqRel && t.requirement === parsed.reqRel)
    const task = matches.length === 1 ? matches[0] : undefined
    const empty = { goal: parsed.goal, duty: parsed.duty, stage: parsed.stage, requirement: null, designs: [], mockups: [] }
    // Never borrow another task's documents via an obsolete bridge pointer.
    if (tasks.length && !task) return empty
    const req = task?.requirement ?? parsed.reqRel
    const taskId = id ?? (typeof task?.id === 'number' ? task.id : undefined)
    const ux = parsed.stage === 'UX'
    const paths = Array.isArray(task?.designDocs) ? rows(task.designDocs).map(d => d.path) : parsed.designRels
    const slug = localDoc(req) ? basename(req, '.md') : ''
    const slugs = tasks.map(t => localDoc(t.requirement) ? basename(t.requirement, '.md') : '')
    const unique = segment(slug) && slugs.filter(s => s === slug).length <= 1
    const designs = paths.filter(localDoc).filter(path => {
      if (!ux) return true
      if (Array.isArray(task?.designDocs)) return /-ux\.md$/i.test(path)
      return unique && path === 'design/' + slug + '-ux.md'
    })
    const link = async (rel: string): Promise<GoalTreeDocLink> => {
      const abs = join(root, rel)
      return { rel, abs, exists: (await this.files(dirname(abs))).has(basename(abs)) }
    }
    const result: GoalTreeNodeDocs = {
      ...empty,
      requirement: localDoc(req) ? await link(req) : null,
      designs: await Promise.all([...new Set(designs)].map(link)),
    }
    const legacy = single && tasks.length <= 1
    const dir = 'design/mockups'
    const files = ux || legacy ? await this.files(join(root, dir)) : new Set<string>()
    const seen = new Set<string>()
    const candidates: GoalTreeDocLink[] = []
    const add = (rel: string, kind?: GoalTreeDocLink['kind'], label?: string): void => {
      if (seen.has(rel) || !localDoc(rel)) return
      seen.add(rel)
      candidates.push({ rel, abs: join(root, rel), exists: true, ...(kind ? { kind, label } : {}) })
    }
    if (ux) {
      // A task directory wins over old slug galleries. Only the named manifest
      // may associate unqualified filenames (e.g. direction-a.html) with a UX.
      const scoped = taskId !== undefined ? dir + '/tasks/' + taskId : null
      const own = scoped ? await this.files(join(root, scoped)) : new Set<string>()
      const folder = scoped && own.size ? scoped : dir
      const named = unique && (files.has('manifest-' + slug + '.json') || files.has('index-' + slug + '.html'))
      const suffix = folder !== dir ? '' : named ? '-' + slug : legacy ? '' : null
      if (suffix !== null) {
        const manifest = await this.json(join(root, folder, 'manifest' + suffix + '.json'))
        add(folder + '/index' + suffix + '.html', 'gallery')
        const variants = rows(manifest?.variants)
        // Before the first manifest lands, an isolated task directory can
        // already contain a standalone draft. Never scan the shared folder.
        if (folder !== dir && !own.has('manifest.json')) {
          for (const src of [...own].sort()) variants.push({ src })
        }
        for (const item of variants.slice(0, 64)) {
          const src = item.src
          if (!segment(src) || !/\.html$/i.test(src) || /^(?:index(?:-.*)?|final|proposal|context)\.html$/i.test(src)) continue
          if (folder === dir && !legacy && /^mockup-/i.test(src) && src !== 'mockup-' + slug + '.html') continue
          add(folder + '/' + src, 'variant', typeof item.name === 'string' ? item.name : src)
        }
      }
      if (unique) {
        if (folder === dir) {
          add(dir + '/mockup-' + slug + '.html', 'draft')
          const index = await this.json(join(root, dir, 'taskindex-' + slug + '.json'))
          for (const entry of rows(index?.mockups)) {
            if (typeof entry.spec !== 'string' || !designs.includes(entry.spec) || !localDoc(entry.file)) continue
            if (!/^design\/mockups\/[^/]+\.html$/i.test(entry.file) || /\/(?:index(?:-.*)?|final)\.html$/i.test(entry.file)) continue
            if (slugs.some(other => other !== slug && entry.file === dir + '/mockup-' + other + '.html')) continue
            add(entry.file, 'draft', typeof entry.title === 'string' ? entry.title : undefined)
          }
        }
        const proto = 'design/prototypes/' + slug
        add(proto + '.html', 'prototype')
        for (const variant of ['a', 'b']) {
          if (!slugs.includes(slug + '-' + variant)) add(proto + '-' + variant + '.html', 'prototype', variant.toUpperCase())
        }
        add(proto + '-flow.svg', 'flow')
        const supplement = await link(proto + '-supplement.md')
        if (supplement.exists && !designs.includes(supplement.rel)) result.designs.push(supplement)
      }
      if (taskId !== undefined) {
        const plan = await this.json(join(root, 'design', 'ux-plan.json'))
        const workspace = plan?.workspace
        if (segment(workspace)) {
          const state = await this.json(join(this.repo, '.rdd', 'visual-workspaces', workspace, 'workspace.json'))
          if (typeof state?.archive === 'string' && relative(root, resolve(this.repo, state.archive)) === '') {
            for (const branch of rows(state.branches)) {
              if (branch.task !== taskId || !segment(branch.id) || typeof branch.view !== 'string') continue
              if (branch.status !== 'draft' && branch.status !== 'merged') continue
              if (branch.status === 'merged' && (branch.generation ?? 0) !== (task?.ux_generation ?? 0)) continue
              add(dir + '/branches/' + workspace + '/' + branch.id + '/preview.html', 'branch', branch.view)
            }
          }
        }
      }
    } else if (legacy) {
      // Preserve the old single-task DEV/QA reference links.
      const names = [...files].sort()
      for (const name of ['final.html', 'index.html', ...names]) {
        if (files.has(name) && /\.(html|png)$/i.test(name)) add(dir + '/' + name)
      }
      for (const name of [...await this.files(join(root, dir, 'images'))].sort()) {
        if (/\.png$/i.test(name)) add(dir + '/images/' + name)
      }
      candidates.splice(8)
    } else if (taskId !== undefined) {
      const index = await this.json(join(root, dir, 'final-index.json'))
      if (rows(index?.targets).some(target => target.task === taskId)) add(dir + '/final.html')
    }
    if (!candidates.length) return result
    const base = await realpath(root).catch(() => null)
    const available = await Promise.all(candidates.map(async doc => {
      if (!base || !(await this.files(dirname(doc.abs))).has(basename(doc.abs))) return false
      // A symlinked subdirectory must not redirect a preview to another task.
      return await realpath(doc.abs).then(path => relative(join(base, doc.rel), path) === '', () => false)
    }))
    result.mockups = candidates.filter((_, i) => available[i])
    return result
  }
}
