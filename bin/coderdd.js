#!/usr/bin/env node
const fs = require('node:fs');
const path = require('node:path');
const { spawnSync } = require('node:child_process');

// npm link points here even when dist is missing or predates the update command.
// Only a source checkout contains tsconfig.json and src/cli/index.ts.
const root = path.resolve(__dirname, '..');
const args = process.argv.slice(2);
if (args[0] === 'update' && fs.existsSync(path.join(root, 'tsconfig.json')) &&
    fs.existsSync(path.join(root, 'src', 'cli', 'index.ts'))) {
  const preview = args.some(arg => ['--dry-run', '--help', '-h'].includes(arg));
  if (!preview) {
    const compiler = path.join(root, 'node_modules', 'typescript', 'bin', 'tsc');
    if (!fs.existsSync(compiler)) {
      console.error('缺少 TypeScript，请在 codeRDD 源码仓库执行 npm install。');
      process.exit(1);
    }
    console.log('编译本地 codeRDD CLI…');
    const result = spawnSync(process.execPath, [compiler, '-p', 'tsconfig.json', '--noEmitOnError'],
      { cwd: root, stdio: 'inherit' });
    if (result.status !== 0) {
      console.error(result.error?.message || 'CLI 编译失败，已停止更新。');
      process.exit(1);
    }
  } else if (!fs.existsSync(path.join(root, 'dist', 'cli', 'index.js'))) {
    console.error('预览需要已编译的 CLI，请先在 codeRDD 源码仓库执行 npm run build。');
    process.exit(1);
  }
}

require('../dist/cli/index.js');
