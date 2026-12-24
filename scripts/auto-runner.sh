#!/bin/bash
# 本地无人值守执行器：由 launchd WatchPaths 监听 .release-queue/ 自动触发
# 支持 mode:
#   - "test"    : 运行完整 ./test.sh（编译 + selftest + fontlint + statelint + uitest + snapshot + 对比度验收）
#   - "build"   : 运行完整 ./build.sh（含通用架构签名与 DMG）
#   - "release" : 运行完整 ./release.sh
#   - "ping"    : 通道自检
set -uo pipefail

REPO_DIR="$(cd "$(dirname "$0")/.." && pwd)"
QUEUE_DIR="$REPO_DIR/.release-queue"
TRIGGER="$QUEUE_DIR/trigger.json"
RUNNING="$QUEUE_DIR/running.json"
STATUS="$QUEUE_DIR/status.json"
LOG="$QUEUE_DIR/last-result.log"
SUMMARY="$QUEUE_DIR/summary.txt"
LOCK_DIR="$QUEUE_DIR/.lock"

export PATH="$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
export LANG="zh_CN.UTF-8"
export LC_ALL="zh_CN.UTF-8"

mkdir -p "$QUEUE_DIR"

# 没有待执行任务时直接退出（避免状态文件写入引发递归重入）
[ -f "$TRIGGER" ] || exit 0

# 互斥锁：防止并发触发
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
  exit 0
fi

cleanup() {
  rm -f "$RUNNING"
  rmdir "$LOCK_DIR" 2>/dev/null || true
}
trap cleanup EXIT

# 原子认领任务
mv "$TRIGGER" "$RUNNING" 2>/dev/null || exit 0

PARSED=$(/usr/bin/python3 - "$RUNNING" <<'PY'
import json, sys, shlex
with open(sys.argv[1], "r", encoding="utf-8") as f:
    d = json.load(f)
for k in ("id", "mode", "args", "env"):
    v = d.get(k, "")
    if isinstance(v, list):
        v = " ".join(str(x) for x in v)
    elif isinstance(v, dict):
        v = " ".join(f"{ek}={shlex.quote(str(ev))}" for ek, ev in v.items())
    else:
        v = str(v)
    print(f"{k.upper()}={shlex.quote(v)}")
PY
) || {
  echo "❌ 解析 trigger.json 失败" > "$LOG"
  exit 1
}
eval "$PARSED"

STARTED_AT="$(date '+%Y-%m-%d %H:%M:%S')"

write_status() {
  local state="$1"
  local code="$2"
  local finished="${3:-}"
  /usr/bin/python3 - "$STATUS" "$ID" "$MODE" "$state" "$code" "$STARTED_AT" "$finished" <<'PY'
import json, sys, os
out, jid, mode, state, code, started, finished = sys.argv[1:]
obj = {
    "id": jid,
    "mode": mode,
    "state": state,
    "exit_code": int(code),
    "started_at": started,
    "finished_at": finished,
}
tmp = out + ".tmp"
with open(tmp, "w", encoding="utf-8") as f:
    json.dump(obj, f, ensure_ascii=False, indent=2)
os.replace(tmp, out)
PY
}

write_status "running" 0 ""

cd "$REPO_DIR"
{
  echo "=== Mac Optimizer Auto-Runner ==="
  echo "Task ID : $ID"
  echo "Mode    : $MODE"
  echo "Args    : ${ARGS:-}"
  echo "Started : $STARTED_AT"
  echo "================================="
} > "$LOG"

EXIT_CODE=0
case "$MODE" in
  test)
    if [ -n "${ENV:-}" ]; then
      eval "$ENV ./test.sh ${ARGS:-}" >> "$LOG" 2>&1 || EXIT_CODE=$?
    else
      ./test.sh ${ARGS:-} >> "$LOG" 2>&1 || EXIT_CODE=$?
    fi
    if [ -f "$REPO_DIR/build-test/summary.txt" ]; then
      cp "$REPO_DIR/build-test/summary.txt" "$SUMMARY" 2>/dev/null || true
    fi
    ;;
  build)
    if [ -n "${ENV:-}" ]; then
      eval "$ENV ./build.sh ${ARGS:-}" >> "$LOG" 2>&1 || EXIT_CODE=$?
    else
      ./build.sh ${ARGS:-} >> "$LOG" 2>&1 || EXIT_CODE=$?
    fi
    ;;
  release)
    if [ -n "${ENV:-}" ]; then
      eval "$ENV ./release.sh ${ARGS:-}" >> "$LOG" 2>&1 || EXIT_CODE=$?
    else
      ./release.sh ${ARGS:-} >> "$LOG" 2>&1 || EXIT_CODE=$?
    fi
    ;;
  push)
    git push ${ARGS:-origin main} >> "$LOG" 2>&1 || EXIT_CODE=$?
    ;;
  install)
    APP_SRC="$REPO_DIR/build/Mac一键优化.app"
    APP_DST="/Applications/Mac一键优化.app"
    if [ ! -d "$APP_SRC" ]; then
      echo "❌ 未找到构建产物：$APP_SRC" >> "$LOG"
      EXIT_CODE=1
    else
      /usr/bin/osascript -e 'tell application "Mac一键优化" to quit' >> "$LOG" 2>&1 || true
      /usr/bin/pkill -x MacOptimizer >> "$LOG" 2>&1 || true
      sleep 1
      rm -rf "$APP_DST" >> "$LOG" 2>&1 || EXIT_CODE=$?
      if [ "$EXIT_CODE" -eq 0 ]; then
        /usr/bin/ditto "$APP_SRC" "$APP_DST" >> "$LOG" 2>&1 || EXIT_CODE=$?
      fi
      if [ "$EXIT_CODE" -eq 0 ]; then
        /usr/bin/codesign --verify --deep --strict "$APP_DST" >> "$LOG" 2>&1 || EXIT_CODE=$?
      fi
      if [ "$EXIT_CODE" -eq 0 ]; then
        /usr/bin/open -a "$APP_DST" >> "$LOG" 2>&1 || EXIT_CODE=$?
        echo "✅ 已安装并启动：$APP_DST" >> "$LOG"
      fi
    fi
    ;;
  ping)
    echo "pong: mac-optimizer auto-runner is active under $(whoami) (HOME=$HOME)" >> "$LOG"
    ;;
  *)
    echo "❌ 未知模式：$MODE" >> "$LOG"
    EXIT_CODE=2
    ;;
esac

FINISHED_AT="$(date '+%Y-%m-%d %H:%M:%S')"
echo "=== Finished ($FINISHED_AT) exit=$EXIT_CODE ===" >> "$LOG"

if [ "$EXIT_CODE" -eq 0 ]; then
  write_status "done" 0 "$FINISHED_AT"
  if [ "$MODE" = "test" ]; then
    /usr/bin/osascript -e "display notification \"./test.sh 全量验收通过\" with title \"Mac 一键优化自动测试\"" 2>/dev/null || true
  elif [ "$MODE" = "release" ]; then
    /usr/bin/osascript -e "display notification \"自动发布流程已完成\" with title \"Mac 一键优化自动发版\"" 2>/dev/null || true
  fi
else
  write_status "failed" "$EXIT_CODE" "$FINISHED_AT"
  /usr/bin/osascript -e "display notification \"$MODE 执行失败（exit $EXIT_CODE），请查看 .release-queue/last-result.log\" with title \"Mac 一键优化自动任务\"" 2>/dev/null || true
fi

exit "$EXIT_CODE"
