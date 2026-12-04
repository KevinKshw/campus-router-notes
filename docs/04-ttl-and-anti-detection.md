# 04 · 校园网反共享检测

> 背景：校园网按"一台终端"计费，且有共享检测，路由器一开就被踢下线。
> 完整脚本与可执行部署器在另一个仓库：**`campus-router-ttl`**（本仓库只保留决策与经验，
> 避免两份代码不同步）。

## 1. 检测向量（按危险性排序）

| # | 检测向量 | 默认状态 | 风险 | 对策 |
|---|---------|---------|------|------|
| 1 | **TTL 不一致** | 手机/Windows 默认 128、Linux 默认 64，校园网只需看到两种 TTL 就能判定多设备 | 🔴 致命 | 所有出站统一 TTL=64 |
| 2 | **DHCP 主机名** | udhcpc 发送 `hostname:<厂商名>` | 🔴 致命 | 改通用名 + `sendhostname=1` |
| 3 | **dnsmasq 监听 WAN IP** | 校园网端口扫描能看到 `10.11.x.x:53` | 🟠 高 | 只绑 `br-lan` + `lo` |
| 4 | **dnsmasq authoritative** | 对外宣告自己是权威服务器 | 🟠 高 | 关掉 |
| 5 | **WAN 侧服务** | UPnP / WS-Discovery / KMS / FTP / SMB / uhttpd / dropbear | 🟠 高 | 全部只绑 LAN 或不监听 |
| 6 | **ICMP 信息泄露** | timestamp / address-mask 请求有回应 | 🟡 中 | 过滤 |
| 7 | **Fullcone NAT** | 行为与家用路由一致但被标记 | 🟡 中 | 关 |
| 8 | **组播泄漏** | WAN 侧收到 LAN 的 IGMP/SSDP | 🟡 中 | 阻断 |
| 9 | **conntrack 痕迹** | UDP 会话留太久 | 🟢 低 | 缩短超时 |
| 10 | **MAC OUI** | 厂商 OUI（同一型号设备都一样，不构成个人标识） | 🟢 低 | 非必要不改（风险大，且校园网一般没厂家库） |

## 2. TTL 统一的三种持久化

只靠 `nft` 命令会重启丢失，所以同时挂在**三个**地方（任一成功即可）：

1. procd 服务 `/etc/init.d/ttlfix`（`START=21`）；
2. `/etc/rc.local` 里直接 `nft -f /etc/nft.d/10-ttl.nft`；
3. hotplug：`/etc/hotplug.d/iface/90-ttl`（WAN up 事件）。

规则本体：

```nft
table inet ttlfix {
    chain postrouting {
        type filter hook postrouting priority mangle; policy accept;
        oifname != "lo" ip ttl set 64
        oifname != "lo" ip6 hoplimit set 64
    }
}
```

> 注意**不要**用 `iifname "br-lan"` 限定——WAN 自己发起的连接（DNS、NTP、代理）
> 也会带上原始 TTL，必须一起改。

## 3. DHCP 主机名

```sh
uci set system.@system[0].hostname='OpenWrt'
uci set network.wan.hostname='OpenWrt'
uci set network.wan.sendhostname='1'
uci commit system network
ifdown wan; sleep 2; ifup wan
```

验证：在 WAN 侧抓包看 DHCP DISCOVER 的 option 12。

## 4. dnsmasq 只绑内网

```sh
uci set dhcp.@dnsmasq[0].authoritative='0'
uci set dhcp.@dnsmasq[0].bindinterfaces='1'
uci add_list dhcp.@dnsmasq[0].interface='br-lan'
uci add_list dhcp.@dnsmasq[0].interface='lo'
uci commit dhcp
/etc/init.d/dnsmasq restart
```

验证：`netstat -lnup | grep ':53'`，输出里**不能出现 WAN 的 IP**。

## 5. 清理 WAN 侧监听

```sh
netstat -lnup | grep -v 192.168.1.1
```

逐条处理：uhttpd / dropbear 用 `Interface` 绑 `br-lan`（**注意**：dropbear 的
`Interface` 列表有 bug，加 `tailscale0` 之类的会直接起不来，见 [05](05-troubleshooting.md)），
KMS / UPnP / SMB / FTP 直接停掉并在防火墙 DROP。

## 6. 一个反复被踢的诊断流程

1. `nft list ruleset | grep ttl` —— TTL 规则是否还在；
2. WAN 侧抓 5 分钟流量，看有没有非 64 的 TTL、有没有意外的 UDP 5353/1900；
3. 看 PassWall / sing-box 是否用了**自己的** udp-bound / direct bound 出站，
   它们绕过了 nft 的 postrouting（需要单独挂规则）；
4. 换设备对比：把手机 Wi-Fi 关掉只用一台 PC，看是否仍被踢——如果是，说明
   问题不在 TTL，而在认证方式（MAC 绑定 / 802.1X 会话）。

## 7. 边界

- 本方案基于**实测**，不同学校的检测策略不同，不保证通用；
- 改 MAC 是最后的手段，会破坏 OUI 一致性并可能触发准入系统的换机流程；
- **不要**用来做违规的事（转售、多户共享），本文仅讨论"一个宿舍、多台自己的设备"。

## 8. 相关仓库

- `campus-router-ttl`：完整脚本、`deploy_ttl.py`（paramiko 一键部署 + check/apply/verify）、
  `router-ttl.sh`、LuCI ipk。本仓库不重复维护。