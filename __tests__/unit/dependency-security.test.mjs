import { createRequire } from 'node:module';
import { readFileSync } from 'node:fs';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { describe, expect, it } from 'vitest';

const require = createRequire(import.meta.url);
const REPO_ROOT = fileURLToPath(new URL('../..', import.meta.url));

describe('依赖安全回归', () => {
  it('brace-expansion 使用 CVE-2026-102276/102277/102278 的 1.x 修复版且保持 CommonJS 兼容', () => {
    const { version } = require('brace-expansion/package.json');
    const expand = require('brace-expansion');

    expect(version).toBe('1.1.21');
    expect(typeof expand).toBe('function');
    expect(expand('file{1,2}.txt')).toEqual(['file1.txt', 'file2.txt']);
  });

  it('minimatch@3 仍能通过安全回补版执行 brace 匹配', () => {
    const minimatch = require('minimatch');

    expect(minimatch('file2.txt', 'file{1,2}.txt')).toBe(true);
    expect(minimatch('file3.txt', 'file{1,2}.txt')).toBe(false);
  });

  it('安全回补会限制展开结果总长度，避免无界内存增长', () => {
    const expand = require('brace-expansion');

    expect(expand('{a,b}{c,d}', { maxLength: 3 })).toEqual(['ac']);
  });

  it('deepmerge 固定在 CVE-2026-93753 影响范围之外的兼容版本', () => {
    const lockfile = readFileSync(join(REPO_ROOT, 'pnpm-lock.yaml'), 'utf8');
    const lockedVersions = [...lockfile.matchAll(/^ {2}'?deepmerge@([^():\s]+)(?:\([^)]*\))?'?:/gm)].map(
      (match) => match[1],
    );

    expect(lockedVersions.length).toBeGreaterThan(0);
    expect(lockedVersions.every((version) => version === '4.1.2')).toBe(true);
  });

  it('安全 overrides 单一来源在 pnpm-workspace.yaml（pnpm 12 不再读 package.json 的 pnpm 字段）', () => {
    const pkg = JSON.parse(readFileSync(join(REPO_ROOT, 'package.json'), 'utf8'));
    const workspace = readFileSync(join(REPO_ROOT, 'pnpm-workspace.yaml'), 'utf8');

    // package.json 的 pnpm 字段在 pnpm 12 会被整段忽略，两处并存会造成版本相关的歧义
    expect(pkg.pnpm?.overrides).toBeUndefined();

    const overridesBlock = workspace.match(/^overrides:\n((?: {2}\S.*\n)+)/m);
    expect(overridesBlock, 'pnpm-workspace.yaml 应包含 overrides 段').toBeTruthy();
    expect(overridesBlock[1]).toContain('brace-expansion: 1.1.21');
    expect(overridesBlock[1]).toContain('deepmerge: 4.1.2');
    expect(overridesBlock[1]).toContain('nanoid: 6.0.2');
    expect(overridesBlock[1]).toContain("'@puppeteer/browsers': 3.2.6");
    expect(overridesBlock[1]).toContain('cross-spawn: 7.1.1');
  });

  it('cross-spawn 固定在 Windows 参数注入修复版（GHSA-w3gc-668g-rf8f / GHSA-m6qr-m48x-3xhh）', () => {
    const lockfile = readFileSync(join(REPO_ROOT, 'pnpm-lock.yaml'), 'utf8');
    const lockedVersions = [...lockfile.matchAll(/^ {2}'?cross-spawn@([^():\s]+)(?:\([^)]*\))?'?:/gm)].map(
      (match) => match[1],
    );

    expect(lockedVersions.length).toBeGreaterThan(0);
    expect(lockedVersions.every((version) => version === '7.1.1')).toBe(true);
  });

  it('Renovate 不会覆盖 deepmerge 的安全版本锁定', () => {
    const renovate = JSON.parse(readFileSync(join(REPO_ROOT, 'renovate.json'), 'utf8'));
    const deepmergeRule = renovate.packageRules.find((rule) => rule.matchPackageNames?.includes('deepmerge'));

    expect(deepmergeRule?.enabled).toBe(false);
  });
});
