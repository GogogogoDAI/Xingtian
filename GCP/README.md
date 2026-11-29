# Debian 网络流量持续监控脚本 (`traffic_monitor.sh`)

`traffic_monitor.sh` 是一个适用于 **Debian 10 / 11 / 12 / 13** 及 **Ubuntu 衍生版** 的轻量级 Bash 监控脚本，用于持续统计服务器网卡的**入口（RX）与出口（TX）流量**，支持**每月 1 号自动重置**、**出口流量达阈值自动关机**以及**每日北京时间 08:00 定时推送流量报告至 `ntfy.sh/jobi`**。

## 功能特性

- **每 5 分钟自动检测**：安装时优先注册 `systemd timer`（`traffic-monitor.timer`），若系统未启用 `systemd` 则自动回退至 `/etc/cron.d/traffic-monitor`，同时使用 `flock` 文件锁防止任务重叠执行。
- **跨重启持久化统计**：从内核 `/sys/class/net/<网卡>/statistics/{rx_bytes,tx_bytes}` 采集实时计数，并将累计值持久化到 `/var/lib/traffic-monitor/state`。即使服务器重启导致内核计数器归零，也能自动衔接累计流量。
- **每月 1 号自动重置**：内部固定使用北京时间（`Asia/Shanghai`，若缺少 `tzdata` 则自动回退至 POSIX `CST-8`），跨月时自动将当月入口与出口流量清零并记录日志。
- **出口超限自动关机**：默认当月出口流量（TX）达到 **180 GiB**（`180 * 1024^3` 字节）时，先向 `https://ntfy.sh/jobi` 发送紧急告警通知，随后自动执行系统关机（`systemctl poweroff` / `shutdown -h now` / `poweroff`）。
- **每日北京时间 08:00 定时推送**：每天北京时间 `08:00` 后的首次检测窗口内，将当月已用入口与出口流量推送至 `https://ntfy.sh/jobi`，并记录 `LAST_REPORT_DATE` 避免当日重复发送（若发送失败将在下个 5 分钟周期自动重试）。
- **零重型依赖**：除推送通知所需的 `curl`（`--install` 时自动检测安装）外，仅依赖系统自带的 `awk`、`flock`、`ip` 与 `date`。

## 快速安装与使用

脚本地址：`https://raw.githubusercontent.com/GogogogoDAI/Xingtian/refs/heads/main/GCP/traffic_monitor.sh`

在目标 Debian / Ubuntu 服务器上下载并一键安装：

**使用 `curl`：**

```bash
curl -fsSL https://raw.githubusercontent.com/GogogogoDAI/Xingtian/refs/heads/main/GCP/traffic_monitor.sh -o traffic_monitor.sh && chmod +x traffic_monitor.sh && sudo ./traffic_monitor.sh --install
```

**或使用 `wget`：**

```bash
wget -qO traffic_monitor.sh https://raw.githubusercontent.com/GogogogoDAI/Xingtian/refs/heads/main/GCP/traffic_monitor.sh && chmod +x traffic_monitor.sh && sudo ./traffic_monitor.sh --install
```

安装完成后建议测试一次 `ntfy` 推送连通性：

```bash
sudo /usr/local/bin/traffic_monitor.sh --test-notify
```

## 命令参数说明

| 参数 | 说明 |
| --- | --- |
| `--install` | 安装脚本至 `/usr/local/bin/traffic_monitor.sh`，初始化配置与状态，并启用每 5 分钟定时检测 |
| `--check` | 执行一次流量检测、跨月重置、日报推送及超限关机检查 |
| `--dry-run` | 模拟执行一次检测（不发送通知、不执行关机，但会更新本地状态） |
| `--status` | 查看当前配置、统计月份、当月已用入口/出口流量及定时服务状态 |
| `--test-notify` | 立即发送一条测试消息至配置的 `NTFY_URL` |
| `--reset` | 手动将当月已用入口与出口流量清零 |
| `--uninstall` | 停止并移除 `systemd timer` / `cron` 定时任务及 `/usr/local/bin/traffic_monitor.sh` |
| `-h`, `--help` | 显示帮助信息 |

## 配置文件说明

安装后配置文件位于 `/etc/traffic-monitor/config.conf`（重新安装时若已存在则会保留原有配置）：

```bash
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
```

> 提示：若云厂商（如 GCP 等）按十进制 **GB**（`1 GB = 1000^3` 字节）而非二进制 **GiB** 计费，可将 `UNIT_BYTES` 修改为 `1000000000`，以更稳妥地避免超出账单额度。

## 相关路径

- 安装后主程序：`/usr/local/bin/traffic_monitor.sh`
- 配置文件：`/etc/traffic-monitor/config.conf`
- 流量状态文件：`/var/lib/traffic-monitor/state`
- 运行日志：`/var/log/traffic-monitor.log`
- 并发锁文件：`/run/traffic-monitor.lock`
- systemd 单元：`/etc/systemd/system/traffic-monitor.service`、`/etc/systemd/system/traffic-monitor.timer`
- cron 回退配置：`/etc/cron.d/traffic-monitor`

## 常用运维命令

```bash
# 查看当前流量统计
sudo /usr/local/bin/traffic_monitor.sh --status

# 查看运行日志
tail -f /var/log/traffic-monitor.log

# 查看 systemd timer 状态与下次触发时间
systemctl status traffic-monitor.timer
systemctl list-timers traffic-monitor.timer
```
