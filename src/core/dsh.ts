import { spawnSync } from 'node:child_process';
import { join, resolve } from 'node:path';
import { SOURCE_ROOT } from './config';

export function validateProfile(profile: string): void {
  if (!/^[a-zA-Z0-9_][a-zA-Z0-9_.-]*$/.test(profile)) throw new Error('无效的 profile 名称。');
}

export function runDsh(action: 'install' | 'status' | 'update', opts: {
  profile: string; release?: string; offline?: string;
  parts?: string[]; skills?: string[]; cli?: string; dsh?: string;
}): void {
  if (process.platform !== 'win32') throw new Error('DSH 完整安装目前仅支持 Windows。');
  if (opts.offline && opts.release) throw new Error('--offline 与 --release 不能同时使用。');
  validateProfile(opts.profile);
  if (opts.release && !/^(latest|v\d+\.\d+\.\d+(-[\w.-]+)?)$/.test(opts.release)) {
    throw new Error('请指定 latest 或 vX.Y.Z 格式的发布标签。');
  }
  const args = ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-File',
    join(SOURCE_ROOT, 'scripts', 'install-rdd.ps1'), '-Profile', opts.profile];
  if (action === 'status') args.push('-Status');
  if (opts.offline) args.push('-Offline', resolve(opts.offline));
  if (opts.release) args.push('-Release', opts.release);
  if (action === 'update') {
    if (!opts.offline || !opts.parts?.length) throw new Error('缺少更新包或组件。');
    args.push('-UpdateParts', opts.parts.join(','));
    if (opts.skills?.length) args.push('-SkillNames', opts.skills.join(','));
  }
  const env = { ...process.env };
  if (opts.dsh) env.DSH_HOME = opts.dsh;
  if (opts.cli) env.CODERDD_DSH_CLI = opts.cli;
  const result = spawnSync('powershell.exe', args, { stdio: 'inherit', env });
  if (result.error) throw result.error;
  if (result.status !== 0) throw new Error('用户级操作失败，请检查上方错误后重试。');
}
