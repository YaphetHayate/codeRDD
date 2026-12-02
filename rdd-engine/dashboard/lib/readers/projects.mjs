// Reader: the managed-project list as card / switcher-row view models.
//
// One entry per stored project: display name (directory basename), reachability
// (probed per request, never persisted — a restored directory becomes reachable
// again automatically) and, only when the caller asks for detail, the project's
// own RDD version (`.rdd/install.json`) plus its requirement-archive count.
// Unreachable entries are kept (only annotated) and never deep-read.
import { basename, join } from 'node:path'

import { makeEnvelope, readJson } from '../io.mjs'
import { INSTALL_JSON_REL, validateProjectRoot } from '../paths.mjs'
import { PROJECT_LIST_CAP } from '../project-list.mjs'
import { countArchiveDirs } from './archives.mjs'

const DOMAIN = 'projects'
const SOURCE = '~/.rdd/dashboard/projects.json + <项目>/.rdd/install.json'

/** Visible reason line for a dead entry (UX C9), keyed by the verdict code. */
const UNREACHABLE_REASONS = {
  'no-rdd-dir': '目录不存在（可能已删除或移动）。用顶栏「切换」重新选择。',
  'not-data-root': '不再是 RDD 数据根（缺少 changes/ 等数据目录）。用顶栏「切换」重新选择。',
}

/** Short tooltip form of the same reason (UX C9 title). */
const UNREACHABLE_TITLES = {
  'no-rdd-dir': '目录不存在（可能已删除或移动）',
  'not-data-root': '不再是 RDD 数据根（缺少 changes/ 等数据目录）',
}

/** Compare project roots tolerantly (separator + win32 case). */
function sameProjectRoot(left, right) {
  if (typeof left !== 'string' || typeof right !== 'string') return false
  const normalize = (value) => value.replace(/\\/g, '/').replace(/\/+$/, '').toLowerCase()
  return normalize(left) === normalize(right)
}

/** The project's own installed RDD version, or null when unrecorded. */
function readRddVersion(projectRoot) {
  const parsed = readJson(join(projectRoot, INSTALL_JSON_REL))
  const version = parsed.value !== null && typeof parsed.value === 'object' ? parsed.value.version : undefined
  return typeof version === 'string' && version.trim() !== '' ? version.trim() : null
}



/**
 * Map stored entries onto the card shape shared by the home view, the switcher
 * panel and `GET /api/projects`.
 * @param {object[]} entries
 * @param {{currentRoot?: string, detail?: boolean}} [options]
 * @returns {object[]}
 */
export function readProjects(entries, options = {}) {
  const currentRoot = options.currentRoot
  const detail = options.detail === true
  const projects = []
  for (const entry of Array.isArray(entries) ? entries : []) {
    if (entry === null || typeof entry !== 'object') continue
    const projectRoot = typeof entry.projectRoot === 'string' ? entry.projectRoot : ''
    if (projectRoot === '') continue
    const verdict = validateProjectRoot(projectRoot)
    const reachable = verdict.ok === true
    const card = {
      name: basename(projectRoot),
      projectRoot,
      isCurrent: sameProjectRoot(projectRoot, currentRoot),
      reachable,
      unreachableReason: reachable ? null : UNREACHABLE_REASONS[verdict.code] ?? verdict.message ?? '',
      unreachableTitle: reachable ? null : UNREACHABLE_TITLES[verdict.code] ?? '',
      rddVersion: null,
      archiveCount: null,
      addedAt: typeof entry.addedAt === 'string' ? entry.addedAt : '',
      lastUsedAt: typeof entry.lastUsedAt === 'string' ? entry.lastUsedAt : '',
    }
    if (detail && reachable) {
      card.rddVersion = readRddVersion(verdict.projectRoot)
      card.archiveCount = countArchiveDirs(verdict.projectRoot)
    }
    projects.push(card)
  }
  return projects
}

/**
 * `GET /api/projects` envelope (data face, same shape as every other domain).
 * @param {object[]} projects
 * @param {{engineVersion?: string, cap?: number, listPath?: string, currentRoot?: string, error?: string|null}} [options]
 */
export function buildProjectsEnvelope(projects, options = {}) {
  const env = makeEnvelope(DOMAIN, SOURCE)
  env.available = true
  env.data = {
    projects,
    engineVersion: options.engineVersion ?? null,
    cap: options.cap ?? PROJECT_LIST_CAP,
    listPath: options.listPath ?? null,
    currentRoot: options.currentRoot ?? null,
  }
  if (options.error) {
    env.meta.notes.push(`已纳管清单读取失败（${options.listPath}）：${options.error}`)
  }
  return env
}