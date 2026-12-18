import { existsSync } from 'node:fs'
import { delimiter, dirname, join } from 'node:path'
import { fileURLToPath } from 'node:url'
import { present } from './catalog.mjs'

function powershell() {
  if (process.platform!=='win32') return 'pwsh'
  return (process.env.PATH??'').split(delimiter).map(dir=>join(dir,'pwsh.exe')).find(existsSync) ?? 'powershell.exe'
}

function pytestCommand(root,script,selector) {
  const venv = process.platform==='win32' ? '.venv/Scripts/python.exe' : '.venv/bin/python'
  let python, cwd
  for (let dir=dirname(script); ; dir=dirname(dir)) {
    if (!python && existsSync(join(dir,venv))) python=join(dir,venv)
    if (!cwd && ['pytest.ini','.pytest.ini','pyproject.toml','tox.ini','setup.cfg','pytest.toml']
        .some(file=>existsSync(join(dir,file)))) cwd=dir
    if (dir===root || dirname(dir)===dir) break
  }
  const adapter = fileURLToPath(new URL('./pytest_one.py',import.meta.url))
  return {cwd:cwd??root, command:[process.env.RDD_PYTHON || python || 'python',adapter,script,selector],
    env:{...process.env,PYTEST_ADDOPTS:'',PYTHONIOENCODING:'utf-8'}}
}

export function commandFor(root,c) {
  const {runner,file,selector} = c.execution
  if (!present(root,file)) throw Error('执行入口已失效')
  const script = join(root,file)
  const pytest = runner==='pytest' ? pytestCommand(root,script,selector) : null
  const [cmd,...args] = pytest?.command ?? {
    node:[process.execPath,script,selector],
    python:['python',script,selector],
    powershell:[runner==='powershell' && powershell(),'-NoProfile','-NonInteractive',
      ...(process.platform==='win32'?['-ExecutionPolicy','RemoteSigned']:[]),'-File',script,selector]
  }[runner]
  return {cmd,args,cwd:pytest?.cwd??root,env:pytest?.env??process.env}
}
