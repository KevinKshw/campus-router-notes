#!/bin/sh
# backup.sh — 只备份"配置"，不备份密钥/密码
# 用法: sh scripts/backup.sh [输出目录，默认 ./backup-YYYYmmdd-HHMM]
# 在路由器上执行（或 scp 上去执行）。产物里含有 uuid / 密码，务必不要提交到公开仓库。

set -e
OUT="${1:-/tmp/router-backup-$(date +%Y%m%d-%H%M)}"
mkdir -p "$OUT"

# 1. 全部 UCI 配置（文本，可 diff）
for c in /etc/config/*; do
    uci export "$(basename "$c")" > "$OUT/uci-$(basename "$c").txt" 2>/dev/null || true
done

# 2. 自定义脚本与开机钩子
for f in /etc/rc.local \
         /etc/init.d/ttlfix /etc/init.d/devlimit /etc/init.d/adguardhome \
         /etc/hotplug.d/iface/* \
         /etc/nft.d/*.nft \
         /usr/sbin/devlimit \
         /etc/crontabs/root; do
    [ -f "$f" ] && { mkdir -p "$OUT/files$(dirname "$f")"; cp "$f" "$OUT/files$f"; }
done

# 3. LuCI 自建页面
mkdir -p "$OUT/files/www/luci-static/resources/view"
[ -f /www/luci-static/resources/view/devlimit.js ] && \
    cp /www/luci-static/resources/view/devlimit.js "$OUT/files/www/luci-static/resources/view/"

# 4. 软件包清单
opkg list-installed > "$OUT/opkg-installed.txt" 2>/dev/null || true

# 5. 当前运行态（诊断用，不是配置）
{
    echo "### date";   date
    echo "### uptime"; uptime
    echo "### listen"; netstat -lntup 2>/dev/null
    echo "### nft";    nft list ruleset 2>/dev/null
    echo "### routes"; ip route
} > "$OUT/runtime.txt" 2>/dev/null || true

tar -czf "$OUT.tar.gz" -C "$(dirname "$OUT")" "$(basename "$OUT")"
echo "已生成: $OUT.tar.gz"
echo
echo "⚠️  包内可能含敏感信息（PassWall uuid/password、Wi-Fi 密码、/etc/hosts）。"
echo "   放到公开仓库前请先运行: sh scripts/restore.sh sanitize <文件>"