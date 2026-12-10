#!/bin/bash
# Apply split-net: AliDNS + managed hosts pins + China-direct routes.
set -euo pipefail

if [ "$(id -u)" -ne 0 ]; then
  echo "需要管理员权限。请双击「一键应用-Mac.command」，或在终端运行 sudo。"
  exit 1
fi

HERE="$(cd "$(dirname "$0")" && pwd)"
ROOT="$(cd "$HERE/../.." && pwd)"
PROFILE="${SPLIT_NET_PROFILE:-$ROOT/config/profile.json}"
PREFIX_SRC="$ROOT/data/cn-ipv4.txt"
BASE="/Library/Application Support/split-net"
STATE_DIR="/usr/local/var/split-net"
BACKUP_DIR="$STATE_DIR/backups"
HOSTS="/etc/hosts"
MARKER_BEGIN="# >>> split-net"
MARKER_END="# <<< split-net"
LEGACY_PLIST="/Library/LaunchDaemons/local.china-direct.plist"
NEW_PLIST="/Library/LaunchDaemons/local.split-net.plist"

if [ ! -f "$PROFILE" ] || [ ! -f "$PREFIX_SRC" ]; then
  echo "找不到配置文件，请保持整个 split-net 文件夹完整。当前目录: $ROOT"
  exit 1
fi

mkdir -p "$BASE" "$STATE_DIR" "$BACKUP_DIR"
STAMP=$(date '+%Y%m%d-%H%M%S')

echo "======== 正在应用 split-net $STAMP ========"

# --- backup hosts ---
cp "$HOSTS" "$BACKUP_DIR/hosts.$STAMP"
echo "已备份 hosts 到 $BACKUP_DIR/hosts.$STAMP"

# --- merge hosts from profile.json ---
/usr/bin/python3 - "$HOSTS" "$PROFILE" "$MARKER_BEGIN" "$MARKER_END" <<'PY'
import json, re, sys
from pathlib import Path

hosts_path, profile_path, begin, end = sys.argv[1:5]
text = Path(hosts_path).read_text(encoding="utf-8", errors="replace")
profile = json.loads(Path(profile_path).read_text(encoding="utf-8"))

managed_hosts = []
owned = set()
for group in profile.get("hosts_groups", []):
    managed_hosts.append(f"# {group.get('name') or group.get('id')}")
    for entry in group.get("entries", []):
        ip = entry["ip"].strip()
        host = entry["host"].strip().lower()
        managed_hosts.append(f"{ip}\t{host}")
        owned.add(host)

# Remove previous managed block.
pattern = re.compile(re.escape(begin) + r".*?" + re.escape(end) + r"\n?", re.S)
text = pattern.sub("", text)

# Also drop older comment-style pins and any leftover lines we now own.
legacy_headers = {
    "# chatgpt pinned addresses",
    "# muse pinned addresses",
    "# discord pinned addresses",
    "# google pinned addresses",
    "# x / twitter pinned addresses",
}
out_lines = []
skip_blank_after_legacy = False
for line in text.splitlines():
    stripped = line.strip()
    lower = stripped.lower()
    if lower in legacy_headers:
        skip_blank_after_legacy = True
        continue
    if skip_blank_after_legacy and stripped == "":
        skip_blank_after_legacy = False
        continue
    skip_blank_after_legacy = False
    if stripped and not stripped.startswith("#"):
        parts = stripped.split()
        if len(parts) >= 2 and parts[1].lower() in owned:
            continue
    out_lines.append(line)

body = "\n".join(out_lines).rstrip() + "\n\n"
block = begin + "\n# 由 split-net 管理，请勿手改这一段。卸载时会自动移除。\n"
block += "\n".join(managed_hosts) + "\n" + end + "\n"
Path(hosts_path).write_text(body + block, encoding="utf-8")
print(f"已写入 hosts：{sum(len(g.get('entries', [])) for g in profile.get('hosts_groups', []))} 条")
PY

# --- DNS: backup then set AliDNS on hardware services ---
/usr/bin/python3 -c "import json,sys; p=json.load(open(sys.argv[1])); sys.exit(0 if p.get('policy',{}).get('dns',{}).get('apply',True) else 1)" "$PROFILE" && APPLY_DNS=1 || APPLY_DNS=0
DNS1=$(/usr/bin/python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['policy']['dns']['servers'][0])" "$PROFILE")
DNS2=$(/usr/bin/python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['policy']['dns']['servers'][1])" "$PROFILE")

if [ "$APPLY_DNS" -eq 1 ]; then
  DNS_BACKUP="$BACKUP_DIR/dns.$STAMP.txt"
  : > "$DNS_BACKUP"
  # bash 3.2 + set -e can abort a while-read loop; DNS failures must not stop install.
  set +e
  networksetup -listallnetworkservices 2>/dev/null | tail -n +2 | sed 's/^*//' | while IFS= read -r svc; do
    [ -z "$svc" ] && continue
    info=$(networksetup -getinfo "$svc" 2>/dev/null)
    echo "$info" | grep -q "^IP address: [0-9]" || continue
    current=$(networksetup -getdnsservers "$svc" 2>/dev/null)
    printf '%s\t%s\n' "$svc" "$(echo "$current" | tr '\n' ' ')" >> "$DNS_BACKUP"
    if networksetup -setdnsservers "$svc" "$DNS1" "$DNS2"; then
      echo "Set DNS on $svc to $DNS1 $DNS2"
    else
      echo "WARN: failed to set DNS on $svc (already using $current)"
    fi
  done
  if [ -f "$DNS_BACKUP" ]; then
    cp "$DNS_BACKUP" "$STATE_DIR/dns.last-backup"
  fi
  set -e
fi

# --- stop and migrate older china-direct ---
if [ -f "$LEGACY_PLIST" ]; then
  launchctl bootout system "$LEGACY_PLIST" >/dev/null 2>&1 || true
  if [ -x /usr/local/bin/china-direct ]; then
    /usr/local/bin/china-direct remove >/dev/null 2>&1 || true
  fi
  rm -f "$LEGACY_PLIST" /usr/local/bin/china-direct
  rm -rf "/Library/Application Support/china-direct"
  echo "已迁移并移除旧的 china-direct"
fi

if [ -f "$NEW_PLIST" ]; then
  launchctl bootout system "$NEW_PLIST" >/dev/null 2>&1 || true
fi

# --- install daemon ---
cp "$PREFIX_SRC" "$BASE/cn-ipv4.txt"
cp "$HERE/split-net-direct" "$BASE/split-net-direct"
chmod 755 "$BASE/split-net-direct"
ln -sfn "$BASE/split-net-direct" /usr/local/bin/split-net-direct
cp "$HERE/local.split-net.plist" "$NEW_PLIST"
chmod 644 "$NEW_PLIST"

# --- flush DNS cache (HUP is not always enough) ---
dscacheutil -flushcache >/dev/null 2>&1 || true
killall -9 mDNSResponder >/dev/null 2>&1 || true
killall -9 mDNSResponderHelper >/dev/null 2>&1 || true
echo "已刷新 DNS 缓存"

# --- apply routes then start monitor ---
/usr/local/bin/split-net-direct apply || true
launchctl bootstrap system "$NEW_PLIST"
echo "后台监控已启动，切换 VPN 后会自动恢复国内直连。"

echo
echo "======== 当前状态 ========"
/usr/local/bin/split-net-direct status || true
echo
echo "完成。国内站点走本地网络，海外站点继续走 VPN。"
echo "如需卸载，双击「一键卸载-Mac.command」。"
