# 00 · 总览

一台家用路由器（JDCloud AX1800 Pro / 高通 IPQ60xx / OpenWrt 系固件）放在**校园网**后面，
作为宿舍唯一上网出口。这个仓库记录的是把它从"只会拨号转发"配置成一套**可用、可维护、
断网时能自己救回来**的系统的全部关键决策。

> 所有 IP、域名、账号、密钥均已替换为占位符，见 [README](../README.md) 的占位符对照表。

## 1. 硬件与固件

| 项 | 值 |
|----|----|
| 设备 | JDCloud AX1800 Pro |
| SoC | Qualcomm IPQ6000（NSS 加速，`ipq60xx` 目标） |
| 固件 | OpenWrt 系（ImmortalWrt 21.02 内核 + 自编译 Lua 界面） |
| 内存 | 512 MB（跑 AdGuard Home 后余量不大，别多加过滤列表） |
| 包管理器 | `opkg` |

## 2. 网络拓扑

```
          校园网交换机（802.1X / 网页认证）
                     │
              eth3 (WAN)  10.x.x.x/19  gw 10.x.x.1   ← 唯一出口，单 MAC
                     │
          ┌──────────┴──────────┐
          │  路由器 br-lan       │  192.168.1.1/24
          └──────────┬──────────┘
                     │
        ┌────────────┼─────────────┬──────────────┐
      PC .x1      手机         室友设备 .xN     访客
```

**关键约束**：校园网按"一台终端"计费，并且有共享检测（TTL、主机名、DNS 上游、
同源并发特征）。所以整条链路上的所有出站流量必须对校园网**表现为一台普通电脑**。

## 3. 服务清单

| 服务 | 端口 | 作用 | 文档 |
|------|------|------|------|
| dnsmasq | 53 | DHCP + 把 DNS 查询转发给 AdGuard | [03](03-devlimit-plugin.md) |
| AdGuard Home | 5333 / 3000 | 广告过滤、查询日志 | [02](02-adguard-home.md) |
| chinadns-ng | 15353 | 国内/国外 DNS 分流（PassWall 拉起的） | [01](01-passwall-adguard-dns.md) |
| sing-box | 1041 | PassWall 实际出站的代理内核 | [01](01-passwall-adguard-dns.md) |
| PassWall | — | 规则与 DNS 编排 | [01](01-passwall-adguard-dns.md) |
| TTL + 反检测脚本 | — | 让流量看起来像单机 | [04](04-ttl-and-anti-detection.md) |
| devlimit（自写） | — | 按设备硬限速 | [03](03-devlimit-plugin.md) |
| ttyd | 7681 | 浏览器终端（救命通道，见 [05](05-troubleshooting.md)） | |

## 4. 分层原则（血泪总结）

这套系统出过 3 次以上"全家断网"，原因全在同一条链上。教训是**分层**：

1. **每一层只做一件事**，dnsmasq 只转发、AdGuard 只过滤、chinadns 只分流、sing-box 只出站。
2. **每一层都要能独立测**：`nslookup 域名 127.0.0.1#端口` 逐层往上游打。
3. **永远保留一条不经过过滤的回落路径**：dnsmasq 的 `server` 列表最后加一个公共 DNS。
4. **改动前可回滚**：想清楚"哪条 UCI 命令能撤回"，再敲下一条。

## 5. 目录

```
docs/
  00-overview.md              本文
  01-passwall-adguard-dns.md  DNS 链路 + PassWall 分流 + 环路陷阱
  02-adguard-home.md          AdGuard 安装、配置、密码重置、故障演练
  03-devlimit-plugin.md       自研按设备限速插件（含源码）
  04-ttl-and-anti-detection.md 校园网反共享检测
  05-troubleshooting.md       所有踩过的坑与恢复步骤
plugins/
  README.md                   插件速查表：作用 / 依赖 / 易 Bug 点
  luci-app-devlimit/          可直接 scp 到 / 的小插件
scripts/
  backup.sh  restore.sh  diag.sh
```