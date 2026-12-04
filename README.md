# campus-router

一套**校园网路由器**的完整配置笔记：单台家用路由器带一个宿舍，
同时做到 DNS 分流、广告过滤、代理出站、按设备限速、反共享检测，
并且**断网时能自己救回来**。

> 写作顺序按真实踩坑顺序来。每个"为什么这样配"背后都有一次具体的故障，
> 详见 [docs/05-troubleshooting.md](docs/05-troubleshooting.md)。

## 目录

| 文档 | 内容 |
|------|------|
| [00 · 总览](docs/00-overview.md) | 拓扑、服务清单、分层原则 |
| [01 · PassWall + AdGuard DNS 链路](docs/01-passwall-adguard-dns.md) | 分流架构、自环陷阱、节点域名鸡生蛋 |
| [02 · AdGuard Home](docs/02-adguard-home.md) | 安装、端口、密码重置、故障演练 |
| [03 · devlimit 设备限速](docs/03-devlimit-plugin.md) | 自研 LuCI 插件（nft + 关 NSS offload） |
| [插件清单](plugins/README.md) | 每个插件的作用、依赖、易 Bug 点 |
| [04 · 校园网反共享检测](docs/04-ttl-and-anti-detection.md) | TTL 统一、主机名、WAN 侧服务清理 |
| [05 · 故障排查](docs/05-troubleshooting.md) | 7 次断网事故的现场与恢复步骤 |

## 快速开始

```sh
# 1. 自检：当前链路是否健康（只读）
scp scripts/diag.sh root@<router>:/tmp/ && ssh root@<router> 'sh /tmp/diag.sh'

# 2. 备份：把当前配置（含敏感信息，勿上传）打包到 /tmp
scp scripts/backup.sh root@<router>:/tmp/ && ssh root@<router> 'sh /tmp/backup.sh'

# 3. 安装设备限速插件
scp -r plugins/luci-app-devlimit/root/* root@<router>:/
ssh root@<router> 'chmod +x /usr/sbin/devlimit /etc/init.d/devlimit && /etc/init.d/devlimit enable && /etc/init.d/devlimit start'
# → LuCI: 网络 → 设备限速
```

## 最终架构

```
客户端 ──53──> dnsmasq ──5333──> AdGuard Home ──15353──> chinadns-ng ──> 国内 DNS（直连）
              (DHCP)             (广告过滤)               │              └─> 国外 DNS（PassWall 代理）
                                                         └──────────────> sing-box ──> 代理节点
```

出站方向：`nft TTL=64`（[04](docs/04-ttl-and-anti-detection.md)），
按设备限速走 `nft limit burst + drop`（[03](docs/03-devlimit-plugin.md)）。

## 占位符对照

本仓库**不包含任何真实 IP、域名、账号、密码、密钥**。阅读时请按下表替换：

| 占位符 | 含义 |
|--------|------|
| `192.168.1.1` / `192.168.1.x` | 路由器 LAN 地址 / LAN 网段 |
| `10.x.x.x` | 校园网分配给 WAN 的地址 |
| `<节点域名>` / `node.example.com` | 代理服务商节点 |
| `<节点IP>` | 节点解析出的地址 |
| `<SNI>` | 节点 TLS 的 servername |
| `<tag>` / `cfg01411c` | dnsmasq 在 `/etc/config/dhcp` 里的 section 名，用 `uci show dhcp \| grep '=dnsmasq'` 查 |
| `<REDACTED>` | 密码 / uuid / token |

固件与机型：JDCloud AX1800 Pro（IPQ60xx）。其他 OpenWrt 设备大体适用，
但 **NSS/ECM 相关部分只对高通 IPQ 系列有效**。

## 许可

MIT。纯属个人配置记录，按"现状"提供，不保证适用于你的网络环境。
请遵守你所在校园网的使用协议。

## 相关

- `campus-router-ttl`：TTL 统一 / 反检测的完整脚本与一键部署器（本仓库只保留决策，不重复维护代码）。