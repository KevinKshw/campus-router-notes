# 03 · devlimit：按设备硬限速（自研 LuCI 插件）

> 室友蹭网把带宽占满，需要一个"选设备、填数字、立刻生效"的限速；
> 但 OpenWrt 官方源里没有现成的（`staled`、`simple-qos`、`wondershaper` 全都不存在），
> `tc police` 在 cake 队列下又不起作用。最后用 **nftables limit burst + drop** 实现。

## 1. 原理

在 `forward` 链（优先级 0）上，对目标设备的 IP 打两条规则：

```nft
ip daddr 192.168.1.100 limit rate 20mbytes/second burst 2mbytes accept
ip daddr 192.168.1.100 drop
```

TOKEN 桶的硬上限：平均 20 MB/s，允许最多 ~2 MB 的突发。
上传方向把 `daddr` 换成 `saddr`、速率换成 4 MB/s。

**为什么不用 tc**：

- egress police 管不住从 WAN 进 br-lan 的流量（方向反了）；
- 挂到 `ifb` 上做 ingress，内核 `tc` 一直报 `RTNETLINK answers: Invalid argument`；
- nft 的方案在 NSS 关闭时实测有效（单流 22 MB/s → 20 MB/s，时延只涨 2.5 ms）。

## 2. 坑：ECM/NSS 硬件加速会绕过 nft

IPQ60xx 的 ECM（NSS 前端 offload）让转发走硬件，**nft 规则根本看不到包**，
限速完全不生效。所以插件在"有任何规则生效"时先关掉 IPv4 offload：

```sh
echo 1 > /sys/kernel/debug/ecm/front_end_ipv4_stop   # 有规则时
echo 0 > /sys/kernel/debug/ecm/front_end_ipv4_stop   # 无规则时恢复
```

代价：关掉 offload 后整机转发走 CPU，千兆跑不满（实测 ~600 MB/s）。
所以规则要**用完就删**，不要长期挂着。

## 3. 安装

```sh
# 本机
scp -r plugins/luci-app-devlimit/root/* root@192.168.1.1:/
# 路由器
chmod +x /usr/sbin/devlimit /etc/init.d/devlimit
/etc/init.d/devlimit enable
/etc/init.d/devlimit start
# 清 LuCI 缓存
rm -rf /tmp/luci-indexcache /tmp/luci-modulecache
```

之后在 LuCI：**网络 → 设备限速**。

## 4. 配置文件

`/etc/config/devlimit`：

```
config global 'global'
	option enabled '1'

config rule 'example'
	option name 'guest'
	option ip '192.168.1.100'
	option down_mbps '20'
	option up_mbps '4'
	option enabled '1'
```

> 字段名叫 `_mbps` 但单位是 **MB/s**（乘 8 才是 Mbps）。这是历史遗留，别改，
> 改了要同步改 `devlimit` 和 `devlimit.js` 两处。

## 5. 命令行

```sh
/usr/sbin/devlimit apply     # 按配置重建规则（LuCI 保存时自动调用）
/usr/sbin/devlimit status    # active / inactive + 条目数 + 当前 ECM 状态 + 规则
/usr/sbin/devlimit stop      # 清空所有规则并恢复 ECM
```

## 6. LuCI 页面的两个坑

**设备下拉框为空**：`luci-rpc.getHostHints` 返回的结构是
`{ "<mac>": { "name": "...", "ipaddrs": ["192.168.1.100"] } }`，
**没有** `ipaddr` 字段。正确写法：

```js
var ip = h.ipaddr || (h.ipaddrs && h.ipaddrs.length ? h.ipaddrs[0] : null);
```

**看不到新加的条目**：这是 rpcd ACL 的问题，`acl.d/luci-app-devlimit.json` 里
必须同时给 `uci` 的 read/write 和 `/usr/sbin/devlimit` 的 exec 权限，
**保存后要浏览器 Ctrl+F5** 清掉前端的 `uci.state` 缓存。

## 7. ubus 无 cookie 的坑

如果你用脚本模拟登录来测 LuCI 页面（wget 带 cookie），注意：
**ubus 的 sid 不能用 cookie 方式**，必须是 `ubus call session login` 拿到 sid
再拼在 URL 里，否则永远 403。用 cookie-jar 的方式只能测静态页。

## 8. 卸载

```sh
/usr/sbin/devlimit stop
/etc/init.d/devlimit disable
rm -f /usr/sbin/devlimit /etc/init.d/devlimit /etc/config/devlimit
rm -f /www/luci-static/resources/view/devlimit.js
rm -f /usr/share/luci/menu.d/luci-app-devlimit.json
rm -f /usr/share/rpcd/acl.d/luci-app-devlimit.json
```