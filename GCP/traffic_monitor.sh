#!/usr/bin/env bash
# ==============================================================================
# Debian 网络流量持续监控脚本 (入口/出口流量统计、月度重置、超限自动关机、每日定时通知)
# 适用系统: Debian 10 / 11 / 12 / 13 及 Ubuntu 衍生版
# 功能:
#   1. 每 5 分钟检测一次指定网卡的入口 (RX) 与出口 (TX) 累计流量 (支持重启持久化)
#   2. 每月 1 号 (北京时间) 自动重置当月已用流量
#   3. 当月出口流量 (TX) 达到 180 GiB 时发送告警通知并自动关机
#   4. 每天早上北京时间 08:00 将当月已用入口/出口流量发送至 https://ntfy.sh/jobi
# ==============================================================================

set -uo pipefail

# ----------------------------- 默认配置 (可通过配置文件覆盖) -----------------------------
CONFIG_DIR="/etc/traffic-monitor"
CONFIG_FILE="${CONFIG_DIR}/config.conf"
STATE_DIR="/var/lib/traffic-monitor"
STATE_FILE="${STATE_DIR}/state"
LOCK_FILE="/run/traffic-monitor.lock"
LOG_FILE="/var/log/traffic-monitor.log"
INSTALL_BIN="/usr/local/bin/traffic_monitor.sh"
SERVICE_NAME="traffic-monitor"

# 监控网卡 (留空则自动探测默认路由网卡)
IFACE=""
# 出口流量关机阈值 (单位由 UNIT_BYTES 决定，默认 180 GiB)
TX_LIMIT_G=180
# 1 GiB = 1073741824 字节; 如需按十进制 1 GB = 1000000000 计算请修改此处
UNIT_BYTES=1073741824
# ntfy 推送地址
NTFY_URL="https://ntfy.sh/jobi"
# 每日推送时间 (北京时间小时，24小时制两位数字，默认 08)
REPORT_HOUR="08"

# 设置北京时间 (若系统缺少 tzdata，回退到 POSIX CST-8，保证始终为 UTC+8)
if [[ -f /usr/share/zoneinfo/Asia/Shanghai ]]; then
    export TZ="Asia/Shanghai"
else
    export TZ="CST-8"
fi

# ----------------------------- 工具函数 -----------------------------
log_msg() {
    local level="$1"
    shift
    local ts
    ts="$(date '+%Y-%m-%d %H:%M:%S')"
    local line="[${ts}] [${level}] $*"
    echo "$line"
    if [[ -w "$(dirname "$LOG_FILE")" ]] || [[ -w "$LOG_FILE" ]]; then
        echo "$line" >> "$LOG_FILE" 2>/dev/null || true
    fi
}

die() {
    log_msg "ERROR" "$*" >&2
    exit 1
}

check_root() {
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        echo "错误: 请使用 root 权限运行 (例如: sudo bash $0 ...)" >&2
        exit 1
    fi
}

load_config() {
    if [[ -f "$CONFIG_FILE" ]]; then
        # 仅解析合法的 KEY=VALUE 行，避免执行非预期代码
        while IFS='=' read -r key val; do
            [[ -z "$key" || "$key" =~ ^[[:space:]]*# ]] && continue
            key="${key// /}"
            val="${val%\"}"
            val="${val#\"}"
            val="${val%\'}"
            val="${val#\'}"
            case "$key" in
                IFACE)       IFACE="$val" ;;
                TX_LIMIT_G)  TX_LIMIT_G="$val" ;;
                UNIT_BYTES)  UNIT_BYTES="$val" ;;
                NTFY_URL)    NTFY_URL="$val" ;;
                REPORT_HOUR) REPORT_HOUR="$val" ;;
            esac
        done < "$CONFIG_FILE"
    fi

    [[ "$TX_LIMIT_G" =~ ^[0-9]+$ ]] || die "配置错误: TX_LIMIT_G 必须为正整数 (当前: ${TX_LIMIT_G})"
    [[ "$UNIT_BYTES" =~ ^[0-9]+$ ]] || die "配置错误: UNIT_BYTES 必须为正整数 (当前: ${UNIT_BYTES})"
    [[ "$REPORT_HOUR" =~ ^[0-9]{2}$ ]] || die "配置错误: REPORT_HOUR 必须为两位数字如 08 (当前: ${REPORT_HOUR})"
}

detect_iface() {
    if [[ -n "$IFACE" ]]; then
        if [[ -r "/sys/class/net/${IFACE}/statistics/rx_bytes" ]]; then
            echo "$IFACE"
            return 0
        fi
        die "指定的网卡 '${IFACE}' 不存在或无法读取流量统计。"
    fi

    local detected=""
    if command -v ip >/dev/null 2>&1; then
        detected="$(ip -o route show to default 2>/dev/null | awk '{for(i=1;i<=NF;i++) if($i=="dev"){print $(i+1); exit}}')"
    fi

    if [[ -z "$detected" || ! -r "/sys/class/net/${detected}/statistics/rx_bytes" ]]; then
        for path in /sys/class/net/*; do
            local name
            name="$(basename "$path")"
            [[ "$name" == "lo" ]] && continue
            [[ "$name" =~ ^(docker|br-|veth|virbr|tun|tap) ]] && continue
            if [[ -r "${path}/statistics/rx_bytes" ]]; then
                detected="$name"
                break
            fi
        done
    fi

    [[ -n "$detected" ]] || die "未能自动探测到可用网卡，请在 ${CONFIG_FILE} 中手动设置 IFACE。"
    echo "$detected"
}

format_bytes() {
    local bytes="$1"
    awk -v b="$bytes" -v u="$UNIT_BYTES" 'BEGIN {
        if (u == 1000000000) {
            unit_g = "GB"; unit_m = "MB"; div_m = 1000000;
        } else {
            unit_g = "GiB"; unit_m = "MiB"; div_m = 1048576;
        }
        if (b >= u) {
            printf "%.2f %s", b / u, unit_g;
        } else {
            printf "%.2f %s", b / div_m, unit_m;
        }
    }'
}

calc_percent() {
    local current="$1"
    local limit="$2"
    awk -v c="$current" -v l="$limit" 'BEGIN {
        if (l <= 0) { printf "0.00"; }
        else { printf "%.2f", (c / l) * 100; }
    }'
}

read_state() {
    STATE_MONTH=""
    RX_MONTH=0
    TX_MONTH=0
    LAST_RX=0
    LAST_TX=0
    LAST_REPORT_DATE=""
    STATE_EXISTS=0

    if [[ -f "$STATE_FILE" ]]; then
        STATE_EXISTS=1
        while IFS='=' read -r key val; do
            [[ -z "$key" || "$key" =~ ^[[:space:]]*# ]] && continue
            case "$key" in
                MONTH)            STATE_MONTH="$val" ;;
                RX_MONTH)         [[ "$val" =~ ^[0-9]+$ ]] && RX_MONTH="$val" ;;
                TX_MONTH)         [[ "$val" =~ ^[0-9]+$ ]] && TX_MONTH="$val" ;;
                LAST_RX)          [[ "$val" =~ ^[0-9]+$ ]] && LAST_RX="$val" ;;
                LAST_TX)          [[ "$val" =~ ^[0-9]+$ ]] && LAST_TX="$val" ;;
                LAST_REPORT_DATE) LAST_REPORT_DATE="$val" ;;
            esac
        done < "$STATE_FILE"
    fi
}

write_state() {
    mkdir -p "$STATE_DIR"
    local tmp_file="${STATE_FILE}.tmp.$$"
    cat > "$tmp_file" <<EOF
MONTH=${STATE_MONTH}
RX_MONTH=${RX_MONTH}
TX_MONTH=${TX_MONTH}
LAST_RX=${LAST_RX}
LAST_TX=${LAST_TX}
LAST_REPORT_DATE=${LAST_REPORT_DATE}
EOF
    mv -f "$tmp_file" "$STATE_FILE"
}

send_ntfy() {
    local title="$1"
    local priority="$2"
    local tags="$3"
    local body="$4"

    if ! command -v curl >/dev/null 2>&1; then
        log_msg "ERROR" "未找到 curl 命令，无法发送 ntfy 通知。"
        return 1
    fi

    if curl -fsS --retry 2 --retry-delay 3 --max-time 15 \
        -H "Title: ${title}" \
        -H "Priority: ${priority}" \
        -H "Tags: ${tags}" \
        -d "$body" \
        "$NTFY_URL" >/dev/null; then
        return 0
    else
        log_msg "ERROR" "发送 ntfy 通知失败 (URL: ${NTFY_URL})。"
        return 1
    fi
}

do_shutdown() {
    if command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
        systemctl poweroff
    elif command -v shutdown >/dev/null 2>&1; then
        shutdown -h now
    else
        poweroff
    fi
}

# ----------------------------- 核心检测逻辑 -----------------------------
run_check() {
    local dry_run="${1:-0}"
    check_root
    load_config

    mkdir -p "$STATE_DIR" "$(dirname "$LOCK_FILE")"
    exec 9>"$LOCK_FILE"
    if ! flock -n 9; then
        log_msg "WARN" "已有检测实例正在运行，跳过本次执行。"
        exit 0
    fi

    local iface
    iface="$(detect_iface)"
    local cur_rx cur_tx
    cur_rx="$(<"/sys/class/net/${iface}/statistics/rx_bytes")"
    cur_tx="$(<"/sys/class/net/${iface}/statistics/tx_bytes")"

    [[ "$cur_rx" =~ ^[0-9]+$ && "$cur_tx" =~ ^[0-9]+$ ]] || die "读取网卡 ${iface} 流量数据失败。"

    local cur_month cur_date cur_hour now_str
    cur_month="$(date '+%Y-%m')"
    cur_date="$(date '+%Y-%m-%d')"
    cur_hour="$(date '+%H')"
    now_str="$(date '+%Y-%m-%d %H:%M:%S')"

    read_state

    if [[ "$STATE_EXISTS" -eq 0 ]]; then
        # 首次初始化：以当前内核计数为基准，从 0 开始累计本月流量
        STATE_MONTH="$cur_month"
        RX_MONTH=0
        TX_MONTH=0
        LAST_RX="$cur_rx"
        LAST_TX="$cur_tx"
        LAST_REPORT_DATE=""
        log_msg "INFO" "首次初始化流量监控 (网卡: ${iface}, 月份: ${STATE_MONTH})，当月流量从 0 开始累计。"
    elif [[ "$STATE_MONTH" != "$cur_month" ]]; then
        # 每月 1 号跨月自动重置
        log_msg "INFO" "检测到跨月 (${STATE_MONTH} -> ${cur_month})，上月流量 [RX: $(format_bytes "$RX_MONTH"), TX: $(format_bytes "$TX_MONTH")]，已自动重置为 0。"
        STATE_MONTH="$cur_month"
        RX_MONTH=0
        TX_MONTH=0
        LAST_RX="$cur_rx"
        LAST_TX="$cur_tx"
    else
        # 计算本次增量；若 cur < last 说明系统重启过或网卡计数器被重置，直接按 cur 计算增量
        local delta_rx delta_tx
        if (( cur_rx >= LAST_RX )); then
            delta_rx=$(( cur_rx - LAST_RX ))
        else
            delta_rx="$cur_rx"
            log_msg "INFO" "检测到入口计数器归零 (重启或网卡重置)，本次增量按 ${cur_rx} 字节计入。"
        fi

        if (( cur_tx >= LAST_TX )); then
            delta_tx=$(( cur_tx - LAST_TX ))
        else
            delta_tx="$cur_tx"
            log_msg "INFO" "检测到出口计数器归零 (重启或网卡重置)，本次增量按 ${cur_tx} 字节计入。"
        fi

        RX_MONTH=$(( RX_MONTH + delta_rx ))
        TX_MONTH=$(( TX_MONTH + delta_tx ))
        LAST_RX="$cur_rx"
        LAST_TX="$cur_tx"
    fi

    local limit_bytes=$(( TX_LIMIT_G * UNIT_BYTES ))
    local rx_fmt tx_fmt limit_fmt pct host_name
    rx_fmt="$(format_bytes "$RX_MONTH")"
    tx_fmt="$(format_bytes "$TX_MONTH")"
    limit_fmt="$(format_bytes "$limit_bytes")"
    pct="$(calc_percent "$TX_MONTH" "$limit_bytes")"
    host_name="$(hostname -s 2>/dev/null || hostname)"

    # 先持久化最新统计数据
    write_state
    log_msg "INFO" "网卡=${iface} 月份=${STATE_MONTH} 入口=${rx_fmt} (${RX_MONTH} B) 出口=${tx_fmt} (${TX_MONTH} B / ${limit_fmt}, ${pct}%)"

    # 1) 每日北京时间 08:00 推送流量报告 (08:00-08:59 内首次执行触发一次)
    if [[ "$cur_hour" == "$REPORT_HOUR" && "$LAST_REPORT_DATE" != "$cur_date" ]]; then
        local report_body
        report_body=$(cat <<EOF
主机: ${host_name}
网卡: ${iface}
统计月份: ${STATE_MONTH} (北京时间)
统计时间: ${now_str} (UTC+8)
入口流量 (RX): ${rx_fmt}
出口流量 (TX): ${tx_fmt} / ${limit_fmt} (${pct}%)
EOF
)
        if [[ "$dry_run" -eq 1 ]]; then
            log_msg "INFO" "[DRY-RUN] 模拟发送每日 08:00 通知到 ${NTFY_URL}"
        else
            if send_ntfy "Debian Daily Traffic Report (${host_name})" "default" "bar_chart" "$report_body"; then
                LAST_REPORT_DATE="$cur_date"
                write_state
                log_msg "INFO" "已发送北京时间 ${REPORT_HOUR}:00 流量报告至 ${NTFY_URL}"
            fi
        fi
    fi

    # 2) 判断出口流量是否达到阈值 (180 GiB)
    if (( TX_MONTH >= limit_bytes )); then
        local alert_body
        alert_body=$(cat <<EOF
[紧急告警] 出口流量已达到关机阈值，系统即将自动关机！
主机: ${host_name}
网卡: ${iface}
统计月份: ${STATE_MONTH}
统计时间: ${now_str} (UTC+8)
入口流量 (RX): ${rx_fmt}
出口流量 (TX): ${tx_fmt} / ${limit_fmt} (${pct}%)
EOF
)
        log_msg "WARN" "出口流量已达到阈值 (${tx_fmt} >= ${limit_fmt})，准备执行自动关机！"
        if [[ "$dry_run" -eq 1 ]]; then
            log_msg "WARN" "[DRY-RUN] 模拟发送告警并跳过关机。"
        else
            send_ntfy "ALERT: Traffic Limit Reached - Shutting Down (${host_name})" "urgent" "rotating_light,warning" "$alert_body" || true
            sync
            sleep 2
            do_shutdown
        fi
    fi
}

show_status() {
    check_root
    load_config
    local iface
    iface="$(detect_iface)"
    read_state

    local limit_bytes=$(( TX_LIMIT_G * UNIT_BYTES ))
    echo "========================================"
    echo " Debian 流量监控状态"
    echo "========================================"
    echo "配置文件   : ${CONFIG_FILE}"
    echo "状态文件   : ${STATE_FILE}"
    echo "监控网卡   : ${iface}"
    echo "推送地址   : ${NTFY_URL} (每日北京时间 ${REPORT_HOUR}:00)"
    echo "统计月份   : ${STATE_MONTH:-未初始化} (北京时间)"
    echo "已用入口   : $(format_bytes "$RX_MONTH") (${RX_MONTH} bytes)"
    echo "已用出口   : $(format_bytes "$TX_MONTH") / $(format_bytes "$limit_bytes") ($(calc_percent "$TX_MONTH" "$limit_bytes")%)"
    echo "上次日报   : ${LAST_REPORT_DATE:-暂无}"
    if command -v systemctl >/dev/null 2>&1 && systemctl list-unit-files "${SERVICE_NAME}.timer" >/dev/null 2>&1; then
        echo "定时服务   : systemd timer ($(systemctl is-active "${SERVICE_NAME}.timer" 2>/dev/null || echo 'inactive'))"
    elif [[ -f "/etc/cron.d/${SERVICE_NAME}" ]]; then
        echo "定时服务   : cron (/etc/cron.d/${SERVICE_NAME})"
    else
        echo "定时服务   : 未安装"
    fi
    echo "========================================"
}

test_notify() {
    check_root
    load_config
    local iface
    iface="$(detect_iface)"
    read_state
    local limit_bytes=$(( TX_LIMIT_G * UNIT_BYTES ))
    local host_name
    host_name="$(hostname -s 2>/dev/null || hostname)"
    local now_str
    now_str="$(date '+%Y-%m-%d %H:%M:%S')"

    local body
    body=$(cat <<EOF
[测试通知] Debian 流量监控连通性测试
主机: ${host_name}
网卡: ${iface}
统计月份: ${STATE_MONTH:-$(date '+%Y-%m')}
当前时间: ${now_str} (UTC+8)
入口流量 (RX): $(format_bytes "$RX_MONTH")
出口流量 (TX): $(format_bytes "$TX_MONTH") / $(format_bytes "$limit_bytes") ($(calc_percent "$TX_MONTH" "$limit_bytes")%)
EOF
)
    if send_ntfy "Debian Traffic Monitor Test (${host_name})" "default" "white_check_mark" "$body"; then
        echo "测试通知发送成功 -> ${NTFY_URL}"
    else
        die "测试通知发送失败，请检查网络及 curl 配置。"
    fi
}

reset_traffic() {
    check_root
    load_config
    local iface
    iface="$(detect_iface)"
    local cur_rx cur_tx
    cur_rx="$(<"/sys/class/net/${iface}/statistics/rx_bytes")"
    cur_tx="$(<"/sys/class/net/${iface}/statistics/tx_bytes")"
    STATE_MONTH="$(date '+%Y-%m')"
    RX_MONTH=0
    TX_MONTH=0
    LAST_RX="$cur_rx"
    LAST_TX="$cur_tx"
    LAST_REPORT_DATE=""
    write_state
    log_msg "INFO" "已手动重置当月流量统计 (网卡: ${iface}, 月份: ${STATE_MONTH})。"
}

# ----------------------------- 安装与卸载 -----------------------------
install_monitor() {
    check_root

    # 1. 确保依赖 curl 存在
    if ! command -v curl >/dev/null 2>&1; then
        echo "正在安装依赖 curl..."
        export DEBIAN_FRONTEND=noninteractive
        apt-get update -qq && apt-get install -y -qq curl
    fi

    # 2. 复制脚本到 /usr/local/bin/traffic_monitor.sh
    local self_path
    self_path="$(readlink -f "$0")"
    if [[ "$self_path" != "$INSTALL_BIN" ]]; then
        install -m 0755 "$self_path" "$INSTALL_BIN"
    else
        chmod 0755 "$INSTALL_BIN"
    fi

    # 3. 写入默认配置文件 (若已存在则保留)
    mkdir -p "$CONFIG_DIR" "$STATE_DIR"
    if [[ ! -f "$CONFIG_FILE" ]]; then
        cat > "$CONFIG_FILE" <<EOF
# Debian 流量监控配置文件
# 监控网卡 (留空表示自动探测默认路由网卡，例如 eth0 / ens3)
IFACE=""
# 每月出口流量关机阈值 (默认 180)
TX_LIMIT_G=180
# 换算单位: 1073741824 (GiB, 1024^3) 或 1000000000 (GB, 1000^3)
UNIT_BYTES=1073741824
# ntfy 推送地址
NTFY_URL="https://ntfy.sh/jobi"
# 每日发送报告时间 (北京时间小时，默认 08)
REPORT_HOUR="08"
EOF
        chmod 0644 "$CONFIG_FILE"
    fi

    # 4. 立即执行一次检测以初始化基线状态
    "$INSTALL_BIN" --check

    # 5. 配置每 5 分钟执行一次的定时任务 (优先使用 systemd timer，否则回退 cron)
    if command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
        cat > "/etc/systemd/system/${SERVICE_NAME}.service" <<EOF
[Unit]
Description=Debian Network Traffic Monitor Check
After=network-online.target
Wants=network-online.target

[Service]
Type=oneshot
ExecStart=${INSTALL_BIN} --check
EOF

        cat > "/etc/systemd/system/${SERVICE_NAME}.timer" <<EOF
[Unit]
Description=Run Debian Traffic Monitor every 5 minutes

[Timer]
OnBootSec=1min
OnCalendar=*:0/5:00
AccuracySec=5s
Unit=${SERVICE_NAME}.service

[Install]
WantedBy=timers.target
EOF

        systemctl daemon-reload
        systemctl enable --now "${SERVICE_NAME}.timer"
        # 移除可能存在的旧 cron 配置避免重复运行
        rm -f "/etc/cron.d/${SERVICE_NAME}"
        echo "已安装并启用 systemd timer (每 5 分钟检测一次)。"
    else
        cat > "/etc/cron.d/${SERVICE_NAME}" <<EOF
SHELL=/bin/bash
PATH=/usr/local/sbin:/usr/local/bin:/sbin:/bin:/usr/sbin:/usr/bin
*/5 * * * * root ${INSTALL_BIN} --check >/dev/null 2>&1
EOF
        chmod 0644 "/etc/cron.d/${SERVICE_NAME}"
        echo "已写入 cron 定时任务 /etc/cron.d/${SERVICE_NAME} (每 5 分钟检测一次)。"
    fi

    show_status
    echo "提示: 可运行 'sudo ${INSTALL_BIN} --test-notify' 测试 ntfy 推送。"
}

uninstall_monitor() {
    check_root
    if command -v systemctl >/dev/null 2>&1 && [[ -d /run/systemd/system ]]; then
        systemctl disable --now "${SERVICE_NAME}.timer" >/dev/null 2>&1 || true
        rm -f "/etc/systemd/system/${SERVICE_NAME}.service" "/etc/systemd/system/${SERVICE_NAME}.timer"
        systemctl daemon-reload
    fi
    rm -f "/etc/cron.d/${SERVICE_NAME}" "$INSTALL_BIN" "$LOCK_FILE"
    echo "已移除定时任务与主程序 (${INSTALL_BIN})。"
    echo "配置与历史流量数据保留在 ${CONFIG_DIR} 与 ${STATE_DIR}，如需彻底删除请手动执行:"
    echo "  rm -rf ${CONFIG_DIR} ${STATE_DIR} ${LOG_FILE}"
}

usage() {
    cat <<EOF
用法: sudo bash $0 [选项]

选项:
  --install       安装脚本并配置每 5 分钟自动检测 (systemd timer / cron)
  --check         执行一次流量检测、跨月重置、日报推送及超限关机检查
  --dry-run       模拟执行一次检测 (不发送通知、不关机，但会更新本地状态)
  --status        查看当前监控配置与当月已用流量
  --test-notify   立即发送一条测试消息到 ${NTFY_URL}
  --reset         手动将当月已用流量清零
  --uninstall     卸载定时任务与脚本
  -h, --help      显示此帮助信息
EOF
}

case "${1:-}" in
    --install)     install_monitor ;;
    --check)       run_check 0 ;;
    --dry-run)     run_check 1 ;;
    --status)      show_status ;;
    --test-notify) test_notify ;;
    --reset)       reset_traffic ;;
    --uninstall)   uninstall_monitor ;;
    -h|--help|"")  usage ;;
    *)
        echo "未知参数: $1" >&2
        usage
        exit 1
        ;;
esac
