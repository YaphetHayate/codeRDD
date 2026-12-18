import { existsSync } from 'node:fs'
import { readdir, readFile, stat } from 'node:fs/promises'
import { dirname, isAbsolute, join, relative, resolve } from 'node:path'
import type { Context } from '@deepseek-ai/cordis'
import type {} from '@deepseek-ai/dsh-tools'
import type { FsTarget, FsWriteIntent } from '@deepseek-ai/dsh-fs'
import { binding, changePath, changeSet, publish } from './_vendor/change-set.mjs'

type Owner = ReturnType<typeof binding>
type Pending = { path: string; operation: string; before_version: string | null }
type Capture = {
  cwd: string
  root?: string
  session: string
  lookup?: Promise<Owner | undefined>
  owner?: Owner
  pending: Map<string, Pending>
  events: (Pending & { after_version: string | null })[]
}

function project(cwd: string) {
  for (let path = resolve(cwd); ; path = dirname(path)) {
    if (existsSync(join(path, '.rdd', 'goal-trees'))) return path
    if (dirname(path) === path) return undefined
  }
}

const json = async (file: string) => JSON.parse((await readFile(file, 'utf8')).replace(/^\uFEFF/, ''))

// Stat only run state, never walk source files. Cache candidate IDs, not session ownership.
// A steal, redo or session reuse must be checked again even within the same turn.
function sessionLookup() {
  const cache = new Map<string, { stamp: string; ids: string[] }>()
  return async (root: string, session: string) => {
    const base = join(root, '.rdd', 'goal-trees')
    const matches: Owner[] = []
    const runs = await readdir(base, { withFileTypes: true })
    await Promise.all(runs.map(async run => {
      if (!run.isDirectory() || !/^[\w-][\w.-]*$/.test(run.name)) return
      const state = join(base, run.name, 'state')
      const file = join(state, 'tree.json')
      try {
        const info = await stat(file, { bigint: true })
        const stamp = [info.mtimeNs, info.ino, info.size].join('/')
        let cached = cache.get(file)
        if (cached?.stamp !== stamp) {
          const tree = await json(file)
          const ids = tree.nodes.filter((n: {status:string}) => n.status === 'claimed')
            .map((n: {id:string}) => n.id).filter((id:string) => /^n\d+$/.test(id))
          cached = { stamp, ids }
          cache.set(file, cached)
        }
        for (const id of cached.ids) {
          const claim = join(state, 'claims', id + '.json')
          if (!existsSync(claim) || (await json(claim)).dsh_session_id !== session) continue
          const owner = binding(root, run.name, id)
          if (owner.session_id === session) matches.push(owner)
        }
      } catch (error) {
        // Old/partial runs may not have a tree or bridge.
        if ((error as NodeJS.ErrnoException).code !== 'ENOENT') throw error
      }
    }))
    if (matches.length > 1) throw Error('会话同时认领了多个节点，请用 rdd-changes record 明确归属')
    return matches[0]
  }
}

/** Pair intent and observation by the exact tool actor and resolved target.
 * Never change a policy decision or throw from a synchronous observer.
 */
export function captureChanges(ctx: Context, override?: string): void {
  const lookup = sessionLookup()
  const actors = new WeakMap<object, Capture>()
  // Only re-read the run ledger when another live writer has touched this path.
  // The CLI always derives the full conflict set, including other processes and restarts.
  const recent = new Map<string, number>()
  const warn = (e: unknown) => ctx.logger.warn('rdd-changes: ' + String(e))
  ctx.on('tools/pre-execute', async (exec, next) => {
    try {
      const session = exec.agent?.session
      const cwd = override ?? session?.header.cwd
      if (session && cwd) actors.set(exec, { cwd, session: session.id, pending: new Map(), events: [] })
    } catch (e) { warn(e) }
    return next()
  })
  const intent = (operation: string) => async <T extends FsWriteIntent | {version:string} | undefined>(
    target: FsTarget, actor: object | undefined, next: () => T | Promise<T>,
  ): Promise<T> => {
    const guard = await next()
    const capture = actor && actors.get(actor)
    if (!capture) return guard
    try {
      capture.root ??= project(capture.cwd)
      if (!capture.root) return guard
      const full = ctx.get('fs')?.processPath(target)
      if (!full || !isAbsolute(full)) return guard
      const path = changePath(capture.root, relative(capture.root, full))
      capture.lookup ??= lookup(capture.root, capture.session).catch(e => { warn(e); return undefined })
      capture.owner = await capture.lookup
      if (capture.owner) {
        const before_version = guard && 'version' in guard ? guard.version : null
        capture.pending.set(target.targetKey, { path, operation, before_version })
      }
    } catch (e) { warn(e) }
    return guard
  }
  ctx.on('fs/write-intent', intent('write'), { prepend: true })
  ctx.on('fs/edit-intent', intent('edit'), { prepend: true })
  ctx.on('fs/delete-intent', intent('delete'), { prepend: true })
  ctx.on('fs/observed', (target, observed, actor) => {
    const capture = actor && actors.get(actor)
    const pending = capture?.pending.get(target.targetKey)
    if (!capture || !pending) return
    capture.pending.delete(target.targetKey)
    const after_version = observed.kind === 'present' ? observed.version : null
    if (pending.operation === 'delete' && after_version !== null) return
    if (pending.operation === 'write' && after_version === null) return
    if (pending.before_version !== null && pending.before_version === after_version) return
    // A successful move observes the edit source as absent and its write destination as present.
    capture.events.push({ ...pending, operation: after_version === null ? 'delete' : pending.operation, after_version })
  })
  ctx.on('tools/result', exec => {
    const capture = actors.get(exec)
    actors.delete(exec)
    if (!capture?.events.length || !capture.owner || !capture.root) return
    // An apply_patch may have completed several writes before a later operation failed.
    try {
      const { root, owner, events } = capture
      publish(root, owner, events, 'dsh.file-tool')
      const canonical = (path: string) => process.platform === 'win32' ? path.toLowerCase() : path
      const changed = new Set<string>()
      for (const event of events) {
        const file = canonical(event.path)
        const k = join(root, owner.run_id, file)
        if (recent.has(k) && recent.get(k) !== owner.task_id) changed.add(file)
        recent.set(k, owner.task_id)
        if (recent.size > 4096) recent.delete(recent.keys().next().value!)
      }
      if (!changed.size) return
      for (const { path, tasks } of changeSet(root, owner.run_id, owner.node_id).conflicts) {
        if (changed.has(canonical(path))) warn('共享文件 ' + path + ' 涉及任务 ' + tasks.join(', '))
      }
    } catch (e) { warn(e) }
  })
}
