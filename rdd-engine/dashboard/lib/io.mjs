// Tolerant filesystem reads shared by every reader.
//
// All RDD data files are UTF-8 without BOM (.rdd/ encoding convention), but the
// dashboard must also survive BOM-carrying writers and half-written lines while
// other role sessions keep writing the same files. Every helper therefore
// degrades to null/[] plus a note instead of throwing.
import { createHash } from 'node:crypto'
import { mkdirSync, readFileSync, readdirSync, renameSync, statSync, unlinkSync, writeFileSync } from 'node:fs'
import { basename, dirname, join } from 'node:path'

import { isExcludedPath } from './paths.mjs'

/**
 * Read a text file, stripping a UTF-8 BOM if a writer left one.
 * @param {string} absolutePath
 * @returns {{text: string|null, error: string|null}}
 */
export function readText(absolutePath) {
  try {
    const raw = readFileSync(absolutePath, 'utf8')
    return { text: raw.charCodeAt(0) === 0xfeff ? raw.slice(1) : raw, error: null }
  } catch (error) {
    if (error.code === 'ENOENT') return { text: null, error: null }
    return { text: null, error: error.message }
  }
}

/**
 * Parse JSON text defensively.
 * @param {string|null} text
 * @returns {{value: unknown|null, error: string|null}}
 */
export function parseJson(text) {
  if (text === null || text === undefined || text.trim() === '') {
    return { value: null, error: null }
  }
  try {
    return { value: JSON.parse(text), error: null }
  } catch (error) {
    return { value: null, error: error.message }
  }
}

/**
 * Read + parse a JSON file in one step.
 * @param {string} absolutePath
 * @returns {{value: unknown|null, missing: boolean, error: string|null}}
 */
export function readJson(absolutePath) {
  const { text, error } = readText(absolutePath)
  if (text === null) return { value: null, missing: error === null, error }
  const parsed = parseJson(text)
  return { value: parsed.value, missing: false, error: parsed.error }
}

/**
 * Strip JSONC decorations (line comments, block comments, trailing commas)
 * outside string literals, then parse. Some agent tools ship their static config
 * as JSONC; the dashboard only needs the whitelisted subtree, and the error text
 * stays a bare parser message (position only, never file content).
 * @param {string} text
 * @returns {{value: unknown|null, error: string|null}}
 */
export function parseJsonc(text) {
  const body = text.charCodeAt(0) === 0xfeff ? text.slice(1) : text
  try {
    return { value: JSON.parse(stripTrailingCommas(stripJsComments(body))), error: null }
  } catch (error) {
    return { value: null, error: error instanceof Error ? error.message : String(error) }
  }
}

/**
 * Index just past the JSON string literal that starts at `start` (an opening
 * quote). An unterminated literal runs to the end of the text, which keeps the
 * tolerant header behaviour of both JSONC passes.
 */
function stringEndOf(text, start) {
  let index = start + 1
  while (index < text.length) {
    if (text[index] === '\\') {
      index += 2
      continue
    }
    if (text[index] === '"') return index + 1
    index += 1
  }
  return text.length
}

/**
 * The one "scan JSON text outside its string literals" walk shared by both JSONC
 * passes: string literals are copied verbatim (so a `//`, `/*` or `,` INSIDE a
 * string is never touched), and every other position is handed to `onCode`,
 * which returns the text to emit plus the index to visit next. Each pass keeps
 * only its own policy (comment skipping vs trailing-comma removal) — the string
 * state machine lives here once.
 * @param {string} text
 * @param {(source: string, index: number) => {emit: string, next: number}} onCode
 * @returns {string}
 */
function transformOutsideStrings(text, onCode) {
  let out = ''
  let index = 0
  while (index < text.length) {
    if (text[index] === '"') {
      const end = stringEndOf(text, index)
      out += text.slice(index, end)
      index = end
      continue
    }
    const step = onCode(text, index)
    out += step.emit
    index = step.next
  }
  return out
}

/** Remove line / block comments that sit outside a JSON string literal. */
function stripJsComments(text) {
  return transformOutsideStrings(text, (source, index) => {
    const char = source[index]
    if (char === '/' && source[index + 1] === '/') {
      let next = index + 2
      while (next < source.length && source[next] !== '\n') next += 1
      return { emit: '', next }
    }
    if (char === '/' && source[index + 1] === '*') {
      let next = index + 2
      while (next < source.length && !(source[next] === '*' && source[next + 1] === '/')) next += 1
      return { emit: '', next: Math.min(next + 2, source.length) }
    }
    return { emit: char, next: index + 1 }
  })
}

/** Remove commas that sit directly before `}` / `]` outside string literals. */
function stripTrailingCommas(text) {
  return transformOutsideStrings(text, (source, index) => {
    const char = source[index]
    if (char !== ',') return { emit: char, next: index + 1 }
    let lookahead = index + 1
    while (lookahead < source.length && /\s/.test(source[lookahead])) lookahead += 1
    const terminator = source[lookahead]
    return terminator === '}' || terminator === ']' ? { emit: '', next: index + 1 } : { emit: char, next: index + 1 }
  })
}

/**
 * SHA-256 of a UTF-8 text body as lowercase hex — the baseline hash both write
 * faces (inline patch preflight and raw apply) compare against.
 * @param {string} text
 * @returns {string}
 */
export function sha256Text(text) {
  return createHash('sha256').update(text, 'utf8').digest('hex')
}

/**
 * List directory entries (files + directories), never throwing.
 * @param {string} absolutePath
 * @returns {import('node:fs').Dirent[]}
 */
export function listEntries(absolutePath) {
  try {
    return readdirSync(absolutePath, { withFileTypes: true })
  } catch {
    return []
  }
}

/**
 * List non-excluded child directories, paired with their mtime.
 * @param {string} absolutePath
 * @returns {{name: string, path: string, mtimeMs: number}[]}
 */
export function listDirs(absolutePath) {
  return listEntries(absolutePath)
    .filter((entry) => entry.isDirectory() && !isExcludedPath(entry.name))
    .map((entry) => {
      const childPath = join(absolutePath, entry.name)
      let mtimeMs = 0
      try {
        mtimeMs = statSync(childPath).mtimeMs
      } catch {
        mtimeMs = 0
      }
      return { name: entry.name, path: childPath, mtimeMs }
    })
}

/**
 * List non-excluded files in a directory.
 * @param {string} absolutePath
 * @param {(name: string) => boolean} [accept]
 * @returns {{name: string, path: string, mtimeMs: number}[]}
 */
export function listFiles(absolutePath, accept = () => true) {
  return listEntries(absolutePath)
    .filter(
      (entry) =>
        entry.isFile() && !isExcludedPath(entry.name) && accept(entry.name)
    )
    .map((entry) => {
      const childPath = join(absolutePath, entry.name)
      let mtimeMs = 0
      try {
        mtimeMs = statSync(childPath).mtimeMs
      } catch {
        mtimeMs = 0
      }
      return { name: entry.name, path: childPath, mtimeMs }
    })
}

/**
 * Count directory entries that the exclusion rule rejects (for the explicit
 * "fixtures excluded" declaration the UI must show).
 * @param {string} absolutePath
 * @param {(name: string) => boolean} [accept]
 * @returns {number}
 */
export function countExcludedDirs(absolutePath, accept = () => true) {
  return listEntries(absolutePath).filter(
    (entry) => entry.isDirectory() && accept(entry.name) && isExcludedPath(entry.name)
  ).length
}

/**
 * Format a millisecond timestamp as an ISO-8601 UTC string (empty when absent).
 * @param {number} mtimeMs
 * @returns {string}
 */
export function isoFromMs(mtimeMs) {
  if (!Number.isFinite(mtimeMs) || mtimeMs <= 0) return ''
  return new Date(mtimeMs).toISOString()
}

/**
 * Write one JSON document atomically: mkdir -p the parent, write a sibling tmp
 * file, rename it over the target (same directory ⇒ same volume ⇒ atomic).
 * On failure the tmp file is best-effort unlinked and the ORIGINAL file stays
 * untouched — the caller never has to roll back.
 *
 * Serialisation is the shared write-face format: 2-space indent + one trailing
 * newline (identical to the search-config / ux-subagents writers).
 *
 * @param {string} targetPath absolute destination path
 * @param {unknown} value JSON-serialisable value
 * @returns {{path: string, bytes: number, writtenAt: string}}
 */
let atomicTmpSeq = 0
export function writeJsonAtomic(targetPath, value) {
  const body = `${JSON.stringify(value, null, 2)}\n`
  const dir = dirname(targetPath)
  atomicTmpSeq += 1
  const tmp = join(dir, `${basename(targetPath)}.${process.pid}-${atomicTmpSeq}.tmp`)
  try {
    mkdirSync(dir, { recursive: true })
    writeFileSync(tmp, body, 'utf8')
    renameSync(tmp, targetPath)
  } catch (error) {
    try {
      unlinkSync(tmp)
    } catch {
      /* best effort — the error below is the actionable one */
    }
    throw error
  }
  return { path: targetPath, bytes: Buffer.byteLength(body, 'utf8'), writtenAt: new Date().toISOString() }
}

/**
 * Build the unified response envelope every domain endpoint returns.
 * @param {string} domain
 * @param {string} source repo-relative description of the data source
 * @param {string[]} [notes]
 * @returns {{domain: string, available: boolean, meta: object, data: unknown}}
 */
export function makeEnvelope(domain, source, notes = []) {
  return {
    domain,
    available: false,
    meta: {
      source,
      generatedAt: new Date().toISOString(),
      notes: notes.filter((note) => typeof note === 'string' && note !== ''),
    },
    data: null,
  }
}
