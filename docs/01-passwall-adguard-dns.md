# 02 · PassWall + AdGuard Home 的分流 DNS 链路

> 本文记录一套"国内分流 + 广告过滤 + 代理 DNS 引导"的完整 DNS 架构，以及踩过的坑。
> 所有 IP / 域名 / 密码均为占位符，请替换成自己的。

## 1. 最终链路

```
客户端
  │  UDP/TCP 53
  ▼
dnsmasq          127.0.0.1:53  /  192.168.1.1:53     ← 同时负责 DHCP
  │  server=127.0.0.1#5333
  ▼
AdGuard Home     0.0.0.0:5333                         ← 广告 / 恶意域名拦截，查询日志
  │  upstream = 127.0.0.1:15353
  ▼
chinadns-ng      :::15353                             ← 国内 / 国外分流
  ├── china-dns  → 223.5.5.5, 119.29.29.29            ← 国内域名，直连
  └── trust-dns  → tcp://1.1.1.1#53                   ← 国外域名，被 PassWall 透明代理
```

三者的职责不要混：

| 组件 | 只做一件事 | 常见错误 |
|------|-----------|---------|
| dnsmasq | DHCP + 把查询转给 AdGuard | 被 PassWall 改写后绑不上 IPv4 |
| AdGuard Home | 过滤 + 统计 | upstream 指回 chinadns，与下一条形成环 |
| chinadns-ng | 分国内外 | `china-dns` 指回 AdGuard 或指自己 |

## 2. 环路的成因（本项目的核心坑）

PassWall 在 `start_dns()` 里这样决定 `china-dns` 的上游：

```sh
# /usr/share/passwall/app.sh  (约 1438 行)
local china_ng_local_dns=$(IFS=','; set -- $LOCAL_DNS;
    [ "${1%%[#:]*}" = "127.0.0.1" ] && echo "$1" || ([ -n "$2" ] && echo "$*" || echo "$1"))
```

再往下（约 1450-1460 行），当 `direct_dns_mode=tcp` 时：

```sh
china_ng_local_dns="tcp://${DIRECT_DNS}"
```

而 `direct_dns` / `direct_dns_mode` 在 UCI 里 **默认是空的**。空值时 PassWall 回落到
"从 dnsmasq 的 `server=` 列表里取第一项"——也就是我们为了让 AdGuard 接管的
`127.0.0.1#5333`，甚至 `127.0.0.1#15353`（chinadns 自己）。

于是每次 `/etc/init.d/passwall restart` 都会重新生成：

```conf
# /tmp/etc/passwall/acl/default/chinadns_ng.conf
china-dns 127.0.0.1#15353      ← 指向自己，无限递归 → 所有查询超时
```

**手动 sed 改这个文件没用**，它在每次重启时都会被覆盖。
正确做法是把上游写进 UCI，让生成器有明确的输入：

```sh
uci set passwall.@global[0].direct_dns='223.5.5.5,119.29.29.29'
uci set passwall.@global[0].direct_dns_mode='udp'
uci commit passwall
/etc/init.d/passwall restart
head -5 /tmp/etc/passwall/acl/default/chinadns_ng.conf
# bind-addr ::
# bind-port 15353
# china-dns 223.5.5.5,119.29.29.29   ← 正确
```

> `china-dns` 多地址用逗号分隔，`_dns_local` 会原样透传。

## 3. bind-addr 的 IPv4 陷阱

PassWall 生成的是 `bind-addr ::`。某些 chinadns-ng 构建在 `::` 上只开 IPv6 socket
（`netstat -lnup` 里显示 `:::15353` 但 IPv4 查询全部超时），而此时 AdGuard 的
upstream 写的是 `127.0.0.1:15353`，于是整条链断掉。

排查：

```sh
netstat -lnup | grep 15353     # 看是 0.0.0.0:15353 还是 :::15353
nslookup www.baidu.com 127.0.0.1#15353
```

如果只有 IPv6，把配置改成 `bind-addr 0.0.0.0`。但注意：**这是生成文件，重启会丢**。
稳妥的写法是让上游走 IPv6 回环（`[::1]:15353`），或在 AdGuard 里直接写
`tcp://[::1]:15353`，让 socket 家族一致。

## 4. "鸡生蛋"：sing-box 解析不了代理服务器域名

sing-box 启动时要解析代理节点的域名，而解析依赖的就是上面这条链。
如果链本身坏了（比如第一次部署时 DNS 还没通），sing-box 会一直起不来，
表现为：

```
ERROR connection: open connection to 34.1.2.3:443 using outbound/trojan[...]:
read tcp 192.168.0.2:xxxxx->203.0.113.10:443: connection reset by peer
```

注意这里的 `connection reset by peer` **不一定是节点挂了**——也可能是 sing-box
根本没连上，或者 SNI 不对。判断方法：

```sh
# 1) 节点端口是否通
openssl s_client -connect 203.0.113.10:443 -servername node.example.com
#    CONNECTED(00000003) + 有证书 = 服务端活着
#    write:errno=104      = 服务端主动断开（可能封了你的 IP）

# 2) 用国内 DNS 查节点真实 IP，和本地解析结果对比
nslookup node.example.com 223.5.5.5
nslookup node.example.com 127.0.0.1
```

**解决**：把代理节点域名钉死到 `/etc/hosts`，让 sing-box 不依赖 DNS 引导。

```sh
# /etc/hosts （示例）
203.0.113.10  node-a.example.com
198.51.100.7  node-b.example.com
```

> 代价：机场换 IP 后要手动更新。更适合的长期方案是在 PassWall 里给节点填 IP，
> 或用 DoH（`https://1.1.1.1/dns-query`）作为 `direct_dns`，走 443 端口绕过 53 封锁。

## 5. dnsmasq 绑定丢失

PassWall 以 `dns_redirect=0` 运行时，不会接管主 dnsmasq，但会在某些路径下
重写 `/var/etc/dnsmasq.conf.<tag>`。如果出现：

```sh
netstat -lnup | grep ':53\b'
# 只剩 ::1:53 / fe80::...:53，没有 127.0.0.1:53 和 192.168.1.1:53
```

说明 `bind-dynamic` 只绑到了 IPv6。重启 dnsmasq 即可恢复：

```sh
/etc/init.d/dnsmasq restart
netstat -lnup | grep ':53\b'
```

如果反复出现，检查 `/tmp/etc/passwall/` 下是否有残留的 dnsmasq 配置片段，
以及 UCI 里 `dhcp.<tag>.interface` 是否包含 `br-lan`。

## 6. 验证清单

```sh
# 国内域名
nslookup www.baidu.com 127.0.0.1          # 应返回 IP
# 国外域名
nslookup www.google.com 127.0.0.1         # 应返回 IP（末行 No answer 是 IPv6 干扰，可忽略）
# 广告域名
nslookup ads.doubleclick.net 127.0.0.1    # 应 NXDOMAIN
# 代理本身
curl -x socks5h://127.0.0.1:1070 -s -o /dev/null -w '%{http_code}\n' https://www.google.com
# 应为 200
```

## 7. 回滚

```sh
uci delete passwall.@global[0].direct_dns
uci delete passwall.@global[0].direct_dns_mode
uci commit passwall
/etc/init.d/passwall restart
```

再把 dnsmasq 的 `server` 列表里的 `127.0.0.1#5333` 去掉，恢复默认上游。