# 05 · 故障排查与恢复

> 这个文件记的是**真实发生过的断网事故**，以及每次是怎么爬出来的。
> 顺序 = 发生顺序。

## 0. 万能三步

```sh
# 1) 路由器自己能不能上网（绕开一切代理/DNS）
ping -c2 223.5.5.5
# 2) DNS 是否分层健康
nslookup www.baidu.com 127.0.0.1        # dnsmasq
nslookup www.baidu.com 127.0.0.1#5333   # AdGuard
nslookup www.baidu.com 127.0.0.1#15353  # chinadns
# 3) 代理是否通
curl -x socks5h://127.0.0.1:1070 -s -o /dev/null -w '%{http_code}\n' https://www.google.com
```

哪一层先挂，就从那一层往上修。**不要**一上来就 `reboot`——重启会让
`/tmp` 下的生成配置全部重来，可能导致同一故障复现甚至叠加。

---

## 事故 1：改了 DNS 端口，全家断网

**现象**：能 ping 通 IP，所有域名解析超时。

**原因**：把 dnsmasq 挪到 5335 端口让 AdGuard 占 53，但防火墙里还留着
旧的 `nat PREROUTING --dport 53 -j REDIRECT --to-ports 53` 自环规则。
客户端查 53 被重定向到 53，而 dnsmasq 已经不在 53 上了。

**恢复**：

```sh
iptables -t nat -D PREROUTING -p udp --dport 53 -j REDIRECT --to-ports 53
iptables -t nat -D PREROUTING -p tcp --dport 53 -j REDIRECT --to-ports 53
uci set dhcp.<tag>.port='53'; uci commit dhcp; /etc/init.d/dnsmasq restart
```

**教训**：不要为了"让 AdGuard 占 53"去搬 dnsmasq。AdGuard 用 5333，
dnsmasq 永远留在 53，对客户端零感知。

---

## 事故 2：AdGuard 起不来 → 整个网络没 DNS

**现象**：`/etc/init.d/adguardhome start` 后立刻退出，`ps` 里看不到进程。

**原因**：用 sed 改 yaml 时，把一段 `enabled: true` 复制成了两行，
yaml 解析失败；而 dnsmasq 仍然把查询转发到 5333。

**恢复**：

```sh
/usr/bin/AdGuardHome -c /etc/adguardhome.yaml --check-config   # 会明确报哪一行错
vi /etc/adguardhome.yaml                                       # 删掉重复键
/etc/init.d/adguardhome start
```

**教训**：
1. 改 yaml **永远**先 `--check-config`；
2. dnsmasq 的 `server` 列表里留一个外部 DNS 当回退（见 [02](02-adguard-home.md) §8）；
3. 不要用 sed 改含 `/` 的 URL 行（`\/` 转义会把 yaml 改坏）。

---

## 事故 3：chinadns 自环，Google 打不开

**现象**：国内网站正常，Google / YouTube 超时；`/tmp/etc/passwall/acl/default/chinadns_ng.conf`
里 `china-dns 127.0.0.1#15353`（指向自己）。

**原因**：PassWall 的 `direct_dns` 默认为空时，会从 dnsmasq 的上游列表里取第一项，
而那一项正好是我们为了接 AdGuard 加的 `127.0.0.1#5333` / `#15353`。
每次 `/etc/init.d/passwall restart` 都重新生成这个文件。

**恢复**：

```sh
uci set passwall.@global[0].direct_dns='223.5.5.5,119.29.29.29'
uci set passwall.@global[0].direct_dns_mode='udp'
uci commit passwall
/etc/init.d/passwall restart
head -5 /tmp/etc/passwall/acl/default/chinadns_ng.conf   # 确认 china-dns 是外部 IP
```

**教训**：`/tmp/etc/passwall/**` 下的文件都是**生成物**，手改无效，
必须改 UCI 让生成器产出正确的值。

---

## 事故 4：代理节点"用着好好的突然就废了"

**现象**：PassWall 显示节点运行，但 `curl -x socks5h://127.0.0.1:1070` 报
`error:0A000126:SSL routines::unexpected eof while reading`；
sing-box 日志 `read tcp ...-><节点IP>:443: connection reset by peer`。

**原因**（两种，要分清）：
1. **节点真的挂了**——服务端主动断 TCP。`openssl s_client -connect <ip>:443 -servername <sni>`
   会看到 `write:errno=104`；
2. **sing-box 解析不了节点域名**——节点填的是域名，解析又依赖刚坏掉的 DNS 链（鸡生蛋）。

**判定**：

```sh
openssl s_client -connect <节点IP>:443 -servername <SNI> </dev/null 2>&1 | head -20
# 有证书链 = 服务端活着；connection reset = 服务端拒绝
nslookup <节点域名> 223.5.5.5
nslookup <节点域名> 127.0.0.1     # 两次结果不同 = CDN/GeoDNS，要钉死
```

**恢复**：

```sh
# (a) 切到活着的节点
uci set passwall.@global[0].tcp_node='<另一个节点>'
uci set passwall.@global[0].udp_node='<另一个节点>'
uci commit passwall && /etc/init.d/passwall restart

# (b) 把节点域名钉到 /etc/hosts，sing-box 不再需要 DNS 引导
echo '<节点IP> <节点域名>' >> /etc/hosts

# (c) 用 IP 查域名时得到多个结果，就选 openssl 验证通过的那个
```

**教训**：代理节点的域名解析是**整条链最先被卡住**的一环。
在能连通之前，先用 `/etc/hosts` 把节点钉死，再谈 DNS 分流。

---

## 事故 5：dropbear 加了 Interface 起不来 → 彻底失联

**现象**：`uci add_list dropbear.@dropbear[0].Interface='tailscale0'` 之后，
SSH 完全连不上，**重启也没用**（配置持久化了）。

**原因**：dropbear 的 init 脚本在多网卡绑定时有 bug，列表里出现一个不存在的
接口就整个守护进程不启动。

**恢复**（只能物理接触或走别的通道）：

- 如果 ttyd 还开着：浏览器打开 `http://192.168.1.1:7681` 直接粘贴
  ```sh
  uci del_list dropbear.@dropbear[0].Interface='tailscale0'
  uci commit dropbear
  /etc/init.d/dropbear restart
  ```
- 否则接显示器/串口，或长按复位。

**教训**：**永远不要**动 dropbear 的 `Interface` 列表。需要"只在某些接口监听"
就用防火墙的 `zone` 规则，别去改守护进程的绑定。

---

## 事故 6：Tailscale 的 uhttpd 绑定没生效

**现象**：`uci set uhttpd.main.interface='tailscale0'` 后，tailnet 内访问不通。

**原因**：uhttpd 的 `interface` 选项在部分构建里是**静默失败**的。

**修复**：直接写地址

```sh
uci add_list uhttpd.main.listen_http='<tailnet IP>:80'
uci add_list uhttpd.main.listen_https='<tailnet IP>:443'
uci commit uhttpd && /etc/init.d/uhttpd restart
```

并在 `rc.local` 里加一个开机脚本，等 tailscale 起来后再重启 uhttpd。

---

## 事故 7：连续改了一堆东西，不知道是哪一步断的

**教训**（最重要的一条）：

1. 改之前先想清楚**回滚命令**；
2. 一次只动一层，动完立刻验证（§0 三步）；
3. 涉及 DNS 的改动，**永远保持至少一条能上网的路径**，
   哪怕临时把 dnsmasq 指回 `223.5.5.5`；
4. 失联后不要急着重启——先想"还有哪个入口能进来"（SSH / ttyd / LuCI / 局域网 DHCP 里的 IP）。

## 附：一键自检脚本

`scripts/diag.sh` 会按 §0 的顺序跑一遍，并输出每一层的实际监听与上游配置：

```sh
scp scripts/diag.sh root@192.168.1.1:/tmp/ && ssh root@192.168.1.1 'sh /tmp/diag.sh'
```