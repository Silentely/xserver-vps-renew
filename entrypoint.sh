#!/bin/bash
set -euo pipefail

LOG_PREFIX="[xserver-vps-renew]"
XVFB_PID=""

# 统一时间戳：尊重 TZ，缺省东京时区（与主脚本日志 formatLogTimestamp 一致），
# 避免本地/未设 TZ 容器与主脚本日志出现时区不一致
ts() {
    TZ="${TZ:-Asia/Tokyo}" date -Iseconds
}

# ============================================================
# 挂载卷权限自动修复与非 root 降权
# 若以 root 启动（如 docker compose 挂载宿主机 ./data），自动修复挂载卷权限并降权至 appuser
# ============================================================
if [ "$(id -u)" = "0" ]; then
    echo "$LOG_PREFIX 🔧 正在初始化挂载卷权限并降权至 appuser..."
    TARGET_DATA_DIR="${CHROME_USER_DATA:-/data/chrome-profile}"
    mkdir -p "$TARGET_DATA_DIR" /var/log /tmp/.X11-unix
    chown -R appuser:appuser /data /var/log 2>/dev/null || true
    chown root:root /tmp/.X11-unix 2>/dev/null || true
    chmod 1777 /tmp/.X11-unix 2>/dev/null || true
    chmod -R 700 "$TARGET_DATA_DIR" 2>/dev/null || true
    if command -v gosu >/dev/null 2>&1; then
        exec gosu appuser "$0" "$@"
    else
        exec su -p -s /bin/bash appuser -c 'exec "$@"' -- "$0" "$@"
    fi
fi

# ============================================================
# 容器环境诊断（通过 ENABLE_DIAGNOSTICS=true 启用）
# ============================================================
if [ "${ENABLE_DIAGNOSTICS:-}" = "true" ] \
    && [ "${SKIP_DIAGNOSTICS:-}" != "true" ] \
    && [ -x /app/diagnostics.sh ]; then
    if ! /app/diagnostics.sh; then
        echo "$LOG_PREFIX ❌ 启动诊断/验证码 API 预热失败，停止续期流程"
        exit 1
    fi
fi

# ============================================================
# Xvfb 虚拟显示器（按需启动）
# 改由 run_renew() 在执行续期时按需启动并在结束后立即回收，
# 彻底消除定时等待期间（99% 闲置时间）常驻的显存与进程开销
# ============================================================

# ============================================================
# 显示定时任务信息
# ============================================================
show_cron_schedule() {
    local cron_expr="$1"
    if [ -z "$cron_expr" ]; then
        echo "未设置定时"
        return
    fi

    # 解析 cron 表达式显示易读时间
    local minute hour
    minute=$(echo "$cron_expr" | awk '{print $1}')
    hour=$(echo "$cron_expr" | awk '{print $2}')

    # 每天固定时刻（如 "30 20 * * *"），显示易读格式
    if [[ "$minute" =~ ^[0-9]+$ ]] && [[ "$hour" =~ ^[0-9]+$ ]]; then
        echo "每天 $(printf "%02d:%02d" "$hour" "$minute") (容器本地时间 - 东京)"
        return
    fi

    # 每 N 小时错峰 M 分（如 compose 默认 "27 */4 * * *"）
    if [[ "$minute" =~ ^[0-9]+$ ]] && [[ "$hour" =~ ^\*/([0-9]+)$ ]]; then
        echo "每 ${BASH_REMATCH[1]} 小时（逢第 ${minute} 分，容器本地时间 - 东京）"
        return
    fi

    # 每 N 小时（分钟为 *，如 "* */4 * * *"）
    if [ "$minute" = "*" ] && [[ "$hour" =~ ^\*/([0-9]+)$ ]]; then
        echo "每 ${BASH_REMATCH[1]} 小时 (容器本地时间 - 东京)"
        return
    fi

    echo "$cron_expr (容器本地时间)"
}

# ============================================================
# 执行续期脚本（Chrome 由 puppeteer.launch 管理）
# 🔧 修复：执行成功后显示下次续期时间
# ============================================================
run_renew() {
    # 互斥保护：防止定时任务与手工 --once 并发执行冲突（避免抢占 Xvfb 与 Chrome profile）
    exec 9>/tmp/xserver-renew.lock
    if ! flock -n 9; then
        echo "$LOG_PREFIX ⏩ 上一次续期仍在运行中，跳过本次执行"
        return 0
    fi

    echo "$LOG_PREFIX ====== 开始执行续期 $(ts) ======"
    if [ -n "${RENEWAL_STATUS_FILE:-}" ]; then
        echo "$LOG_PREFIX 状态文件: $RENEWAL_STATUS_FILE"
    fi

    # 按需启动 Xvfb 虚拟显示器（仅在执行期间运行，闲置期自动释放，保持低内存）
    local STARTED_XVFB=false
    if ! pgrep -f "Xvfb :99" > /dev/null; then
        echo "$LOG_PREFIX 启动 Xvfb 虚拟显示器..."
        rm -f /tmp/.X99-lock 2>/dev/null || true
        XVFB_RES="${XVFB_RESOLUTION:-1440x900x24}"
        Xvfb :99 -screen 0 "$XVFB_RES" -nolisten tcp &
        XVFB_PID=$!
        STARTED_XVFB=true
        sleep 1
    fi

    # 兜底约束 Node 堆内存上限与 GC 暴露，避免在 512MB 等轻量容器中 OOM
    case "${NODE_OPTIONS:-}" in
        *--max-old-space-size*) ;;
        *) export NODE_OPTIONS="${NODE_OPTIONS:-} --max-old-space-size=128" ;;
    esac
    case "${NODE_OPTIONS:-}" in
        *--expose-gc*) ;;
        *) export NODE_OPTIONS="${NODE_OPTIONS:-} --expose-gc" ;;
    esac

    local EXIT_CODE=0
    node /app/xserver-vps-renew.mjs || EXIT_CODE=$?

    # 执行完毕后清理可能异常残留的 Chrome 子进程（防御性回收，杜绝僵尸进程常驻占用内存）
    pkill -f "(chrome|chromium)" 2>/dev/null || true

    # 日志尺寸保护：若累计日志超过 5MB，保留最新 2000 行，避免长期驻留导致磁盘与 Page Cache 膨胀
    if [ -f /var/log/xserver-renew.log ]; then
        local LOG_SIZE
        LOG_SIZE=$(wc -c < /var/log/xserver-renew.log 2>/dev/null || echo 0)
        if [ "$LOG_SIZE" -gt 5242880 ]; then
            tail -n 2000 /var/log/xserver-renew.log > /var/log/xserver-renew.log.tmp 2>/dev/null \
                && mv /var/log/xserver-renew.log.tmp /var/log/xserver-renew.log 2>/dev/null || true
        fi
    fi

    # 执行完毕后若由本次启动 Xvfb，则立即回收，确保定时等待期间（数小时）容器零显示器开销
    if [ "$STARTED_XVFB" = "true" ] && [ -n "$XVFB_PID" ]; then
        kill "$XVFB_PID" 2>/dev/null || true
        wait "$XVFB_PID" 2>/dev/null || true
        XVFB_PID=""
        rm -f /tmp/.X99-lock 2>/dev/null || true
    fi

    case "$EXIT_CODE" in
        0)
            echo "$LOG_PREFIX ✅ 续期检查完成（成功或无需续期）"
            if [ -n "${CRON_SCHEDULE:-}" ]; then
                NEXT_RUN=$(show_cron_schedule "$CRON_SCHEDULE")
                echo "$LOG_PREFIX ⏭️ 下次续期检查: $NEXT_RUN"
            fi
            ;;
        75)
            echo "$LOG_PREFIX ⏸️ 官方维护，跳过（当日已续期）"
            ;;
        76)
            echo "$LOG_PREFIX ⏸️ 官方维护，已发送维护提醒"
            ;;
        *)
            echo "$LOG_PREFIX ❌ 续期失败，退出码: $EXIT_CODE"
            ;;
    esac

    echo "$LOG_PREFIX ====== 执行完毕 $(ts) ======"
    return $EXIT_CODE
}

# ============================================================
# 信号处理（优雅退出）
# ============================================================
cleanup() {
    local EXIT_CODE="${1:-0}"
    echo "$LOG_PREFIX 收到退出信号，正在清理..."
    [ -n "$XVFB_PID" ] && kill "$XVFB_PID" 2>/dev/null || true
    pkill -f "Xvfb :99" 2>/dev/null || true
    exit "$EXIT_CODE"
}
trap cleanup SIGTERM SIGINT

# ============================================================
# 运行模式判断
#
# ⚠️ --once 必须优先于 CRON_SCHEDULE 判断（#7）：
# cron-run.sh 在容器环境继承 CRON_SCHEDULE 时调用本脚本 --once。
# 若先判断 CRON_SCHEDULE，会再次进入定时模式并 exec supercronic，
# flock 永不释放，后续 cron 全部「上一次执行仍在运行，跳过」。
# ============================================================
if [ "${1:-}" = "--once" ]; then
    # 单次执行（cron 触发 / docker exec / compose run --once）
    # 不进入定时模式；CRON_SCHEDULE 仅用于日志「下次检查」提示（可为空）
    run_renew
elif [ -n "${CRON_SCHEDULE:-}" ]; then
    # 校验 CRON_SCHEDULE 白名单字符，防止命令注入与格式异常
    if [[ ! "$CRON_SCHEDULE" =~ ^[0-9a-zA-Z\ \*\/,-]+$ ]]; then
        echo "$LOG_PREFIX ❌ 错误: CRON_SCHEDULE 包含非法字符: $CRON_SCHEDULE"
        exit 1
    fi

    # 定时模式：先立即执行一次，然后定时调度
    echo "$LOG_PREFIX 🕒 定时模式: $CRON_SCHEDULE"

    # 显示定时任务信息
    SCHEDULE_INFO=$(show_cron_schedule "$CRON_SCHEDULE")
    echo "$LOG_PREFIX ⏭️ 定时任务: $SCHEDULE_INFO"

    # 创建 cron 执行脚本（通过环境变量白名单内联导出，不落盘敏感信息）
    # 使用命名管道将 cron 输出同时写入文件和 stdout（确保 docker logs 可见）
    cat > /app/cron-run.sh <<'CRONSCRIPT'
#!/bin/bash
LOG_PREFIX="[xserver-vps-renew]"

# 统一时间戳：尊重 TZ，缺省东京时区（与主脚本日志一致）
ts() {
    TZ="${TZ:-Asia/Tokyo}" date -Iseconds
}

# 从父进程环境继承所需变量（白名单内联导出，避免凭据落盘）
export XSERVER_MEMBER_ID="${XSERVER_MEMBER_ID:-}"
export XSERVER_PASSWORD="${XSERVER_PASSWORD:-}"
export CAPTCHA_API="${CAPTCHA_API:-}"
export CAPTCHA_WARMUP_IMAGE="${CAPTCHA_WARMUP_IMAGE:-}"
export CAPTCHA_WARMUP_EXPECTED="${CAPTCHA_WARMUP_EXPECTED:-}"
export CAPSOLVER_API_KEY="${CAPSOLVER_API_KEY:-}"
export ANTICAPTCHA_API_KEY="${ANTICAPTCHA_API_KEY:-}"
export ANTICAPTCHA_SOFT_ID="${ANTICAPTCHA_SOFT_ID:-}"
export YESCAPTCHA_API_KEY="${YESCAPTCHA_API_KEY:-}"
export YESCAPTCHA_API_BASE="${YESCAPTCHA_API_BASE:-}"
export YESCAPTCHA_TASK_TYPE="${YESCAPTCHA_TASK_TYPE:-}"
export TWOCAPTCHA_API_KEY="${TWOCAPTCHA_API_KEY:-}"
export TURNSTILE_PROVIDER_ORDER="${TURNSTILE_PROVIDER_ORDER:-}"
export TURNSTILE_PROVIDER_MAX_FAILURES="${TURNSTILE_PROVIDER_MAX_FAILURES:-}"
export TG_BOT_TOKEN="${TG_BOT_TOKEN:-}"
export TG_CHAT_ID="${TG_CHAT_ID:-}"
export TG_NOTIFY_DETAIL="${TG_NOTIFY_DETAIL:-}"
export TG_NOTIFY_SKIP="${TG_NOTIFY_SKIP:-}"
export TG_NOTIFY_MAINTENANCE="${TG_NOTIFY_MAINTENANCE:-}"
export MAINTENANCE_HTTP_CODES="${MAINTENANCE_HTTP_CODES:-}"
export MAINTENANCE_KEYWORDS="${MAINTENANCE_KEYWORDS:-}"
export MAINTENANCE_PROBE_URL="${MAINTENANCE_PROBE_URL:-}"
export MAINTENANCE_PROBE_TIMEOUT_MS="${MAINTENANCE_PROBE_TIMEOUT_MS:-}"
export MAINTENANCE_NOTICE_FILE="${MAINTENANCE_NOTICE_FILE:-}"
export NOTIFY_NEXT_RUN_HOURS="${NOTIFY_NEXT_RUN_HOURS:-}"
export LOG_LEVEL="${LOG_LEVEL:-}"
export SAVE_TURNSTILE_SCREENSHOTS="${SAVE_TURNSTILE_SCREENSHOTS:-}"
export PROXY_TYPE="${PROXY_TYPE:-}"
export PROXY_ADDRESS="${PROXY_ADDRESS:-}"
export PROXY_PORT="${PROXY_PORT:-}"
export PROXY_LOGIN="${PROXY_LOGIN:-}"
export PROXY_PASSWORD="${PROXY_PASSWORD:-}"
export CHROME_PATH="${CHROME_PATH:-}"
export CHROME_USER_DATA="${CHROME_USER_DATA:-}"
export TZ="${TZ:-Asia/Tokyo}"
# 不向 --once 子进程导出 CRON_SCHEDULE 作为模式开关；调用处显式 CRON_SCHEDULE=""（#7）
# 仅展示用：透传真实调度表达式，供通知「下次执行」按 cron 间隔估算，不作模式开关（#10）
export CRON_SCHEDULE_DISPLAY="${CRON_SCHEDULE:-}"
export RENEW_DELAY_MAX_MINUTES="${RENEW_DELAY_MAX_MINUTES:-30}"
export RENEWAL_STATUS_FILE="${RENEWAL_STATUS_FILE:-}"
export ALERT_AFTER_FAILURES="${ALERT_AFTER_FAILURES:-}"
export ENABLE_DIAGNOSTICS="${ENABLE_DIAGNOSTICS:-}"
export NAVIGATION_TIMEOUT_MS="${NAVIGATION_TIMEOUT_MS:-}"
export LOGIN_NAVIGATION_RETRIES="${LOGIN_NAVIGATION_RETRIES:-}"
export LOGIN_NAVIGATION_RETRY_DELAY_MS="${LOGIN_NAVIGATION_RETRY_DELAY_MS:-}"
export TURNSTILE_TIMEOUT_MS="${TURNSTILE_TIMEOUT_MS:-}"
export TURNSTILE_API_TIMEOUT_MS="${TURNSTILE_API_TIMEOUT_MS:-}"
export CAPTCHA_MAX_RETRY="${CAPTCHA_MAX_RETRY:-}"
export SUBMISSION_RESULT_TIMEOUT_MS="${SUBMISSION_RESULT_TIMEOUT_MS:-}"
export TURNSTILE_RENDER_WAIT_MS="${TURNSTILE_RENDER_WAIT_MS:-}"
export SAVE_CAPTCHA_DATASET="${SAVE_CAPTCHA_DATASET:-}"
export CAPTCHA_DATASET_DIR="${CAPTCHA_DATASET_DIR:-}"

echo "$LOG_PREFIX ====== 定时任务触发 $(ts) ======"

# ============================================================
# 随机延时（固定 cron 触发后 0–N 分钟再访问）
# 固定时刻触发会让访问行为每天完全可预测；在触发后随机等待
# 0–RENEW_DELAY_MAX_MINUTES 分钟再访问，降低时间特征。
# 仅定时触发生效；容器启动后的首次检查与手动 --once 传 --no-delay 跳过。
#
# 两道安全钳制（防「配大了反而更危险」）：
#   1) 硬上限 120 分钟——12h 续期窗口内最后一次触发（默认 20:27 JST）延时
#      120 分钟后仍留 ~1.5h 重试余量；再大就会把尝试推近/推过到期时刻（24:00）
#   2) 不超过下一次调度触发（等间隔 "*/N" 调度可解析），预留 5 分钟保护带，
#      避免延时越过下一次触发导致两个 run 反序/重叠
# ============================================================
DELAY_HARD_CAP_MINUTES=120
if [ "${1:-}" != "--no-delay" ]; then
    case "$RENEW_DELAY_MAX_MINUTES" in
        ''|*[!0-9]*)
            echo "$LOG_PREFIX ⚠️ RENEW_DELAY_MAX_MINUTES 非非负整数，忽略随机延时: $RENEW_DELAY_MAX_MINUTES"
            ;;
        *)
            # 10# 前缀强制十进制，避免 "08" 等被算术展开当成非法八进制
            DELAY_MAX_MINUTES=$((10#$RENEW_DELAY_MAX_MINUTES))

            # 钳制 1：硬上限（受 12h 续期窗口约束）
            if [ "$DELAY_MAX_MINUTES" -gt "$DELAY_HARD_CAP_MINUTES" ]; then
                echo "$LOG_PREFIX ⚠️ RENEW_DELAY_MAX_MINUTES=${RENEW_DELAY_MAX_MINUTES} 超过安全上限 ${DELAY_HARD_CAP_MINUTES} 分钟（受 12h 续期窗口约束），已收紧为 ${DELAY_HARD_CAP_MINUTES}"
                DELAY_MAX_MINUTES=$DELAY_HARD_CAP_MINUTES
            fi

            # 钳制 2：不超过下一次调度触发（仅等间隔 "*/N" 可解析）
            CRON_HOUR_FIELD=$(echo "${CRON_SCHEDULE_DISPLAY:-}" | awk '{print $2}')
            if [[ "$CRON_HOUR_FIELD" =~ ^\*/([0-9]+)$ ]]; then
                DELAY_INTERVAL_SECONDS=$(( BASH_REMATCH[1] * 3600 - 300 ))
                if [ "$DELAY_INTERVAL_SECONDS" -lt 0 ]; then
                    DELAY_INTERVAL_SECONDS=0
                fi
                if [ "$((DELAY_MAX_MINUTES * 60))" -gt "$DELAY_INTERVAL_SECONDS" ]; then
                    echo "$LOG_PREFIX ⚠️ 随机延时上限受调度间隔约束（每 ${BASH_REMATCH[1]} 小时、预留 5 分钟），已由 ${DELAY_MAX_MINUTES} 分钟收紧为 $((DELAY_INTERVAL_SECONDS / 60)) 分钟"
                    DELAY_MAX_MINUTES=$((DELAY_INTERVAL_SECONDS / 60))
                fi
            fi

            if [ "$DELAY_MAX_MINUTES" -gt 0 ]; then
                MAX_DELAY_SECONDS=$((DELAY_MAX_MINUTES * 60))
                # $RANDOM 为 bash 内建（0–32767），拼接两次扩大取值范围，避免依赖 od/shuf
                RANDOM_UINT=$(( (RANDOM << 15) | RANDOM ))
                DELAY_SECONDS=$((RANDOM_UINT % (MAX_DELAY_SECONDS + 1)))
                echo "$LOG_PREFIX ⏳ 随机延时 ${DELAY_SECONDS} 秒后执行（0–${DELAY_MAX_MINUTES} 分钟随机）"
                sleep "$DELAY_SECONDS"
            fi
            ;;
    esac
fi

MAX_RETRIES=3
for i in $(seq 1 $MAX_RETRIES); do
    # 防御纵深：调用时清空 CRON_SCHEDULE，配合上方 --once 优先，杜绝嵌套 supercronic（#7）
    # 通知「下次执行」经 CRON_SCHEDULE_DISPLAY 按真实 cron 估算；外部调度场景回退 NOTIFY_NEXT_RUN_HOURS
    if cd /app && CRON_SCHEDULE="" SKIP_DIAGNOSTICS=true ./entrypoint.sh --once; then
        echo "$LOG_PREFIX ✅ 续期成功"
        exit 0
    else
        # 必须在 else 分支内取值：if 复合命令在条件为假时返回 0，跳出 if 后 $? 已被覆盖
        EXIT_CODE=$?
    fi
    # 官方维护专用退出码（75=当日已续期静默跳过 / 76=已发送维护提醒）：
    # 维护属预期内暂停，重试无意义，直接结束本轮，不计入失败
    if [ "$EXIT_CODE" -eq 75 ]; then
        echo "$LOG_PREFIX ⏸️ 官方维护，跳过（当日已续期）"
        exit 0
    fi
    if [ "$EXIT_CODE" -eq 76 ]; then
        echo "$LOG_PREFIX ⏸️ 官方维护，已发送维护提醒"
        exit 0
    fi
    if [ $i -lt $MAX_RETRIES ]; then
        echo "$LOG_PREFIX ⚠️ 第 $i 次失败，等待 30 秒后重试..."
        sleep 30
    fi
done
echo "$LOG_PREFIX ❌ 续期失败，已重试 $MAX_RETRIES 次"
exit 1
CRONSCRIPT
    chmod +x /app/cron-run.sh

    # 确保日志文件存在（tail -f 需要文件已存在）
    touch /var/log/xserver-renew.log

    # 写入 crontab：输出同时写文件和 stdout（通过 tee）
    echo "$CRON_SCHEDULE /app/cron-run.sh 2>&1 | tee -a /var/log/xserver-renew.log" > /app/crontab

    echo "$LOG_PREFIX cron 已配置，容器将持续运行。"

    # 立即执行第一次检查（失败最多重试 3 次）
    echo "$LOG_PREFIX 启动后立即检查一次到期情况..."
    RETRY_COUNT=0
    MAX_RETRIES=3

    while [ $RETRY_COUNT -lt $MAX_RETRIES ]; do
        # --no-delay：容器刚启动，无需再随机等待；失败重试也不应重复延时
        if /app/cron-run.sh --no-delay; then
            echo "$LOG_PREFIX ✅ 首次检查成功，进入定时模式"
            break
        else
            RETRY_COUNT=$((RETRY_COUNT + 1))
            if [ $RETRY_COUNT -lt $MAX_RETRIES ]; then
                echo "$LOG_PREFIX ⚠️ 第 $RETRY_COUNT 次失败，等待 10 秒后重试..."
                sleep 10
            else
                echo "$LOG_PREFIX ❌ 失败 $MAX_RETRIES 次，跳过本次续期，等待下次定时执行"
            fi
        fi
    done

    # 使用绝对路径规避旧版 reaper 不搜索 PATH 导致 PID 1 ForkExec 失败（#8）
    # 启用 -passthrough-logs 直通任务日志，避免每行包裹 channel=stdout iteration=... 等冗余元数据
    # exec 替换当前进程并保持前台，后续代码不可达
    echo "$LOG_PREFIX 🚀 supercronic 已启动，定时任务: $SCHEDULE_INFO"
    exec /usr/local/bin/supercronic -passthrough-logs /app/crontab
else
    # 单次模式：执行完毕后退出
    echo "$LOG_PREFIX 单次执行模式"
    RUN_EXIT_CODE=0
    run_renew || RUN_EXIT_CODE=$?
    cleanup "$RUN_EXIT_CODE"
fi
