#!/bin/bash
# Remove split-net routes, daemon, managed hosts, and restore DNS if we changed it.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "需要管理员权限。请双击「一键卸载-Mac.command」，或在终端运行 sudo。"
  exit 1
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
STATE_DIR="/usr/local/var/split-net"
HOSTS="/etc/hosts"
MARKER_BEGIN="# >>> split-net"
MARKER_END="# <<< split-net"
LEGACY_PLIST="/Library/LaunchDaemons/local.china-direct.plist"
NEW_PLIST="/Library/LaunchDaemons/local.split-net.plist"

echo "======== 正在卸载 split-net ========"

if [ -f "$NEW_PLIST" ]; then
  launchctl bootout system "$NEW_PLIST" >/dev/null 2>&1 || true
fi
if [ -f "$LEGACY_PLIST" ]; then
  launchctl bootout system "$LEGACY_PLIST" >/dev/null 2>&1 || true
fi

if [ -x /usr/local/bin/split-net-direct ]; then
  /usr/local/bin/split-net-direct remove || true
elif [ -x /usr/local/bin/china-direct ]; then
  /usr/local/bin/china-direct remove || true
fi

rm -f "$NEW_PLIST" "$LEGACY_PLIST"
rm -f /usr/local/bin/split-net-direct /usr/local/bin/china-direct
rm -rf "/Library/Application Support/split-net" "/Library/Application Support/china-direct"

# Remove managed hosts block only.
if [ -f "$HOSTS" ]; then
  python3 - "$HOSTS" "$MARKER_BEGIN" "$MARKER_END" <<'PY'
import re, sys
from pathlib import Path
path, begin, end = sys.argv[1:4]
text = Path(path).read_text(encoding="utf-8", errors="replace")
pattern = re.compile(re.escape(begin) + r".*?" + re.escape(end) + r"\n?", re.S)
new = pattern.sub("", text).rstrip() + "\n"
Path(path).write_text(new, encoding="utf-8")
print("已移除 split-net 管理的 hosts 条目，其它内容保留。")
PY
fi

# Restore DNS from last backup, if present.
if [ -L "$STATE_DIR/dns.last-backup" ] || [ -f "$STATE_DIR/dns.last-backup" ]; then
  while IFS=$'\t' read -r svc rest; do
    [ -z "$svc" ] && continue
    # If original was automatic / empty, restore empty (DHCP).
    if echo "$rest" | grep -qi "aren't any DNS Servers\|there aren't"; then
      networksetup -setdnsservers "$svc" Empty
      echo "已将「$svc」的 DNS 恢复为自动获取"
    else
      servers=$(echo "$rest" | awk '{for(i=1;i<=NF;i++) if ($i ~ /^[0-9.]+$/) print $i}')
      if [ -n "$servers" ]; then
        # shellcheck disable=SC2086
        networksetup -setdnsservers "$svc" $servers
        echo "已将「$svc」的 DNS 恢复为 $servers"
      fi
    fi
  done < "$STATE_DIR/dns.last-backup"
fi

dscacheutil -flushcache >/dev/null 2>&1 || true
killall -9 mDNSResponder >/dev/null 2>&1 || true
killall -9 mDNSResponderHelper >/dev/null 2>&1 || true

# Keep backups, drop live state.
rm -f /usr/local/var/split-net/gateway /var/run/split-net.lockdir/pid
rm -rf /var/run/split-net.lockdir /usr/local/var/china-direct

echo "卸载完成。hosts 备份仍在 $STATE_DIR/backups（如有）。"
