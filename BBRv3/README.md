# BBRv3 一键安装脚本 for Debian

<div align="center">

![BBRv3](https://img.shields.io/badge/BBR-v3-brightgreen?style=for-the-badge&logo=linux)
![Debian](https://img.shields.io/badge/Debian-Supported-red?style=for-the-badge&logo=debian)
![Shell](https://img.shields.io/badge/Shell-Bash-blue?style=for-the-badge&logo=gnu-bash)
![License](https://img.shields.io/badge/License-MIT-yellow?style=for-the-badge)

**专为 Debian 系统设计的 BBRv3 交互式一键安装脚本**

适配 1GB 内存 / 双核 CPU 低资源环境

</div>

---

## 📌 简介

BBRv3（Bottleneck Bandwidth and Round-trip propagation time v3）是 Google 开发的新一代 TCP 拥塞控制算法，相较于 BBRv1 拥有更优秀的吞吐量和更低的延迟表现。

本脚本提供全交互式菜单，自动完成内核升级、BBR 启用、sysctl 优化等全流程操作，无需手动配置。

---

## ⚡ 一键安装

```bash
bash <(curl -sL https://raw.githubusercontent.com/GogogogoDAI/Xingtian/refs/heads/main/BBRv3/install_bbrv3.sh)
```

或手动下载执行：

```bash
# 下载脚本
curl -O https://raw.githubusercontent.com/GogogogoDAI/Xingtian/refs/heads/main/BBRv3/install_bbrv3.sh

# 赋予执行权限
chmod +x install_bbrv3.sh

# 以 root 运行
sudo bash install_bbrv3.sh
```

---

## 🖥️ 系统要求

| 项目 | 要求 |
|------|------|
| 操作系统 | Debian 10 / 11 / 12 / **13 (Trixie)** |
| 内存 | ≥ 512 MB（优化适配 **1GB** 内存） |
| CPU | 单核及以上（优化适配**双核**） |
| 磁盘 | ≥ 2 GB 可用空间 |
| 架构 | `x86_64` / `aarch64` |
| 权限 | **root** 或 sudo |
| 内核（BBRv3）| ≥ 6.2（推荐 **6.5+**） |

> **注意**：
> - Debian 13 (Trixie) 默认内核为 **6.12**，**原生支持 BBRv3**，选择选项 `2` 直接启用即可，无需升级内核
> - Debian 12 (Bookworm) 默认内核为 6.1，脚本会自动从 backports 安装最新内核

---

## 📋 功能菜单

```
  ____  ____  ____       ____
 | __ )| __ )|  _ \ __  |___ \
 |  _ \|  _ \| |_) \ \ / / __) |
 | |_) | |_) |  _ < \ V / / __/
 |____/|____/|_| \_\ \_/ |_____|

  Debian BBRv3 一键安装脚本
  日志：/var/log/bbrv3_install.log
------------------------------------------------------------
  请选择操作：

  1) 自动安装最新 BBRv3 内核（推荐，从 Debian backports）
  2) 仅启用 BBR（当前内核已满足版本要求）
  3) 配置系统 sysctl 参数（网络优化）
  4) 查看当前 BBR / 内核状态
  5) 卸载 BBRv3 内核（恢复默认）
  6) 检测网络优化效果（快速测速）
  0) 退出
```

| 选项 | 功能描述 |
|------|---------|
| `1` | 自动添加 Debian backports 源，搜索并安装最新内核，更新 GRUB |
| `2` | 在已满足版本要求的内核上直接启用 BBR，无需重启 |
| `3` | 写入 `/etc/sysctl.d/99-bbrv3.conf` 并立即生效 |
| `4` | 查看内核版本、BBR 状态、TCP 统计、网络接口信息 |
| `5` | 清理 BBRv3 配置文件及可选卸载 backports 内核 |
| `6` | 使用 speedtest-cli 测速 + ping 延迟检测 |

---

## 🔧 sysctl 优化参数

脚本写入 `/etc/sysctl.d/99-bbrv3.conf`，针对 1GB 内存 / 双核 CPU 保守优化：

```ini
# 拥塞控制 & 队列调度
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr

# TCP 缓冲区（1GB 内存保守值）
net.core.rmem_max = 134217728
net.core.wmem_max = 134217728
net.ipv4.tcp_rmem = 4096 87380 67108864
net.ipv4.tcp_wmem = 4096 65536 67108864

# TCP 功能增强
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_ecn = 1
net.ipv4.tcp_mtu_probing = 1

# 连接管理（双核保守值）
net.core.somaxconn = 32768
net.ipv4.tcp_max_syn_backlog = 8192
net.ipv4.tcp_tw_reuse = 1

# 安全加固
net.ipv4.tcp_syncookies = 1
net.ipv4.ip_forward = 1
```

---

## 📊 BBRv3 vs BBRv1 性能对比

| 指标 | BBRv1 | BBRv3 |
|------|-------|-------|
| 吞吐量提升 | 基准 | +10% ~ +30% |
| 延迟（RTT） | 一般 | 更低、更稳定 |
| 丢包恢复 | 一般 | 更快速 |
| 高并发稳定性 | 一般 | 显著改善 |
| 内核版本要求 | ≥4.9 | ≥6.2（推荐 6.5+）|

---

## 🚀 完整流程示例

```bash
# 步骤 1：执行脚本
sudo bash install_bbrv3.sh

# 步骤 2：选择 [1] 安装 BBRv3 内核
# 步骤 3：确认安装，等待完成

# 步骤 4：重启系统
reboot

# 步骤 5：重新执行脚本，选择 [2] 启用 BBR
sudo bash install_bbrv3.sh

# 步骤 6：选择 [4] 验证状态
# 确认输出：
# net.ipv4.tcp_congestion_control = bbr
# net.core.default_qdisc = fq
```

---

## 🔍 手动验证

安装完成后，可手动执行以下命令验证：

```bash
# 查看当前内核版本
uname -r

# 验证 BBR 已启用
sysctl net.ipv4.tcp_congestion_control
# 期望输出：net.ipv4.tcp_congestion_control = bbr

# 验证队列调度
sysctl net.core.default_qdisc
# 期望输出：net.core.default_qdisc = fq

# 查看可用拥塞控制算法
cat /proc/sys/net/ipv4/tcp_available_congestion_control

# 查看 BBR 模块状态
lsmod | grep bbr
```

---

## 📁 文件说明

```
BBRv3/
├── install_bbrv3.sh     # 主安装脚本
└── README.md            # 说明文档

# 运行后自动生成：
/etc/sysctl.d/99-bbrv3.conf      # 网络优化参数
/etc/modules-load.d/bbr.conf     # BBR 模块自动加载
/var/log/bbrv3_install.log       # 安装日志
```

---

## ⚠️ 注意事项

> **安装新内核后必须重启系统才能生效！**

- 国内 VPS 建议将 apt 源替换为镜像站（如清华、阿里云）再执行脚本
- 安装过程中请保持网络稳定，避免中断
- 脚本会自动记录全程日志至 `/var/log/bbrv3_install.log`
- 如需回滚，使用菜单 `[5]` 卸载或在 GRUB 中选择旧内核启动

---

## 🛠️ 常见问题

**Q：选项 1 安装内核后重启，BBR 还是未启用？**
> 重启后重新运行脚本，选择 `[2]` 或 `[3]` 应用 sysctl 配置即可。

**Q：backports 中找不到更新内核？**
> 尝试手动添加源：
> ```bash
> echo "deb http://deb.debian.org/debian bookworm-backports main" >> /etc/apt/sources.list
> apt update
> ```

**Q：VPS 重启后 BBR 失效？**
> 确认 `/etc/sysctl.d/99-bbrv3.conf` 文件存在且内容正确，`sysctl --system` 重新应用。

**Q：1GB 内存会 OOM 吗？**
> 脚本已针对 1GB 内存保守配置缓冲区，不会触发 OOM。内核安装使用 apt 包管理器，峰值内存消耗约 200~400MB。

---

## 📜 License

MIT License © 2024

---

<div align="center">

**如果对你有帮助，欢迎 ⭐ Star 支持！**

[🐛 报告问题](https://github.com/GogogogoDAI/Xingtian/issues) · [💡 功能建议](https://github.com/GogogogoDAI/Xingtian/issues)

</div>
