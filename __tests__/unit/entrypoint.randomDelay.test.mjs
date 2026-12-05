/**
 * 定时续期随机抖动（RENEW_DELAY_MAX_MINUTES）
 *
 * 固定 cron 触发后随机等待 0–N 分钟再访问，降低每天同一时刻请求的行为特征。
 * 仅定时触发生效：容器启动后的首次检查与手动 --once 通过 --no-delay 跳过。
 */
import { mkdtempSync, mkdirSync, writeFileSync, readFileSync, rmSync, chmodSync, existsSync } from 'node:fs';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { spawnSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';
import { describe, it, expect, afterEach } from 'vitest';

const REPO_ROOT = fileURLToPath(new URL('../..', import.meta.url));
const ENTRYPOINT_SRC = readFileSync(join(REPO_ROOT, 'entrypoint.sh'), 'utf8');

const cronRunBody = (() => {
  const match = ENTRYPOINT_SRC.match(/cat > \/app\/cron-run\.sh <<'CRONSCRIPT'([\s\S]*?)CRONSCRIPT/);
  if (!match) throw new Error('entrypoint.sh 中未找到 cron-run.sh heredoc');
  return match[1];
})();

const cleanups = [];

/** 以临时目录替换 /app，mock sleep 与 entrypoint，真实执行生成的 cron-run.sh */
function makeHarness() {
  const root = mkdtempSync(join(tmpdir(), 'entrypoint-delay-'));
  cleanups.push(root);
  const app = join(root, 'app');
  const bin = join(root, 'bin');
  mkdirSync(app);
  mkdirSync(bin);

  const sleepLog = join(root, 'sleep.log');
  writeFileSync(join(bin, 'sleep'), `#!/bin/bash\necho "$*" >> "${sleepLog}"\nexit 0\n`);

  const script = join(root, 'cron-run.sh');
  writeFileSync(script, cronRunBody.replaceAll('/app', app));
  writeFileSync(join(app, 'entrypoint.sh'), '#!/bin/bash\necho "mock-entrypoint $*"\nexit 0\n');

  for (const path of [join(bin, 'sleep'), join(app, 'entrypoint.sh'), script]) {
    chmodSync(path, 0o755);
  }

  return { root, app, bin, script, sleepLog };
}

function runScheduled(harness, { args = [], maxMinutes = 30, omitMax = false, cronSchedule = null } = {}) {
  const env = {
    PATH: `${harness.bin}:/usr/bin:/bin`,
    HOME: harness.root,
    TZ: 'Asia/Tokyo',
  };
  if (!omitMax) env.RENEW_DELAY_MAX_MINUTES = String(maxMinutes);
  // cron-run.sh 会 export CRON_SCHEDULE_DISPLAY="${CRON_SCHEDULE:-}"，据此推导调度间隔
  if (cronSchedule !== null) env.CRON_SCHEDULE = cronSchedule;

  return spawnSync('bash', [harness.script, ...args], {
    encoding: 'utf8',
    timeout: 5000,
    cwd: harness.app,
    env,
  });
}

function readSleeps(harness) {
  if (!existsSync(harness.sleepLog)) return [];
  return readFileSync(harness.sleepLog, 'utf8').trim().split('\n').filter(Boolean);
}

afterEach(() => {
  while (cleanups.length) {
    rmSync(cleanups.pop(), { recursive: true, force: true });
  }
});

describe('定时续期随机抖动（RENEW_DELAY_MAX_MINUTES）', () => {
  it('cron-run 白名单透传 RENEW_DELAY_MAX_MINUTES，默认 30 分钟', () => {
    expect(cronRunBody).toMatch(/^export RENEW_DELAY_MAX_MINUTES="\$\{RENEW_DELAY_MAX_MINUTES:-30\}"$/m);
  });

  it('定时 cron 触发不带 --no-delay；启动首次检查显式 --no-delay', () => {
    expect(ENTRYPOINT_SRC).toMatch(/echo "\$CRON_SCHEDULE \/app\/cron-run\.sh 2>&1/);
    expect(ENTRYPOINT_SRC).toMatch(/\/app\/cron-run\.sh --no-delay/);
  });

  it('定时触发会在执行前 sleep 0–N 分钟（默认 30 分钟）', () => {
    const harness = makeHarness();
    const result = runScheduled(harness, { omitMax: true });

    expect(result.error, `不应超时/异常: ${result.error}`).toBeUndefined();
    expect(result.status, `stdout:\n${result.stdout}\nstderr:\n${result.stderr}`).toBe(0);

    const sleeps = readSleeps(harness);
    expect(sleeps).toHaveLength(1);
    const seconds = Number(sleeps[0]);
    expect(Number.isInteger(seconds), `sleep 参数应为整数秒: ${sleeps[0]}`).toBe(true);
    expect(seconds).toBeGreaterThanOrEqual(0);
    expect(seconds).toBeLessThanOrEqual(30 * 60);

    // 随机延时必须在真正调用续期脚本之前
    expect(result.stdout).toContain('随机延时');
    expect(result.stdout.indexOf('随机延时')).toBeLessThan(result.stdout.indexOf('mock-entrypoint'));
  });

  it('--no-delay 跳过随机延时（启动首次检查 / 失败重试路径）', () => {
    const harness = makeHarness();
    const result = runScheduled(harness, { args: ['--no-delay'] });

    expect(result.status, `stdout:\n${result.stdout}\nstderr:\n${result.stderr}`).toBe(0);
    expect(readSleeps(harness)).toEqual([]);
    expect(result.stdout).not.toContain('随机延时');
    expect(result.stdout).toContain('mock-entrypoint');
  });

  it('RENEW_DELAY_MAX_MINUTES=0 关闭随机延时', () => {
    const harness = makeHarness();
    const result = runScheduled(harness, { maxMinutes: 0 });

    expect(result.status, `stdout:\n${result.stdout}\nstderr:\n${result.stderr}`).toBe(0);
    expect(readSleeps(harness)).toEqual([]);
    expect(result.stdout).toContain('mock-entrypoint');
  });

  it('前导零按十进制解析（"08" = 8 分钟，不被当成非法八进制）', () => {
    const harness = makeHarness();
    const result = runScheduled(harness, { maxMinutes: '08' });

    expect(result.status, `stdout:\n${result.stdout}\nstderr:\n${result.stderr}`).toBe(0);
    const sleeps = readSleeps(harness);
    expect(sleeps).toHaveLength(1);
    expect(Number(sleeps[0])).toBeGreaterThanOrEqual(0);
    expect(Number(sleeps[0])).toBeLessThanOrEqual(8 * 60);
  });

  it('非法值忽略随机延时并输出告警，不阻断续期', () => {
    const harness = makeHarness();
    const result = runScheduled(harness, { maxMinutes: '30m' });

    expect(result.status, `stdout:\n${result.stdout}\nstderr:\n${result.stderr}`).toBe(0);
    expect(readSleeps(harness)).toEqual([]);
    expect(result.stdout).toContain('非非负整数');
    expect(result.stdout).toContain('mock-entrypoint');
  });

  it('超过硬上限被收紧为 120 分钟并告警（12h 续期窗口保护）', () => {
    const harness = makeHarness();
    const result = runScheduled(harness, { maxMinutes: 300 });

    expect(result.status, `stdout:\n${result.stdout}\nstderr:\n${result.stderr}`).toBe(0);
    const sleeps = readSleeps(harness);
    expect(sleeps).toHaveLength(1);
    expect(Number(sleeps[0])).toBeLessThanOrEqual(120 * 60);
    expect(result.stdout).toContain('超过安全上限 120 分钟');
  });

  it('等间隔调度（*/1）把延时上限收紧到「距下次触发 - 5 分钟」以内', () => {
    const harness = makeHarness();
    const result = runScheduled(harness, { maxMinutes: 120, cronSchedule: '0 */1 * * *' });

    expect(result.status, `stdout:\n${result.stdout}\nstderr:\n${result.stderr}`).toBe(0);
    const sleeps = readSleeps(harness);
    expect(sleeps).toHaveLength(1);
    // 1 小时 - 5 分钟保护带 = 3300 秒
    expect(Number(sleeps[0])).toBeLessThanOrEqual(3300);
    expect(result.stdout).toContain('调度间隔约束');
  });

  it('非等间隔调度（每日固定时刻）不套用间隔约束，仅保留硬上限', () => {
    const harness = makeHarness();
    const result = runScheduled(harness, { maxMinutes: 120, cronSchedule: '0 8 * * *' });

    expect(result.status, `stdout:\n${result.stdout}\nstderr:\n${result.stderr}`).toBe(0);
    const sleeps = readSleeps(harness);
    expect(sleeps).toHaveLength(1);
    expect(Number(sleeps[0])).toBeLessThanOrEqual(120 * 60);
    expect(result.stdout).not.toContain('调度间隔约束');
  });
});
