import { lstat, readFile } from 'node:fs/promises'
import { basename, dirname, join, resolve } from 'node:path'
import type { Context } from '@deepseek-ai/cordis'
import type {} from '@deepseek-ai/dsh-tools'

function directScope(cwd: string) {
  const dir = resolve(cwd)
  if (!/[\\\/]\.rdd[\\\/]goal-trees[\\\/][^\\\/]+[\\\/]direct[\\\/]d[0-9a-f]{32}$/i.test(dir)) return
  return { dir, id: basename(dir), run: dirname(dirname(dir)) }
}

export function directWorkspaceMatches(cwd: string | undefined, id: string): boolean {
  return !!cwd && directScope(cwd)?.id === id
}

/** No generic shell, patch, messaging or delegation in a direct workspace.
 * The one shell operation is the exact engine receipt command for this job. */
export function guardDirectWork(ctx: Context): void {
  ctx.on('tools/pre-execute', async (exec, next) => {
    const session = exec.agent?.session
    const scope = session?.header.cwd && directScope(session.header.cwd)
    if (!scope) return next()
    const deny = { kind: 'deny' as const, reason: 'TREE 直交仅允许认领、读取快照、写独立产物和本次回调。需要协作请回报 blocked。' }
    let allow = false
    try {
      const book = JSON.parse(await readFile(join(scope.run, 'state', 'direct.json'), 'utf8'))
      const job = book.jobs.find((item: {id: string}) => item.id === scope.id)
      if (!job || job.session !== session.id || job.run !== basename(scope.run)) return deny
      if (!['sent', 'running', 'blocked'].includes(job.status)) return deny
      if ((await lstat(scope.dir)).isSymbolicLink() || (await lstat(dirname(scope.dir))).isSymbolicLink()) return deny
      const args = exec.arguments as Record<string, unknown>
      if ((exec.name === 'pwsh' || exec.name === 'bash') && typeof args.command === 'string' && typeof job.command === 'string') {
        if (!Object.keys(args).every(k => ['command', 'description', 'timeoutMs'].includes(k))) return deny
        const suffix = args.command.slice(job.command.length)
        allow = args.command.startsWith(job.command) && (
          (job.status === 'sent' && suffix === '') ||
          (/^ -DirectOutcome (done|failed|blocked|cancelled) -Reason '[\p{L}\p{N} .,，。_-]{1,180}'$/u.test(suffix)
            && (job.status === 'running' || !suffix.startsWith(' -DirectOutcome done ')))
        )
      } else if (job.status === 'running' && (exec.name === 'read' || exec.name === 'write')) {
        const file = exec.name === 'read' ? 'input.txt' : 'output.txt'
        if (args.file_path !== file && args.file_path !== join(scope.dir, file)) return deny
        if (!Object.keys(args).every(k => ['file_path', 'content', 'limit', 'offset'].includes(k))) return deny
        try {
          const target = await lstat(join(scope.dir, file))
          allow = target.isFile() && target.nlink === 1
        } catch (e) {
          allow = exec.name === 'write' && (e as NodeJS.ErrnoException).code === 'ENOENT'
        }
      }
    } catch { return deny }
    return allow ? next() : deny
  }, { prepend: true })
}
