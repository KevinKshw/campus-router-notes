#!/bin/sh
# restore.sh — 从 backup.sh 的产物恢复配置，或做脱敏
# 用法:
#   sh scripts/restore.sh restore  /tmp/router-backup-xxxx.tar.gz   # 恢复 UCI（不含自定义脚本）
#   sh scripts/restore.sh sanitize /path/to/uci-passwall.txt        # 脱敏后输出到 stdout
#
# 恢复前请自行备份当前状态！恢复会 uci import 并重启相关服务。

set -e
MODE="$1"; SRC="$2"
[ -z "$MODE" ] || [ -z "$SRC" ] && { sed -n '2,9p' "$0"; exit 1; }

TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

case "$MODE" in
restore)
    tar -xzf "$SRC" -C "$TMP"
    D=$(find "$TMP" -maxdepth 2 -name 'uci-*.txt' | head -n1 | xargs dirname)
    [ -z "$D" ] && { echo "包里没有找 uci-*.txt"; exit 1; }

    # 先停掉会自动重写配置的服务
    /etc/init.d/passwall stop 2>/dev/null || true

    for f in "$D"/uci-*.txt; do
        name=$(basename "$f" .txt | sed 's/^uci-//')
        [ -f "/etc/config/$name" ] || continue   # 只恢复该固件上存在的包
        echo "→ import $name"
        uci import "$name" < "$f"
    done

    uci commit
    echo
    echo "恢复完成。建议依次:"
    echo "  /etc/init.d/network restart"
    echo "  /etc/init.d/dnsmasq restart"
    echo "  /etc/init.d/adguardhome restart"
    echo "  /etc/init.d/passwall start"
    echo "  /etc/init.d/firewall reload"
    echo "  sh scripts/diag.sh"
    ;;

sanitize)
    sed -E \
        -e "s/(option (password|key|psk|secret|uuid|token|auth)[[:space:]]+'?)[^']*'?/\1<REDACTED>'/g" \
        -e "s/(uuid:?[[:space:]]*)[0-9a-f]{8}-[0-9a-f-]{27}/\1<REDACTED>/g" \
        -e "s#(https?://)[A-Za-z0-9._-]+(/dns-query)?#\1dns.example.com\2#g" \
        -e "s/\b([0-9]{1,3}\.){3}[0-9]{1,3}\b/<IP>/g" \
        -e "s/([0-9a-f]{2}:){5}[0-9a-f]{2}/<MAC>/g" \
        -e "s/[A-Za-z0-9._-]+\.(provider-a|provider-b|provider-c)\.[a-z]+/node.example.com/g" \
        "$SRC"
    ;;

*)
    echo "未知模式: $MODE（restore | sanitize）"; exit 1 ;;
esac