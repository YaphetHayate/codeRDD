import { Command } from 'commander';
import { VERSION } from '../core/config';
import { runInit } from '../core/init';
import { runUpdate } from '../core/update';
import { runUninstall } from '../core/uninstall';
import { runDsh } from '../core/dsh';

const program = new Command();

program
  .name('coderdd')
  .description('RDD 工作流安装器：skills 安装到 .rdd/ 作为唯一真实源，并将 AI 客户端目录链接到它')
  .version(VERSION);

program
  .command('init')
  .description('在目标目录安装 RDD 工作流（交互式，或用 --tools/--roles 非交互）')
  .argument('[target]', '目标项目目录', '.')
  .option('--tools <tools>', '要适配的客户端，逗号分隔（opencode,claude）')
  .option('--roles <roles>', '要安装的角色，逗号分隔（engine,pm,cto,ux,dev,qa,eval,pse,auditor）')
  .option('--force', '内容不同的受管理文件直接覆盖')
  .option('--yes', '跳过交互确认，使用默认值（全部角色，opencode）')
  .action(async (target: string, opts) => {
    await runInit({ target, tools: opts.tools, roles: opts.roles, force: !!opts.force, yes: !!opts.yes });
  });

program
  .command('update')
  .description('按组件更新，项目级优先，用户级兜底')
  .argument('[target]', '目标项目目录', '.')
  .option('--dry-run', '预览更新范围，不构建、不写入')
  .option('--project-only', '只更新项目安装清单内的内容')
  .option('--profile <name>', '选择 DSH profile', 'web')
  .option('--offline <dir>', '用户级组件使用指定发行包目录和 SHA256SUMS')
  .action(async (target: string, opts) => {
    await runUpdate({ target, ...opts });
  });

program
  .command('uninstall')
  .description('按安装清单卸载（保留 .rdd 运行时数据）')
  .argument('[target]', '目标项目目录', '.')
  .action(async (target: string) => {
    await runUninstall({ target });
  });

const dsh = program.command('dsh').description('管理用户级 codeRDD 和 DSH profile');
dsh.command('install')
  .description('安装或升级引擎、技能、探索、Goal Tree 和角色预设')
  .option('--profile <name>', 'DSH profile', 'web')
  .option('--release <tag>', 'GitHub Release 标签，例如 v1.2.0')
  .option('--offline <dir>', '使用本地四个 tgz 和 SHA256SUMS')
  .action(opts => runDsh('install', opts));
dsh.command('status')
  .description('检查当前 profile 和用户级安装，缺件时返回非零')
  .option('--profile <name>', 'DSH profile', 'web')
  .action(opts => runDsh('status', opts));

program.parseAsync(process.argv).catch((err: Error) => {
  console.error(`错误: ${err.message}`);
  process.exitCode = 1;
});
