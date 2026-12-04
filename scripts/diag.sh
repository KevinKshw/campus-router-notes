#!/bin/sh
# diag.sh — 分层 DNS / 代理自检，按 上游←下游 的顺序逐层探测
# 用法: scp scripts/diag.sh root@192.168.1.1:/tmp/ && ssh root@192.168.1.1 'sh /tmp/diag.sh'
# 全部只读，不修改任何配置。

GW=192.168.1.1
TEST_CN=www.baidu.com
TEST_EN=www.google.com
TEST_AD=ads.doubleclick.net

ok()   { printf '  \033[32m[OK]\033[0m   %s\n' "$*"; }
bad()  { printf '  \033[31m[FAIL]\033[0m %s\n' "$*"; }
info() { printf '         %s\n' "$*"; }

echo "===== 1. 基础连通 ====="
if ping -c 2 -W 2 223.5.5.5 >/dev/null 2>&1; then ok "WAN 可达 (ping 223.5.5.5)"; else bad "WAN 不可达"; fi
if ping -c 2 -W 2 $GW >/dev/null 2>&1; then ok "LAN 网关可达"; else bad "LAN 网关不可达"; fi

echo
echo "===== 2. DNS 分层 ====="
for ep in "127.0.0.1" "127.0.0.1#5333" "127.0.0.1#15353"; do
  r=$(nslookup $TEST_CN $ep 2>&1)
  if echo "$r" | grep -q 'Address.*[0-9]\+\.[0-9]\+\.[0-9]\+\.[0-9]'; then
    ok "国内域名 @$ep"
  else
    bad "国内域名 @$ep"
    info "$(echo "$r" | tail -n 2 | tr '\n' ' ')"
  fi
done

r=$(nslookup $TEST_EN 127.0.0.1 2>&1)
if echo "$r" | grep -q 'Address.*[0-9]\+\.[0-9]\+\.[0-9]\+\.[0-9]'; then
  ok "国外域名 @dnsmasq"
else
  bad "国外域名 @dnsmasq"
fi

r=$(nslookup $TEST_AD 127.0.0.1 2>&1)
if echo "$r" | grep -qi 'NXDOMAIN\|0\.0\.0\.0\|127\.0\.0\.1'; then
  ok "广告域名被拦截 ($TEST_AD)"
else
  bad "广告域名未被拦截 —— AdGuard 过滤可能未生效"
fi

echo
echo "===== 3. 监听状态 ====="
info "53/5333/15353 端口监听:"
netstat -lnup 2>/dev/null | grep -E ':(53|5333|15353)\b' | sed 's/^/         /'
netstat -lntp 2>/dev/null | grep -E ':(53|5333|15353|3000|1041)\b' | sed 's/^/         /'

for p in 53 5333 15353; do
  if netstat -lnup 2>/dev/null | grep -q "0.0.0.0:$p \|192.168.1.1:$p \|127.0.0.1:$p "; then
    ok "端口 $p 有 IPv4 监听"
  else
    bad "端口 $p 无 IPv4 监听（可能只剩 ::: 的 IPv6 socket，IPv4 查询会超时）"
  fi
done

echo
echo "===== 4. 进程 ====="
for pat in dnsmasq AdGuardHome chinadns sing-box; do
  pid=$(pidof $pat 2>/dev/null)
  if [ -n "$pid" ]; then ok "$pat (pid $pid)"; else bad "$pat 未运行"; fi
done

echo
echo "===== 5. 上游配置 ====="
info "dnsmasq server 列表:"
uci show dhcp 2>/dev/null | grep '\.server=' | sed 's/^/         /'
info "AdGuard upstream:"
grep -A6 'upstream_dns' /etc/adguardhome.yaml 2>/dev/null | sed 's/^/         /'
info "chinadns-ng 生成配置:"
for f in /tmp/etc/passwall/acl/*/chinadns_ng.conf; do
  [ -f "$f" ] && { echo "         --- $f"; head -6 "$f" | sed 's/^/         /'; }
done
info "PassWall direct_dns:"
uci show passwall 2>/dev/null | grep -E 'direct_dns' | sed 's/^/         /'

echo
echo "===== 6. 环路检测 ====="
if grep -rqs '127\.0\.0\.1#15353' /tmp/etc/passwall/acl/*/chinadns_ng.conf 2>/dev/null; then
  bad "chinadns 上游指向自己 (127.0.0.1#15353) —— 自环！"
elif grep -rqs 'china-dns 127\.0\.0\.1#5333' /tmp/etc/passwall/acl/*/chinadns_ng.conf 2>/dev/null; then
  bad "chinadns 上游指向 AdGuard (127.0.0.1#5333) —— 与 AdGuard→chinadns 形成环！"
else
  ok "未检测到 DNS 环路"
fi

echo
echo "===== 7. 代理出站 ====="
code=$(curl -x socks5h://127.0.0.1:1070 -s -m 12 -o /dev/null -w '%{http_code}' https://www.google.com 2>/dev/null)
case "$code" in
  200|204|301|302|303) ok "socks5h://127.0.0.1:1070 → $code" ;;
  ""|000) bad "socks5h://127.0.0.1:1070 连接失败（节点挂了或 sing-box 没起来）" ;;
  *) bad "socks5h://127.0.0.1:1070 → HTTP $code" ;;
esac

echo
echo "===== 8. 节点域名解析一致性 ====="
# 需要自己替换为实际节点域名
# for d in node1.example.com node2.example.com; do
#   a=$(nslookup $d 223.5.5.5 2>/dev/null | awk '/^Address/ && !/#/ {print $NF; exit}')
#   b=$(nslookup $d 127.0.0.1 2>/dev/null | awk '/^Address/ && !/#/ {print $NF; exit}')
#   [ "$a" = "$b" ] && ok "$d: $a" || bad "$d 解析不一致: $a vs $b（需钉 /etc/hosts）"
# done
info "（取消 scripts/diag.sh 中第 8 节的注释并填入节点域名后可自动检查）"

echo
echo "完成。若有 FAIL，请对照 docs/05-troubleshooting.md 处理。"