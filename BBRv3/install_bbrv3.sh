#!/usr/bin/env bash
# ==============================================================================
# Debian BBRv3 (XanMod 内核) 交互式一键安装与管理脚本
# 适用系统: Debian 10 / 11 / 12 / 13 (x86_64) 及 Ubuntu 衍生版
# ==============================================================================

set -uo pipefail

KEYRING_DIR="/etc/apt/keyrings"
KEYRING_FILE="${KEYRING_DIR}/xanmod-archive-keyring.gpg"
REPO_FILE="/etc/apt/sources.list.d/xanmod-release.list"
SYSCTL_FILE="/etc/sysctl.d/99-bbrv3.conf"
XANMOD_KEY_URLS=(
    "https://gitlab.com/afrd.gpg"
    "https://dl.xanmod.org/archive.key"
    "https://keyserver.ubuntu.com/pks/lookup?op=get&search=0x86F7D09EE734E623"
)
XANMOD_REPO_BASE="http://deb.xanmod.org"

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
BOLD='\033[1m'
NC='\033[0m'

info()    { echo -e "${BLUE}[INFO]${NC} $*"; }
success() { echo -e "${GREEN}[OK]${NC} $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC} $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*" >&2; }

pause() {
    echo ""
    read -r -p "按回车键返回主菜单..." _ || true
}

confirm() {
    local prompt_msg="$1"
    local default_ans="${2:-N}"
    local ans=""
    local hint="[y/N]"
    [[ "$default_ans" =~ ^[Yy]$ ]] && hint="[Y/n]"
    read -r -p "${prompt_msg} ${hint}: " ans || return 1
    ans="${ans:-$default_ans}"
    [[ "$ans" =~ ^[Yy]$ ]]
}

check_root() {
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        error "请使用 root 权限运行此脚本 (例如: sudo bash $0)"
        exit 1
    fi
}

check_system() {
    if [[ ! -f /etc/debian_version ]] || ! command -v apt-get >/dev/null 2>&1; then
        error "本脚本仅支持 Debian / Ubuntu (基于 apt-get 的系统)。"
        exit 1
    fi

    local arch
    arch="$(uname -m)"
    if [[ "$arch" != "x86_64" ]]; then
        error "检测到当前系统架构为 ${arch}。"
        error "XanMod 官方仓库目前仅提供 x86_64 (amd64) 架构的 BBRv3 内核，暂不支持 ${arch}。"
        exit 1
    fi

    if command -v systemd-detect-virt >/dev/null 2>&1; then
        local virt
        virt="$(systemd-detect-virt 2>/dev/null || true)"
        case "$virt" in
            openvz|lxc|lxc-libvirt|docker|podman|wsl)
                warn "检测到当前运行环境为容器虚拟化 (${virt})，通常无法更换宿主机内核！"
                if ! confirm "是否仍要继续进入脚本？" "N"; then
                    exit 1
                fi
                ;;
        esac
    fi
}

get_os_info() {
    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        source /etc/os-release
        echo "${PRETTY_NAME:-Debian}"
    else
        echo "Debian $(cat /etc/debian_version 2>/dev/null || echo 'Unknown')"
    fi
}

get_codename() {
    local codename=""
    if [[ -r /etc/os-release ]]; then
        # shellcheck disable=SC1091
        source /etc/os-release
        codename="${VERSION_CODENAME:-}"
    fi
    if [[ -z "$codename" ]] && command -v lsb_release >/dev/null 2>&1; then
        codename="$(lsb_release -sc 2>/dev/null || true)"
    fi
    echo "${codename:-bookworm}"
}

# 检测 x86-64 psABI 微架构等级 (对应 XanMod 官方 check_x86-64_psabi.sh 逻辑)
detect_cpu_level() {
    awk '
    BEGIN {
        while (!/flags/) if (getline < "/proc/cpuinfo" != 1) exit 1
        if (/lm/&&/cmov/&&/cx8/&&/fpu/&&/fxsr/&&/mmx/&&/syscall/&&/sse2/) level = 1
        if (level == 1 && /cx16/&&/lahf_lm/&&/popcnt/&&/sse4_1/&&/sse4_2/&&/ssse3/) level = 2
        if (level == 2 && /avx/&&/avx2/&&/bmi1/&&/bmi2/&&/f16c/&&/fma/&&(/abm/||/lzcnt/)&&/movbe/&&/xsave/) level = 3
        if (level == 3 && /avx512f/&&/avx512bw/&&/avx512cd/&&/avx512dq/&&/avx512vl/) level = 4
        if (level > 0) {
            printf "x64v%d\n", level
            exit 0
        }
        exit 1
    }' 2>/dev/null || echo "x64v1"
}

get_bbr_version() {
    local ver=""
    if command -v modinfo >/dev/null 2>&1; then
        ver="$(modinfo tcp_bbr 2>/dev/null | awk -F': *' '/^version:/ {print $2; exit}')"
    fi
    echo "$ver"
}

get_bbr_status_label() {
    local cc qdisc ver kernel
    cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo 'unknown')"
    qdisc="$(sysctl -n net.core.default_qdisc 2>/dev/null || echo 'unknown')"
    ver="$(get_bbr_version)"
    kernel="$(uname -r)"

    if [[ "$cc" == "bbr" ]]; then
        if [[ "$ver" == 3* ]] || [[ "$kernel" == *xanmod* ]]; then
            echo -e "${GREEN}已启用 BBRv3${NC} (版本: ${ver:-XanMod内置}, 队列: ${qdisc})"
        else
            echo -e "${YELLOW}已启用 BBR (非 v3)${NC} (版本: ${ver:-v1/默认}, 队列: ${qdisc})"
        fi
    else
        echo -e "${RED}未启用 BBR${NC} (当前: ${cc}, 队列: ${qdisc})"
    fi
}

check_boot_space() {
    local avail_mb
    avail_mb="$(df -m /boot 2>/dev/null | awk 'NR==2 {print $4}')"
    if [[ -n "$avail_mb" ]] && [[ "$avail_mb" =~ ^[0-9]+$ ]] && (( avail_mb < 200 )); then
        warn "/boot 分区剩余空间仅约 ${avail_mb} MB，安装新内核可能会导致空间不足！"
        warn "建议先使用主菜单的【清理旧内核】释放空间。"
        if ! confirm "是否仍要继续安装？" "N"; then
            return 1
        fi
    fi
    return 0
}

check_secure_boot() {
    if command -v mokutil >/dev/null 2>&1; then
        if mokutil --sb-state 2>/dev/null | grep -qi "SecureBoot enabled"; then
            warn "检测到系统开启了 Secure Boot！"
            warn "XanMod 内核未经过微软 UEFI 签名，开启 Secure Boot 可能导致重启后无法引导新内核。"
            warn "建议在 BIOS/UEFI 或云面板中关闭 Secure Boot 后再安装。"
            if ! confirm "我已知晓风险，继续执行？" "N"; then
                return 1
            fi
        fi
    fi
    return 0
}

cleanup_stale_xanmod_repos() {
    local f
    rm -f "$REPO_FILE"

    # 清理 /etc/apt/sources.list.d/ 下其他脚本或历史残留的 xanmod 源文件 (.list / .sources)
    shopt -s nullglob
    for f in /etc/apt/sources.list.d/*; do
        [[ -f "$f" ]] || continue
        if [[ "$(basename "$f")" == *xanmod* ]]; then
            warn "检测到残留的 XanMod 源文件，正在移除: ${f}"
            rm -f "$f"
        elif grep -q 'deb\.xanmod\.org' "$f" 2>/dev/null; then
            if [[ "$f" == *.list ]]; then
                warn "检测到 ${f} 中包含旧版 XanMod 源配置，已自动注释清理。"
                sed -i -E 's|^(\s*deb\s+.*deb\.xanmod\.org.*)|# [已由 BBRv3 脚本清理] \1|' "$f"
            else
                warn "检测到 ${f} 中包含 deb.xanmod.org 配置，请手动检查该文件。"
            fi
        fi
    done
    shopt -u nullglob

    # 清理 /etc/apt/sources.list 中可能手写或残留的 xanmod 源行
    if [[ -f /etc/apt/sources.list ]] && grep -qE '^\s*deb\s+.*deb\.xanmod\.org' /etc/apt/sources.list; then
        warn "检测到 /etc/apt/sources.list 中包含旧版 XanMod 源配置，已自动注释清理。"
        sed -i -E 's|^(\s*deb\s+.*deb\.xanmod\.org.*)|# [已由 BBRv3 脚本清理] \1|' /etc/apt/sources.list
    fi
}

install_prerequisites() {
    cleanup_stale_xanmod_repos

    info "正在安装基础依赖 (wget, curl, gnupg, ca-certificates, lsb-release)..."
    export DEBIAN_FRONTEND=noninteractive
    if ! apt-get update -y; then
        error "apt-get update 失败，请检查网络或系统软件源。"
        return 1
    fi
    if ! apt-get install -y wget curl gnupg ca-certificates lsb-release; then
        error "安装基础依赖失败。"
        return 1
    fi
    success "基础依赖安装完成。"
}

download_and_import_xanmod_key() {
    mkdir -p "$KEYRING_DIR"
    rm -f "$KEYRING_FILE"

    local tmp_key url fetched=0
    tmp_key="$(mktemp)"

    for url in "${XANMOD_KEY_URLS[@]}"; do
        info "尝试获取 GPG 密钥: ${url}"
        : > "$tmp_key"

        if curl -fsSL --connect-timeout 10 --max-time 25 --retry 2 "$url" -o "$tmp_key" 2>/dev/null \
            || wget -qT 15 -t 2 -O "$tmp_key" "$url" 2>/dev/null; then
            if grep -q "BEGIN PGP PUBLIC KEY BLOCK" "$tmp_key" 2>/dev/null; then
                if gpg --batch --yes --dearmor -o "$KEYRING_FILE" "$tmp_key" 2>/dev/null && [[ -s "$KEYRING_FILE" ]]; then
                    chmod 644 "$KEYRING_FILE"
                    fetched=1
                    success "已成功导入 XanMod GPG 密钥。"
                    break
                fi
            else
                warn "该地址返回的内容不是有效的 OpenPGP 公钥（可能被 Cloudflare 拦截），尝试下一个源..."
            fi
        else
            warn "从该地址下载失败，尝试下一个源..."
        fi
    done

    rm -f "$tmp_key"

    if (( fetched == 0 )); then
        error "所有官方 GPG 密钥源均下载或导入失败，请检查服务器网络、DNS 或 IPv4/IPv6 连通性。"
        return 1
    fi
    return 0
}

setup_xanmod_repo() {
    info "正在导入 XanMod 官方 GPG 密钥..."
    download_and_import_xanmod_key || return 1

    local codename repo_dist="" cand
    codename="$(get_codename)"

    # XanMod 官方仓库已移除旧版 releases 通道及旧发行版 (如 bullseye/jammy)，按优先级探测可用通道
    local candidates=("$codename" "bookworm" "trixie")
    for cand in "${candidates[@]}"; do
        [[ -z "$cand" ]] && continue
        if curl -fsSL --connect-timeout 8 --max-time 15 -o /dev/null "${XANMOD_REPO_BASE}/dists/${cand}/InRelease" 2>/dev/null \
            || wget -qT 10 -t 1 --spider "${XANMOD_REPO_BASE}/dists/${cand}/InRelease" 2>/dev/null; then
            repo_dist="$cand"
            break
        fi
    done

    if [[ -z "$repo_dist" ]]; then
        warn "无法在线探测 XanMod 可用通道，默认尝试使用 ${codename}..."
        repo_dist="$codename"
    elif [[ "$repo_dist" != "$codename" ]]; then
        warn "XanMod 官方仓库暂未提供 ${codename} 通道，已自动回退至兼容的 ${repo_dist} 通道。"
    fi

    info "正在配置 XanMod APT 软件源 (通道: ${repo_dist})..."
    echo "deb [signed-by=${KEYRING_FILE}] ${XANMOD_REPO_BASE} ${repo_dist} main" > "$REPO_FILE"

    if ! apt-get update -y; then
        if [[ "$repo_dist" != "bookworm" ]]; then
            warn "使用 ${repo_dist} 通道更新失败，尝试回退到 bookworm 通道..."
            echo "deb [signed-by=${KEYRING_FILE}] ${XANMOD_REPO_BASE} bookworm main" > "$REPO_FILE"
            if ! apt-get update -y; then
                error "XanMod 软件源更新失败，请检查网络或 DNS 设置。"
                return 1
            fi
        else
            error "XanMod 软件源更新失败，请检查网络或 DNS 设置。"
            return 1
        fi
    fi

    success "XanMod 官方软件源配置成功。"
}

configure_sysctl_bbr() {
    local qdisc="${1:-fq}"
    local enable_tuning="${2:-no}"

    info "正在写入 BBRv3 网络配置到 ${SYSCTL_FILE} (队列算法: ${qdisc})..."

    cat > "$SYSCTL_FILE" <<EOF
# 由 Debian BBRv3 管理脚本生成
net.core.default_qdisc = ${qdisc}
net.ipv4.tcp_congestion_control = bbr
EOF

    if [[ "$enable_tuning" == "yes" ]]; then
        cat >> "$SYSCTL_FILE" <<'EOF'

# 常用 TCP 性能调优参数
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_ecn = 1
net.core.rmem_max = 16777216
net.core.wmem_max = 16777216
net.ipv4.tcp_rmem = 4096 87380 16777216
net.ipv4.tcp_wmem = 4096 65536 16777216
EOF
    fi

    # 清理 /etc/sysctl.conf 中可能冲突的旧设置（注释掉，保留备份）
    if [[ -f /etc/sysctl.conf ]] && grep -qE '^\s*net\.(core\.default_qdisc|ipv4\.tcp_congestion_control)\s*=' /etc/sysctl.conf; then
        cp /etc/sysctl.conf "/etc/sysctl.conf.bak.$(date +%Y%m%d%H%M%S)"
        sed -i -E 's/^\s*(net\.(core\.default_qdisc|ipv4\.tcp_congestion_control)\s*=.*)/# [已迁移至 99-bbrv3.conf] \1/' /etc/sysctl.conf
        info "已自动注释 /etc/sysctl.conf 中的旧 BBR 配置并创建备份。"
    fi

    if sysctl --system >/dev/null 2>&1; then
        success "sysctl 配置已应用。"
    else
        warn "sysctl --system 返回非零状态（若当前旧内核暂不支持所选模块，重启进入新内核后将自动生效）。"
    fi
}

install_xanmod_kernel() {
    local branch="$1"   # main | lts | edge | rt
    local cpu_lvl="$2"  # x64v1 | x64v2 | x64v3 | x64v4
    local pkg_name=""

    # 兼容处理：main / edge / rt 分支通常从 x64v2 起步，x64v1 仅 LTS 提供
    if [[ "$cpu_lvl" == "x64v1" && "$branch" != "lts" ]]; then
        warn "检测到 CPU 指令集为 x64v1，XanMod ${branch} 分支通常不提供 x64v1 包。"
        warn "已自动为您切换为兼容的 LTS 分支 (linux-xanmod-lts-x64v1)。"
        branch="lts"
    fi

    if [[ "$branch" == "main" ]]; then
        pkg_name="linux-xanmod-${cpu_lvl}"
    else
        pkg_name="linux-xanmod-${branch}-${cpu_lvl}"
    fi

    check_boot_space || return 1
    check_secure_boot || return 1

    echo ""
    info "准备安装内核包: ${BOLD}${pkg_name}${NC}"
    if ! confirm "确认开始安装？" "Y"; then
        info "已取消安装。"
        return 0
    fi

    install_prerequisites || return 1
    setup_xanmod_repo || return 1

    if ! apt-cache show "$pkg_name" >/dev/null 2>&1; then
        error "在 XanMod 仓库中未找到软件包: ${pkg_name}"
        warn "可能原因：该分支不支持 ${cpu_lvl} 指令集，请尝试降低指令集版本或改用 LTS 分支。"
        return 1
    fi

    info "正在下载并安装 ${pkg_name}，请耐心等待..."
    export DEBIAN_FRONTEND=noninteractive
    if ! apt-get install -y "$pkg_name"; then
        error "安装 ${pkg_name} 失败。"
        return 1
    fi

    if command -v update-grub >/dev/null 2>&1; then
        info "正在更新 GRUB 引导配置..."
        update-grub || warn "update-grub 执行出现警告，请检查引导配置。"
    fi

    echo ""
    if confirm "是否立即写入 BBRv3 sysctl 配置 (默认队列 fq + bbr)？" "Y"; then
        local tune="no"
        if confirm "是否同时启用推荐的 TCP 缓冲与 FastOpen 优化参数？" "N"; then
            tune="yes"
        fi
        configure_sysctl_bbr "fq" "$tune"
    fi

    echo ""
    success "======================================================="
    success "XanMod BBRv3 内核 (${pkg_name}) 安装完成！"
    success "需要重启系统以加载新内核并启用 BBRv3。"
    success "重启后可再次运行本脚本选择【5】验证 BBRv3 状态。"
    success "======================================================="

    if confirm "是否立即重启系统？" "Y"; then
        info "系统将在 3 秒后重启..."
        sleep 3
        reboot
    else
        warn "请记得稍后手动执行 reboot 重启服务器。"
    fi
}

menu_custom_install() {
    local detected_lvl branch choice cpu_lvl
    detected_lvl="$(detect_cpu_level)"

    echo ""
    echo -e "${CYAN}--- 自定义选择 XanMod 内核版本 ---${NC}"
    echo -e "当前 CPU 自动检测最高支持等级: ${GREEN}${detected_lvl}${NC}"
    echo ""
    echo "请选择 XanMod 分支:"
    echo "  1) main  (主线稳定版 - 推荐，均衡性能与稳定性)"
    echo "  2) lts   (长期支持版 - 最稳妥，支持老旧 x64v1 CPU)"
    echo "  3) edge  (前沿测试版 - 最新内核特性)"
    echo "  4) rt    (实时内核版 - 低延迟场景)"
    echo "  0) 返回上级"
    read -r -p "请输入选项 [1-4, 默认 1]: " choice || return 0
    choice="${choice:-1}"

    case "$choice" in
        1) branch="main" ;;
        2) branch="lts" ;;
        3) branch="edge" ;;
        4) branch="rt" ;;
        0) return 0 ;;
        *) warn "无效选项。"; return 1 ;;
    esac

    echo ""
    echo "请选择 CPU 指令集优化等级 (不可高于当前 CPU 支持的 ${detected_lvl}):"
    echo "  1) x64v1 (老旧 64 位 CPU，仅 LTS 分支支持)"
    echo "  2) x64v2 (Intel Nehalem / AMD Bulldozer 及以上)"
    echo "  3) x64v3 (Intel Haswell / AMD Zen 及以上，主流 VPS 推荐)"
    echo "  4) x64v4 (支持 AVX-512 的新款 CPU)"
    echo "  5) 使用自动检测结果 (${detected_lvl})"
    read -r -p "请输入选项 [1-5, 默认 5]: " choice || return 0
    choice="${choice:-5}"

    case "$choice" in
        1) cpu_lvl="x64v1" ;;
        2) cpu_lvl="x64v2" ;;
        3) cpu_lvl="x64v3" ;;
        4) cpu_lvl="x64v4" ;;
        5) cpu_lvl="$detected_lvl" ;;
        *) warn "无效选项。"; return 1 ;;
    esac

    install_xanmod_kernel "$branch" "$cpu_lvl"
}

menu_configure_bbr() {
    local choice qdisc tune="no"
    echo ""
    echo -e "${CYAN}--- 配置 BBR 队列算法与网络优化 ---${NC}"
    echo "请选择默认队列调度算法 (default_qdisc):"
    echo "  1) fq      (Fair Queue - 官方推荐，配合 BBRv3 兼容性与吞吐最佳)"
    echo "  2) fq_pie  (FQ-PIE - 适合高延迟/易拥塞链路)"
    echo "  3) cake    (CAKE - 优秀的缓冲膨胀控制，适合家庭/弱网出口)"
    echo "  0) 返回上级"
    read -r -p "请输入选项 [1-3, 默认 1]: " choice || return 0
    choice="${choice:-1}"

    case "$choice" in
        1) qdisc="fq" ;;
        2) qdisc="fq_pie" ;;
        3) qdisc="cake" ;;
        0) return 0 ;;
        *) warn "无效选项。"; return 1 ;;
    esac

    if confirm "是否同时写入推荐的 TCP 缓冲与 FastOpen 优化参数？" "N"; then
        tune="yes"
    fi

    configure_sysctl_bbr "$qdisc" "$tune"
    echo ""
    info "当前生效配置："
    echo "  net.core.default_qdisc          = $(sysctl -n net.core.default_qdisc 2>/dev/null || echo 'N/A')"
    echo "  net.ipv4.tcp_congestion_control = $(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo 'N/A')"
}

show_diagnostics() {
    local kernel cc qdisc avail_cc bbr_ver
    kernel="$(uname -r)"
    cc="$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null || echo 'N/A')"
    qdisc="$(sysctl -n net.core.default_qdisc 2>/dev/null || echo 'N/A')"
    avail_cc="$(sysctl -n net.ipv4.tcp_available_congestion_control 2>/dev/null || echo 'N/A')"
    bbr_ver="$(get_bbr_version)"

    echo ""
    echo -e "${CYAN}================ BBRv3 与内核详细状态 ================${NC}"
    echo -e "操作系统       : $(get_os_info)"
    echo -e "当前运行内核   : ${BOLD}${kernel}${NC}"
    echo -e "CPU 架构/等级  : $(uname -m) / $(detect_cpu_level)"
    echo -e "拥塞控制算法   : ${cc}"
    echo -e "可用拥塞算法   : ${avail_cc}"
    echo -e "默认队列算法   : ${qdisc}"
    echo -e "tcp_bbr 版本   : ${bbr_ver:-未知 (可能编译进内核或未加载模块)}"
    echo -e "BBRv3 综合判定 : $(get_bbr_status_label)"
    echo ""

    if command -v modinfo >/dev/null 2>&1; then
        local mod_out
        mod_out="$(modinfo tcp_bbr 2>/dev/null | grep -E '^(filename|version|description|author):' || true)"
        if [[ -n "$mod_out" ]]; then
            echo -e "${CYAN}--- modinfo tcp_bbr ---${NC}"
            echo "$mod_out"
            echo ""
        fi
    fi

    echo -e "${CYAN}--- 已安装的 Linux 内核镜像 ---${NC}"
    dpkg-query -W -f='${Status}\t${Package}\t${Version}\n' 'linux-image-*' 2>/dev/null \
        | awk '$1 == "install" && $3 == "installed" {printf "  %-42s %s\n", $4, $5}' || true
    echo ""

    if [[ -f "$SYSCTL_FILE" ]]; then
        echo -e "${CYAN}--- ${SYSCTL_FILE} 内容 ---${NC}"
        cat "$SYSCTL_FILE"
    else
        echo -e "${YELLOW}尚未创建 ${SYSCTL_FILE}${NC}"
    fi
    echo -e "${CYAN}======================================================${NC}"
}

cleanup_old_kernels() {
    local current_kernel
    current_kernel="$(uname -r)"

    echo ""
    echo -e "${CYAN}--- 清理旧内核 (释放 /boot 空间) ---${NC}"
    info "当前正在运行的内核: ${BOLD}${current_kernel}${NC} (将被严格保留)"

    local old_pkgs=()
    while IFS= read -r pkg; do
        [[ -z "$pkg" ]] && continue
        # 跳过元包和当前正在运行的内核包
        if [[ "$pkg" == "linux-image-amd64" ]] || [[ "$pkg" == "linux-headers-amd64" ]]; then
            continue
        fi
        if [[ "$pkg" == *"$current_kernel"* ]]; then
            continue
        fi
        old_pkgs+=("$pkg")
    done < <(dpkg-query -W -f='${Status}\t${Package}\n' 'linux-image-[0-9]*' 'linux-headers-[0-9]*' 2>/dev/null \
        | awk '$1 == "install" && $3 == "installed" {print $4}')

    if (( ${#old_pkgs[@]} == 0 )); then
        success "没有可清理的旧内核包。"
        return 0
    fi

    echo ""
    warn "以下旧内核/头文件包将被卸载:"
    printf '  - %s\n' "${old_pkgs[@]}"
    echo ""

    if ! confirm "确认卸载上述旧内核包？" "N"; then
        info "已取消清理。"
        return 0
    fi

    export DEBIAN_FRONTEND=noninteractive
    if apt-get purge -y "${old_pkgs[@]}" && apt-get autoremove -y; then
        if command -v update-grub >/dev/null 2>&1; then
            update-grub || true
        fi
        success "旧内核清理完成。"
        df -h /boot 2>/dev/null || true
    else
        error "清理旧内核过程中出现错误。"
        return 1
    fi
}

uninstall_xanmod() {
    echo ""
    echo -e "${CYAN}--- 卸载 XanMod 内核并恢复 Debian 官方内核 ---${NC}"
    warn "此操作将："
    echo "  1. 确保已安装 Debian 官方默认内核 (linux-image-amd64)"
    echo "  2. 卸载所有已安装的 XanMod 内核及头文件"
    echo "  3. 移除 XanMod APT 软件源与 GPG 密钥"
    echo "  4. 更新 GRUB 引导"
    echo ""

    if ! confirm "确认执行卸载并恢复官方内核？" "N"; then
        info "已取消操作。"
        return 0
    fi

    export DEBIAN_FRONTEND=noninteractive
    info "正在确保 Debian 官方默认内核 (linux-image-amd64) 已安装..."
    apt-get update -y || true
    if ! apt-get install -y linux-image-amd64; then
        error "无法安装 Debian 官方默认内核 (linux-image-amd64)，为防止系统无法启动，已中止卸载！"
        return 1
    fi

    local xanmod_pkgs=()
    while IFS= read -r pkg; do
        [[ -n "$pkg" ]] && xanmod_pkgs+=("$pkg")
    done < <(dpkg-query -W -f='${Status}\t${Package}\n' '*xanmod*' 2>/dev/null \
        | awk '$1 == "install" && $3 == "installed" {print $4}')

    if (( ${#xanmod_pkgs[@]} > 0 )); then
        info "正在卸载 XanMod 软件包..."
        printf '  - %s\n' "${xanmod_pkgs[@]}"
        apt-get purge -y "${xanmod_pkgs[@]}" || warn "部分 XanMod 软件包卸载时返回警告。"
        apt-get autoremove -y || true
    else
        info "未检测到已安装的 XanMod 内核包。"
    fi

    rm -f "$REPO_FILE" "$KEYRING_FILE"
    info "已移除 XanMod 软件源与 GPG 密钥。"

    if [[ -f "$SYSCTL_FILE" ]] && confirm "是否同时删除 ${SYSCTL_FILE}？" "N"; then
        rm -f "$SYSCTL_FILE"
        sysctl --system >/dev/null 2>&1 || true
        info "已删除 ${SYSCTL_FILE}。"
    fi

    if command -v update-grub >/dev/null 2>&1; then
        info "正在更新 GRUB 引导..."
        update-grub || true
    fi

    apt-get update -y >/dev/null 2>&1 || true
    success "XanMod 内核卸载完成，重启后将进入 Debian 官方内核。"

    if confirm "是否立即重启系统？" "Y"; then
        sleep 3
        reboot
    fi
}

show_menu() {
    clear 2>/dev/null || true
    local cpu_lvl
    cpu_lvl="$(detect_cpu_level)"

    echo -e "${CYAN}============================================================${NC}"
    echo -e "${BOLD}         Debian BBRv3 (XanMod 内核) 交互式管理脚本${NC}"
    echo -e "${CYAN}============================================================${NC}"
    echo -e " 系统版本 : $(get_os_info)"
    echo -e " 当前内核 : ${BOLD}$(uname -r)${NC}"
    echo -e " CPU 等级 : ${GREEN}${cpu_lvl}${NC} ($(uname -m))"
    echo -e " BBR 状态 : $(get_bbr_status_label)"
    echo -e "${CYAN}------------------------------------------------------------${NC}"
    echo -e "  ${GREEN}1.${NC} 一键安装 BBRv3 内核 (XanMod Main 主线版 - 推荐)"
    echo -e "  ${GREEN}2.${NC} 一键安装 BBRv3 内核 (XanMod LTS 长期支持版)"
    echo -e "  ${GREEN}3.${NC} 自定义选择 XanMod 分支与 CPU 指令集版本安装"
    echo -e "  ${GREEN}4.${NC} 配置 BBR 队列算法 (fq / fq_pie / cake) 与网络优化"
    echo -e "  ${GREEN}5.${NC} 查看 BBRv3 运行状态与系统内核详情"
    echo -e "  ${YELLOW}6.${NC} 清理旧内核 (释放 /boot 空间)"
    echo -e "  ${RED}7.${NC} 卸载 XanMod 内核并恢复 Debian 官方内核"
    echo -e "  ${BLUE}0.${NC} 退出脚本"
    echo -e "${CYAN}============================================================${NC}"
}

main() {
    check_root
    check_system

    local choice cpu_lvl
    while true; do
        show_menu
        read -r -p "请输入选项 [0-7]: " choice || exit 0
        cpu_lvl="$(detect_cpu_level)"

        case "$choice" in
            1)
                install_xanmod_kernel "main" "$cpu_lvl"
                pause
                ;;
            2)
                install_xanmod_kernel "lts" "$cpu_lvl"
                pause
                ;;
            3)
                menu_custom_install
                pause
                ;;
            4)
                menu_configure_bbr
                pause
                ;;
            5)
                show_diagnostics
                pause
                ;;
            6)
                cleanup_old_kernels
                pause
                ;;
            7)
                uninstall_xanmod
                pause
                ;;
            0)
                info "已退出脚本。"
                exit 0
                ;;
            *)
                warn "无效选项，请输入 0-7 之间的数字。"
                sleep 1
                ;;
        esac
    done
}

main "$@"
