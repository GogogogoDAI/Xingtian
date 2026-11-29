#!/usr/bin/env bash
# ==============================================================================
# Debian 13 (Trixie) SNIProxy 交互式一键安装与管理脚本
# 适用系统: Debian 13 (Trixie) 及 Debian 10 / 11 / 12 / Ubuntu 衍生版
# ==============================================================================

set -uo pipefail

CONFIG_FILE="/etc/sniproxy.conf"
DEFAULT_FILE="/etc/default/sniproxy"
LOG_DIR="/var/log/sniproxy"
BACKUP_DIR="/etc/sniproxy.bak"

# 颜色定义
RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
CYAN='\033[0;36m'
NC='\033[0m'

info()    { echo -e "${BLUE}[INFO]${NC} $*"; }
success() { echo -e "${GREEN}[OK]${NC} $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC} $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*" >&2; }

check_root() {
    if [[ "${EUID:-$(id -u)}" -ne 0 ]]; then
        error "请使用 root 权限运行此脚本 (例如: sudo bash $0)"
        exit 1
    fi
}

check_debian() {
    if [[ ! -f /etc/debian_version ]] || ! command -v apt-get >/dev/null 2>&1; then
        error "本脚本仅支持 Debian / Ubuntu (基于 apt-get 与 systemd 的系统)。"
        exit 1
    fi

    if [[ -f /etc/os-release ]]; then
        local os_id="" ver_id="" codename=""
        os_id="$(. /etc/os-release && echo "${ID:-}")"
        ver_id="$(. /etc/os-release && echo "${VERSION_ID:-}")"
        codename="$(. /etc/os-release && echo "${VERSION_CODENAME:-}")"
        if [[ "$os_id" == "debian" && "$ver_id" == "13" ]] || [[ "$codename" == "trixie" ]]; then
            info "检测到目标系统: Debian 13 (${codename:-trixie})"
        else
            info "检测到当前系统: ${os_id:-unknown} ${ver_id:-} (${codename:-unknown})，将以兼容模式运行。"
        fi
    fi

    if ! command -v systemctl >/dev/null 2>&1 || [[ ! -d /run/systemd/system ]]; then
        warn "未检测到运行中的 systemd，服务启停与状态检查可能受限。"
    fi
}

is_valid_port() {
    local port="$1"
    [[ "$port" =~ ^[0-9]+$ ]] && (( port >= 1 && port <= 65535 ))
}

is_valid_ident() {
    local name="$1"
    [[ "$name" =~ ^[a-zA-Z0-9_-]+$ ]]
}

is_valid_ip() {
    local ip="$1"
    if [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        local IFS='.'
        local -a octets=($ip)
        for o in "${octets[@]}"; do
            (( 10#$o >= 0 && 10#$o <= 255 )) || return 1
        done
        return 0
    fi
    [[ "$ip" =~ : ]] && return 0
    return 1
}

prompt_default() {
    local prompt_msg="$1"
    local default_val="$2"
    local input_val=""
    if ! read -r -p "${prompt_msg} [默认: ${default_val}]: " input_val; then
        echo "" >&2
        exit 1
    fi
    echo "${input_val:-$default_val}"
}

prompt_port() {
    local prompt_msg="$1"
    local default_val="$2"
    local port=""
    while true; do
        port="$(prompt_default "$prompt_msg" "$default_val")"
        if is_valid_port "$port"; then
            echo "$port"
            return 0
        fi
        warn "端口无效，请输入 1-65535 之间的整数。" >&2
    done
}

prompt_port_required() {
    local prompt_msg="$1"
    local port=""
    while true; do
        if ! read -r -p "${prompt_msg}: " port; then
            echo "" >&2
            exit 1
        fi
        if is_valid_port "$port"; then
            echo "$port"
            return 0
        fi
        warn "端口无效，请手动输入 1-65535 之间的整数。" >&2
    done
}

prompt_bind_prefix() {
    local bind_choice custom_ip
    echo "请选择监听地址绑定方式:" >&2
    echo "  1) 0.0.0.0 (监听所有 IPv4 地址，推荐)" >&2
    echo "  2) [::]    (监听 IPv6 / 双栈地址)" >&2
    echo "  3) 不指定 IP (仅写端口号，由系统默认绑定)" >&2
    echo "  4) 自定义 IP (如 127.10.0.0)" >&2
    read -r -p "请输入选项 [1-4, 默认 1]: " bind_choice
    case "${bind_choice:-1}" in
        1) echo "0.0.0.0:" ;;
        2) echo "[::]:" ;;
        3) echo "" ;;
        4)
            while true; do
                custom_ip="$(prompt_default "请输入绑定 IP 地址" "127.0.0.1")"
                if is_valid_ip "$custom_ip"; then
                    if [[ "$custom_ip" =~ : ]] && [[ "$custom_ip" != \[*\] ]]; then
                        echo "[${custom_ip}]:"
                    else
                        echo "${custom_ip}:"
                    fi
                    return 0
                fi
                warn "无效的 IP 地址。" >&2
            done
            ;;
        *) echo "0.0.0.0:" ;;
    esac
}

backup_config() {
    if [[ -f "$CONFIG_FILE" ]]; then
        mkdir -p "$BACKUP_DIR"
        local backup_path="${BACKUP_DIR}/sniproxy.conf.$(date +%Y%m%d%H%M%S)"
        cp -a "$CONFIG_FILE" "$backup_path"
        info "已备份原配置至: ${backup_path}"
    fi
}

detect_run_user() {
    if [[ -f "$CONFIG_FILE" ]]; then
        local existing_user
        existing_user="$(awk '/^[[:space:]]*user[[:space:]]+/{print $2; exit}' "$CONFIG_FILE" 2>/dev/null || true)"
        if [[ -n "$existing_user" ]] && id -u "$existing_user" >/dev/null 2>&1; then
            echo "$existing_user"
            return 0
        fi
    fi
    if id -u sniproxy >/dev/null 2>&1; then
        echo "sniproxy"
    elif id -u _sniproxy >/dev/null 2>&1; then
        echo "_sniproxy"
    else
        echo "daemon"
    fi
}

detect_pidfile() {
    if command -v systemctl >/dev/null 2>&1; then
        local unit_pid
        unit_pid="$(systemctl show -p PIDFile --value sniproxy 2>/dev/null || true)"
        if [[ -n "$unit_pid" ]]; then
            echo "$unit_pid"
            return 0
        fi
    fi
    if [[ -f "$CONFIG_FILE" ]]; then
        local existing_pid
        existing_pid="$(awk '/^[[:space:]]*pidfile[[:space:]]+/{print $2; exit}' "$CONFIG_FILE" 2>/dev/null || true)"
        if [[ -n "$existing_pid" ]]; then
            echo "$existing_pid"
            return 0
        fi
    fi
    echo "/run/sniproxy.pid"
}

enable_sniproxy_default() {
    if [[ -f "$DEFAULT_FILE" ]]; then
        if grep -qE '^[#[:space:]]*ENABLED=' "$DEFAULT_FILE"; then
            sed -i 's/^[#[:space:]]*ENABLED=.*/ENABLED=1/' "$DEFAULT_FILE"
            success "已启用 ${DEFAULT_FILE} (ENABLED=1)。"
        fi
    fi
}

has_sniproxy_dns_support() {
    local bin_path
    bin_path="$(command -v sniproxy 2>/dev/null || echo "/usr/sbin/sniproxy")"
    [[ -x "$bin_path" ]] && ldd "$bin_path" 2>/dev/null | grep -q "libudns"
}

ensure_systemd_service() {
    if systemctl list-unit-files 2>/dev/null | grep -q '^sniproxy\.service'; then
        return 0
    fi

    info "未检测到系统自带 sniproxy.service，正在创建 systemd 服务单元..."
    cat > /etc/systemd/system/sniproxy.service <<'EOF'
[Unit]
Description=HTTPS SNI Proxy
After=network-online.target
Wants=network-online.target

[Service]
Type=simple
ExecStart=/usr/sbin/sniproxy -f -c /etc/sniproxy.conf
Restart=on-failure
RestartSec=3

[Install]
WantedBy=multi-user.target
EOF
    systemctl daemon-reload >/dev/null 2>&1 || true
    success "已创建 /etc/systemd/system/sniproxy.service。"
}

build_sniproxy_with_dns() {
    info "准备从 GitHub (dlundquist/sniproxy) 拉取源码并编译启用 DNS (libudns) 支持的版本..."
    export DEBIAN_FRONTEND=noninteractive

    local pcre_pkg="libpcre2-dev"
    if ! apt-cache show libpcre2-dev >/dev/null 2>&1; then
        pcre_pkg="libpcre3-dev"
    fi

    local build_pkgs=(
        git build-essential autoconf automake libtool gettext
        pkg-config libev-dev "$pcre_pkg" libudns-dev ca-certificates
    )
    if ! apt-get install -y "${build_pkgs[@]}"; then
        error "安装编译依赖失败。"
        return 1
    fi

    local build_dir
    build_dir="$(mktemp -d)"
    info "正在克隆源码到临时目录 ${build_dir}..."
    if ! git clone --depth 1 https://github.com/dlundquist/sniproxy.git "${build_dir}/sniproxy"; then
        rm -rf "$build_dir"
        error "克隆 sniproxy 仓库失败，请检查网络连接。"
        return 1
    fi

    info "正在编译 sniproxy (--enable-dns)..."
    (
        cd "${build_dir}/sniproxy" || exit 1
        ./autogen.sh && \
        ./configure --prefix=/usr --sbindir=/usr/sbin --enable-dns && \
        make -j"$(nproc 2>/dev/null || echo 1)"
    )
    if [[ $? -ne 0 ]]; then
        rm -rf "$build_dir"
        error "源码编译 sniproxy 失败。"
        return 1
    fi

    systemctl stop sniproxy 2>/dev/null || true
    if ! (cd "${build_dir}/sniproxy" && make install); then
        rm -rf "$build_dir"
        error "安装编译后的 sniproxy 二进制文件失败。"
        return 1
    fi
    rm -rf "$build_dir"

    if ! has_sniproxy_dns_support; then
        error "编译完成但仍未检测到 libudns 链接，请检查系统环境。"
        return 1
    fi

    if dpkg -s sniproxy >/dev/null 2>&1; then
        apt-mark hold sniproxy >/dev/null 2>&1 || true
        info "已锁定 sniproxy 软件包 (apt-mark hold)，防止系统更新覆盖回无 DNS 版本。"
    fi

    ensure_systemd_service
    success "已成功编译并安装支持 DNS (libudns) 的 sniproxy。"
}

install_sniproxy() {
    info "正在更新 APT 软件源索引..."
    export DEBIAN_FRONTEND=noninteractive
    if ! apt-get update -y; then
        error "apt-get update 失败，请检查网络或 /etc/apt/sources.list 配置。"
        return 1
    fi

    if apt-cache show sniproxy >/dev/null 2>&1; then
        if dpkg -s sniproxy >/dev/null 2>&1 && has_sniproxy_dns_support; then
            success "检测到已安装支持 DNS (libudns) 的 sniproxy，跳过重复安装。"
            enable_sniproxy_default
            return 0
        fi

        apt-mark unhold sniproxy >/dev/null 2>&1 || true
        info "检测到官方源中存在 sniproxy，正在安装基础包..."
        if ! apt-get install -y sniproxy ca-certificates; then
            error "通过 apt-get 安装 sniproxy 失败。"
            return 1
        fi

        enable_sniproxy_default

        if has_sniproxy_dns_support; then
            success "sniproxy 安装完成，已具备 DNS (libudns) 解析支持。"
            return 0
        else
            warn "检测到官方源安装的 sniproxy 缺少 libudns 支持（Debian 13 已知问题），无法解析 .* *:80 / *:443 等通配规则。"
            info "正在自动切换为源码编译以补齐 DNS 解析支持（保留系统 systemd 配置）..."
            build_sniproxy_with_dns
            return $?
        fi
    else
        warn "当前 APT 软件源未索引到 sniproxy 软件包。"
        local build_choice
        build_choice="$(prompt_default "是否从上游源码编译并安装支持 DNS 的 sniproxy? (y/n)" "y")"
        if [[ "$build_choice" =~ ^[Yy]$ ]]; then
            build_sniproxy_with_dns
            return $?
        fi
        return 1
    fi
}

setup_log_dir() {
    local run_user="$1"
    mkdir -p "$LOG_DIR"
    if id -u "$run_user" >/dev/null 2>&1; then
        chown -R "${run_user}:${run_user}" "$LOG_DIR" 2>/dev/null || chown -R "$run_user" "$LOG_DIR"
    fi
}

domain_to_regex() {
    local raw="$1"
    raw="${raw// /}"
    if [[ "$raw" == \*.* ]]; then
        raw="${raw#\*.}"
    fi
    if [[ "$raw" =~ [\^\$\*\+\?\[\]\(\)\|\\\\] ]]; then
        echo "$raw"
        return 0
    fi
    local escaped="${raw//./\\.}"
    echo "(^|\\.)${escaped}\$"
}

configure_resolver_values() {
    local dns1 dns2 mode_choice mode_val

    echo ""
    echo -e "${CYAN}--- 配置 DNS 解析器 (resolver) ---${NC}"
    while true; do
        dns1="$(prompt_default "请输入主 DNS 服务器 IP" "8.8.8.8")"
        if is_valid_ip "$dns1"; then
            break
        fi
        warn "无效的 IP 地址。"
    done

    while true; do
        dns2="$(prompt_default "请输入备用 DNS 服务器 IP (留空或输入 none 跳过)" "1.1.1.1")"
        if [[ "$dns2" == "none" ]] || [[ -z "$dns2" ]]; then
            dns2=""
            break
        fi
        if is_valid_ip "$dns2"; then
            break
        fi
        warn "无效的 IP 地址。"
    done

    echo "请选择 IP 解析模式 (mode):"
    echo "  1) ipv4_only  - 仅解析 IPv4 (推荐，避免无 IPv6 出口时连接失败)"
    echo "  2) ipv4_first - IPv4 优先，失败再尝试 IPv6"
    echo "  3) ipv6_first - IPv6 优先，失败再尝试 IPv4"
    echo "  4) ipv6_only  - 仅解析 IPv6"
    read -r -p "请输入选项 [1-4, 默认 1]: " mode_choice
    case "${mode_choice:-1}" in
        1) mode_val="ipv4_only" ;;
        2) mode_val="ipv4_first" ;;
        3) mode_val="ipv6_first" ;;
        4) mode_val="ipv6_only" ;;
        *) warn "无效选项，默认使用 ipv4_only。"; mode_val="ipv4_only" ;;
    esac

    RESOLVER_DNS1="$dns1"
    RESOLVER_DNS2="$dns2"
    RESOLVER_MODE="$mode_val"
}

write_initial_config() {
    local run_user pidfile
    run_user="$(detect_run_user)"
    pidfile="$(detect_pidfile)"

    backup_config

    configure_resolver_values

    echo ""
    echo -e "${CYAN}--- 选择监听与代理模式 ---${NC}"
    echo "  1) 通用 SNI 透明代理 (手动设置 HTTP + HTTPS 监听端口，分别转发 *:80 与 *:443)"
    echo "  2) 白名单 SNI 透明代理 (手动设置 HTTP + HTTPS 监听端口，仅放行指定域名到 *:80 / *:443)"
    echo "  3) 自定义单端口 / 指定后端分流 (适合反向代理或自定义端口)"
    local preset_choice
    read -r -p "请输入选项 [1-3, 默认 1]: " preset_choice
    preset_choice="${preset_choice:-1}"

    echo ""
    local bind_prefix=""
    bind_prefix="$(prompt_bind_prefix)"

    local access_log_choice enable_access_log="n"
    access_log_choice="$(prompt_default "是否记录请求访问日志到 ${LOG_DIR}/access.log? (y/n)" "n")"
    if [[ "$access_log_choice" =~ ^[Yy]$ ]]; then
        enable_access_log="y"
        setup_log_dir "$run_user"
    fi

    local listen_blocks=""
    local table_blocks=""
    local -a ports_to_open=()

    if [[ "$preset_choice" == "3" ]]; then
        local custom_port proto_choice proto_val default_target table_name target_addr domain_input regex_val
        custom_port="$(prompt_port_required "请手动输入监听端口")"
        ports_to_open+=("$custom_port")

        echo "请选择协议类型:"
        echo "  1) tls  (HTTPS / TLS SNI，对应 table 默认目标 *:443)"
        echo "  2) http (明文 HTTP Host，对应 table 默认目标 *:80)"
        read -r -p "请输入选项 [1/2, 默认 1]: " proto_choice
        if [[ "${proto_choice:-1}" == "2" ]]; then
            proto_val="http"
            default_target="*:80"
            table_name="http_hosts"
        else
            proto_val="tls"
            default_target="*:443"
            table_name="https_hosts"
        fi

        local rules=""
        info "添加域名路由规则 (输入空行结束；至少添加一条规则):"
        while true; do
            read -r -p "  输入域名或正则 (如 example.com 或 .*，回车结束): " domain_input || break
            if [[ -z "$domain_input" ]]; then
                if [[ -n "$rules" ]]; then
                    break
                fi
                warn "请至少添加一条规则，或输入 .* 匹配所有域名。"
                continue
            fi
            regex_val="$(domain_to_regex "$domain_input")"
            target_addr="$(prompt_default "  目标后端地址 (host:port 或 ${default_target})" "${default_target}")"
            rules+="    ${regex_val} ${target_addr}"$'\n'
        done

        listen_blocks+="listen ${bind_prefix}${custom_port} {"$'\n'
        listen_blocks+="    proto ${proto_val}"$'\n'
        listen_blocks+="    table ${table_name}"$'\n'
        if [[ "$enable_access_log" == "y" ]]; then
            listen_blocks+="    access_log {"$'\n'
            listen_blocks+="        filename ${LOG_DIR}/access.log"$'\n'
            listen_blocks+="    }"$'\n'
        fi
        listen_blocks+="}"$'\n'

        table_blocks+="table ${table_name} {"$'\n'
        table_blocks+="${rules}"
        table_blocks+="}"$'\n'
    else
        local http_port https_port
        http_port="$(prompt_port_required "请手动输入 HTTP 监听端口 (对应 table 目标 *:80)")"
        ports_to_open+=("$http_port")

        https_port="$(prompt_port_required "请手动输入 HTTPS (TLS) 监听端口 (对应 table 目标 *:443)")"
        while [[ "$https_port" == "$http_port" ]]; do
            warn "HTTPS 监听端口不能与 HTTP 监听端口 (${http_port}) 相同。"
            https_port="$(prompt_port_required "请重新手动输入 HTTPS (TLS) 监听端口")"
        done
        ports_to_open+=("$https_port")

        local http_rules="" https_rules=""
        if [[ "$preset_choice" == "2" ]]; then
            info "请输入白名单域名 (每行一个，如 netflix.com 或 *.openai.com，直接回车结束):"
            local wl_input wl_regex
            while true; do
                read -r -p "  白名单域名 (回车完成): " wl_input || break
                if [[ -z "$wl_input" ]]; then
                    if [[ -n "$http_rules" ]]; then
                        break
                    fi
                    warn "白名单不能为空，请至少输入一个域名。"
                    continue
                fi
                wl_regex="$(domain_to_regex "$wl_input")"
                http_rules+="    ${wl_regex} *:80"$'\n'
                https_rules+="    ${wl_regex} *:443"$'\n'
            done
        else
            http_rules="    .* *:80"$'\n'
            https_rules="    .* *:443"$'\n'
        fi

        listen_blocks+="listen ${bind_prefix}${http_port} {"$'\n'
        listen_blocks+="    proto http"$'\n'
        listen_blocks+="    table http_hosts"$'\n'
        if [[ "$enable_access_log" == "y" ]]; then
            listen_blocks+="    access_log {"$'\n'
            listen_blocks+="        filename ${LOG_DIR}/access.log"$'\n'
            listen_blocks+="    }"$'\n'
        fi
        listen_blocks+="}"$'\n\n'

        listen_blocks+="listen ${bind_prefix}${https_port} {"$'\n'
        listen_blocks+="    proto tls"$'\n'
        listen_blocks+="    table https_hosts"$'\n'
        if [[ "$enable_access_log" == "y" ]]; then
            listen_blocks+="    access_log {"$'\n'
            listen_blocks+="        filename ${LOG_DIR}/access.log"$'\n'
            listen_blocks+="    }"$'\n'
        fi
        listen_blocks+="}"$'\n'

        table_blocks+="table http_hosts {"$'\n'
        table_blocks+="${http_rules}"
        table_blocks+="}"$'\n\n'

        table_blocks+="table https_hosts {"$'\n'
        table_blocks+="${https_rules}"
        table_blocks+="}"$'\n'
    fi

    {
        echo "# Generated by install_sniproxy.sh"
        echo "user ${run_user}"
        echo "pidfile ${pidfile}"
        echo ""
        echo "error_log {"
        echo "    syslog daemon"
        echo "    priority notice"
        echo "}"
        echo ""
        echo "resolver {"
        echo "    nameserver ${RESOLVER_DNS1}"
        if [[ -n "$RESOLVER_DNS2" ]]; then
            echo "    nameserver ${RESOLVER_DNS2}"
        fi
        echo "    mode ${RESOLVER_MODE}"
        echo "}"
        echo ""
        printf "%s\n" "$listen_blocks"
        printf "%s" "$table_blocks"
    } > "$CONFIG_FILE"

    chmod 644 "$CONFIG_FILE"
    success "已生成配置文件: ${CONFIG_FILE}"

    local p
    for p in "${ports_to_open[@]}"; do
        offer_ufw_allow "$p"
    done
}

offer_ufw_allow() {
    local port="$1"
    if command -v ufw >/dev/null 2>&1 && ufw status 2>/dev/null | grep -q "Status: active"; then
        if ufw status | grep -qE "(^|[[:space:]])${port}/tcp([[:space:]]|$)"; then
            info "UFW 已放行端口 ${port}/tcp。"
            return 0
        fi
        local allow_ufw
        allow_ufw="$(prompt_default "检测到 UFW 防火墙已开启，是否放行 TCP 端口 ${port}? (y/n)" "y")"
        if [[ "$allow_ufw" =~ ^[Yy]$ ]]; then
            ufw allow "${port}/tcp" && success "已放行端口 ${port}/tcp。"
        fi
    fi
}

restart_and_verify() {
    if [[ ! -f "$CONFIG_FILE" ]]; then
        warn "配置文件 ${CONFIG_FILE} 不存在，无法启动。"
        return 1
    fi

    info "正在启用并重启 sniproxy 服务..."
    systemctl daemon-reload >/dev/null 2>&1 || true
    if ! systemctl enable sniproxy >/dev/null 2>&1; then
        warn "设置开机自启 (systemctl enable sniproxy) 失败，请手动检查。"
    fi

    if systemctl restart sniproxy; then
        sleep 1
        if systemctl is-active --quiet sniproxy; then
            success "sniproxy 服务启动成功并正在运行！"
            if command -v ss >/dev/null 2>&1; then
                echo -e "${CYAN}当前 SNIProxy 监听端口:${NC}"
                ss -tulnp | grep -i sniproxy || true
            fi
            return 0
        fi
    fi

    error "sniproxy 启动失败，请查看最近日志:"
    journalctl -u sniproxy -n 25 --no-pager 2>/dev/null || true
    return 1
}

list_tables() {
    [[ -f "$CONFIG_FILE" ]] || return 0
    awk '/^[[:space:]]*table[[:space:]]+[a-zA-Z0-9_-]+[[:space:]]*\{/ {
        sub(/^[[:space:]]*table[[:space:]]+/, "", $0)
        sub(/[[:space:]]*\{.*/, "", $0)
        print $0
    }' "$CONFIG_FILE"
}

table_exists() {
    local tbl="$1"
    list_tables | grep -Fxq "$tbl"
}

detect_table_default_target() {
    local tbl="$1"
    local proto=""
    if [[ -f "$CONFIG_FILE" ]]; then
        proto="$(awk -v t="$tbl" '
            BEGIN { in_l = 0; depth = 0; p = ""; match_t = 0 }
            {
                if (in_l == 0 && $0 ~ /^[[:space:]]*listen[[:space:]]+[^[:space:]]+[[:space:]]*\{/) {
                    in_l = 1; depth = 1; p = ""; match_t = 0
                    next
                }
                if (in_l == 1) {
                    if (depth == 1 && $0 ~ /^[[:space:]]*proto[[:space:]]+/) { p = $2 }
                    if (depth == 1 && $0 ~ /^[[:space:]]*table[[:space:]]+/ && $2 == t) { match_t = 1 }
                    n_open = gsub(/\{/, "{", $0)
                    n_close = gsub(/\}/, "}", $0)
                    depth += n_open - n_close
                    if (depth <= 0) {
                        if (match_t && p != "") { print p; exit }
                        in_l = 0
                    }
                }
            }
        ' "$CONFIG_FILE" 2>/dev/null || true)"
    fi

    if [[ "$proto" == "http" ]]; then
        echo "*:80"
    elif [[ "$proto" == "tls" ]]; then
        echo "*:443"
    elif [[ "$tbl" == *https* ]] || [[ "$tbl" == *tls* ]]; then
        echo "*:443"
    elif [[ "$tbl" == *http* ]]; then
        echo "*:80"
    else
        echo "*:443"
    fi
}

list_listeners() {
    [[ -f "$CONFIG_FILE" ]] || return 0
    awk '/^[[:space:]]*listen[[:space:]]+[^[:space:]]+[[:space:]]*\{/ {
        sub(/^[[:space:]]*listen[[:space:]]+/, "", $0)
        sub(/[[:space:]]*\{.*/, "", $0)
        print $0
    }' "$CONFIG_FILE"
}

update_listen_address() {
    local old_listen="$1"
    local new_listen="$2"
    local tmp_file
    tmp_file="$(mktemp)"
    awk -v old_l="$old_listen" -v new_l="$new_listen" '
        {
            if ($0 ~ /^[[:space:]]*listen[[:space:]]+[^[:space:]]+[[:space:]]*\{/) {
                line = $0
                sub(/^[[:space:]]*listen[[:space:]]+/, "", line)
                sub(/[[:space:]]*\{.*/, "", line)
                if (line == old_l) {
                    print "listen " new_l " {"
                    next
                }
            }
            print
        }
    ' "$CONFIG_FILE" > "$tmp_file" && mv "$tmp_file" "$CONFIG_FILE"
}

remove_listen_block() {
    local target_listen="$1"
    local tmp_file
    tmp_file="$(mktemp)"
    awk -v tgt="$target_listen" '
        BEGIN { skipping = 0; depth = 0 }
        {
            if (skipping == 0 && $0 ~ /^[[:space:]]*listen[[:space:]]+[^[:space:]]+[[:space:]]*\{/) {
                line = $0
                sub(/^[[:space:]]*listen[[:space:]]+/, "", line)
                sub(/[[:space:]]*\{.*/, "", line)
                if (line == tgt) {
                    skipping = 1
                    depth = 1
                    next
                }
            }
            if (skipping == 1) {
                n_open = gsub(/\{/, "{", $0)
                n_close = gsub(/\}/, "}", $0)
                depth += n_open - n_close
                if (depth <= 0) {
                    skipping = 0
                }
                next
            }
            print
        }
    ' "$CONFIG_FILE" > "$tmp_file" && mv "$tmp_file" "$CONFIG_FILE"
}

manage_listeners_flow() {
    if [[ ! -f "$CONFIG_FILE" ]]; then
        warn "配置文件不存在，请先执行选项 1 初始化安装。"
        return 1
    fi

    echo ""
    echo -e "${CYAN}--- 监听端口管理 ---${NC}"
    echo "当前已配置的 listen 监听:"
    local -a listeners=()
    while IFS= read -r l; do
        [[ -n "$l" ]] && listeners+=("$l")
    done < <(list_listeners)

    if (( ${#listeners[@]} == 0 )); then
        echo "  (无)"
    else
        local i
        for i in "${!listeners[@]}"; do
            echo "  $((i + 1))) ${listeners[$i]}"
        done
    fi

    echo ""
    echo "  a) 添加新的监听端口 (自动创建对应 table)"
    echo "  m) 修改已有监听端口"
    echo "  d) 删除已有监听端口"
    echo "  0) 返回上级菜单"
    local act
    read -r -p "请选择操作 [a/m/d/0]: " act || return 0

    case "$act" in
        a|A)
            local bind_prefix bind_addr port proto_choice proto_val default_target default_table target_table t
            bind_prefix="$(prompt_bind_prefix)"

            echo "选择协议:"
            echo "  1) tls  (HTTPS，对应 table 默认目标 *:443)"
            echo "  2) http (HTTP，对应 table 默认目标 *:80)"
            read -r -p "请输入选项 [1/2, 默认 1]: " proto_choice
            if [[ "${proto_choice:-1}" == "2" ]]; then
                proto_val="http"
                default_target="*:80"
                port="$(prompt_port_required "请手动输入 HTTP 监听端口")"
                default_table="http_hosts"
            else
                proto_val="tls"
                default_target="*:443"
                port="$(prompt_port_required "请手动输入 HTTPS (TLS) 监听端口")"
                default_table="https_hosts"
            fi

            bind_addr="${bind_prefix}${port}"
            for t in "${listeners[@]}"; do
                if [[ "$t" == "$bind_addr" ]]; then
                    warn "监听 ${bind_addr} 已存在。"
                    return 1
                fi
            done

            if table_exists "$default_table"; then
                default_table="${default_table}_${port}"
            fi

            while true; do
                target_table="$(prompt_default "请输入对应的 table 名称 (若不存在将自动创建)" "${default_table}")"
                if is_valid_ident "$target_table"; then
                    break
                fi
                warn "table 名称仅允许字母、数字、下划线和短横线。"
            done

            backup_config
            cat >> "$CONFIG_FILE" <<EOF

listen ${bind_addr} {
    proto ${proto_val}
    table ${target_table}
}
EOF

            if table_exists "$target_table"; then
                info "table [${target_table}] 已存在，已直接绑定到监听 ${bind_addr}。"
            else
                cat >> "$CONFIG_FILE" <<EOF

table ${target_table} {
    .* ${default_target}
}
EOF
                success "已自动创建 table [${target_table}] (默认转发规则: .* ${default_target})。"
            fi

            success "已添加监听 ${bind_addr} (proto=${proto_val}, table=${target_table})。"
            offer_ufw_allow "$port"
            restart_and_verify
            ;;
        m|M)
            if (( ${#listeners[@]} == 0 )); then
                warn "没有可修改的监听端口。"
                return 0
            fi
            local idx
            read -r -p "请输入要修改的监听序号 [1-${#listeners[@]}]: " idx || return 0
            if ! [[ "$idx" =~ ^[0-9]+$ ]] || (( idx < 1 || idx > ${#listeners[@]} )); then
                warn "无效序号。"
                return 1
            fi

            local target_l="${listeners[$((idx - 1))]}"
            local old_prefix=""
            if [[ "$target_l" == *:* ]]; then
                old_prefix="${target_l%:*}:"
            fi

            local change_ip new_prefix new_port new_bind_addr t
            change_ip="$(prompt_default "是否同时修改绑定 IP (当前: ${old_prefix:-仅端口})? (y/n)" "n")"
            if [[ "$change_ip" =~ ^[Yy]$ ]]; then
                new_prefix="$(prompt_bind_prefix)"
            else
                new_prefix="$old_prefix"
            fi

            new_port="$(prompt_port_required "请手动输入新的监听端口")"
            new_bind_addr="${new_prefix}${new_port}"

            if [[ "$new_bind_addr" == "$target_l" ]]; then
                info "监听地址未变化，跳过修改。"
                return 0
            fi

            for t in "${listeners[@]}"; do
                if [[ "$t" == "$new_bind_addr" ]]; then
                    warn "监听 ${new_bind_addr} 已存在，不能重复。"
                    return 1
                fi
            done

            backup_config
            update_listen_address "$target_l" "$new_bind_addr"
            success "已将监听 ${target_l} 修改为 ${new_bind_addr}。"
            offer_ufw_allow "$new_port"
            restart_and_verify
            ;;
        d|D)
            if (( ${#listeners[@]} == 0 )); then
                warn "没有可删除的监听端口。"
                return 0
            fi
            local idx
            read -r -p "请输入要删除的监听序号 [1-${#listeners[@]}]: " idx || return 0
            if ! [[ "$idx" =~ ^[0-9]+$ ]] || (( idx < 1 || idx > ${#listeners[@]} )); then
                warn "无效序号。"
                return 1
            fi
            local target_l="${listeners[$((idx - 1))]}"
            backup_config
            remove_listen_block "$target_l"
            success "已删除监听 ${target_l}。"
            if [[ -n "$(list_listeners)" ]]; then
                restart_and_verify
            else
                warn "已无剩余监听端口，正在停止 sniproxy..."
                systemctl stop sniproxy 2>/dev/null || true
            fi
            ;;
        0|"")
            return 0
            ;;
        *)
            warn "无效选项。"
            ;;
    esac
}

list_table_rules() {
    local table_name="$1"
    awk -v tbl="$table_name" '
        BEGIN { in_tbl = 0; depth = 0 }
        {
            if (in_tbl == 0 && $0 ~ /^[[:space:]]*table[[:space:]]+[a-zA-Z0-9_-]+[[:space:]]*\{/) {
                line = $0
                sub(/^[[:space:]]*table[[:space:]]+/, "", line)
                sub(/[[:space:]]*\{.*/, "", line)
                if (line == tbl) {
                    in_tbl = 1
                    depth = 1
                    next
                }
            }
            if (in_tbl == 1) {
                n_open = gsub(/\{/, "{", $0)
                n_close = gsub(/\}/, "}", $0)
                depth += n_open - n_close
                if (depth <= 0) {
                    in_tbl = 0
                    next
                }
                clean = $0
                sub(/^[[:space:]]+/, "", clean)
                sub(/[[:space:]]+$/, "", clean)
                if (clean != "" && clean !~ /^#/) {
                    print clean
                }
            }
        }
    ' "$CONFIG_FILE"
}

add_rule_to_table() {
    local table_name="$1"
    local new_rule="$2"
    local tmp_file
    tmp_file="$(mktemp)"

    awk -v tbl="$table_name" -v rule="$new_rule" '
        BEGIN { in_tbl = 0; depth = 0; inserted = 0 }
        {
            if (in_tbl == 0 && $0 ~ /^[[:space:]]*table[[:space:]]+[a-zA-Z0-9_-]+[[:space:]]*\{/) {
                line = $0
                sub(/^[[:space:]]*table[[:space:]]+/, "", line)
                sub(/[[:space:]]*\{.*/, "", line)
                if (line == tbl) {
                    in_tbl = 1
                    depth = 1
                    print
                    next
                }
            }
            if (in_tbl == 1) {
                # 若存在通配兜底规则 (.* * / .* *:80 / .* *:443)，将新规则插在它前面
                if (!inserted && $0 ~ /^[[:space:]]*\.\*[[:space:]]+\*(:[0-9]+)?[[:space:]]*$/) {
                    print "    " rule
                    inserted = 1
                }
                n_open = gsub(/\{/, "{", $0)
                n_close = gsub(/\}/, "}", $0)
                depth += n_open - n_close
                if (depth <= 0) {
                    if (!inserted) {
                        print "    " rule
                        inserted = 1
                    }
                    in_tbl = 0
                }
                print
                next
            }
            print
        }
    ' "$CONFIG_FILE" > "$tmp_file" && mv "$tmp_file" "$CONFIG_FILE"
}

delete_rule_from_table() {
    local table_name="$1"
    local target_idx="$2"
    local tmp_file
    tmp_file="$(mktemp)"

    awk -v tbl="$table_name" -v idx="$target_idx" '
        BEGIN { in_tbl = 0; depth = 0; count = 0 }
        {
            if (in_tbl == 0 && $0 ~ /^[[:space:]]*table[[:space:]]+[a-zA-Z0-9_-]+[[:space:]]*\{/) {
                line = $0
                sub(/^[[:space:]]*table[[:space:]]+/, "", line)
                sub(/[[:space:]]*\{.*/, "", line)
                if (line == tbl) {
                    in_tbl = 1
                    depth = 1
                    print
                    next
                }
            }
            if (in_tbl == 1) {
                n_open = gsub(/\{/, "{", $0)
                n_close = gsub(/\}/, "}", $0)
                depth += n_open - n_close
                if (depth <= 0) {
                    in_tbl = 0
                    print
                    next
                }
                clean = $0
                sub(/^[[:space:]]+/, "", clean)
                sub(/[[:space:]]+$/, "", clean)
                if (clean != "" && clean !~ /^#/) {
                    count++
                    if (count == idx) {
                        next
                    }
                }
                print
                next
            }
            print
        }
    ' "$CONFIG_FILE" > "$tmp_file" && mv "$tmp_file" "$CONFIG_FILE"
}

manage_tables_flow() {
    if [[ ! -f "$CONFIG_FILE" ]]; then
        warn "配置文件不存在，请先执行选项 1 初始化安装。"
        return 1
    fi

    local -a tables=()
    while IFS= read -r t; do
        [[ -n "$t" ]] && tables+=("$t")
    done < <(list_tables)

    if (( ${#tables[@]} == 0 )); then
        warn "当前配置中未找到任何 table 路由表。"
        return 1
    fi

    local target_table="${tables[0]}"
    if (( ${#tables[@]} > 1 )); then
        echo ""
        echo "请选择要管理的路由表 (table):"
        local i
        for i in "${!tables[@]}"; do
            echo "  $((i + 1))) ${tables[$i]}"
        done
        local t_idx
        read -r -p "请输入序号 [1-${#tables[@]}, 默认 1]: " t_idx
        t_idx="${t_idx:-1}"
        if ! [[ "$t_idx" =~ ^[0-9]+$ ]] || (( t_idx < 1 || t_idx > ${#tables[@]} )); then
            warn "无效序号。"
            return 1
        fi
        target_table="${tables[$((t_idx - 1))]}"
    fi

    local default_target
    default_target="$(detect_table_default_target "$target_table")"

    echo ""
    echo -e "${CYAN}--- 路由表 [${target_table}] 当前规则 (默认目标: ${default_target}) ---${NC}"
    local -a rules=()
    while IFS= read -r r; do
        [[ -n "$r" ]] && rules+=("$r")
    done < <(list_table_rules "$target_table")

    if (( ${#rules[@]} == 0 )); then
        echo "  (空)"
    else
        local i
        for i in "${!rules[@]}"; do
            echo "  $((i + 1))) ${rules[$i]}"
        done
    fi

    echo ""
    echo "  1) 添加域名转发规则"
    echo "  2) 删除指定规则"
    echo "  3) 添加兜底全放行规则 (.* ${default_target})"
    echo "  0) 返回上级菜单"
    local act
    read -r -p "请选择 [0-3]: " act || return 0

    case "$act" in
        1)
            local dom regex_val target_addr
            read -r -p "请输入域名或正则表达式 (如 openai.com 或 *.netflix.com): " dom
            if [[ -z "$dom" ]]; then
                warn "域名不能为空。"
                return 1
            fi
            regex_val="$(domain_to_regex "$dom")"
            target_addr="$(prompt_default "请输入目标转发地址 (${default_target} 或 host:port)" "${default_target}")"
            backup_config
            add_rule_to_table "$target_table" "${regex_val} ${target_addr}"
            success "已添加规则: ${regex_val} ${target_addr}"
            restart_and_verify
            ;;
        2)
            if (( ${#rules[@]} == 0 )); then
                warn "当前没有可删除的规则。"
                return 0
            fi
            local r_idx
            read -r -p "请输入要删除的规则序号 [1-${#rules[@]}]: " r_idx || return 0
            if ! [[ "$r_idx" =~ ^[0-9]+$ ]] || (( r_idx < 1 || r_idx > ${#rules[@]} )); then
                warn "无效序号。"
                return 1
            fi
            backup_config
            delete_rule_from_table "$target_table" "$r_idx"
            success "已删除规则 #${r_idx}: ${rules[$((r_idx - 1))]}"
            restart_and_verify
            ;;
        3)
            backup_config
            add_rule_to_table "$target_table" ".* ${default_target}"
            success "已添加全放行规则: .* ${default_target}"
            restart_and_verify
            ;;
        0|"")
            return 0
            ;;
        *)
            warn "无效选项。"
            ;;
    esac
}

update_resolver_flow() {
    if [[ ! -f "$CONFIG_FILE" ]]; then
        warn "配置文件不存在，请先执行选项 1 初始化安装。"
        return 1
    fi

    configure_resolver_values
    backup_config

    local new_block
    new_block="resolver {"$'\n'
    new_block+="    nameserver ${RESOLVER_DNS1}"$'\n'
    if [[ -n "$RESOLVER_DNS2" ]]; then
        new_block+="    nameserver ${RESOLVER_DNS2}"$'\n'
    fi
    new_block+="    mode ${RESOLVER_MODE}"$'\n'
    new_block+="}"

    local tmp_file
    tmp_file="$(mktemp)"
    NEW_BLK="$new_block" awk '
        BEGIN { skipping = 0; depth = 0; replaced = 0 }
        {
            if (skipping == 0 && $0 ~ /^[[:space:]]*resolver[[:space:]]*\{/) {
                skipping = 1
                depth = 1
                if (!replaced) {
                    print ENVIRON["NEW_BLK"]
                    replaced = 1
                }
                next
            }
            if (skipping == 1) {
                n_open = gsub(/\{/, "{", $0)
                n_close = gsub(/\}/, "}", $0)
                depth += n_open - n_close
                if (depth <= 0) {
                    skipping = 0
                }
                next
            }
            print
        }
        END {
            if (!replaced) {
                print ""
                print ENVIRON["NEW_BLK"]
            }
        }
    ' "$CONFIG_FILE" > "$tmp_file" && mv "$tmp_file" "$CONFIG_FILE"

    success "已更新 resolver 配置。"
    restart_and_verify
}

show_status() {
    echo ""
    echo -e "${CYAN}=== SNIProxy 版本与运行状态 ===${NC}"
    if command -v sniproxy >/dev/null 2>&1; then
        sniproxy -V 2>&1 || true
        if has_sniproxy_dns_support; then
            echo -e "DNS 解析支持 (libudns): ${GREEN}已启用${NC}"
        else
            echo -e "DNS 解析支持 (libudns): ${RED}未启用${NC} (通配符 * 转发将不可用，建议重新执行选项 1 修复)"
        fi
    else
        warn "尚未检测到 sniproxy 可执行文件。"
    fi

    echo ""
    if systemctl list-unit-files | grep -q '^sniproxy'; then
        systemctl status sniproxy --no-pager -l || true
    else
        warn "未检测到 sniproxy 系统服务。"
    fi

    if command -v ss >/dev/null 2>&1; then
        echo ""
        echo -e "${CYAN}=== 监听端口 ===${NC}"
        ss -tulnp | grep -i sniproxy || echo "(暂无 sniproxy 监听端口)"
    fi

    echo ""
    echo -e "${CYAN}=== 当前配置文件 (${CONFIG_FILE}) ===${NC}"
    if [[ -f "$CONFIG_FILE" ]]; then
        cat "$CONFIG_FILE"
    else
        warn "配置文件不存在。"
    fi
}

manage_service_flow() {
    echo ""
    echo "  1) 启动 / 重启 sniproxy"
    echo "  2) 停止 sniproxy"
    echo "  3) 查看实时日志 (Ctrl+C 退出)"
    local act
    read -r -p "请选择 [1-3]: " act
    case "$act" in
        1) restart_and_verify ;;
        2) systemctl stop sniproxy && success "sniproxy 已停止。" ;;
        3)
            if [[ -f "${LOG_DIR}/access.log" ]]; then
                echo "请选择日志来源: 1) systemd 日志 (journalctl)  2) 访问日志 (${LOG_DIR}/access.log)"
                local log_src
                read -r -p "请选择 [1/2, 默认 1]: " log_src
                if [[ "${log_src:-1}" == "2" ]]; then
                    tail -f "${LOG_DIR}/access.log"
                    return 0
                fi
            fi
            journalctl -u sniproxy -f
            ;;
        *) warn "无效选项。" ;;
    esac
}

firewall_flow() {
    echo ""
    echo -e "${CYAN}=== 防火墙放行检测 ===${NC}"
    if ! command -v ufw >/dev/null 2>&1; then
        info "未安装 ufw，若使用 nftables / iptables 或云厂商安全组，请手动放行对应 TCP 端口 (如 80、443)。"
        return 0
    fi
    if ! ufw status 2>/dev/null | grep -q "Status: active"; then
        info "检测到 UFW 未启用。"
        return 0
    fi

    local -a listeners=()
    while IFS= read -r l; do
        [[ -n "$l" ]] && listeners+=("$l")
    done < <(list_listeners)

    if (( ${#listeners[@]} == 0 )); then
        local custom_p
        custom_p="$(prompt_port_required "未检测到配置监听，请手动输入要放行的 TCP 端口")"
        offer_ufw_allow "$custom_p"
        return 0
    fi

    local l port
    for l in "${listeners[@]}"; do
        port="${l##*:}"
        if is_valid_port "$port"; then
            offer_ufw_allow "$port"
        fi
    done
}

full_install_flow() {
    install_sniproxy || return 1
    write_initial_config
    restart_and_verify
}

uninstall_flow() {
    echo ""
    warn "即将停止并卸载 sniproxy。"
    local confirm
    confirm="$(prompt_default "确认继续卸载? (y/n)" "n")"
    if [[ ! "$confirm" =~ ^[Yy]$ ]]; then
        info "已取消卸载。"
        return 0
    fi

    systemctl stop sniproxy 2>/dev/null || true
    systemctl disable sniproxy 2>/dev/null || true
    apt-mark unhold sniproxy >/dev/null 2>&1 || true

    local purge_cfg
    purge_cfg="$(prompt_default "是否同时删除配置文件 (${CONFIG_FILE})、备份与日志? (y/n)" "n")"

    if dpkg -s sniproxy >/dev/null 2>&1; then
        if [[ "$purge_cfg" =~ ^[Yy]$ ]]; then
            apt-get purge -y sniproxy
            rm -rf "$CONFIG_FILE" "$LOG_DIR" "$BACKUP_DIR"
            success "已彻底卸载 sniproxy 并清理配置与日志。"
        else
            apt-get remove -y sniproxy
            success "已卸载 sniproxy（保留了配置文件 ${CONFIG_FILE}）。"
        fi
    else
        rm -f /usr/sbin/sniproxy /etc/systemd/system/sniproxy.service
        systemctl daemon-reload >/dev/null 2>&1 || true
        if [[ "$purge_cfg" =~ ^[Yy]$ ]]; then
            rm -rf "$CONFIG_FILE" "$LOG_DIR" "$BACKUP_DIR"
            success "已彻底卸载源码安装的 sniproxy 并清理配置与日志。"
        else
            success "已卸载源码安装的 sniproxy（保留了配置文件 ${CONFIG_FILE}）。"
        fi
    fi

    apt-get autoremove -y >/dev/null 2>&1 || true
}

main_menu() {
    check_root
    check_debian

    while true; do
        echo ""
        echo -e "${GREEN}===========================================${NC}"
        echo -e "${GREEN}  Debian 13 SNIProxy 交互式安装与管理脚本  ${NC}"
        echo -e "${GREEN}===========================================${NC}"
        echo "  1) 一键安装并配置 SNIProxy (初始化)"
        echo "  2) 监听端口管理 (添加 / 修改 / 删除 listen 端口)"
        echo "  3) 域名路由规则管理 (白名单 / 转发 / 全放行)"
        echo "  4) 修改 DNS 解析器设置 (nameserver / IPv4-IPv6)"
        echo "  5) 查看运行状态与当前配置"
        echo "  6) 服务控制 (重启 / 停止 / 查看日志)"
        echo "  7) 防火墙端口放行检测 (UFW)"
        echo "  8) 卸载 SNIProxy"
        echo "  0) 退出"
        echo ""
        local choice
        read -r -p "请输入选项 [0-8]: " choice || exit 0
        case "$choice" in
            1) full_install_flow ;;
            2) manage_listeners_flow ;;
            3) manage_tables_flow ;;
            4) update_resolver_flow ;;
            5) show_status ;;
            6) manage_service_flow ;;
            7) firewall_flow ;;
            8) uninstall_flow ;;
            0) exit 0 ;;
            *) warn "无效输入，请输入 0-8。" ;;
        esac
    done
}

main_menu "$@"
