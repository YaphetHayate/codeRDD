import { parseArgs } from 'node:util'
import { resolve } from 'node:path'
import { binding, changeSet, publish } from './change-set.mjs'

const usage = [
  'rdd-changes record --run RUN --node NODE --file PATH [--file PATH ...] [--operation edit|write|delete]',
  'rdd-changes list --run RUN [--node NODE] [--project DIR] [--json]'
].join('\n')
const string = {type:'string'}
function main() {
  const {values:f,positionals} = parseArgs({allowPositionals:true,options:{
    run:string,node:string,project:string,file:{...string,multiple:true},operation:string,
    json:{type:'boolean'},help:{type:'boolean'}
  }})
  if (f.help) return console.log(usage)
  const root = resolve(f.project??'.')
  if (positionals.length!==1 || !f.run) throw Error(usage)
  if (positionals[0]==='record') {
    if (!f.node || !f.file?.length) throw Error(usage)
    const owner = binding(root,f.run,f.node)
    if (process.env.DSH_SESSION_ID && owner.session_id && owner.session_id!==process.env.DSH_SESSION_ID)
      throw Error('当前 DSH 会话与认领不符')
    publish(root,owner,f.file.map(path=>({path,operation:f.operation??'edit'})),'cli')
  } else if (positionals[0]!=='list' || f.file || f.operation) throw Error(usage)
  const result = changeSet(root,f.run,f.node)
  if (f.json) return console.log(JSON.stringify(result,null,2))
  for (const e of result.events)
    console.log(e.at,'T'+e.task_id,e.node_id,e.role,e.source==='cli'?'声明':'宿主记录',e.operation,e.path)
  console.log('召回范围',result.files.length,'个文件')
  for (const w of result.warnings) console.warn('提示 '+w)
}
try { main() } catch (e) {
  if (process.argv.includes('--json')) console.log(JSON.stringify({ok:false,error:e.message}))
  else console.error(e.message)
  process.exitCode=2
}
