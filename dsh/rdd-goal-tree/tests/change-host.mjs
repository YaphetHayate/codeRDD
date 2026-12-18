// Optional real DSH tool pipeline integration, using the sibling checkout's own fixtures.
import assert from 'node:assert/strict'
import { createRequire } from 'node:module'
import { join, resolve } from 'node:path'
import { pathToFileURL } from 'node:url'
import { mkdirSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs'
import { captureChanges } from '../lib/change-capture.js'
import { changeSet } from '../../../rdd-engine/scripts/change-set.mjs'

const base = resolve(process.env.DSH_CHECKOUT ?? '../dsh/deepseek-harness')
const modules = createRequire(join(base,'packages/deliverables/workspace-changes/package.json'))
const load = name => import(pathToFileURL(modules.resolve('@deepseek-ai/'+name)))
const {Context} = await load('cordis')
const {provideWorkingDirectoryFixture} = await load('dsh-agent-loop-testkit')
const {executeToolFixture} = await load('dsh-tool-testkit')
const {LocalFileSystem} = await load('dsh-fs-local')
const ctx = new Context()
const scratch = resolve('.rdd/tmp')
mkdirSync(scratch,{recursive:true})
const cwd = mkdtempSync(join(scratch,'real-dsh-'))
try {
  for (const name of ['session','subprocess-local']) await ctx.plugin((await load('dsh-'+name)).default)
  provideWorkingDirectoryFixture(ctx,cwd)
  for (const name of ['session-projection','system-prompt','tools']) await ctx.plugin((await load('dsh-'+name)).default)
  await ctx.plugin(await load('dsh-tool-executor-native'))
  await ctx.plugin(LocalFileSystem,{cwd})
  await ctx.plugin(await load('dsh-fs-observation-policy'))
  await ctx.plugin(await load('dsh-tool-fs'),{applyPatch:true})
  await ctx.plugin({name:'capture-test',apply:ctx=>captureChanges(ctx)})
  const session = ctx.sessions.create('test-worker',{meta:{cwd}})
  const dir = join(cwd,'.rdd/goal-trees/r1')
  mkdirSync(join(dir,'state/claims'),{recursive:true})
  const put=(name,obj)=>writeFileSync(join(dir,name+'.json'),JSON.stringify(obj))
  put('bridge',{nodes:{n1:{task_id:1}}})
  put('state/tree',{nodes:[{id:'n1',role:'dev',status:'claimed',claimed_at:'t1'}]})
  put('state/claims/n1',{run_id:'r1',node_id:'n1',dsh_session_id:session.id,claimed_at:'t1'})
  let index=0
  async function execute(name,args) {
    const outcome = await executeToolFixture(ctx,{agent:{session},signal:new AbortController().signal,
      callId:'tool-'+(++index),name,arguments:args})
    assert.equal(outcome.isError,false,JSON.stringify(outcome.content))
  }
  const patch = body => execute('apply_patch',{input:'*** Begin Patch\n'+body+'\n*** End Patch'})
  await patch('*** Add File: demo.txt\n+alpha')
  await execute('read',{file_path:'demo.txt'})
  await patch('*** Update File: demo.txt\n@@\n-alpha\n+beta')
  await patch('*** Delete File: demo.txt')
  const set = changeSet(cwd,'r1','n1')
  assert.deepEqual(set.events.map(e=>e.operation),['write','edit','delete'])
  assert.deepEqual(set.files,['demo.txt'])
  console.log('RDD_PASS real-dsh')
} finally {
  await ctx.fiber.dispose()
  rmSync(cwd,{recursive:true,force:true})
}
