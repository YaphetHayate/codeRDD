import { readFileSync, realpathSync } from 'node:fs'
import { join } from 'node:path'
import { pathKey, present } from './catalog.mjs'

// Estimate static scope without launching test code or instrumenting a run.
// Only accept a unique named block with a recognizable end in a shared file.
function blocks(lines) {
  const ranges = new Map()
  for (const [start,line] of lines.entries()) {
    const match = /^(\s*)(?:(?:export\s+)?(?:async\s+)?function\s+([\w$-]+)\b.*\{\s*|(?:async\s+)?def\s+(\w+)\s*\(.*:\s*(?:#.*)?)$/i.exec(line)
    if (!match) continue
    const [,indent,braced,python] = match
    const name = braced || python
    let end = start+1
    while (end<lines.length) {
      const text = lines[end]
      if (text.trim() && !text.trimStart().startsWith('#') && text.search(/\S/)<=indent.length) break
      end++
    }
    const valid = python || lines[end]?.trim()==='}'
    ranges.set(name, valid && !ranges.has(name) ? [start,end+(braced?1:0)] : null)
  }
  return ranges
}

function fileLines(path,entries) {
  const lines=readFileSync(path,'utf8').split(/\r\n?|\n/)
  if (!entries.some(e=>e.hit)) return lines.filter(line=>line.trim()).length
  const ranges=blocks(lines)
  const skipped=new Set(), kept=new Set()
  for (const {selector,hit} of entries) {
    const name=selector.split('[')[0].split('::').at(-1)
    const range=ranges.get(name)
    if (!range) return
    for (let i=range[0];i<range[1];i++) if (lines[i].trim()) (hit?kept:skipped).add(i)
  }
  for (const i of kept) skipped.delete(i)
  return skipped.size
}

export function selectionLines(root,pool,cases) {
  const selected=new Set(cases.map(c=>c.feature+'/'+c.id))
  const files=new Map()
  try {
    for (const {feature,id,execution:{file,selector}} of pool) {
      if (!present(root,file)) return
      const path=realpathSync.native(join(root,file))
      const key=pathKey(path)
      if (!files.has(key)) files.set(key,{path,entries:[]})
      files.get(key).entries.push({selector,hit:selected.has(feature+'/'+id)})
    }
    let total=0
    for (const {path,entries} of files.values()) {
      if (entries.every(e=>e.hit)) continue
      const count=fileLines(path,entries)
      if (count===undefined) return
      total+=count
    }
    return total
  } catch {
    // Missing sources must never prevent the selected tests from running.
    return undefined
  }
}
