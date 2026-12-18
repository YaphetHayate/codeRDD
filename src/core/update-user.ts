import { execFileSync } from 'node:child_process';
import { copyFileSync, existsSync, mkdtempSync, rmSync, writeFileSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, resolve } from 'node:path';
import { SOURCE_ROOT } from './config';
import { runDsh } from './dsh';
import { sha256 } from './fs-utils';

interface UserPlan {
  dsh: string;
  profile: string;
  parts: string[];
  skills: string[];
}

const packages = [
  { parts: ['engine'], script: 'engine-package', folder: 'engine', file: 'rdd-engine.tgz' },
  { parts: ['skills', 'patch', 'rdd-skills'], script: 'skills-package', folder: 'skills', file: 'rdd-skills.tgz' },
  { parts: ['dsh-rdd-explore'], script: 'dsh-plugin', folder: 'plugin', file: 'dsh-rdd-explore.tgz' },
  { parts: ['dsh-rdd-goal-tree'], script: 'dsh-goal-tree', folder: 'plugin', file: 'dsh-rdd-goal-tree.tgz' },
];

function findCheckout() {
  const configured = process.env.DSH_CHECKOUT || process.env.RDD_DSH_CHECKOUT;
  if (configured) return resolve(configured);
  return ['deepseek-harness', 'deepseek-harness-master']
    .map(name => resolve(SOURCE_ROOT, '..', 'dsh', name))
    .find(dir => existsSync(join(dir, 'pnpm-workspace.yaml')));
}

function buildPackages(parts: string[], stage: string, checkout?: string) {
  const env = { ...process.env, npm_config_loglevel: 'error' };
  if (checkout) Object.assign(env, { DSH_CHECKOUT: checkout, RDD_DSH_CHECKOUT: checkout });
  const sums = [];
  for (const pkg of packages) {
    if (!pkg.parts.some(part => parts.includes(part))) continue;
    const script = join(SOURCE_ROOT, 'scripts', `build-${pkg.script}.mjs`);
    if (!existsSync(script)) throw new Error('当前 CLI 未附带源码构建脚本，请通过 --offline 指定发行包目录。');
    execFileSync(process.execPath, [script], { cwd: SOURCE_ROOT, env, stdio: 'inherit' });
    const file = join(stage, pkg.file);
    copyFileSync(join(SOURCE_ROOT, 'dist', pkg.folder, pkg.file), file);
    sums.push(`${sha256(file)}  ${pkg.file}`);
  }
  writeFileSync(join(stage, 'SHA256SUMS'), sums.join('\n') + '\n');
}

export function updateUser(plan: UserPlan, offline?: string): void {
  const checkout = findCheckout();
  const cli = checkout && join(checkout, 'apps', 'cli', 'lib', 'bin.js');
  const stage = offline ? resolve(offline) : mkdtempSync(join(tmpdir(), 'coderdd-update-'));
  try {
    if (!offline) buildPackages(plan.parts, stage, checkout);
    runDsh('update', { ...plan, offline: stage,
      cli: !process.env.CODERDD_DSH_CLI && cli && existsSync(cli) ? cli : undefined });
  } finally {
    if (!offline) rmSync(stage, { recursive: true, force: true });
  }
}
