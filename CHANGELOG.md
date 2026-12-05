# Changelog

## [Unreleased]

### 修复（2026-12-05）
- **依赖安全 overrides 迁移至 `pnpm-workspace.yaml`（解除 pnpm v12 升级阻塞）**：pnpm v12 起不再读取 `package.json` 的 `pnpm` 字段，PR #48（pnpm 10.34.9 → 12.26.0）因此静默丢弃全部 4 个安全 override，`brace-expansion` 回落到 1.1.22、`deepmerge` 升到受 CVE-2026-93753 影响的 4.3.1，被 `dependency-security.test.mjs` 拦截。实测 pnpm 12 仅从 `pnpm-workspace.yaml` 读取 overrides，而 pnpm 10 两处并存时以 `package.json` 优先（会造成「看版本决定谁生效」的歧义），故收敛为单一来源：overrides 整体迁入 `pnpm-workspace.yaml`，`package.json` 的 `pnpm` 字段移除。旧锁在 pnpm 10 下重新解析后 `pnpm-lock.yaml` 字节级不变（4 个锁定版本保持 1.1.21 / 4.1.2 / 6.0.2 / 3.2.6）。Dockerfile 同步 `COPY pnpm-workspace.yaml`：镜像内若缺该文件，pnpm 会以空 overrides 校验锁文件并触发 `ERR_PNPM_LOCKFILE_CONFIG_MISMATCH`（本地已复现/验证）
- 验证：新增「安全 overrides 单一来源」守卫用例；`pnpm test` 36 文件 / 633 用例全绿；pnpm 10 重新生成锁文件 `diff` 为空；以 pnpm 12 在临时目录验证 `pnpm-workspace.yaml` 的 `overrides` 生效（brace-expansion 锁在 1.1.21）
- **CI：修复镜像 Trivy 门禁（libtiff6 HIGH ×2，CVE-2026-12912 / CVE-2026-52490）**：`libtiff6` 随 Chrome 依赖链引入，安全修复版 `4.5.0-6+deb12u5` 已于 2026-12-03 23:11 UTC 进入 bookworm-security（已核对 security-tracker 与 deb.debian.org 的 u5 包）。失败根因不是「Debian 未修」，而是 GHA 构建缓存（`cache-from: type=gha`）复用了旧的 apt 层，使镜像停留在 `u4`：Dockerfile 末尾 `apt-get install --only-upgrade` 追加 `libtiff6`，既显式拉起安全版又让该 RUN 文本变化以击穿层缓存
- 影响说明：`Build and push` 位于 Trivy 扫描之前，故门禁变红时 `latest` / `sha-*` 已发布（本次镜像为含随机延时钳制的新版本，仅安全扫描未过）；本修复推送后由新一轮构建产出 u5 镜像
- 验证：`libtiff6_4.5.0-6+deb12u5_amd64.deb` 的 `Last-Modified` = 2026-12-03 23:11 UTC（早于失败构建 2026-12-05 04:14 UTC 约 29 小时）；security-tracker 显示 bookworm(security) 已为 u5；待 CI 重建后由 Trivy 复核

### 迭代（2026-12-05）
- **随机延时加两道安全钳制（防「配大了反而越过窗口」）**：① 硬上限 120 分钟——12h 续期窗口内最后一次触发（默认 `20:27` JST）延时 120 分钟后仍留 ~1.5h 重试余量，超过则收紧为 120 并告警；② 不超过下一次调度触发——等间隔表达式（如 `27 */4 * * *`，`*/N` 小时段可解析）预留 5 分钟保护带后取小，避免延时越过下一次触发导致两个 run 反序/重叠；非等间隔表达式（如每日固定时刻 `0 8 * * *`）无法解析间隔，仅保留硬上限。用于解释并约束「两天都落在北京时间 11:58」这类窄带现象：窗口自到期日 12:00 JST 开启、`12:27` 首次触发，30 分钟抖动本就只能落在固定窄带内
- 验证：`pnpm test` 36 文件 / 632 用例全绿（新增 4 用例：硬上限收紧、等间隔收紧、非等间隔不套用、配置值钳制告警）；`bash -n entrypoint.sh` 通过

### 迭代（2026-12-03）
- **定时续期检查新增随机抖动**：固定 cron 触发后随机等待 0–`RENEW_DELAY_MAX_MINUTES` 分钟（默认 30，设为 0 关闭）再真正访问，避免每天在同一时刻产生完全可预测的请求行为。延时在生成的 `cron-run.sh` 中执行，仅作用于定时触发；容器启动后的首次检查与手动 `--once` 显式传 `--no-delay` 跳过，失败重试也不会重复延时。`.env.example` / README / CLAUDE.md 同步新增变量说明；`env-whitelist` 测试将 `RENEW_DELAY_MAX_MINUTES` 登记为 entrypoint 专用配置（主脚本不读取）
- 验证：`pnpm test` 36 文件 / 629 用例全绿（新增 7 用例：默认值 30 分钟、`0` 关闭、非法值忽略、`--no-delay` 跳过、延时范围与执行顺序）；`bash -n entrypoint.sh` 通过

### 迭代（2026-10-22）
- **官方维护智能降级：补充连接层故障交叉验证**：登录页导航出现 `ERR_TIMED_OUT / ERR_CONNECTION_TIMED_OUT / ERR_CONNECTION_REFUSED / ERR_NAME_NOT_RESOLVED` 时视为「疑似维护」，用主脚本网络栈探测官方主站维护公告（`MAINTENANCE_PROBE_URL`，默认 `www.xserver.ne.jp`）——主站可达且页面含维护关键词 → 升级为确认维护，走 MaintenanceError 分流（当日已续期静默跳过 / 未续期发维护提醒，同日去重）；主站也不可达或无公告 → 本机/代理网络问题，走原「超时/网络」失败与重试。交叉验证失败不吞真实故障（仅「主站可达 + 明确公告」同时满足才降级）。`MaintenanceError` 支持字符串 status（连接层经主站确认）；维护提醒按 `statusLabel` 展示「HTTP 503 / 连接层故障」。新增 `MAINTENANCE_PROBE_URL`、`MAINTENANCE_PROBE_TIMEOUT_MS`（默认 10000）；`.env.example` / README / RUNBOOK 同步
- 验证：`npm test` 35 文件 / 620 用例全绿（新增连接层判定、交叉验证、navigate 拦截 9 用例；既有 ERR_TIMED_OUT 重试用例已 mock 主站探测保持确定）

### 迭代（2026-10-21）
- **官方维护（503）智能降级**：登录页命中官方维护页时不再归类为「其他错误」并按 `MAX_RETRIES=3` 连发失败通知。新增 `src/maintenance.mjs`——`MaintenanceError`（`code='MAINTENANCE'`，不可重试）、`detectMaintenance`（状态码 ∈ `MAINTENANCE_HTTP_CODES` 且命中 `MAINTENANCE_KEYWORDS` 或页面无 `#memberid` 才降级）、`resolveMaintenanceOutcome`（按当日续期状态分流）与维护提醒去重；`navigateToLoginPage` 趁早拦截，`isRetryableLoginNavigationError` 之外单独排除维护错误。当日已续期/已保障（含当日仅有 `skipped` 记录）→ 记录跳过、无通知、退出码 75；当日未续期 → 发送一次「官方维护提醒」（同一自然日最多 1 次，受 `TG_NOTIFY_MAINTENANCE` 控制，不受 `TG_NOTIFY_SKIP`/compact 影响）、退出码 76。`entrypoint.sh` / 生成的 `cron-run.sh` 识别 75/76 后打印对应文案并结束本轮，不计失败、不重试。`hasRenewedToday` / `hasTodaySkipCoverage` 按容器本地时区（默认 Asia/Tokyo）归类 ISO UTC 记录；旧状态文件无新字段仍可读，升级后首轮即生效
- 新增 4 个环境变量：`TG_NOTIFY_MAINTENANCE`（默认 true）、`MAINTENANCE_HTTP_CODES`（默认 `503,502,504`）、`MAINTENANCE_KEYWORDS`（默认 `メンテナンス,一時停止,保守`）、`MAINTENANCE_NOTICE_FILE`（默认 `/data/chrome-profile/maintenance-notice.json`）；README / RUNBOOK / `.env.example` 同步
- 验证：`npm test` 35 文件 / 611 用例全绿（新增 maintenance 43 用例、entrypoint 退出码透传 2 用例）；本地以 mock 状态文件跑通验收表格（当日已续期静默跳过、当日未续期首条提醒、同日去重、次日再提醒、非 503 走原重试、200 正常页不触发、UTC 23:xx = JST 次日跨时区归类）

### 修复（2026-10-11）
- **CI：解除镜像构建阻断（续期判定用例的时刻依赖）**：`panelFlow.checkRenewal` 的「成功找到今天到期的免费 VPS 时返回 needed: true」用例用真实时钟（`new Intl.DateTimeFormat(...).format(new Date())`）推导当天日期，而 `isRenewalDue` 对纯日期到期文案按东京日末 23:59:59 估算剩余小时——该断言只在东京 12:00 之后成立，东京上午运行的 CI 必然失败。修复：用例改为 `vi.spyOn(Date, 'now')` 固定时钟至东京 20:00（UTC 11:00）并由该时刻推导日期，另补「东京 09:00、到期日为当天 → `not_due`」边界用例覆盖 12h 续期窗口两侧；影响面：`docker-publish` 的 `Run unit tests` 位于构建推送之前，自 PR #16 合并（01:41 UTC = 东京 10:41）起连续 5 次 run 全部失败，`latest` 镜像停留在 10-07 版本
- 验证：受控时钟复现东京 09:00 / 12:00 / 20:00 三点 needed 分别为 false / true / true；修复前本地 `npm test` 1 failed、修复后 546/547 全绿；推送后 CI run 38103695850 的 unit tests、coverage gate、build & push、supercronic 冒烟、Trivy 扫描全部 success，发布 `latest` 与 `sha-b076be4`

### 迭代（2026-10-11）
- **CI：新增 PR 测试关卡 + 严格按 lock 安装**：新增 `.github/workflows/pr-tests.yml`（`pull_request`，仅跑 `npm ci` + `npm test`），依赖升级类 PR 在合并前即可暴露测试失败，不再等 push 到 main 由 docker-publish 暴露；`docker-publish.yml` 安装步骤由 `npm install` 改为 `npm ci`，严格按 package-lock.json 安装
- **测试：时钟卫生守卫与覆盖率门槛收紧**：新增 `testClockHygiene` 元测试，剥离注释后扫描全部测试文件，禁止裸 `new Date()` / `Date.now()` / `performance.now()`，放行固定时刻入参（`Date.parse` / `Date.UTC` / `new Date(ms)`）、假时钟（`vi.useFakeTimers`）与确定性替身（`vi.spyOn(Date, 'now')`、`Date.now = () => 固定值`）；vitest 覆盖率门槛由 25/28/28/28 提升至 60/65/60/60（当前水位约 68%），并断言扫描到 20 个以上测试文件防止守卫空转
- **重构：主脚本决策逻辑抽出为纯函数模块**：新增 `src/main-logic.mjs`——`buildKnownVpsInfo`（本轮 VPS 上下文与历史兜底合并）、`resolveSkipOutcome`（跳过/人工确认出口与文案）、`buildMissingVpsWarning`、`resolveEscalation`（连续失败达阈值或 Turnstile 全平台熔断）、`resolveOutcomeIcon`；主脚本仅保留编排与副作用，判定行为不变（新增 16 用例，模块行覆盖 100%）
- **依赖机器人收敛**：`renovate.json` 增加非大版本升级分组（minor/patch/pin/digest 合为一个 PR）与 `lockFileMaintenance`，并声明依赖升级统一由 Renovate 管理——Dependabot 版本更新只能在仓库设置中关闭（REST API 无对应端点，仅安全更新存在 `automated-security-fixes` 端点）
- **.trivyignore 复扫清理（失效条目 19 条）**：① Go stdlib 15 条——条目登记的是官方 supercronic release 内嵌的 Go 1.24.4 标准库，而镜像自 2971a7e 起改为多阶段从源码重建、今日升至 `golang:1.27`，经 OSV 版本查询（package `stdlib` / ecosystem `Go` / version `1.27.0`）确认这 15 个 CVE 均不影响 Go 1.27.0，即不适用于任何 1.27.x；② npm 内嵌依赖 4 条——命中路径为 `/usr/local/lib/node_modules/npm/node_modules/**`，npm/npx/corepack/yarn 自 1226e55 起已从运行镜像整体移除；③ 保留 Debian 系统包段（apt 仓库暂无修复版本）与 brace-expansion 段（minimatch@3.x 约束下无法升到 5.x），并在文件头补充复核方法（在仓库外目录执行 `trivy image` 得到未过滤命中列表）与「失效条目会静默真实漏洞」的提示
- 验证：`node --check` 全仓通过；34 文件 / 565 用例全绿（净增 18）；`npm run test:coverage` 通过收紧后的门槛（68.0%）；`pr-tests.yml` 与 `docker-publish.yml` 经 YAML 解析校验，`renovate.json` 经 JSON 解析校验；Go 段判定依据 OSV 逐条比对（15/15 不在受影响集合）；待办：镜像端到端复核依赖 CI 的 Trivy 门禁（本地 `trivy image` 因网络代理三次重置层拉取未能完成）

### 修复（2026-10-01）
- **Dependabot 告警 #20（medium）：`brace-expansion` CVE-2026-102277**（`{a},b}` 重写导致二次方时间展开的 CPU DoS，`< 1.1.21` 受影响）：overrides 由 `1.1.20` 升至 `1.1.21` 并同步 package-lock.json 与依赖安全回归断言；1.1.21 仍为 1.x 线，依赖集（`balanced-match` / `concat-map`）与 CommonJS 导出不变，满足 minimatch@3.x 的 `^1.1.7` 约束
- 验证：本地 Trivy 0.74.0 A/B（severity medium 起）——1.1.20 树报 `brace-expansion` CVE-2026-102277（与 Dependabot 报告一致），1.1.21 树 0 命中；`npm test` 32 文件 / 545 用例全绿

### 修复（2026-10-01）
- **CI：修复镜像构建 Trivy 门禁失败（HIGH ×8）**：① Node.js 侧 `brace-expansion` 传递依赖报 CVE-2026-102276/CVE-2026-102278（stack exhaustion / 嵌套花括号递归 DoS），`package.json` overrides 由 `1.1.18` 升至 `1.1.20`（两漏洞分别要求 ≥1.1.19 与 ≥1.1.20，1.x 线满足 minimatch@3.x 的 `^1.1.7` 约束）并同步 package-lock.json；② Debian 侧 `libexpat1` 报 6 个 HIGH（CVE-2024-28757/2025-59375/2026-25210/2026-45186/2026-66046/2026-93990），Trivy 依据安全通告标注修复版 `2.5.0-1+deb12u4`，但已核对 security.debian.org 的 bookworm-security 索引与 pool，实际最高仅到 `2.5.0-1+deb12u3`（镜像内即此版本），u4 尚未入库、apt 无从升级，故按既有惯例记入 `.trivyignore`（含移除条件：待 u4 发布）；expat 属 Chrome/Xvfb 字体依赖链，容器内无对外暴露的 XML 输入攻击面
- 验证：本地 Trivy 0.74.0 A/B 对比——旧锁生产依赖树报 `brace-expansion` 2 HIGH（与 CI 完全一致），新锁生产依赖树 0 HIGH/CRITICAL；`.trivyignore` 新增段与失败报告六个 CVE 逐一对应（逐条核对命中）；`npm test` 32 文件 / 545 用例全绿

### 修复（2026-10-01）
- **修复：「已连续成功 N 次」被记录窗口截断封顶**：状态文件只保留最近 30 条记录（`DEFAULT_MAX_RECORDS=30`），而每 4 小时检查一次的部署每天仅 1 次真续期 + 5 次跳过，30 条 ≈ 5 天窗口，连续成功次数数到头 5 后就恒为 5（第 6 天起进一出一）。改为在状态文件持久化独立 `successStreak` 字段：续期成功 +1、失败清零、跳过不变，与记录滑动窗口解耦，计数不再封顶。旧格式文件缺失该字段时按现有记录回退统计，升级后首次写入即补齐（新增 12 用例，含跨窗口连续增长回归用例）
- 验证：`node --check` 全仓 + 32 文件 / 545 用例全绿（净增 12 用例）；端到端模拟「每天 1 真续期 + 5 跳过」跨 10 天计数 1→10 不间断、文件仍截断为 30 条，旧文件（无 successStreak）迁移后首轮补齐并正确延续

### 迭代（2026-08-27）
- **性能：日志时间戳 formatter 缓存**：`formatLogTimestamp` 原每条日志新建 `Intl.DateTimeFormat`（日志路径上最重的对象），改为按 timeZone 惰性缓存复用；tz 取值仅 `TZ` 一两种，缓存基数极小无需上限（新增缓存命中用例）
- **性能：提交结果轮询自适应退避**：新增 `panel-flow.resolveSubmissionPollIntervalMs`——提交后前 10s（成功/失败信号最常见窗口）保持 base 间隔，10-30s 退避 1s、30s 后退避 2s；`waitForSubmissionResult` 固定 400ms 跑满 120s ≈300 次 CDP evaluate 往返，退避后 ≈90 次（降约 70%），判定语义与提前返回行为不变（新增 5 用例）
- **日志降噪：轮询路径与重复摘要**：`getTurnstileToken` 在轮询/软等待中被反复调用，evaluate 失败（导航竞态）由 error 降为 debug；「Turnstile 由 X 求解成功」（主脚本 `[步骤N]` 已含）、failover 链路串与 AntiCaptcha 域名代理提示（启动段/求解时已 info）在 turnstile-flow / failover 入口降 debug，消除同信息双/三处输出（新增 2 用例）
- **友好度：TURNSTILE_PROVIDER_ORDER 拼写错误告警**：新增 `turnstile.listUnknownTurnstileProviderNames`，平台名拼错（如 `CapSolvr`）原被静默忽略导致 failover 链路悄悄变短，启动即 warn 列出未识别项与可用平台（新增 4 用例）
- **友好度：cron 调度易读文案扩展**：`entrypoint.sh show_cron_schedule` 新增「分钟固定 + 小时 */N」（compose 默认 `27 */4 * * *` → `每 4 小时（逢第 27 分…）`）与「* + */N」两种格式，原样回显兜底（新增 4 用例，bash 运行时求值真实函数）
- **排障：diagnostics.sh 状态文件可写性探测**：新增「💾 状态持久化」段——目录不存在/可写/不可写与文件不可写四态明示，挂载卷权限不足由运行中炸错提前到诊断阶段暴露（新增 5 用例，新测试文件 diagnostics.statusFile.test.mjs）
- **排障：启动日志运行环境行**：启动横幅新增 `运行环境: Node vX | platform/arch`（Node 版本差异曾造成 Intl/语法行为偏差，平台决定 Chrome 探测路径）
- **用户脚本：续期判定对齐主脚本 #5**：`xserver-renews.js` 原「今天或明天到期即跳转续期页」，明天到期的续期窗口明天才开，提前访问只命中官方「12時間前」拦截页；改为仅今天到期跳转，删除死变量 tomorrow；状态面板 ✕ 关闭按钮键盘可达（role=button + tabindex + Enter/Space）；版本 1.0.6 → 1.0.7
- **文案/健壮性打包**：失败通知加粗标签 `<strong>` 统一为 `<b>`（新增断言）；`notify()` JSDoc kind 补 `manual_confirm`；`handleCaptchaPage` 重试次数下限 1 且循环兜底改为显式 throw（消除静默返回 undefined 被当作成功元数据的边界）
- 验证：`node --check` 全仓 + 25 文件 / 479 用例全绿（净增 21 用例），覆盖率门禁达标（分支 60%+）；浏览器流程模块沿用既有「依赖真实页面无单测」政策

### 迭代（2026-08-14）
- **安全：修复 Dependabot alert GHSA-jmr9-qjv8-65gv（high）**：`extract-zip <= 2.0.1` 符号链接路径遍历（CVE-2026-56876）影响全部已发布版本、上游暂无修复版；经 `overrides` 将传递依赖 `@puppeteer/browsers` 由 `2.10.3` 强制升至 `3.2.0`（改用 `modern-tar` 解压，彻底移除 `extract-zip` 依赖链）。已核对 `rebrowser-puppeteer-core` 所需的 14 个导出符号（`launch`/`computeExecutablePath`/`resolveBuildId`/`createProfile`/`TimeoutError` 等）在 3.x 全部保留；`Browser` enum 与 2.x 一致
- **安全：nanoid 漏洞顺带修复**：`npm audit` 检出 dev 链 `vitest → vite → postcss → nanoid@3.3.16` 的 GHSA-2v37-7h3g-55p8（high，size=0 时自定义生成器死循环），`overrides` 强制 `nanoid@3.3.18`（同 major 修复版）
- **运行时要求：Node >= 22.12.0**：`package.json` engines 由 `>=18.0.0` 上调（`@puppeteer/browsers@3.2.0` 要求），Docker 基础镜像 `node:22-slim` 与 CI `node-version: 22` 均满足，无需改动
- **CI 修复：Trivy 镜像扫描门禁（HIGH）**：推送后 `docker-publish.yml` 的 Trivy 扫描失败——① 镜像内 xorg（`xserver-common`/`xvfb`）为 `2:21.1.7-3+deb12u12`，7 个 CVE（CVE-2026-50256/50257/50258/50259/50260/50261/50264）修复版本为 `deb12u13`，因 apt 层命中构建缓存未升级，Dockerfile 新增 `apt-get install -y --only-upgrade xvfb xserver-common` 显式升级并使缓存失效；② `supercronic` v0.2.36 官方 release 用 Go 1.24.6 构建，内嵌 stdlib 报 CVE-2026-39821/46600（修复需 Go ≥1.26.6），而最新 v0.2.48 仍用 Go 1.26.5（低于修复版本），改为 Docker 多阶段构建：`golang:1.26`（Go 1.26.6+）从同 tag 源码重建，ldflags 注入与官方 Makefile 一致（`-X main.Version`）；`-test` 行为与官方 release 一致（CI smoke test 兼容）
- 验证：`node --check` 全仓 + 23 文件 / 439 用例全绿；`npm audit --registry=https://registry.npmjs.org` 报 0 vulnerabilities；`npm ls extract-zip` 确认依赖链已移除；Docker 内 `npm ci --omit=dev` 生产依赖同步受益；supercronic v0.2.48 本机 Go 1.26.6 重建通过 `-test /dev/null` 冒烟验证

### 迭代（2026-08-11）
- **性能：成功路径状态文件读取合并**：main 成功路径 `getRenewalStatus` 由 2 次外部读取合并为 1 次——`priorTotalRuns` 用持久化后 `totalRuns > 1` 等价推导（persist 前 N 条 → 后 N+1 条），`hasHistory` 语义不变，每轮减少 1 次文件 I/O
- **排障：浏览器 console / 页面 JS 异常 / 失败请求监听**：`LOG_LEVEL=debug` 时主脚本监听 `page.on('console'|'pageerror'|'requestfailed')` 并带 `[页面console:级别]` / `[页面JS异常]` / `[请求失败]` 前缀输出；每类设条数上限（50/30/50）防极端页面刷屏——Cloudflare 或页面脚本报错在排障时由此可见
- **通知：失败通知附验证码重试上下文**：`handleCaptchaPage` 最后一次重试抛错时附带 `error.captchaAttempts`（独立字段，不与 Turnstile failover 的 attempts 数组混用），`buildFailureNotifyMessage` 新增 `captchaRetries` 参数，>1 时展示「🔄 验证码识别已重试 N 次（上限 M）」（full/compact 均生效；≤1 不展示避免噪音；新增 2 用例）
- **日志：超长消息截断 + 步骤序号**：新增 `utils.clampLogMessage`（默认 3000 字符，保留截断标记），`emitLog` 对超长错误堆栈/诊断片段截断防刷屏（新增 3 用例）；`pushStep` 日志行带 `[步骤N]` 序号，与通知过程步骤（1. 2. 3.）一一对应，便于 `docker logs` 对账
- **用户脚本修复：Turnstile token 监听失效**：`xserver-renews.js` 原 `MutationObserver` 仅观察 `value` attribute，而 Turnstile 内部以 property 赋值写入 `input.value`，observer 大概率永不触发导致恒等 15s 超时；改为 500ms 轮询为主 + attribute 观察兜底；并显式处理 `cf-turnstile-response` 输入框缺失（提示手动完成而非 TypeError）
- **用户脚本 UI/UX**：状态面板新增标题行（🔄 Xserver VPS 自动续期）+ 手动关闭按钮（✕）；success 状态 3s 自动收起（每次更新重置定时器，防残留遮挡）；「无需续期」分支冗余的手动 3s 移除已删除
- **代码质量：多余导出收敛**：22 个仅模块内部使用的符号去掉 `export`（`CAPTCHA_LENGTH` / `FAILURE_PATTERNS` / `TURNSTILE_C_DATA_ATTRS` / `LOG_LEVEL_TAG` / `manualConfirmError` 等），缩小 API 面；`solveTurnstileViaAPI` 轮询段独立为 `pollTurnstileTaskResult`（单函数 130 → 70 行）；`waitForTurnstile` 精简未使用的 theme/action 字段读取
- **友好度：CLI `--version` / `--help`**：主脚本支持 `-v/--version`（打印版本）与 `-h/--help`（用法 + 关键环境变量 + 文档入口），未配置环境时即可查看；启动横幅新增「📖 文档: README.md / RUNBOOK.md」入口行
- **文案一致性**：人工确认通知「下次执行」统一为「下次检查」（与成功/失败/跳过通知一致，语义更准确；新增断言）
- 验证：`node --check` 全仓 + 23 文件 / 439 用例全绿（净增 5 用例），覆盖率门禁达标；浏览器流程模块沿用既有「依赖真实页面无单测」政策

### 迭代（2026-08-08）
- **截图按需写入**：`turnstile-flow` 求解前后截图仅在 `LOG_LEVEL=debug` 时落盘（新增 `SAVE_TURNSTILE_SCREENSHOTS=true` 可强制开启），避免默认级别下每轮运行向 `/tmp` 累积无用截图（新增 3 用例）
- **`page.close` 异常防御**：新增 `page-utils.safeClosePage`，skip/success 路径 close 抛错仅记 warn 不中断——防止「已跳过/已成功 + 失败」双通知误报（close 失败由 finally 中 `browser.close` 兜底回收；新增 4 用例）
- **自然通过降级立即点击**：`waitForTurnstileToken` 首次点击立即触发（原前 10 秒纯轮询空等），后续仍按 10 秒间隔重试；`clickFn` 可注入便于单测（新增 3 用例）
- **VPS 行解析纯函数化**：`checkRenewalNeeded` 内联 40+ 行单元格解析收敛为 `renewal-logic.extractVpsInfoFromCellTexts`（页面端仅提取文本，解析在 Node 端完成），清理未用参数（新增 7 用例）
- **日志降噪**：skip 路径 `pushStep` 与 `logText` 去重（相同文案只输出一条，总耗时由流程结束行统一输出）；验证码提交后「当前页面 URL」降噪为 debug（轮询结果行已含同信息）
- **人工确认通知友好度**：`buildManualConfirmNotifyMessage` 同时给出 Docker 与本地 Node 两种重跑命令，适配非容器部署用户
- **用户脚本策略对齐**：`xserver-renews.js` Turnstile 超时不再强制提交（必然「認証に失敗」），改为提示手动完成人机验证，与主脚本「未通过禁止提交」一致
- **诊断脚本脱敏**：`diagnostics.sh` 代理地址输出经 `mask_address` 脱敏（保留末尾 4 字符），与主脚本 `maskProxyAddress` 惯例一致
- **新到期日提取收敛**：主脚本内联「更新後の利用期限」TD 查找 + 正文回退收敛为 `page-utils.extractNewExpireDate`（evaluate 异常回退空串不抛错；新增 4 用例）
- **时间戳时区显式化**：`entrypoint.sh` / `cron-run.sh` / `diagnostics.sh` 的时间戳统一经 `ts()`（`TZ` 缺省 `Asia/Tokyo`），与主脚本 `formatLogTimestamp` 时区一致，本地/未设 TZ 容器不再出现时区漂移
- 验证：`node --check` + 23 文件 / 430 用例全绿（净增 20 用例），覆盖率门禁达标；浏览器流程模块沿用既有「依赖真实页面无单测」政策

### 迭代（2026-08-07）
- **分阶段耗时日志**：主脚本 `pushStep` 每步日志附带耗时（距上一步/启动），`docker logs` 可直接定位慢环节（Chrome 启动 / 登录 / 验证码 / Turnstile）；通知中的执行步骤文本保持纯净不受影响
- **提交后结果软等待**：`panel-flow` 新增 `waitForSubmissionResult`——提交后轮询页面直到命中明确「成功」信号即提前返回（正常路径提速），未命中则等待至 2s 上限（与原固定等待行为下限一致），避免成功页渲染完成前过早读到中间态而误判失败（新增 4 用例）
- **Turnstile token 软等待**：`turnstile-flow` 注入 token 后固定 `sleep(2s)` 改为轮询 `cf-turnstile-response` 至 2s 上限——token 就绪立即继续，最坏路径不变
- **通知时间格式统一**：`formatTokyoDateTime` 委托 `formatLogTimestamp`（固定宽度 `YYYY-MM-DD HH:mm:ss`）——通知与日志时间戳一致，`docker logs` 与 Telegram 对账不再因 zh-CN locale 的 `2026/8/7 18:10:49` 格式漂移而困扰
- **失败通知补「下次检查」**：`buildFailureNotifyMessage` 新增 `nextRunAt` 行（compact/full 均展示）——失败后用户可预期下次自动重试时间，不必误以为需手动盯守
- **Turnstile 轮询日志降噪**：debug 模式下轮询进度每 5 轮输出一次（原每 3s 一条，120s 超时 ≈40 行刷屏）；瞬态网络异常/HTTP 错误首次 + 每 5 次保留，信号不丢失
- **启动日志上次运行摘要**：main 启动时输出上次运行结局（成功/失败/跳过 + 东京时间 + 连续失败/成功统计），cron 每次触发第一眼可见上次状态；首次运行输出提示
- **用户脚本 UI/UX**（`xserver-renews.js`）：状态面板支持 `prefers-reduced-motion`（禁用位移动画）、长文本滚动（max-height 40vh + overflow-y）、状态色过渡动画（0.3s ease）、`role=status` + `aria-live=polite` 无障碍播报
- **容器诊断增强**（`diagnostics.sh`）：新增「关键 API 连通性」探测——Keras 验证码识别端点与已配置的 Turnstile 打码平台 API 基址（冷启动超时/平台不可达为续期失败高频根因；GET 405 视为可达，仅验证连通）
- 验证：`node --check` + 22 文件 / 410 用例全绿（新增 7 用例），覆盖率门禁达标；浏览器流程模块（panel-flow / turnstile-flow）沿用既有「依赖真实页面无单测」政策

### 迭代（2026-08-07）
- **日志可观测性**：`emitLog` 输出增加 `[DEBUG]/[INFO]/[WARN]/[ERROR]` 级别标签，`docker logs` 可按级别过滤/采集；新增纯函数 `formatLogLine`（utils）锁定「时间戳 + 级别 + 消息」格式（error 自动补 ❌，消息已带不重复）；主脚本底部兜底「未捕获异常」也走统一日志格式（原裸 `console.error` 无时间戳）
- **日志级别语义修正**：关键路径告警从 info 提级 warn——主脚本「未配置任何 Turnstile 打码平台」、failover「✖ 第 N 次失败」「⚡ 已熔断切换」（`LOG_LEVEL=warn` 下仍可见，避免静默熔断）；failover 测试 logger mock 补齐 `warn/error` 并对齐 `NOOP_LOGGER` 契约，新增 warn 断言
- **时间戳单源化**：新增 `formatLogTimestamp`（utils，locale 无关固定宽度 `YYYY-MM-DD HH:mm:ss`、`hourCycle: h23` 防午夜 24 点制），主脚本 `ts()` 委托之；`renewal-status.mjs` 读写/状态查询接入可选 logger 参数（默认控制台兜底），主脚本注入 `LOGGER` 后状态读写日志同样带时间戳与级别标签；启动摘要日志新增「时区」字段（兼作 env-whitelist 防漂移守卫的 `TZ` 读取点）
- **通知文案**：「下次执行」统一为「下次检查」（成功/跳过通知，语义更准确）；成功通知新增「📈 已连续成功 N 次」——`renewal-status` 新增 `countConsecutiveSuccesses` 纯函数（跳过类不计入不中断），`getRenewalStatus` 增加 `consecutiveSuccesses` 字段；失败通知 `proxyHint` 为空时不再产生双空行
- **Telegram 可靠性**：新增 `parseTelegramSendResult` 纯函数——Bot API 对「chat 不存在/被屏蔽」等逻辑错误返回 HTTP 200 + `{ok:false}`，原实现会误报「已发送」，现校验响应体并输出 `description`
- **性能**：Turnstile 渲染等待与验证码图重试等待由固定 `sleep(2000/3000ms)` 改为「软等待」`waitForSelectorSoft`（page-utils 新纯函数）：selector 出现立即继续、超时最坏与原等待一致——正常路径提速，最坏路径不变
- **浏览器指纹体检**：新增 `analyzeFingerprintHealth` 纯函数——`navigator.webdriver=true`（Stealth 失效最强信号）及设备内存/核心数异常时启动即 warn 告警
- **用户脚本 UI**（`xserver-renews.js`）：状态面板升级为状态色方案（成功绿/错误红/警告琥珀/信息蓝），圆角/内边距/阴影/最大宽度/换行优化，新增淡入动画；错误/警告/成功路径的 9 处提示点按语义着色
- 验证：`node --check` + 21 文件 / 403 用例全绿（新增 27 用例），覆盖率门禁达标（branches 63.9% / lines 57.1%，阈值 25% / 28%）；浏览器流程模块（panel-flow / turnstile-flow）沿用既有「依赖真实页面无单测」政策

### 迭代（2026-08-06）
- **cron 环境变量白名单防漂移测试**：新增 `env-whitelist.test.mjs`（4 用例）校验三处清单同步——主脚本 `CONFIG` 读取项 ⊆ `entrypoint.sh` cron-run.sh 白名单（防定时模式配置静默丢失）、白名单 ⊆ `.env.example`（防漏文档）、白名单无重复、`.env.example` 可配置项均被主脚本或 entrypoint 读取；`CRON_SCHEDULE`（#7 有意不导出）与 `CRON_SCHEDULE_DISPLAY` / `ENABLE_DIAGNOSTICS`（内部透传）列为预期例外
- 验证：`node --check` + 21 文件 / 376 用例全绿

### 重构（2026-08-06）
- **主脚本拆分（1638 → 795 行）**：Turnstile 浏览器交互层（`waitForTurnstile` / `waitForTurnstileToken` / `clickTurnstileFallback` / `getTurnstileToken` / `humanMouseMove`）下沉 `src/turnstile-flow.mjs`；Xserver 面板流程（登录 / 同意页 / 到期检查 / 续期确认 / 验证码提交 / 重试导航）下沉 `src/panel-flow.mjs`；页面工具（`waitForNav` / `getText` / `getBodyText`）下沉 `src/page-utils.mjs`；`main()` 仅保留编排、通知与状态持久化（新增 7 个 page-utils 用例）
- **消除跨模块 magic string 重复**：`notify.mjs` 的 `isTurnstileAllProvidersFailed` 委托 `src/turnstile.mjs` 的 `isTurnstileOutageError` + `TURNSTILE_ALL_PROVIDERS_FAILED` 常量（原注释声称"避免循环依赖"但依赖图无环，纯属复制）；删伪理由注释
- **修复 Turnstile callback 双重触发**：`waitForTurnstile` 内联回调注入块与 `injectTurnstileToken` 内重复调用同一 `data-callback`，现单次调用并以返回值记录注入结果
- **属性名单一来源**：`extractTurnstileParams` 经 `page.evaluate` 第二参数透传 `TURNSTILE_C_DATA_ATTRS` / `TURNSTILE_CHL_PAGE_DATA_ATTRS`，与 `readTurnstileWidgetParams` 共用常量，删除"必须手工同步"的内联副本（新增单源断言用例）
- **结构化分级 logger**：src 模块 logger 参数由单函数改为 `{ info, debug, warn, error }`，级别决策归属模块；删除 `utils.isNoisyModuleLog` 字符串嗅探（原依赖消息文案反推级别，文案一改即静默失效）及其用例，新增 `NOOP_LOGGER`
- **失败路径 outage 判定单次求值**：main catch 先 `classifyRenewalFailure` 一次，`turnstileAllProvidersFailed` 由分类结果派生，不再对同一判定重复求值 3 次
- **清理**：`isRenewalDue` 移除未使用参数 `tomorrow`（僵尸签名）；`formatTokyoDateTime` 尊重 `TZ` 环境变量（与日志时区契约一致）；`buildRenewUrl` 标注 URL 子串替换脆弱点
- 验证：`node --check` + 20 文件 / 372 用例全绿，覆盖率门禁达标（branches 62.2% / lines 55.0%，阈值 25% / 28%）；浏览器流程模块沿用既有"依赖真实页面无单测"政策并已在 CLAUDE.md 记录

### 迭代（2026-08-06）
- **Turnstile widget 参数属性名双名兼容**：`extractTurnstileParams` 现同时读取 `data-c-data`/`data-chl-page-data`（官方注入写法）与 `data-cdata`/`data-chlpagedata`（社区常用写法），抽出纯函数 `readTurnstileWidgetParams`，避免 Anti-Captcha 任务的 `cData`/`chlPageData` 在部分页面漏取（新增 4 用例）
- **去重**：`handleCaptchaPage` 复用 `getTurnstileToken` 检查预填 token，消除重复遍历；抽取 `getBodyText` 统一 4 处页面正文读取；抽取 `listFailedTurnstileProviders` 统一「熔断平台提取」（主脚本过程摘要与 `formatTurnstileNotifyLine` 共用）；失败分类标签表单一来源 `FAILURE_CATEGORY_LABELS`；`recognizeCaptcha` 去除与下层的重复开始/成功日志
- **一致性**：`checkRenewalNeeded` 剩余小时与到期判定统一 `nowMs` 时间基准，避免跨秒边界判定不一致
- **修复**：`resolveCaptchaRetryUrl` 的 `/index` 替换不再重复拼接 `extend` 段（原产出 `.../extend/extend/conf` 错误路径）；登录失败抛错附带页面错误提示，便于 Telegram 通知诊断
- 验证：`node --check` + 19 文件 / 364 用例全绿（新增 5 用例），覆盖率门禁达标（branches 62.5% / lines 54.6%，阈值 25% / 28%）

### 修复（2026-08-05）
- **官方新增「個人情報の取り扱いについて」同意页导致误判「未找到免费 VPS」**
  - 现象：2026-08-05 起登录成功后面板各页均被重定向至 `/xapanel/myaccount/agreement/index`（官方因网络オウル レジストラ业务移管新增的强制同意页）；未同意时 `goto /xapanel/xvps/index` 也被弹回，VPS 列表永不出现 → `no_free_vps`。代码逻辑自项目初始未变，8/4 重构前后一致，属官方页面变更而非代码回归
  - 修复：新增 `ensureAgreementAccepted`（主脚本）/ `handleAgreement`（用户脚本）：检测 `/xapanel/myaccount/agreement` 路径 → 勾选 `#agree_flag_1` → 提交 `input[name="action_user_agreement_do"]`（原生表单 POST `/xapanel/myaccount/agreement/do`）；提交后仍停留在同意页则抛错，避免静默误判
  - 辅助：`checkRenewalNeeded` 查询前等待表格（`waitForSelector` 10s）超时后采集页面结构诊断（URL / `freeServerIco` 数量 / `tr` 行数 / detail 链接 / 表格 HTML 或正文片段），本次即靠该诊断日志定位到同意页
- **自动处理无效时通过 Telegram 提醒用户人工确认**（官方再次改版确认页时不再静默误判）
  - `ensureAgreementAccepted` 失败（找不到复选框/提交按钮、提交后仍停留）抛 `MANUAL_CONFIRMATION_REQUIRED` 错误；`checkRenewalNeeded` 在 `no_free_vps` 且当前 URL 未进入 VPS 面板（`/xvps/`）时标记 `needsManualConfirmation`
  - 两类场景均发送 `buildManualConfirmNotifyMessage`（新通知：提醒登录 Xserver 检查新确认页、手动完成后重跑容器命令），退出码置 1，区别于通用失败/跳过通知
  - 验证：`node --check` + 19 文件 / 359 用例全绿（新增 3 用例），覆盖率门禁达标

### 修复（2026-08-04）
- **「无需续期」场景同一轮发出两条 Telegram 通知（skip + failure）且退出码为 1**
  - 根因：`finishWithSkip`（skip 统一出口）定义于 `main()` 的 `try` 块之外，内部 `page.close()` 所引用的 `page` 为 `try` 块内 `const` 声明的块级变量，不在其词法作用域——skip 通知发送成功后执行 `page.close()` 抛 `ReferenceError: page is not defined`，被 catch 误判为「续期失败」，追加发送失败通知并置退出码 1
  - 触发面：`not_due / no_free_vps / window_blocked` 三个跳过分支（真正续期路径不调用 `finishWithSkip`，故此前未被发现）
  - 修复：`page` 改为显式参数传入 `finishWithSkip`（定义处 + 两处调用点），补充 JSDoc 说明作用域约束
  - 回归：最小复现验证 skip 通知后不再进入 catch；`node --check` + 19 文件 / 356 用例全绿

### 优化（2026-08-04）
- **重构：拆分 `src/notify.mjs`，收敛通用工具到 `src/utils.mjs`**
  - `renewal-logic.mjs`（1303 行）原混合「续期判定 + 通知文案」两类职责；通知构建（消息文案 / 失败分类 / 下次执行估算 / 详情模式 / 截断）约 850 行移入新模块 `src/notify.mjs`，业务逻辑文件降至 440 行
  - `escapeHtml` / `formatTokyoDateTime` / `findChromePath` / `cleanChromeLocks` 收归 `src/utils.mjs`，消除 `escapeHtml` 双份实现
  - `xserver-vps-renew.mjs` 删除 37 项测试驱动死重导出、6 个模块函数薄包装与 `escapeHtml` 死代码包装（原仅为 `escapeHtml.test.mjs` 从主脚本 import 而存在），测试改从 `src/` 直接 import；`escapeHtml.test.mjs` 用例并入 `utils.test.mjs`
  - 顺带修复 `main()` 内 `finishWithSkip` 对后定义 `resolveNextRun` 的前向引用（提升定义，消除 TDZ 隐患）
  - 行为不变：19 测试文件 / 356 用例全绿；`src/` 整体行覆盖率 91.9%（CI 阈值 28%）
- **日志：修复 error 级别跨秒双时间戳 / 重复 ❌**
  - 原 `emitLog` error 分支最多调用 3 次 `ts()`：消息已带 `❌` 前缀且两次取时跨秒时，会输出 `时间戳 ❌ 时间戳 ❌ 消息` 的重复格式
  - 修复：每条日志单次取时间戳；`❌` 前缀是否补充仅依据消息本身是否已带，不再依赖时间戳字符串匹配
- **重构：skip 通知统一出口 `finishWithSkip`**
  - `not_due / no_free_vps / window_blocked` 三个「跳过」分支原先重复约 40 行相同逻辑（结局标记 + 持久化 + skip 通知 + 关页），收敛为单一辅助函数，行为不变
- **健壮性：`parsePositiveInt` 严格整数校验**
  - 原实现 `parseInt` 会静默接受 `"30000ms"` 这类被意外拼接的值（取数字前缀），现仅接受纯数字，非法即回退默认；补充边界测试
- **清理：验证码图片选择器去冗余**（`img[src^="data:image"]` 是 `img[src^="data:"]` 子集，保留后者）
- **文档：`waitForTurnstileToken` 超时日志改准确文案**（原「将尝试强制提交」与实际跳过提交的行为不符）

### 修复（2026-07-31）
- **Docker cron 模式下 Telegram「下次执行」恒显示 +6h 的误导**（核实 [#10](https://github.com/Silentely/xserver-vps-renew/issues/10) 时的附带发现）
  - 根因：#7 修复要求 `cron-run.sh` 对 `--once` 子进程清空 `CRON_SCHEDULE`，node 侧「下次执行」估算失去 cron 依据，回退到 `NOTIFY_NEXT_RUN_HOURS`（默认 6h）
  - 修复：白名单新增仅展示用的 `CRON_SCHEDULE_DISPLAY` 透传真实调度；主脚本估算链变为 `CRON_SCHEDULE_DISPLAY → CRON_SCHEDULE → NOTIFY_NEXT_RUN_HOURS`，该变量不参与任何模式判断（#7 防线不回撤）
  - 注：#10 的「成功+失败双通知」主因不是代码 bug——同一账号 / TG bot 下存在第二个独立运行的旧实例并发执行（排查指引见 issue 回复）

### 优化（2026-07-31）
- **compose 默认调度改为 `27 */4 * * *`**（[#9](https://github.com/Silentely/xserver-vps-renew/issues/9)）
  - 原默认 `0 */6 * * *` 在任意 12h 续期窗口内仅 2 次尝试，且 12:00 整点易踩官方窗口开启边界，被「12時間前」拦截页挡掉一次机会
  - 新默认每 4 小时 + 27 分错峰：窗口内 ≥3 次尝试，避开整点边界竞争；「下次执行」估算按 cron 的 `*/N` 解析自动适配
  - 存量部署不受影响（`CRON_SCHEDULE` 本来就是环境变量）；更新 compose 文件或自行设置 `CRON_SCHEDULE=27 */4 * * *` 即可生效

### 修复（2026-07-29）
- **Dependabot 高危告警 #4：`brace-expansion` 无界展开可导致进程内存耗尽**（[CVE-2026-14257](https://nvd.nist.gov/vuln/detail/CVE-2026-14257) / [GHSA-mh99-v99m-4gvg](https://github.com/advisories/GHSA-mh99-v99m-4gvg)）
  - 将 `package.json` override 从 1.1.16 升级至官方 1.x 兼容安全回补版 1.1.17
  - 保持 `minimatch@3` 所需的 CommonJS 函数接口，避免跨主版本覆盖引入兼容性风险
  - 新增依赖版本、直接展开与 `minimatch` brace 匹配回归测试
- **Dependabot 高危告警：`brace-expansion` CVE-2026-69152 绕过此前回补**（[CVE-2026-69152](https://avd.aquasec.com/nvd/cve-2026-69152)）
  - 将 `package.json` override 从 1.1.17 升级至 1.1.18（`minimatch@3.1.5` 的 `^1.1.7` 范围包含此版本，无兼容性风险）
  - Dependabot 无法自动升级的原因：`overrides` 字面量钉住 `1.1.17`，覆盖了依赖树的自然解析
- **容器首次检查后反复重启并持续发送 Telegram 通知**（[#8](https://github.com/Silentely/xserver-vps-renew/issues/8)）
  - 根因：Supercronic v0.2.34 作为 PID 1 时，reaper 使用裸命令名自启动且不搜索 `PATH`，触发 `Failed to fork exec: no such file or directory`
  - 修复：升级至已修复的 v0.2.36，并通过 `/usr/local/bin/supercronic` 绝对路径启动，形成双层保护
  - 回归：单测固定最低安全版本与绝对启动路径；镜像发布后以真实 PID 1 运行 Supercronic smoke
- **Docker 定时任务死锁：cron 触发后永远「上一次执行仍在运行，跳过」**（[#7](https://github.com/Silentely/xserver-vps-renew/issues/7)）
  - 根因：`cron-run.sh` 调用 `./entrypoint.sh --once` 时继承 `CRON_SCHEDULE`，entrypoint 先判断环境变量再判断 `--once`，误入定时模式并再次 `exec supercronic`，`flock` 永不释放
  - 修复：`--once` **优先于** `CRON_SCHEDULE` 模式判断；`cron-run` 调用时 `CRON_SCHEDULE="" ./entrypoint.sh --once` 双保险
  - 回归：`__tests__/unit/entrypoint.once-mode.test.mjs`（源码顺序 + mock 运行时）
  - 部署后请 `docker compose pull && docker compose up -d` 换新镜像；若容器已假死可先 `docker compose restart`

### 修复（2026-07-26）
- **Turnstile 求解成功后 UA 对齐导致 token 未注入**
  - 先 `injectTurnstileToken` / callback，再尽力 `setUserAgent`；UA 失败只 warn，不判求解失败（避免 `Network.setUserAgentOverride: Target closed` 吞掉已解 token）
  - Turnstile 未通过时**禁止强制提交**，避免必然 `認証に失敗` 并污染重试页
  - 验证码失败重试优先回到 `extend/index?id_vps=…` 再点确认进 conf（裸 `/conf` 常无 Base64 验证码图）
  - 文档 / RUNBOOK / `.env.example` 补充 **Anti-Captcha + 域名代理 → Proxyless 与浏览器出口 IP 不一致** 的风险与处置

### 优化（2026-07-25）
- **日志与 Telegram 通知**
  - 成功 / 跳过 / 失败通知统一附带 **耗时**；失败通知在已知时附带 **服务器名 / 规格 / 到期日 / 剩余时间**
  - 失败自动分类（登录 / 配置 / 图形验证码 / Turnstile / 全平台熔断 / 超时 / 业务限制 / 其他），通知含 `🏷️ 失败类型`，full 模式按类给出处置建议
  - 跳过通知增加 **距可续窗口**（剩余 − 12h）；`TG_NOTIFY_SKIP=false` 可关闭跳过类推送（仅成功/失败）
  - 错误信息与执行过程步骤自动截断（错误默认 ≤500 字；过程最多 15 步、单步 ≤180 字），发送前再兜底 ≤4096 字，避免 Bot API 拒收
  - 新增 `LOG_LEVEL`（debug/info/warn/error）：默认 info；截图、字段数、API 轮询/原始响应、Turnstile 点击轨迹等降为 debug
  - VPS 状态合并为一行日志；Turnstile 求解路径 info 摘要更短；`prefilled`/`natural` 在 TG 中显示为中文
  - 执行过程步骤合并连续重复；失败标题去掉双重 `<b>` 嵌套；登录过程区分 Cookie 复用
  - 启动日志标明日志级别、通知模式与 Telegram 是否已配置；结束日志带结果摘要（成功/跳过/失败）与总耗时
  - 失败持久化记录复用已解析的 VPS 上下文
  - **entrypoint cron 环境白名单**：补齐 `ANTICAPTCHA_*` / `YESCAPTCHA_*` / `TURNSTILE_*` / `TG_NOTIFY_DETAIL` / `TG_NOTIFY_SKIP` / `LOG_LEVEL` 等

### 功能（2026-07-24）
- **Turnstile 多平台 failover + Anti-Captcha**
  - 新增 `ANTICAPTCHA_API_KEY`：按 [Anti-Captcha 官方文档](https://anti-captcha.com/apidoc/task-types/TurnstileTaskProxyless) 调用 `TurnstileTaskProxyless` / `TurnstileTask`（字段 `cData`/`chlPageData`，createTask 可选 `softId`，不提交自定义 UA）；注册邀请链接：https://getcaptchasolution.com/4isxcbvw0n
  - 多 key 时按顺序串行降级：默认 `CapSolver → AntiCaptcha → YesCaptcha → 2Captcha`（可用 `TURNSTILE_PROVIDER_ORDER` 覆盖）
  - 单平台连续失败 `TURNSTILE_PROVIDER_MAX_FAILURES`（默认 3）次后切换下一家；全部熔断抛出 `TURNSTILE_ALL_PROVIDERS_FAILED`
  - Telegram 多平台全挂时推送【最高级告警·删机风险】，明确要求当日手动续期
  - 全挂时跳过图形验证码重试，立即上抛；错误摘要截断，避免日志/Telegram 过长
  - 不再「只启用一家」：预埋的备选 key 会在主平台挂掉时真正被使用
  - **AntiCaptcha 域名代理自动 Proxyless**：`PROXY_ADDRESS` 非 IP（如 `proxy.example.com`）时不提交 `TurnstileTask`，避免官方「Only IP addresses are supported」连失败 3 次
  - Telegram 成功/失败通知补充 Turnstile 平台与 failover 摘要；失败代理提示区分浏览器代理与 AntiCaptcha IP 限制

### 修复（2026-07-23）
- **误判「明天到期」为可续期并进入验证码页**（[#5](https://github.com/Silentely/xserver-vps-renew/issues/5)）
  - `isRenewalDue`：纯日期改为按东京日末估算剩余小时，统一走 ≤12h 窗口；不再把「今天或明天」一律判为可续
  - 新增 `detectRenewalWindowBlocked` / `extractRetryAfterFromText`：识别官方「…以降にお試しください」拦截页
  - `handleRenewalConfirm`：index/conf 遇到窗口未开时软跳过并 Telegram 通知（`reasonCode: window_blocked`），不再误等验证码图导致失败
  - **官方面板核对**（已登录，到期 `2026-07-25`）：
    - 列表 `.contract__term` 仍为纯日期 `YYYY-MM-DD`（无时分）
    - 拦截文案在 `/freevps/extend/index` 与 `/freevps/extend/conf` 均会出现；**#5 用户报错 URL 即 conf 纯拦截页**
    - 未开窗时 index 仍可能保留确认按钮，故不能只靠按钮有无判断
    - conf 页无验证码图 / 输入框，仅标题 + 说明 + 戻る
  - 复现日志：剩余约 47h、到期 `2026-07-24` 时曾错误进入 `extend/conf` 并 `waitForSelector img[src^="data:image"]` 超时

### 修复（2026-07-22）
- Trivy 门禁：`brace-expansion` CVE-2026-13149（1.1.15 → 1.1.16，`package.json` overrides）

### 功能（2026-07-22）
- **Telegram 每次执行均推送**（[#4](https://github.com/Silentely/xserver-vps-renew/issues/4)）
  - 新增 `buildSkipNotifyMessage`：无需续期 / 未找到免费 VPS 时推送完整状态（服务器名、到期、剩余小时、判定原因、下次执行）
  - 成功 / 失败 / 跳过通知均支持「执行过程」步骤摘要
  - 新增 `TG_NOTIFY_DETAIL`：`full`（默认，完整摘要含过程）/ `compact`（简洁摘要，仅关键字段）
  - `checkRenewalNeeded` 改为结构化返回 `{ needed, ... }`，跳过路径可携带 VPS 详情

### 功能（2026-07-20）
- **YesCaptcha** 作为 Turnstile 可选备选提供商（`YESCAPTCHA_API_KEY`）
  - 任务类型：`TurnstileTaskProxyless`（默认）/ `TurnstileTaskProxylessM1`
  - 节点：默认 `https://api.yescaptcha.com`，可用 `YESCAPTCHA_API_BASE` 切国内 `https://cn.yescaptcha.com`
  - 优先级：CapSolver > YesCaptcha > 2Captcha
  - createTask 自动附带开发者参数 `softID: 97020`（[getSoftID](https://yescaptcha.atlassian.net/wiki/spaces/YESCAPTCHA/pages/25526273)）
  - 文档参考：[TurnstileTaskProxyless](https://yescaptcha.atlassian.net/wiki/spaces/YESCAPTCHA/pages/61734913)
- README / `.env.example`：CapSolver 注册改为邀请链接 `https://dashboard.capsolver.com/passport/register?inviteCode=qMhzQIY_e_aG`

### 文档（2026-07-16）
- 明确要求配置 **CapSolver API**（`CAPSOLVER_API_KEY`）用于 Turnstile 人机验证；未配置时成功率极低
- 同步 README / CLAUDE / RUNBOOK / `.env.example`：CapSolver 列入必填说明与快速开始示例

### 修复（2026-07-14）
- 成功通知「下次执行」不再写死 +24h：按 `CRON_SCHEDULE` 的 `*/N` 或 `NOTIFY_NEXT_RUN_HOURS`（默认 6）估算
- Docker：`npm ci` 后再 `npm install -g npm@latest`（先装依赖避开 EALLOWREMOTE，再修基础镜像 npm 内嵌 picomatch/sigstore）
- `package-lock.json` 解析源改回 `registry.npmjs.org`
- `.trivyignore`：登记暂无 apt 升级的 curl/Mesa/libxfont2，以及基础镜像 npm 内嵌 picomatch/sigstore CVE

### 适配官方续期规则变更（2026-07-14）
- **4GB 免费 VPS**：最长使用时间 48h → **24h**；可续期窗口 剩余 24h → **剩余 ≤12h**
- `src/renewal-logic.mjs`：新增 `FREE_VPS_MAX_HOURS` / `RENEWAL_WINDOW_HOURS`；`isRenewalDue` 支持含时分的精确剩余小时判定
- `CAPTCHA_API` 默认公共端点：`https://captcha-api-216250547992.us-central1.run.app`（仍可用环境变量覆盖）
- `docker-compose.yml` 默认 `CRON_SCHEDULE` 改为每 6 小时（`0 */6 * * *`），避免 12h 续期窗口被错过
- 文档同步：README / CLAUDE / RUNBOOK / `.env.example`

### 优化（2026-07-11）
- 新增 `src/renewal-logic.mjs`：到期判定、续期 URL、提交结果解析、到期日提取、通知文案纯函数化
- 超时/重试环境变量：`NAVIGATION_TIMEOUT_MS` / `TURNSTILE_TIMEOUT_MS` / `TURNSTILE_API_TIMEOUT_MS` / `CAPTCHA_MAX_RETRY`
- `CAPTCHA_API` URL 合法性校验；`parsePositiveInt` 统一环境变量解析
- Docker：默认状态文件改为 `/data/chrome-profile/renewal-status.json`（与 Chrome 配置同卷持久化）；健康检查兼容 supercronic / 执行中进程
- 单元测试增至 15 文件 / 209+ 用例（含 `renewalLogic` / `injectTurnstileToken`）

### 修复（2026-07-11）
- **关键**：`writeRenewalStatus` / `getRenewalStatus` 未传入 `RENEWAL_STATUS_FILE`，自定义路径实际不生效
- **关键**：`CONFIG.DEFAULT_UA` 未注入 Turnstile 求解，API 任务始终空 UA
- **关键**：`writeRenewalStatus` 目录权限检查 mock 不全导致测试误报「目录不可写」；不可写时现在明确抛错
- 状态写入失败不再拖垮主流程（`persistRenewalRecord` 吞错记日志）
- `countConsecutiveFailures` 正确跳过 `skipped` 记录，避免「无需续期」打断/污染连败统计

### 新增
- `src/utils.mjs`：`maskProxyAddress` / `getTokyoDateString` / `fetchWithTimeout` / `validateRequiredConfig` / `parsePositiveInt`
- `src/renewal-logic.mjs`：续期业务纯逻辑
- 启动时完整配置校验（含 `CAPTCHA_API`、代理完整性、`PROXY_TYPE` 枚举）
- 无需续期时写入 `skipped` 状态记录，便于监控静默检测

### 优化
- captcha / turnstile / Telegram 统一使用 `fetchWithTimeout`，超时错误更可读
- 脱敏逻辑集中复用；提交结果匹配集中维护，避免主脚本内联散落
- 东京日期计算抽为纯函数，便于单测

### 文档
- 同步 README / CLAUDE / RUNBOOK / `.env.example`：超时变量、`/data` 挂载、测试规模

### 变更（2026-06-30 起累计）
- 核心脚本模块化重构：拆分为 `src/captcha.mjs`、`src/turnstile.mjs`、`src/renewal-status.mjs` 三个独立模块
- 主脚本精简为编排入口（约 1694 行 → 约 1155 行）
- 验证码模块函数签名改为纯函数（接收 `config`/`logger` 参数，不再依赖全局变量）
- Turnstile 模块函数签名改为纯函数（同上）
- 监控持久化模块独立导出常量（`DEFAULT_STATUS_FILE`、`DEFAULT_ALERT_AFTER_FAILURES`）
- Docker 改用非 root 用户 `appuser` + supercronic 替代系统 cron

### 新增
- 续期结果持久化功能（`renewal-status.mjs`），自动记录每次续期时间、结果、到期日
- 告警升级逻辑：连续失败 ≥N 次（`ALERT_AFTER_FAILURES`）时 Telegram 告警附加升级标记
- `RENEWAL_STATUS_FILE` 环境变量（自定义持久化文件路径）
- `ALERT_AFTER_FAILURES` 环境变量（自定义告警升级阈值）
- Vitest 单元测试（当前 13 文件 / 169 用例），覆盖 `src/` 与主脚本纯函数
- `buildTurnstileTask()` 和 `maskTaskForLog()` 从 `solveTurnstileViaAPI` 提取为独立纯函数
- CI 增强：shellcheck 静态分析 + 单元测试自动运行 + 覆盖率门禁（branches ≥25%，functions/lines/statements ≥28%）
- `vitest.config.mjs` 覆盖率覆盖范围扩展到 `src/**/*.mjs` 与 `xserver-vps-renew.mjs`

### 测试
- 新增 `findChromePath.test.mjs`（5 cases）— Chrome 路径搜索逻辑
- 新增 `cleanChromeLocks.test.mjs`（6 cases）— 锁文件清理逻辑
- 新增 `normalizeCaptchaCode.edge.test.mjs`（22 cases）— 验证码标准化边界条件
- 新增 `buildTurnstileTask.test.mjs`（25 cases）— Turnstile 参数构建 + 日志 mask
- 新增 `renewalStatus.test.mjs`（28 cases）— 续期持久化 + 健康检查 + 告警判断
- 新增 `captcha.recognize.test.mjs`、`turnstile.extract.test.mjs`、`turnstile.solve.test.mjs` — API 识别 / 参数提取 / 求解路径
- 已有测试迁移至直接从 `src/` 模块导入

## [2.0.0] - 2026-06-20

### 变更
- 移除废弃的 Google Vision 和 OCR.space OCR 服务，仅保留 Keras 模型 API
- 重命名 `recognizeCaptchaWithBaiduOCR` → `recognizeCaptchaWithKerasAPI`
- 代理凭据日志脱敏
- 添加 renewUrl 来源域名验证
- Canvas 指纹噪声添加边界值检查
- Telegram 通知添加 10 秒超时
- main() 添加直接执行判断，支持 import 测试
- 添加 CONFIG 基础输入验证
- 添加 node: 协议前缀
- 提取 getTurnstileToken 辅助函数消除代码重复
- 提取 HAS_PROXY 常量消除重复计算

### 新增
- `.dockerignore` 文件
- Docker HEALTHCHECK 配置
- CI 添加脚本语法验证步骤（node --check, bash -n）
- CI 添加 Trivy 镜像安全扫描
- docker-compose 日志轮转配置
- CHANGELOG.md
- RUNBOOK.md 故障排查手册
- Vitest 测试框架及单元测试

### 修复
- 修复 cron-run.sh 的 `set -e` 导致定时任务静默失败
- 修复 entrypoint.sh 中不可达代码
- 修复 Turnstile 重试时间窗口（模运算 → 显式计时器）
- 修复 DST 不安全的日期计算
- 修复 `waitForNav` 静默吞没错误
- 移除 Dockerfile 中的凭据 ENV 声明
- cron-run.sh 添加重试逻辑和 flock 互斥锁
- .env.cron 权限收紧（chmod 600）
- README 文档与实际实现同步

### 移除
- `recognizeCaptchaWithGoogleVision` 函数（废弃）
- `recognizeCaptchaWithOCRSpace` 函数（废弃）
- `withTimeout` 函数（死代码）
- `WINDOWS_UA` 常量（未使用）
- `GOOGLE_VISION_API_KEY` 配置项
- `OCRSPACE_API_KEY` 配置项
- `start:launch` 无效脚本
