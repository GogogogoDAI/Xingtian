# Debian BBRv3 (XanMod 内核) 交互式安装脚本

用于在 **Debian 10 / 11 / 12 / 13 (x86_64)** 及 Ubuntu 衍生系统上一键安装内置 **Google BBRv3** 的官方 XanMod 内核，并提供队列算法调优、状态诊断、旧内核清理与一键回退官方内核功能。

## 主要功能

- **自动检测 CPU 指令集等级 (`x64v1` ~ `x64v4`)**：内置本地 `/proc/cpuinfo` 微架构检测逻辑，自动匹配最合适的 XanMod 内核包。
- **一键安装 XanMod BBRv3 内核**：支持主线稳定版 (`main`)、长期支持版 (`lts`) 及自定义分支 (`edge` / `rt`)。
- **安全前置检查**：自动检测 `root` 权限、系统架构、容器虚拟化环境 (OpenVZ/LXC)、`/boot` 剩余空间及 Secure Boot 状态。
- **BBR 队列与 TCP 调优**：支持配置 `fq` / `fq_pie` / `cake` 队列算法，并可选写入推荐 TCP 优化参数至 `/etc/sysctl.d/99-bbrv3.conf`。
- **完整维护工具**：提供 BBRv3 状态诊断 (`modinfo tcp_bbr`)、旧内核清理、以及安全的卸载回退至 Debian 官方内核 (`linux-image-amd64`)。

## 使用方法

```bash
chmod +x install_bbrv3.sh
sudo bash install_bbrv3.sh
```

## 重启后验证 BBRv3

安装完成后重启服务器，运行脚本选择 **5. 查看 BBRv3 运行状态与系统内核详情**，或手动执行：

```bash
uname -r
sysctl net.ipv4.tcp_congestion_control net.core.default_qdisc
modinfo tcp_bbr | grep -E 'version|description'
```

预期输出中内核包含 `xanmod`，`tcp_congestion_control` 为 `bbr`，`modinfo tcp_bbr` 的 `version` 为 `3`。
