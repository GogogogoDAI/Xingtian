# Debian BBRv3 (XanMod 内核) 交互式安装脚本

用于在 **Debian 10 / 11 / 12 / 13 (x86_64)** 及 Ubuntu 衍生系统上一键安装内置 **Google BBRv3** 的官方 XanMod 内核，并提供队列算法调优、状态诊断、旧内核清理与一键回退官方内核功能。

## 主要功能

- **自动检测 CPU 指令集等级 (`x64v1` ~ `x64v4`)**：内置本地 `/proc/cpuinfo` 微架构检测逻辑，自动匹配最合适的 XanMod 内核包。
- **一键安装 XanMod BBRv3 内核**：支持主线稳定版 (`main`)、长期支持版 (`lts`) 及自定义分支 (`edge` / `rt`)。
- **安全前置检查**：自动检测 `root` 权限、系统架构、容器虚拟化环境 (OpenVZ/LXC)、`/boot` 剩余空间及 Secure Boot 状态。
- **BBR 队列与 TCP 调优**：支持配置 `fq` / `fq_pie` / `cake` 队列算法，并可选写入推荐 TCP 优化参数至 `/etc/sysctl.d/99-bbrv3.conf`。
- **完整维护工具**：提供 BBRv3 状态诊断 (`modinfo tcp_bbr`)、旧内核清理、以及安全的卸载回退至 Debian 官方内核 (`linux-image-amd64`)。

## 快速使用

脚本地址：`https://raw.githubusercontent.com/GogogogoDAI/Xingtian/refs/heads/main/BBRv3/install_bbrv3.sh`

在目标 Debian / Ubuntu 服务器上下载并运行（推荐保留脚本以便重启后验证或日常管理）：

**使用 `curl`：**

```bash
curl -fsSL https://raw.githubusercontent.com/GogogogoDAI/Xingtian/refs/heads/main/BBRv3/install_bbrv3.sh -o install_bbrv3.sh && chmod +x install_bbrv3.sh && sudo ./install_bbrv3.sh
```

**或使用 `wget`：**

```bash
wget -qO install_bbrv3.sh https://raw.githubusercontent.com/GogogogoDAI/Xingtian/refs/heads/main/BBRv3/install_bbrv3.sh && chmod +x install_bbrv3.sh && sudo ./install_bbrv3.sh
```

> 提示：由于脚本需要交互式输入，请勿直接通过 `curl ... | bash` 管道运行；下载后执行 `sudo ./install_bbrv3.sh` 即可正常交互。

## 交互菜单说明

| 选项 | 功能 | 说明 |
| --- | --- | --- |
| `1` | 一键安装 BBRv3 内核 (XanMod Main 主线版) | 自动检测 CPU 指令集等级并安装推荐的 XanMod 主线版内核及 sysctl 配置 |
| `2` | 一键安装 BBRv3 内核 (XanMod LTS 长期支持版) | 自动安装长期支持版 XanMod 内核，兼容老旧 `x64v1` CPU |
| `3` | 自定义选择 XanMod 分支与 CPU 指令集版本安装 | 手动选择 `main` / `lts` / `edge` / `rt` 分支与 `x64v1` ~ `x64v4` 等级 |
| `4` | 配置 BBR 队列算法与网络优化 | 选择 `fq` / `fq_pie` / `cake` 队列算法及可选 TCP 优化参数，写入 `/etc/sysctl.d/99-bbrv3.conf` |
| `5` | 查看 BBRv3 运行状态与系统内核详情 | 显示内核版本、`modinfo tcp_bbr`、当前队列与拥塞控制算法、已安装内核列表 |
| `6` | 清理旧内核 | 安全卸载除当前运行内核外的旧内核包，释放 `/boot` 空间 |
| `7` | 卸载 XanMod 内核并恢复 Debian 官方内核 | 先确保已安装 `linux-image-amd64`，再移除 XanMod 内核、软件源与 GPG 密钥并更新 GRUB |
| `0` | 退出脚本 | 退出脚本 |

## 相关路径

- XanMod GPG 密钥：`/etc/apt/keyrings/xanmod-archive-keyring.gpg`
- XanMod APT 软件源：`/etc/apt/sources.list.d/xanmod-release.list`
- BBRv3 sysctl 配置：`/etc/sysctl.d/99-bbrv3.conf`

## 重启后验证 BBRv3

安装完成后重启服务器，运行脚本选择 **5. 查看 BBRv3 运行状态与系统内核详情**，或手动执行：

```bash
uname -r
sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc
modinfo tcp_bbr | grep -E 'version|description'
```

预期输出中内核包含 `xanmod`，`tcp_congestion_control` 为 `bbr`，`modinfo tcp_bbr` 的 `version` 为 `3`。
