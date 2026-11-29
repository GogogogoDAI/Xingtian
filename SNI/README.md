# Debian 13 (Trixie) SNIProxy 一键交互式安装与管理脚本

`install_sniproxy.sh` 是一个专为 **Debian 13 (Trixie)**（并兼容 Debian 11 / 12 及 Ubuntu 衍生版）设计的交互式 Bash 脚本，用于快速安装、配置与管理 `sniproxy` 透明 TLS / HTTP SNI 代理服务。

## 功能特性

- **Debian 13 原生适配**：
  - 优先使用 Debian 13 官方软件源直接安装 `sniproxy`（版本 `0.6.1+git...`）；若检测到当前源无此包，支持一键从 `dlundquist/sniproxy` 上游源码自动编译 `.deb` 安装。
  - 自动识别系统 `sniproxy` 服务预设的运行用户与 `PIDFile`，并检查开启 `/etc/default/sniproxy` 中的 `ENABLED=1`。
- **三种开箱即用配置模式**：
  - **通用 SNI 透明代理**：监听 `80` (HTTP) 与 `443` (TLS) 端口，通过 `.* *` 透明转发所有域名流量。
  - **白名单 SNI 透明代理**：仅允许指定域名及子域名（自动将 `example.com` / `*.example.com` 转换为 PCRE 正则 `(^|\.)example\.com$`），防止主机被任意滥用。
  - **自定义端口 / 指定后端分流**：按域名正则将 TLS/HTTP 流量分流至不同的本地或远程 `host:port`。
- **DNS 解析器交互配置**：
  - 自定义主/备 `nameserver`，支持选择 `ipv4_only`、`ipv4_first`、`ipv6_first`、`ipv6_only` 四种解析模式。
- **全周期管理菜单**：
  - 支持交互式增删 `listen` 监听端口、增删 `table` 域名规则、动态修改 `resolver`、查看 `systemd` 状态与 `ss` 监听端口、查看实时日志、自动检测并放行 UFW 防火墙端口，以及保留或清理配置的一键卸载。

## 快速使用

脚本地址：`https://raw.githubusercontent.com/GogogogoDAI/Xingtian/refs/heads/main/SNI/install_sniproxy.sh`

在目标 Debian 13 服务器上下载并运行（推荐保留脚本以便后续使用管理菜单）：

**使用 `curl`：**

```bash
curl -fsSL https://raw.githubusercontent.com/GogogogoDAI/Xingtian/refs/heads/main/SNI/install_sniproxy.sh -o install_sniproxy.sh && chmod +x install_sniproxy.sh && sudo ./install_sniproxy.sh
```

**或使用 `wget`：**

```bash
wget -qO install_sniproxy.sh https://raw.githubusercontent.com/GogogogoDAI/Xingtian/refs/heads/main/SNI/install_sniproxy.sh && chmod +x install_sniproxy.sh && sudo ./install_sniproxy.sh
```

> 提示：由于脚本需要交互式输入，请勿直接通过 `curl ... | bash` 管道运行；下载后执行 `sudo ./install_sniproxy.sh` 即可正常交互，后续也可直接再次运行进行服务管理。

## 交互菜单说明

| 选项 | 功能 | 说明 |
| --- | --- | --- |
| `1` | 一键安装并配置 SNIProxy (初始化) | 安装软件包、配置 DNS 解析器、选择监听/白名单/分流模式并启动服务 |
| `2` | 监听端口管理 | 添加或删除 `listen` 监听端口（支持 `0.0.0.0`、`[::]`、指定协议与路由表） |
| `3` | 域名路由规则管理 | 查看、添加或删除 `table` 中的域名规则，支持一键添加兜底规则 `.* *` |
| `4` | 修改 DNS 解析器设置 | 在线修改 `resolver` 中的 DNS 服务器和 IPv4/IPv6 优先级并重启生效 |
| `5` | 查看运行状态与当前配置 | 显示 `sniproxy` 版本、`systemctl status`、`ss -tulnp` 端口监听及 `/etc/sniproxy.conf` |
| `6` | 服务控制 | 启动/重启、停止服务，或通过 `journalctl` / `tail -f` 查看实时日志 |
| `7` | 防火墙端口放行检测 | 检测 UFW 状态并为已配置端口一键放行 TCP 规则 |
| `8` | 卸载 SNIProxy | 停止并禁用服务，可选保留或彻底清理配置文件、备份与日志 |
| `0` | 退出 | 退出脚本 |

## 相关路径

- 主配置文件：`/etc/sniproxy.conf`
- 配置自动备份目录：`/etc/sniproxy.bak/`
- Debian 服务开关文件：`/etc/default/sniproxy`
- 可选访问日志目录：`/var/log/sniproxy/`
