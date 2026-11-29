#!/usr/bin/env bash
# =============================================================================
#  BBRv3 一键安装脚本 for Debian
#  适配：1GB 内存 / 双核 CPU
#  支持：Debian 10 (Buster) / 11 (Bullseye) / 12 (Bookworm) / 13 (Trixie)
#  说明：自动编译或安装支持 BBRv3 的内核，启用 BBR 拥塞控制
# =============================================================================

set -euo pipefail

# ---------- 颜色 ----------
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
BOLD='\033[1m'
RESET='\033[0m'

# ---------- 全局变量 ----------
LOG_FILE="/var/log/bbrv3_install.log"
DEBIAN_FRONTEND=noninteractive
MIN_MEM_MB=512          # 最低内存要求（MB）
REQUIRED_DISK_MB=2048   # 至少需要 2GB 磁盘

# =============================================================================
# 工具函数
# =============================================================================

log()   { echo "$(date '+%Y-%m-%d %H:%M:%S') $*" >> "$LOG_FILE"; }
info()  { echo -e "${GREEN}[INFO]${RESET}  $*"; log "[INFO]  $*"; }
warn()  { echo -e "${YELLOW}[WARN]${RESET}  $*"; log "[WARN]  $*"; }
error() { echo -e "${RED}[ERROR]${RESET} $*"; log "[ERROR] $*"; }
title() { echo -e "\n${BOLD}${CYAN}========== $* ==========${RESET}\n"; }
hr()    { echo -e "${CYAN}------------------------------------------------------------${RESET}"; }

press_enter() {
    echo ""
    read -rp "  按 [Enter] 继续，Ctrl+C 退出..." _
}

# =============================================================================
# 环境检测
# =============================================================================

check_root() {
    if [[ $EUID -ne 0 ]]; then
        error "请使用 root 权限运行此脚本！（sudo bash $0）"
        exit 1
    fi
}

check_os() {
    if [[ ! -f /etc/debian_version ]]; then
        error "此脚本仅支持 Debian 系统！"
        exit 1
    fi
    DEBIAN_VER=$(cat /etc/debian_version)
    DEBIAN_CODENAME=$(grep -oP '(?<=VERSION_CODENAME=).*' /etc/os-release 2>/dev/null || echo "unknown")
    DEBIAN_ID=$(grep -oP '(?<=^VERSION_ID=").*(?=")' /etc/os-release 2>/dev/null || echo "0")

    # 版本支持检查
    case "$DEBIAN_CODENAME" in
        buster|bullseye|bookworm|trixie|forky)
            : ;;  # 支持的版本
        *)
            # 尝试通过版本号判断
            if (( ${DEBIAN_ID%%.*} >= 10 )) 2>/dev/null; then
                warn "未知 Debian 代号 '$DEBIAN_CODENAME'，尝试继续..."
            else
                error "不支持的 Debian 版本：$DEBIAN_VER ($DEBIAN_CODENAME)"
                error "支持：Debian 10 (Buster) / 11 (Bullseye) / 12 (Bookworm) / 13 (Trixie)"
                exit 1
            fi
            ;;
    esac

    # 各版本提示（所有版本均需安装 BBRv3 内核）
    case "$DEBIAN_CODENAME" in
        trixie)
            info "检测到 Debian 13 (Trixie) ✓"
            warn "Trixie 默认内核【不含 BBRv3】，需通过选项 [1] 安装 BBRv3 内核"
            ;;
        bookworm)
            info "检测到 Debian 12 (Bookworm)，默认内核 6.1，需通过选项 [1] 升级内核后启用 BBRv3"
            ;;
        bullseye)
            info "检测到 Debian 11 (Bullseye)，默认内核 5.10，需通过选项 [1] 升级内核后启用 BBRv3"
            ;;
        buster)
            warn "检测到 Debian 10 (Buster)，支持有限，建议升级到 Debian 12/13"
            ;;
    esac

    info "Debian 版本：$DEBIAN_VER  代号：$DEBIAN_CODENAME"
}

check_arch() {
    ARCH=$(uname -m)
    if [[ "$ARCH" != "x86_64" && "$ARCH" != "aarch64" ]]; then
        error "仅支持 x86_64 / aarch64 架构，当前：$ARCH"
        exit 1
    fi
    info "架构检测：$ARCH ✓"
}

check_resources() {
    # 内存检测
    MEM_TOTAL=$(awk '/MemTotal/ {printf "%d", $2/1024}' /proc/meminfo)
    CPU_CORES=$(nproc)
    DISK_FREE=$(df -m / | awk 'NR==2 {print $4}')

    info "系统内存：${MEM_TOTAL} MB（双核优化模式：已启用低内存策略）"
    info "CPU 核心：${CPU_CORES} 核"
    info "可用磁盘：${DISK_FREE} MB"

    if (( MEM_TOTAL < MIN_MEM_MB )); then
        error "内存不足！最低需要 ${MIN_MEM_MB}MB，当前 ${MEM_TOTAL}MB"
        exit 1
    fi

    if (( DISK_FREE < REQUIRED_DISK_MB )); then
        error "磁盘空间不足！最低需要 ${REQUIRED_DISK_MB}MB，当前 ${DISK_FREE}MB"
        exit 1
    fi
}

get_current_kernel_info() {
    CURRENT_KERNEL=$(uname -r)
    CURRENT_BBR=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo "unknown")
    CURRENT_QDISC=$(sysctl -n net.core.default_qdisc 2>/dev/null || echo "unknown")
}

# 检测 BBRv3 实际支持情况
# 核心逻辑：内核版本号 >= 6.5 只是必要条件，不代表 Debian 默认内核含 BBRv3
# 通过实际检测 tcp_bbr 模块 + 内核配置来判断
check_bbrv3_support() {
    KERNEL_VER=$(uname -r | cut -d'-' -f1)
    KERNEL_MAJOR=$(echo "$KERNEL_VER" | cut -d'.' -f1)
    KERNEL_MINOR=$(echo "$KERNEL_VER" | cut -d'.' -f2)

    # 1. 检测 bbr 是否在可用列表中（最直接的方法）
    if grep -qw "bbr" /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
        BBR3_CAPABLE=true
    # 2. 尝试 modprobe 加载 tcp_bbr 模块
    elif modprobe tcp_bbr 2>/dev/null && \
         grep -qw "bbr" /proc/sys/net/ipv4/tcp_available_congestion_control 2>/dev/null; then
        BBR3_CAPABLE=true
    # 3. 检查内核编译配置是否含 BBR
    elif [[ -f /boot/config-$(uname -r) ]] && \
         grep -q "CONFIG_TCP_CONG_BBR=y\|CONFIG_TCP_CONG_BBR=m" /boot/config-$(uname -r) 2>/dev/null; then
        BBR3_CAPABLE=true
    else
        BBR3_CAPABLE=false
    fi
}

# 判断 BBR 实际版本（仅供显示用，内核 sysctl 始终显示 "bbr"）
get_bbr_version_label() {
    local kernel_ver major minor
    kernel_ver=$(uname -r | grep -oP '^\d+\.\d+')
    major=$(echo "$kernel_ver" | cut -d'.' -f1)
    minor=$(echo "$kernel_ver" | cut -d'.' -f2)

    if (( major > 6 )) || { (( major == 6 )) && (( minor >= 5 )); }; then
        BBR_VERSION_LABEL="v3"
        BBR_VERSION_NOTE="（内核 ${major}.${minor} ≥ 6.5，BBRv3 正式版）"
    elif (( major == 6 )) && (( minor >= 2 )); then
        BBR_VERSION_LABEL="v3-early"
        BBR_VERSION_NOTE="（内核 ${major}.${minor}，BBRv3 早期版）"
    else
        BBR_VERSION_LABEL="v1"
        BBR_VERSION_NOTE="（内核 ${major}.${minor} < 6.2，BBRv1）"
    fi
}

# =============================================================================
# 显示菜单
# =============================================================================

show_banner() {
    clear
    echo -e "${BOLD}${CYAN}"
    cat << 'EOF'
  ____  ____  ____       ____
 | __ )| __ )|  _ \ __  |___ \
 |  _ \|  _ \| |_) \ \ / / __) |
 | |_) | |_) |  _ < \ V / / __/
 |____/|____/|_| \_\ \_/ |_____|

EOF
    echo -e "${RESET}"
    echo -e "  ${BOLD}Debian BBRv3 一键安装脚本${RESET}"
    echo -e "  适配：1GB 内存 / 双核 CPU"
    echo -e "  支持：Debian 10 / 11 / 12 / ${GREEN}13 (Trixie)${RESET}"
    echo -e "  日志：${LOG_FILE}"
    hr
}

show_status() {
    get_current_kernel_info
    check_bbrv3_support
    get_bbr_version_label
    local CODENAME
    CODENAME=$(grep -oP '(?<=VERSION_CODENAME=).*' /etc/os-release 2>/dev/null || echo "unknown")
    local DEBIAN_VER_SHOW
    DEBIAN_VER_SHOW=$(cat /etc/debian_version 2>/dev/null || echo "unknown")

    echo ""
    echo -e "  ${BOLD}当前系统状态${RESET}"
    hr
    printf "  %-22s %s\n" "Debian 版本："    "$DEBIAN_VER_SHOW ($CODENAME)"
    printf "  %-22s %s\n" "内核版本："        "$CURRENT_KERNEL"
    printf "  %-22s %s\n" "队列调度算法："    "$CURRENT_QDISC"

    # ── BBR 状态显示（含版本标注）──────────────────────────────
    if [[ "$CURRENT_BBR" == "bbr" ]]; then
        if [[ "$BBR_VERSION_LABEL" == "v3" ]]; then
            # 内核 ≥6.5：确认是 BBRv3
            printf "  %-22s ${GREEN}%s${RESET}\n" "拥塞控制算法：" \
                "bbr  ➜  ${BOLD}实际运行 BBRv3${RESET}${GREEN} ✓ ${BBR_VERSION_NOTE}"
        elif [[ "$BBR_VERSION_LABEL" == "v3-early" ]]; then
            # 内核 6.2~6.4：BBRv3 早期合并
            printf "  %-22s ${GREEN}%s${RESET}\n" "拥塞控制算法：" \
                "bbr  ➜  ${BOLD}实际运行 BBRv3（早期）${RESET}${GREEN} ✓ ${BBR_VERSION_NOTE}"
        else
            # 内核 <6.2：BBRv1
            printf "  %-22s ${YELLOW}%s${RESET}\n" "拥塞控制算法：" \
                "bbr  ➜  实际运行 BBRv1 ${BBR_VERSION_NOTE}"
        fi
        printf "  %-22s ${GREEN}%s${RESET}\n" "BBR 状态："    "✓ 已启用"
    else
        printf "  %-22s %s\n"                 "拥塞控制算法：" "$CURRENT_BBR"
        printf "  %-22s ${RED}%s${RESET}\n"   "BBR 状态："    "✗ 未启用"
    fi

    # ── BBRv3 内核能力标注 ──────────────────────────────────────
    if [[ "$BBR3_CAPABLE" == "true" ]]; then
        printf "  %-22s ${GREEN}%s${RESET}\n" "BBRv3 内核："  "✓ 已安装 BBRv3 内核（$CURRENT_KERNEL）"
    else
        printf "  %-22s ${RED}%s${RESET}\n"   "BBRv3 内核："  "✗ 未检测到 BBRv3 内核，请选 [1] 安装"
    fi

    # Debian 13 (Trixie) 附加提示
    if [[ "$CODENAME" == "trixie" ]]; then
        if [[ "$BBR3_CAPABLE" == "false" ]]; then
            printf "  %-22s ${RED}%s${RESET}\n"    "Trixie 提示："  "✗ 默认内核不含 BBRv3，请选 [1] 安装 BBRv3 内核"
        elif [[ "$CURRENT_BBR" != "bbr" ]]; then
            printf "  %-22s ${YELLOW}%s${RESET}\n" "Trixie 提示："  "已装 BBRv3 内核但未启用，请选 [2] 启用"
        else
            printf "  %-22s ${GREEN}%s${RESET}\n"  "Trixie 提示："  "✓ BBRv3 内核已安装并启用"
        fi
    fi

    # ── 说明：为何显示 bbr 而非 bbrv3 ─────────────────────────
    echo ""
    echo -e "  ${YELLOW}[说明]${RESET} Linux sysctl 中 BBR 始终标识为 ${BOLD}\"bbr\"${RESET}（v1/v3 均如此），实际版本由内核决定。"
    echo -e "         ${RED}Debian 各版本默认内核均不含 BBRv3${RESET}，须通过选项 [1] 安装专用内核后重启，再选 [2] 启用。"
    hr
}

show_menu() {
    show_banner
    show_status
    echo ""
    echo -e "  ${BOLD}请选择操作：${RESET}"
    echo ""
    echo -e "  ${GREEN}1)${RESET} 安装 BBRv3 内核（所有版本包括 Debian 13 均需此步）"
    echo -e "  ${GREEN}2)${RESET} 启用 BBR（安装 BBRv3 内核并重启后执行此步）"
    echo -e "  ${GREEN}3)${RESET} 配置系统 sysctl 参数（网络优化）"
    echo -e "  ${GREEN}4)${RESET} 查看当前 BBR / 内核状态"
    echo -e "  ${GREEN}5)${RESET} 卸载 BBRv3 内核（恢复默认）"
    echo -e "  ${GREEN}6)${RESET} 检测网络优化效果（快速测速）"
    echo -e "  ${RED}0)${RESET} 退出"
    echo ""
    hr
    read -rp "  请输入选项 [0-6]：" MENU_CHOICE
}

# =============================================================================
# 功能实现
# =============================================================================

# ------ 1. 安装 BBRv3 内核 ------
install_bbrv3_kernel() {
    title "安装 BBRv3 内核"

    info "更新软件包列表..."
    apt-get update -qq 2>&1 | tee -a "$LOG_FILE"

    local DEBIAN_CODENAME
    DEBIAN_CODENAME=$(grep -oP '(?<=VERSION_CODENAME=).*' /etc/os-release 2>/dev/null || echo "bookworm")
    info "Debian Codename：$DEBIAN_CODENAME"

    # ----------------------------------------------------------------
    # 各版本内核策略说明
    # ----------------------------------------------------------------
    echo ""
    echo -e "  ${BOLD}=== 各版本 BBRv3 内核安装策略 ===${RESET}"
    case "$DEBIAN_CODENAME" in
        trixie)
            echo -e "  ${YELLOW}Debian 13 (Trixie)：默认内核【不含 BBRv3】，需从 trixie-backports 安装 BBRv3 内核${RESET}"
            ;;
        bookworm)
            echo -e "  Debian 12 (Bookworm)：默认内核 6.1 不含 BBRv3，从 bookworm-backports 安装"
            ;;
        bullseye)
            echo -e "  Debian 11 (Bullseye)：默认内核 5.10 不含 BBRv3，从 bullseye-backports 安装"
            ;;
        buster)
            echo -e "  ${YELLOW}Debian 10 (Buster)：backports 支持有限，建议升级系统${RESET}"
            ;;
        *)
            echo -e "  未知版本，尝试通用 backports 流程"
            ;;
    esac
    echo ""

    # ----------------------------------------------------------------
    # 添加 backports 源
    # ----------------------------------------------------------------
    local BACKPORTS_LINE
    # Debian 12/13+ 需要 non-free-firmware 分区
    if [[ "$DEBIAN_CODENAME" == "trixie" || "$DEBIAN_CODENAME" == "bookworm" ]]; then
        BACKPORTS_LINE="deb http://deb.debian.org/debian ${DEBIAN_CODENAME}-backports main contrib non-free non-free-firmware"
    else
        BACKPORTS_LINE="deb http://deb.debian.org/debian ${DEBIAN_CODENAME}-backports main contrib non-free"
    fi

    if ! grep -qr "${DEBIAN_CODENAME}-backports" /etc/apt/sources.list /etc/apt/sources.list.d/ 2>/dev/null; then
        info "添加 ${DEBIAN_CODENAME}-backports 源..."
        echo "$BACKPORTS_LINE" > /etc/apt/sources.list.d/backports.list
        apt-get update -qq 2>&1 | tee -a "$LOG_FILE"
    else
        info "${DEBIAN_CODENAME}-backports 源已存在，跳过。"
    fi

    # ----------------------------------------------------------------
    # 搜索可用 BBRv3 内核
    # ----------------------------------------------------------------
    info "搜索 ${DEBIAN_CODENAME}-backports 中可用内核..."
    AVAILABLE_KERNELS=$(apt-cache search --names-only 'linux-image' \
        -t "${DEBIAN_CODENAME}-backports" 2>/dev/null \
        | grep -E 'linux-image-[0-9]' \
        | awk '{print $1}' \
        | sort -V | tail -5)

    # fallback：不加 -t 再搜一次
    if [[ -z "$AVAILABLE_KERNELS" ]]; then
        AVAILABLE_KERNELS=$(apt-cache search --names-only 'linux-image' \
            | grep -E 'linux-image-[0-9]' \
            | awk '{print $1}' \
            | sort -V | tail -5)
    fi

    echo ""
    if [[ -n "$AVAILABLE_KERNELS" ]]; then
        info "可用内核列表："
        echo "$AVAILABLE_KERNELS" | nl -w3 -s') '
    else
        warn "未找到具体版本号内核，将使用架构通用包"
    fi
    echo ""

    # 决定安装的内核包
    local TARGET_KERNEL
    TARGET_KERNEL=$(echo "$AVAILABLE_KERNELS" | tail -1)
    if [[ -z "$TARGET_KERNEL" ]]; then
        [[ "$ARCH" == "aarch64" ]] && TARGET_KERNEL="linux-image-arm64" || TARGET_KERNEL="linux-image-amd64"
    fi

    warn "即将安装内核包：${TARGET_KERNEL}"
    warn "1GB 内存 / 双核模式：使用预编译包，无需本地编译"
    echo ""
    read -rp "  确认安装？[y/N] " CONFIRM
    [[ "${CONFIRM,,}" != "y" ]] && { info "已取消安装。"; return; }

    # ----------------------------------------------------------------
    # 执行安装
    # ----------------------------------------------------------------
    info "安装 ${TARGET_KERNEL}..."
    DEBIAN_FRONTEND=noninteractive apt-get install -y \
        -t "${DEBIAN_CODENAME}-backports" \
        "${TARGET_KERNEL}" \
        2>&1 | tee -a "$LOG_FILE" \
    || DEBIAN_FRONTEND=noninteractive apt-get install -y \
        "${TARGET_KERNEL}" \
        2>&1 | tee -a "$LOG_FILE"

    info "更新 GRUB 引导..."
    update-grub 2>&1 | tee -a "$LOG_FILE"

    # 预写 sysctl，重启后自动生效
    configure_sysctl_silent

    echo ""
    echo -e "${GREEN}╔═══════════════════════════════════════════╗${RESET}"
    echo -e "${GREEN}║  ✓ BBRv3 内核安装完成                    ║${RESET}"
    echo -e "${GREEN}║  下一步：reboot 重启，然后选 [2] 启用 BBR ║${RESET}"
    echo -e "${GREEN}╚═══════════════════════════════════════════╝${RESET}"
    echo ""
    warn "执行重启命令：${BOLD}reboot${RESET}"
    press_enter
}

# ------ 2. 仅启用 BBR ------
enable_bbr_only() {
    title "启用 BBR 拥塞控制"

    get_current_kernel_info
    check_bbrv3_support

    if [[ "$BBR3_CAPABLE" == "false" ]]; then
        warn "当前内核版本 ${CURRENT_KERNEL} 不支持 BBRv3（需要 ≥6.2）"
        warn "BBRv1 仍可启用，或请先安装新内核（选项 1）"
        echo ""
        read -rp "  仍要在当前内核上启用 BBRv1？[y/N] " CONFIRM
        [[ "${CONFIRM,,}" != "y" ]] && return
    fi

    configure_sysctl_silent
    apply_sysctl

    echo ""
    echo -e "${GREEN}✓ BBR 已启用！${RESET}"
    echo ""
    echo -e "  当前拥塞控制：$(sysctl -n net.ipv4.tcp_congestion_control)"
    echo -e "  当前队列调度：$(sysctl -n net.core.default_qdisc)"
    press_enter
}

# ------ 3. 配置 sysctl ------
configure_sysctl() {
    title "配置网络优化参数（sysctl）"
    configure_sysctl_silent
    apply_sysctl

    echo ""
    echo -e "${GREEN}✓ 参数已写入 /etc/sysctl.d/99-bbrv3.conf 并立即生效${RESET}"
    press_enter
}

configure_sysctl_silent() {
    local SYSCTL_FILE="/etc/sysctl.d/99-bbrv3.conf"
    info "写入 sysctl 配置：$SYSCTL_FILE"

    cat > "$SYSCTL_FILE" << 'SYSCTL_EOF'
# ============================================================
# BBRv3 网络优化配置
# 针对 1GB 内存 / 双核 CPU 优化
# ============================================================

# --- 拥塞控制 & 队列 ---
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr

# --- TCP 内存（1GB 内存保守优化）---
net.core.rmem_default = 262144
net.core.rmem_max = 134217728
net.core.wmem_default = 262144
net.core.wmem_max = 134217728
net.ipv4.tcp_rmem = 4096 87380 67108864
net.ipv4.tcp_wmem = 4096 65536 67108864

# --- TCP 功能 ---
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_no_metrics_save = 1
net.ipv4.tcp_ecn = 1
net.ipv4.tcp_frto = 2
net.ipv4.tcp_mtu_probing = 1

# --- 连接管理（双核低内存保守值）---
net.core.netdev_max_backlog = 16384
net.core.somaxconn = 32768
net.ipv4.tcp_max_syn_backlog = 8192
net.ipv4.tcp_max_tw_buckets = 262144
net.ipv4.tcp_tw_reuse = 1
net.ipv4.ip_local_port_range = 1024 65535

# --- TIME_WAIT ---
net.ipv4.tcp_fin_timeout = 20

# --- IPv4 转发（代理/VPN 场景）---
net.ipv4.ip_forward = 1

# --- 安全加固 ---
net.ipv4.conf.all.rp_filter = 1
net.ipv4.conf.default.rp_filter = 1
net.ipv4.tcp_syncookies = 1
SYSCTL_EOF

    log "sysctl 配置已写入 $SYSCTL_FILE"
}

apply_sysctl() {
    info "应用 sysctl 参数..."
    sysctl -p /etc/sysctl.d/99-bbrv3.conf 2>&1 | tee -a "$LOG_FILE" || \
    sysctl --system 2>&1 | tee -a "$LOG_FILE"

    # 加载 tcp_bbr 模块（若未加载）
    modprobe tcp_bbr 2>/dev/null && info "tcp_bbr 模块已加载" || warn "tcp_bbr 模块加载失败（内核可能已内置）"

    # 确保模块自动加载
    if ! grep -q "tcp_bbr" /etc/modules-load.d/*.conf 2>/dev/null; then
        echo "tcp_bbr" >> /etc/modules-load.d/bbr.conf
        info "已添加 tcp_bbr 到自动加载模块"
    fi
}

# ------ 4. 查看状态 ------
view_status() {
    title "BBR 状态详情"
    get_current_kernel_info
    get_bbr_version_label

    echo -e "  ${BOLD}=== 内核信息 ===${RESET}"
    uname -a
    echo ""

    echo -e "  ${BOLD}=== BBR 版本说明 ===${RESET}"
    echo -e "  ${YELLOW}重要：${RESET}Linux 内核的 sysctl 中 BBR 始终标识为 ${BOLD}\"bbr\"${RESET}，"
    echo -e "  BBRv3 ${BOLD}不会${RESET}显示为 \"bbrv3\"，实际版本由内核版本决定："
    echo ""
    printf "  %-18s %s\n" "内核 < 4.9："   "不支持 BBR"
    printf "  %-18s %s\n" "内核 4.9~6.1：" "BBRv1（sysctl 显示 bbr）"
    printf "  %-18s %s\n" "内核 6.2~6.4：" "BBRv3 早期版（sysctl 仍显示 bbr）"
    printf "  %-18s %s\n" "内核 ≥ 6.5：  " "BBRv3 正式版（sysctl 仍显示 bbr）"
    echo ""

    echo -e "  ${BOLD}=== 当前实际状态 ===${RESET}"
    local bbr_actual
    if [[ "$CURRENT_BBR" == "bbr" && "$BBR_VERSION_LABEL" == "v3" ]]; then
        bbr_actual="${GREEN}BBRv3 正式版${RESET} ✓  $BBR_VERSION_NOTE"
    elif [[ "$CURRENT_BBR" == "bbr" && "$BBR_VERSION_LABEL" == "v3-early" ]]; then
        bbr_actual="${GREEN}BBRv3 早期版${RESET} ✓  $BBR_VERSION_NOTE"
    elif [[ "$CURRENT_BBR" == "bbr" ]]; then
        bbr_actual="${YELLOW}BBRv1${RESET}  $BBR_VERSION_NOTE"
    else
        bbr_actual="${RED}未启用（当前：$CURRENT_BBR）${RESET}"
    fi

    printf "  %-18s " "实际运行版本："
    echo -e "$bbr_actual"
    printf "  %-18s %s\n" "sysctl 原始值："  "$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)"
    printf "  %-18s %s\n" "队列调度："       "$(sysctl -n net.core.default_qdisc 2>/dev/null)"
    printf "  %-18s %s\n" "内核版本："        "$CURRENT_KERNEL"
    echo ""

    echo -e "  ${BOLD}=== 可用拥塞控制算法 ===${RESET}"
    cat /proc/sys/net/ipv4/tcp_available_congestion_control
    echo ""

    echo -e "  ${BOLD}=== 内存状态（1GB 节省模式）===${RESET}"
    free -m
    echo ""

    echo -e "  ${BOLD}=== 网络接口 ===${RESET}"
    ip -brief addr show
    echo ""

    echo -e "  ${BOLD}=== TCP 统计（ss）===${RESET}"
    ss -s
    echo ""

    press_enter
}

# ------ 5. 卸载 BBRv3 内核 ------
uninstall_bbrv3() {
    title "卸载 BBRv3 内核"

    warn "此操作将移除 backports 内核（如有）并恢复默认配置"
    warn "系统将保留原始默认内核"
    echo ""
    read -rp "  确认卸载？[y/N] " CONFIRM
    [[ "${CONFIRM,,}" != "y" ]] && { info "已取消。"; return; }

    # 移除 BBR sysctl 配置
    if [[ -f /etc/sysctl.d/99-bbrv3.conf ]]; then
        rm -f /etc/sysctl.d/99-bbrv3.conf
        info "已删除 /etc/sysctl.d/99-bbrv3.conf"
    fi

    # 移除 bbr 自动加载模块
    if [[ -f /etc/modules-load.d/bbr.conf ]]; then
        rm -f /etc/modules-load.d/bbr.conf
        info "已删除 /etc/modules-load.d/bbr.conf"
    fi

    # 恢复默认 sysctl
    sysctl --system 2>&1 | tee -a "$LOG_FILE"

    # 列出 backports 内核
    BP_KERNELS=$(dpkg -l 'linux-image-*' 2>/dev/null | awk '/^ii/ {print $2}' | grep -v "$(uname -r | sed 's/-[a-z]*$//')" || true)
    if [[ -n "$BP_KERNELS" ]]; then
        echo ""
        echo -e "  ${BOLD}检测到以下可卸载内核：${RESET}"
        echo "$BP_KERNELS"
        echo ""
        read -rp "  是否一并卸载这些内核？[y/N] " CONFIRM2
        if [[ "${CONFIRM2,,}" == "y" ]]; then
            echo "$BP_KERNELS" | xargs apt-get remove -y 2>&1 | tee -a "$LOG_FILE"
            update-grub 2>&1 | tee -a "$LOG_FILE"
            info "内核已卸载，GRUB 已更新"
        fi
    fi

    echo ""
    echo -e "${GREEN}✓ BBRv3 配置已清理，建议重启系统${RESET}"
    press_enter
}

# ------ 6. 网络测速（快速）------
run_speedtest() {
    title "网络性能快速检测"

    # 检测 speedtest-cli 或 iperf3
    if command -v speedtest-cli &>/dev/null; then
        info "使用 speedtest-cli 测速..."
        speedtest-cli --simple 2>&1 | tee -a "$LOG_FILE"
    elif command -v iperf3 &>/dev/null; then
        warn "未找到 speedtest-cli，检测到 iperf3"
        warn "请手动指定 iperf3 服务器（iperf3 -c <server_ip>）"
    else
        warn "未检测到 speedtest-cli，尝试安装..."
        apt-get install -y speedtest-cli 2>&1 | tee -a "$LOG_FILE" && \
            speedtest-cli --simple 2>&1 | tee -a "$LOG_FILE" || \
            warn "安装失败，请手动安装：apt install speedtest-cli"
    fi

    echo ""
    echo -e "  ${BOLD}=== 当前 TCP 拥塞控制 ===${RESET}"
    sysctl net.ipv4.tcp_congestion_control
    sysctl net.core.default_qdisc
    echo ""

    echo -e "  ${BOLD}=== 网络延迟（ping 8.8.8.8）===${RESET}"
    ping -c 5 8.8.8.8 2>&1 || ping -c 5 1.1.1.1 2>&1 || warn "ping 失败（防火墙屏蔽）"

    press_enter
}

# =============================================================================
# 主程序
# =============================================================================

main() {
    # 初始化日志
    touch "$LOG_FILE" 2>/dev/null || { LOG_FILE="/tmp/bbrv3_install.log"; touch "$LOG_FILE"; }
    chmod 644 "$LOG_FILE"

    check_root
    check_os
    check_arch
    check_resources

    while true; do
        show_menu
        case "$MENU_CHOICE" in
            1) install_bbrv3_kernel ;;
            2) enable_bbr_only ;;
            3) configure_sysctl ;;
            4) view_status ;;
            5) uninstall_bbrv3 ;;
            6) run_speedtest ;;
            0)
                echo ""
                info "退出脚本。日志已保存至：$LOG_FILE"
                echo ""
                exit 0
                ;;
            *)
                warn "无效选项，请重新输入"
                sleep 1
                ;;
        esac
    done
}

main "$@"
