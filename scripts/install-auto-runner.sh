#!/bin/bash
# 一次性安装（或卸载）Mac 一键优化本地无人值守 LaunchAgent
# 用法：
#   ./scripts/install-auto-runner.sh             # 安装并启用
#   ./scripts/install-auto-runner.sh --uninstall # 卸载
set -euo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
QUEUE_DIR="$REPO_DIR/.release-queue"
RUNNER="$REPO_DIR/scripts/auto-runner.sh"
LABEL="com.yost.macoptimizer.autorelease"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
UID_NUM="$(id -u)"

if [ "${1:-}" = "--uninstall" ]; then
  launchctl bootout "gui/$UID_NUM" "$PLIST" 2>/dev/null || true
  rm -f "$PLIST"
  echo "✅ 已卸载 $LABEL"
  exit 0
fi

chmod +x "$RUNNER" "$REPO_DIR/scripts/install-auto-runner.sh"
mkdir -p "$HOME/Library/LaunchAgents" "$QUEUE_DIR"

cat > "$PLIST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$RUNNER</string>
  </array>
  <key>WatchPaths</key>
  <array>
    <string>$QUEUE_DIR</string>
  </array>
  <key>ProcessType</key>
  <string>Interactive</string>
  <key>StandardOutPath</key>
  <string>$QUEUE_DIR/launchd.log</string>
  <key>StandardErrorPath</key>
  <string>$QUEUE_DIR/launchd.log</string>
</dict>
</plist>
EOF

launchctl bootout "gui/$UID_NUM" "$PLIST" 2>/dev/null || true
launchctl bootstrap "gui/$UID_NUM" "$PLIST"

# 立刻发一次 ping 自检，确认通道已打通
cat > "$QUEUE_DIR/trigger.json" <<EOF
{"id": "init-ping", "mode": "ping"}
EOF

for _ in $(seq 1 20); do
  if [ -f "$QUEUE_DIR/status.json" ] && grep -q '"id": "init-ping"' "$QUEUE_DIR/status.json" && grep -q '"state": "done"' "$QUEUE_DIR/status.json"; then
    echo "✅ Mac 一键优化无人值守测试/构建通道已启用并通过自检！"
    cat "$QUEUE_DIR/last-result.log"
    exit 0
  fi
  sleep 0.3
done

echo "⚠️ LaunchAgent 已加载，但 6 秒内未收到 ping 回执，请检查 $QUEUE_DIR/launchd.log"
exit 1
