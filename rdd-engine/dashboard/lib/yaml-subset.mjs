/**
 * Fail-closed block-YAML subset reader (zero dependencies, pure function).
 *
 * The ops dashboard reads the DSH profile patch (`cordis.patch.yml`) only to
 * harvest provider / model candidate ids. That file is hand- and tool-written
 * YAML, but a full YAML implementation would be the first third-party code block
 * in a zero-dependency, build-less engine — and a candidate list is the one place
 * where a WRONG value is worse than a missing one (picking a bogus route makes the
 * next launch fail-loud). So this reader deliberately understands only the
 * constructs the DSH patch layer actually uses and answers every unknown construct
 * with an explicit `problem` for the whole document, never a guess:
 *
 *   supported   block mappings, block sequences (`- k: v`, `- 标量`, `-` + block),
 *               plain / single-quoted / double-quoted scalars, `#` comments,
 *               blank lines, one optional leading `---`, empty flow collections
 *               (`[]` / `{}` — the spelling a serializer emits for an empty
 *               value, and the DSH harness fixture relies on), `!!tag`-prefixed
 *               opaque scalars, `|`/`>` block scalars as opaque text
 *   not read    non-empty flow collections (`{a: 1}` / `[1, 2]`) become opaque
 *               strings; their inner structure is never descended into
 *   rejected    anchors / aliases (`&a`, `*a`), `? ` explicit keys, `<<` merge
 *               keys, tab indentation, duplicate keys, multiple documents,
 *               directives (`%YAML`), unterminated quotes, bad indentation
 *
 * A `problem` message carries the category and a line number only — never a
 * fragment of the line. An ops page that renders source diagnostics must never
 * leak file content (the DSH patch holds provider settings), so the reader
 * cannot be the leak.
 */

/** A rejected document: category + line number, never line content. */
export class YamlSubsetProblem extends Error {
  /**
   * @param {'unsupported-yaml'|'duplicate-key'|'tab-indent'|'multi-doc'|'parse-error'} code
   * @param {number} line 1-based source line
   */
  constructor(code, line) {
    super(`${code} at line ${line}`)
    this.name = 'YamlSubsetProblem'
    this.code = code
    this.line = line
  }
}

/** Characters that may not start a plain scalar without being a construct. */
const CONSTRUCT_PREFIX = /^[&*?%@]/

/** A block-scalar header (`|`, `>`, `|-`, `>2-`, …) — the content stays opaque. */
function isBlockScalarHeader(text) {
  return /^[|>](?:[+-]?[0-9]?|[0-9]?[+-]?)$/.test(text)
}

/** The first `:` that ends a mapping key (followed by whitespace or EOL). */
function keyColonOf(content) {
  for (let index = 0; index < content.length; index += 1) {
    if (content[index] !== ':') continue
    if (index + 1 === content.length || /\s/.test(content[index + 1])) return index
  }
  return -1
}

/** Split one mapping line into key + raw value text (`null` when not a key). */
function splitEntry(content) {
  const colon = keyColonOf(content)
  if (colon < 0) return null
  return { key: content.slice(0, colon).trim(), rest: content.slice(colon + 1) }
}

/** True for a block-sequence line (`-`, `- x`). */
function isSeqItem(content) {
  return content === '-' || /^-(\s|$)/.test(content)
}

/** Cut a trailing ` #…` comment that is outside quotes. */
function stripComment(text) {
  let inSingle = false
  let inDouble = false
  for (let index = 0; index < text.length; index += 1) {
    const char = text[index]
    if (inSingle) {
      if (char === "'" && text[index + 1] === "'") index += 1
      else if (char === "'") inSingle = false
      continue
    }
    if (inDouble) {
      if (char === '\\') index += 1
      else if (char === '"') inDouble = false
      continue
    }
    if (char === "'") inSingle = true
    else if (char === '"') inDouble = true
    else if (char === '#' && (index === 0 || /\s/.test(text[index - 1]))) return text.slice(0, index).trimEnd()
  }
  return text
}

/** Index of a quoted scalar's closing quote (`-1` when unterminated). */
function quoteEndOf(text) {
  const quote = text[0]
  for (let index = 1; index < text.length; index += 1) {
    if (text[index] === '\\' && quote === '"') {
      index += 1
      continue
    }
    if (text[index] !== quote) continue
    if (quote === "'" && text[index + 1] === "'") {
      index += 1
      continue
    }
    return index
  }
  return -1
}

/** Unescape one double-quoted scalar body (single-quoted uses `''`). */
function unquote(text, line) {
  const end = quoteEndOf(text)
  if (end < 0 || text.slice(end + 1).trim() !== '') throw new YamlSubsetProblem('parse-error', line)
  const body = text.slice(1, end)
  if (text[0] === "'") return body.replace(/''/g, "'")
  return body.replace(/\\(.)/g, (match, char) => {
    if (char === 'n') return '\n'
    if (char === 't') return '\t'
    if (char === 'r') return '\r'
    if (char === 'b') return '\b'
    if (char === 'f') return '\f'
    return char
  })
}

/**
 * Resolve one inline scalar. `!!tag` prefixes keep their remainder as an opaque
 * string (the patch layer's `!!js` expressions are executable YAML we never
 * evaluate); non-empty flow collections stay opaque for the same reason.
 */
function parseScalar(text, line) {
  if (text[0] === "'" || text[0] === '"') return unquote(text, line)
  if (text.startsWith('!!') || (text[0] === '!' && text.length > 1)) {
    const body = text.replace(/^!{1,2}\S*\s*/, '')
    return body === '' ? null : body
  }
  if (CONSTRUCT_PREFIX.test(text)) throw new YamlSubsetProblem('unsupported-yaml', line)
  if (text === '[]') return []
  if (text === '{}') return {}
  if (text[0] === '[' || text[0] === '{') return text
  if (text === '~' || /^(?:null|Null|NULL)$/.test(text)) return null
  if (/^(?:true|True|TRUE)$/.test(text)) return true
  if (/^(?:false|False|FALSE)$/.test(text)) return false
  return text
}

/** One `{indent, content, line}` record per significant source line. */
function prepareLines(text) {
  const lines = []
  let started = false
  let ended = false
  const source = text.split('\n')
  for (let index = 0; index < source.length; index += 1) {
    const number = index + 1
    const raw = source[index].replace(/\r$/, '')
    if (raw.trim() === '') continue
    const indentText = /^[ \t]*/.exec(raw)[0]
    if (indentText.includes('\t')) throw new YamlSubsetProblem('tab-indent', number)
    const indent = indentText.length
    const content = stripComment(raw.slice(indent)).trimEnd()
    if (content === '') continue
    if (indent === 0 && content === '---') {
      if (started || ended) throw new YamlSubsetProblem('multi-doc', number)
      continue
    }
    if (indent === 0 && /^---\s/.test(content)) throw new YamlSubsetProblem('unsupported-yaml', number)
    if (indent === 0 && content === '...') {
      ended = true
      started = true
      continue
    }
    if (ended) throw new YamlSubsetProblem('multi-doc', number)
    started = true
    lines.push({ indent, content, line: number })
  }
  return lines
}

/** A block scalar's following more-indented lines, dedented, kept opaque. */
function readBlockScalar(lines, index, parentIndent) {
  const collected = []
  let blockIndent = null
  let cursor = index
  while (cursor < lines.length) {
    const line = lines[cursor]
    if (line.indent <= parentIndent) break
    if (blockIndent === null) blockIndent = line.indent
    if (line.indent < blockIndent) break
    collected.push(`${' '.repeat(line.indent - blockIndent)}${line.content}`)
    cursor += 1
  }
  return { value: collected.join('\n'), next: cursor }
}

/** Parse one mapping entry into `entries`; returns the next line index. */
function parseEntry(entries, content, indent, line, nextIndex, lines) {
  if (/^\?(?:\s|$)/.test(content)) throw new YamlSubsetProblem('unsupported-yaml', line)
  const split = splitEntry(content)
  if (split === null || split.key === '') throw new YamlSubsetProblem('parse-error', line)
  if (split.key === '<<' || split.key[0] === '?') throw new YamlSubsetProblem('unsupported-yaml', line)
  if (Object.prototype.hasOwnProperty.call(entries, split.key)) throw new YamlSubsetProblem('duplicate-key', line)
  const valueText = split.rest.trim()
  if (valueText !== '' && isBlockScalarHeader(valueText)) {
    const block = readBlockScalar(lines, nextIndex, indent)
    entries[split.key] = block.value
    return block.next
  }
  if (valueText !== '') {
    entries[split.key] = parseScalar(valueText, line)
    return nextIndex
  }
  const next = lines[nextIndex]
  if (next !== undefined && next.indent > indent) {
    const child = parseBlock(lines, nextIndex, next.indent)
    entries[split.key] = child.value
    return child.next
  }
  if (next !== undefined && next.indent === indent && isSeqItem(next.content)) {
    const child = parseSeq(lines, nextIndex, indent)
    entries[split.key] = child.value
    return child.next
  }
  entries[split.key] = null
  return nextIndex
}

/** Parse a block sequence at `indent`; returns `{value, next}`. */
function parseSeq(lines, index, indent) {
  const items = []
  let cursor = index
  while (cursor < lines.length) {
    const line = lines[cursor]
    if (line.indent < indent) break
    if (line.indent > indent) throw new YamlSubsetProblem('parse-error', line.line)
    if (!isSeqItem(line.content)) break
    const afterDash = line.content.slice(1)
    const pad = /^[ \t]*/.exec(afterDash)[0].length
    const rest = afterDash.slice(pad).trim()
    cursor += 1
    if (rest === '') {
      const child = lines[cursor] !== undefined && lines[cursor].indent > indent
        ? parseBlock(lines, cursor, lines[cursor].indent)
        : { value: null, next: cursor }
      items.push(child.value)
      cursor = child.next
      continue
    }
    if (isBlockScalarHeader(rest)) {
      const block = readBlockScalar(lines, cursor, indent)
      items.push(block.value)
      cursor = block.next
      continue
    }
    if (isSeqItem(rest)) throw new YamlSubsetProblem('unsupported-yaml', line.line)
    if (splitEntry(rest) === null) {
      items.push(parseScalar(rest, line.line))
      continue
    }
    const child = parseInlineMap(lines, cursor, indent + 1 + pad, rest, line.line)
    items.push(child.value)
    cursor = child.next
  }
  return { value: items, next: cursor }
}

/** Parse the mapping that starts inline on a sequence item's first line. */
function parseInlineMap(lines, index, keyIndent, firstContent, firstLine) {
  const entries = {}
  let cursor = parseEntry(entries, firstContent, keyIndent, firstLine, index, lines)
  while (cursor < lines.length) {
    const line = lines[cursor]
    if (line.indent < keyIndent) break
    if (line.indent > keyIndent) throw new YamlSubsetProblem('parse-error', line.line)
    if (isSeqItem(line.content)) throw new YamlSubsetProblem('parse-error', line.line)
    cursor = parseEntry(entries, line.content, keyIndent, line.line, cursor + 1, lines)
  }
  return { value: entries, next: cursor }
}

/** Parse a block mapping at `indent`; returns `{value, next}`. */
function parseMap(lines, index, indent) {
  const entries = {}
  let cursor = index
  while (cursor < lines.length) {
    const line = lines[cursor]
    if (line.indent < indent) break
    if (line.indent > indent) throw new YamlSubsetProblem('parse-error', line.line)
    if (isSeqItem(line.content)) break
    cursor = parseEntry(entries, line.content, indent, line.line, cursor + 1, lines)
  }
  return { value: entries, next: cursor }
}

/** Parse one block at `indent` (sequence or mapping). */
function parseBlock(lines, index, indent) {
  if (isSeqItem(lines[index].content)) return parseSeq(lines, index, indent)
  return parseMap(lines, index, indent)
}

/**
 * A whole document that is one scalar (`[]`, `{}`, a single quoted/plain value)
 * instead of a mapping or sequence — the spelling a patch file uses when its
 * layer is empty.
 */
function parseScalarDocument(lines) {
  if (lines.length !== 1 || isSeqItem(lines[0].content) || splitEntry(lines[0].content) !== null) return null
  return { value: parseScalar(lines[0].content, lines[0].line), next: 1 }
}

/**
 * Parse the supported YAML subset.
 * @param {string} text the document body
 * @returns {{value: unknown, problem: {code: string, message: string, line: number}|null}}
 */
export function parseYamlSubset(text) {
  let lines
  try {
    lines = prepareLines(typeof text === 'string' ? text : '')
  } catch (error) {
    if (error instanceof YamlSubsetProblem) return { value: null, problem: toProblem(error) }
    return { value: null, problem: { code: 'parse-error', message: 'parse-error at line 1', line: 1 } }
  }
  if (lines.length === 0) return { value: null, problem: null }
  try {
    const scalarDocument = parseScalarDocument(lines)
    const parsed = scalarDocument === null ? parseBlock(lines, 0, lines[0].indent) : scalarDocument
    if (parsed.next < lines.length) throw new YamlSubsetProblem('parse-error', lines[parsed.next].line)
    return { value: parsed.value, problem: null }
  } catch (error) {
    if (error instanceof YamlSubsetProblem) return { value: null, problem: toProblem(error) }
    return { value: null, problem: { code: 'parse-error', message: `parse-error at line ${lines[0].line}`, line: lines[0].line } }
  }
}

/** Serialise a problem without ever including source text. */
function toProblem(error) {
  return { code: error.code, message: error.message, line: error.line }
}
