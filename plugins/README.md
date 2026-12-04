# 插件清单

> 只收录**本机实际安装过、并且踩过坑**的插件。每一项都写清楚：
> **作用**（为什么装）、**依赖**（它和谁抢资源/抢端口）、**易 Bug 点**（真实出现过的故障）。
>
> 端口/IP 均为占位符，对照见根目录 README。

## 速查表

| 插件 / 服务 | 层 | 作用 | 危险度 | 详见 |
|---|---|---|---|---|
| PassWall | 代理编排 | 拉 sing-box/chinadns，接订阅，决定哪些流量走节点 | 🔴 高（会改 dnsmasq 与防火墙） | [docs/01](../docs/01-passwall-adguard-dns.md) |
| sing-box | 代理内核 | 实际出站 | 🟠 中 | [docs/01](../docs/01-passwall-adguard-dns.md) |
| chinadns-ng | DNS 分流 | 国内域名直连、国外域名交代理 | 🔴 高（配置为生成物） | [docs/01](../docs/01-passwall-adguard-dns.md) |
| AdGuard Home | DNS 过滤 | 广告/恶意域名拦截、查询日志 | 🔴 高（挂了全网无 DNS） | [docs/02](../docs/02-adguard-home.md) |
| dnsmasq（系统） | DNS/DHCP | 客户端唯一入口，转发给 AdGuard | 🟠 中 | [docs/02](../docs/02-adguard-home.md) |
| ttlfix（scripts） | 反检测 | 出站 TTL 统一 64 | 🟢 低 | [docs/04](../docs/04-ttl-and-anti-detection.md) |
| luci-app-devlimit（自研） | 限速 | 按设备硬限速 | 🟡 中（关 NSS offload） | [docs/03](../docs/03-devlimit-plugin.md) |
| SQM | 队列 | 校园网出口队列整形，压延迟 | 🟢 低 | 见下 |
| tailscale | 远程 | 外网回内网管理 | 🟠 中 | 见下 |
| ttyd | 应急 | 浏览器终端，SSH 失联时的救命通道 | 🟢 低 | [docs/05](../docs/05-troubleshooting.md) |
| cron（busybox） | 运维 | 定时刷新订阅/过滤列表 | 🟢 低 | 见下 |

---

## 1. PassWall

- **作用**：订阅 → 选节点 → 写 sing-box 配置 → 编排防火墙（nft/iptables 规则）+ DNS。
- **依赖**：sing-box（子进程）、chinadns-ng（子进程）、dnsmasq（会被它改写）。
- **易 Bug**：
  1. **DNS 自环**：`direct_dns` 为空时会从 dnsmasq 的上游里取第一项，若该项是
     `127.0.0.1#5333`，就形成 AdGuard→chinadns→AdGuard 环，境外全挂。
     **修法**是设 UCI `passwall.@global[0].direct_dns / direct_dns_mode`，**不是**改生成文件。
  2. **`/tmp/etc/passwall/**` 全是生成物**，重启即覆盖，手改无效。
  3. **重启会杀主 dnsmasq 的 IPv4 绑定**（只剩 `:::53`），表现为"能 ping 通、域名全超时"。
     修法：`/etc/init.d/dnsmasq restart`。
  4. 节点填域名时，sing-box 启动要先解析域名 → 依赖刚被改坏的 DNS 链（鸡生蛋）。
     **先在 `/etc/hosts` 钉死节点 IP**。
  5. 订阅自动更新会覆盖手动改过的节点；改 UCI 前先记下来。
- **验证**：`head -5 /tmp/etc/passwall/acl/*/chinadns_ng.conf` 必须有 `china-dns <外部IP>`。

## 2. sing-box

- **作用**：PassWall 的出站内核，UDP/TCP 都经它转发。
- **易 Bug**：
  1. 日志被写到 `/dev/null`（配置里 `"output": "\/dev\/null"`），排障时要先改出来。
  2. 崩溃后 PassWall 界面仍显示"运行中"——**以 `pidof sing-box` 为准**。
  3. 节点被服务端封 IP 时日志是 `connection reset by peer`，不一定是配置错。

## 3. chinadns-ng

- **作用**：一次查询同时问国内/国外两个上游，按结果挑一个返回。
- **易 Bug**：
  1. 生成配置里 `bind-addr ::`，某些构建只开 IPv6 socket，IPv4 查询全超时。
  2. `china-dns` 条目多人配置时**用逗号连写** `223.5.5.5,119.29.29.29`，
     写成两行只有第一行生效。
  3. 面板里**没有**它的日志，排障靠 `logread | grep chinadns`。

## 4. AdGuard Home

- **作用**：DNS 层广告过滤 + 可视化查询统计 + 自定义上游。
- **依赖**：dnsmasq 把查询转发到 5333；自己再转发到 chinadns:15353。
- **易 Bug**：
  1. **官方源里没有 `luci-app-adguardhome`**，别浪费时间装；管理走 `:3000`。
  2. **手改 yaml 导致重复键 → 进程起不来 → 全网无 DNS**。改完必须
     `/usr/bin/AdGuardHome -c /etc/adguardhome.yaml --check-config`。
  3. `[/lan/]`、`[/OpenWRT/]` 的上游端口写死 dnsmasq 的旧端口（例如 5335），
     dnsmasq 改回 53 后内网域名全解析失败。
  4. 登录失败 5 次锁定 15 分钟（`auth: blocked for 15m`），
     忘记密码只能改 yaml 里的 bcrypt 哈希 + 重启服务。
  5. 过滤列表加太多：路由器内存 512MB，超过 ~5 个列表容易 OOM 被杀。
  6. `stats.db` 不是标准 SQLite（bbolt），`sqlite3` 打不开，别浪费时间。
- **保险**：dnsmasq 的 `server` 列表末尾追加 `223.5.5.5`，AdGuard 挂了不断网。

## 5. dnsmasq（系统自带）

- **作用**：DHCP + 客户端唯一 DNS 入口。
- **易 Bug**：
  1. 被 PassWall 改写后绑定丢失（只有 `::1:53`/`fe80::`，没有 `127.0.0.1:53`）。
  2. UCI section 名不一定是 `cfg01411c`，用 `uci show dhcp | grep '=dnsmasq'` 确认，
     否则 `uci set` 会**新建一个** dnsmasq 实例。
  3. `option port` 与防火墙 `REDIRECT --to-ports` 不同步 → 自环断网（见 docs/05 事故 1）。

## 6. SQM

- **作用**：对 WAN 出口做 CAKE 队列，降低"下载时打游戏卡"。
- **易 Bug**：
  1. 官方源缺 `kmod-sched-cake`，但内核自带 `CONFIG_NET_SCH_CAKE=m`，
     可用 `--force-depends` 安装 `luci-app-sqm`。
  2. `upload` 必须填**真实带宽的 ~90%**，填大等于没填。
  3. 和 PassWall 同时重度占用 CPU 时，路由器会明显发烫、延迟抖动。

## 7. Tailscale

- **作用**：校园网外也能 SSH 回路由器。
- **易 Bug**：
  1. **不要**把 `tailscale0` 加进 dropbear 的 `Interface` 列表——dropbear 会整个起不来，
     而且重启也不恢复（配置已持久化），彻底失联。
  2. `uhttpd` 的 `interface` 选项在部分构建**静默失败**，必须写具体地址
     `listen_http='<tailnet-ip>:80'`。
  3. 路由器的 ACL 只默认允许自己，**其他设备要挂子网路由需要手动 approve**。
  4. `--accept-dns=false` 一定要加，否则 Tailscale 会接管 DNS 导致链断裂。

## 8. ttyd

- **作用**：浏览器里的终端（`:7681`），SSH 失联时最后的救命通道。
- **易 Bug**：
  1. 只能用**人在浏览器里粘贴命令**，脚本无法自动化（PTY 输入在 websocket 里不通）。
  2. 默认 root 免密登录 = 任何人能进，**务必绑定 LAN 且设密码**。

## 9. luci-app-devlimit（本仓库自研）

- **作用**：按设备硬限速（nft limit burst + drop）。
- **易 Bug**：
  1. 不关 ECM/NSS offload → 规则完全不生效（包走硬件）。
  2. 字段名 `*_mbps` 的单位其实是 **MB/s**。
  3. LuCI 设备下拉框：`getHostHints` 返回 `ipaddrs[]` 数组，不是 `ipaddr`。
  4. 改完 ACL 后必须 Ctrl+F5；`ubus` 的 sid 不能用 cookie 传。
- **详见**：[docs/03](../docs/03-devlimit-plugin.md)

---

## 安装顺序建议（避免互相打断）

```
1. dnsmasq 端口固定 53、只绑 br-lan/lo
2. PassWall：先选节点、钉 /etc/hosts、设 direct_dns，确认能出站
3. AdGuard Home：装好、改端口 5333、--check-config、启动
4. dnsmasq 加 server=127.0.0.1#5333 + 回退 223.5.5.5
5. 每加一层立刻跑 scripts/diag.sh
6. 最后再加 SQM / 限速 / Tailscale 这类"锦上添花"的东西
```

**每装一个插件前先问自己：它挂了，我还能上网吗？** 如果答案是"不能"，
那就先给它准备一条回退路径。
