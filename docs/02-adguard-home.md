# 03 · AdGuard Home 部署与运维

> AdGuard Home 装在 OpenWrt 上做 DNS 层过滤。不带 LuCI 前端，
> 管理界面在 `http://192.168.1.1:3000`。

## 1. 安装

```sh
opkg update
opkg install adguardhome
# 或从官方 release 下载 aarch64/arm64 版二进制放到 /usr/bin/AdGuardHome
```

> 注意：**`luci-app-adguardhome` 在官方源里不存在**。不要试图 `opkg install` 它，
> 只会报 "Unknown package"。管理全靠 Web 界面。

启动 / 自启：

```sh
/etc/init.d/adguardhome enable
/etc/init.d/adguardhome start
ps w | grep '[A]dGuardHome'
```

## 2. 端口规划

| 服务 | 端口 | 说明 |
|------|------|------|
| AdGuard DNS | 5333 | **不要用 53**，53 留给 dnsmasq（还要做 DHCP） |
| AdGuard Web | 3000 | 管理界面 |
| dnsmasq | 53 | 仅转发，不直接对外解析 |
| chinadns-ng | 15353 | 分流 |

修改端口：编辑 `/etc/adguardhome.yaml` 的 `dns.port` 与 `http.address`，
然后 `/etc/init.d/adguardhome restart`。

## 3. 接入 dnsmasq

```sh
uci delete dhcp.cfg01411c.server          # cfg01411c 是你的 dnsmasq section 名
uci add_list dhcp.cfg01411c.server='127.0.0.1#5333'
uci commit dhcp
/etc/init.d/dnsmasq restart
```

> section 名不一定是 `cfg01411c`，用 `uci show dhcp | grep '=dnsmasq'` 确认。

## 4. 上游 DNS

编辑 `/etc/adguardhome.yaml` 的 `dns.upstream_dns`：

```yaml
upstream_dns:
  - 127.0.0.1:15353          # 走 chinadns 分流
  - [/lan/]127.0.0.1:53      # 内网域名交给 dnsmasq（注意：端口要和 dnsmasq 实际端口一致）
  - [/OpenWRT/]127.0.0.1:53
```

**最常见的坑**：把 `[/lan/]` 的端口写成 dnsmasq 的旧端口（比如把 dnsmasq 从 5335
挪回 53 之后忘了改），结果内网域名解析走空，或者形成环。

改完必须校验：

```sh
/usr/bin/AdGuardHome -c /etc/adguardhome.yaml --check-config
```

报错会直接指出 yaml 语法问题（缩进、重复键）。**不要用 sed 直接改 yaml**，
路径里有 `\/` 转义，极易改出重复的 `enabled: true` 导致启动失败 → 全网断 DNS。

## 5. 密码重置（无 Web 时的唯一办法）

Web 界面进不去、或者忘了密码：

```sh
# 1) 停服务
/etc/init.d/adguardhome stop

# 2) 用 bcrypt 生成哈希（路由器上一般有 python3；没有就用本机生成后粘贴）
python3 -c 'import bcrypt,sys; print(bcrypt.hashpw(b"YourNewPassword", bcrypt.gensalt(rounds=10)).decode())'

# 3) 编辑 /etc/adguardhome.yaml
#    把 users: 下面的 password: 换成上面输出的 $2y$10$... 整行
#    注意：yaml 里只有一个 users[0]，不要保留旧的 hash 行

# 4) 启动
/etc/init.d/adguardhome start
```

验证：

```sh
curl -s -o /dev/null -w '%{http_code}\n' -u admin:YourNewPassword http://127.0.0.1:3000/control/status
# 200 = 成功， 302/403 = 密码不对
```

> AdGuard 有登录失败锁定：连续输错 5 次会 `auth: blocked for 15m`，只能等或重启服务。

## 6. 过滤列表

在 Web → Filters → DNS blocklists 添加，或直接改 yaml：

```yaml
filters:
  - enabled: true
    name: AdGuard DNS filter
    url: https://adguardteam.github.io/HostlistsRegistry/assets/filter_1.txt
  - enabled: true
    name: URLhaus
    url: https://adguardteam.github.io/HostlistsRegistry/assets/filter_16.txt
```

推荐组合（体积小、误杀低）：AdGuard DNS filter + URLhaus + Phishing Army。
不要一次加十几个列表，路由器内存和加载时间都扛不住。

误杀放行：Web → Filters → Custom filtering rules：

```
@@||example.com^
```

## 7. 查询日志与统计

```sh
# 日志是 JSONL，一行一条
tail -n 20 /var/lib/adguardhome/data/querylog.json

# 关键字段：T(QH) 域名, IP 客户端, Result{Rules,Reason,IsFiltered}
```

统计数据库 `stats.db` 不是标准 SQLite（bbolt 格式），**不能** 用 `sqlite3` 读。
要看统计请用 Web 界面或 `curl http://127.0.0.1:3000/control/stats`。

## 8. 故障演练：AdGuard 挂了怎么办

| 症状 | 原因 | 处理 |
|------|------|------|
| 全屋断网（能 ping 通 IP，解析不了域名） | AdGuard 进程挂了，dnsmasq 仍指向 5333 | `ps w \| grep AdGuard` → 重启；确认端口 |
| 只有内网域名解析不了 | `[/lan/]` 端口错了 | 改成 dnsmasq 实际端口 |
| 开机后没网，手动重启就好 | dnsmasq 比 AdGuard 先起 | AdGuard 的 init 脚本里加 `START=19` 或 dnsmasq 加 `START=20` |
| 修改 yaml 后起不来 | yaml 重复键 / 缩进错 | `--check-config` |

**保险做法**：在 dnsmasq 的 `server` 列表里，AdGuard 之后追加一个外部 DNS：

```sh
uci add_list dhcp.cfg01411c.server='223.5.5.5'
```

这样 AdGuard 挂掉时，查询会回落到 223.5.5.5（代价是失去广告过滤，但不断网）。

## 9. 卸载 / 回滚

```sh
uci delete dhcp.cfg01411c.server
uci commit dhcp
/etc/init.d/adguardhome stop
/etc/init.d/adguardhome disable
opkg remove adguardhome
/etc/init.d/dnsmasq restart
```