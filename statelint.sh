#!/bin/bash
# 2.14 / 2.21 统一状态检查：自动扫描 Sources/MacOptimizer 下全部源码（除显式豁免的旧卡片/行内文案），
# 页面的「正在… / 暂无 / 没有检测到」和整页转圈必须用 StateLine（加载 / 空白 / 未知 / 过期 / 失败 / 完成）。
# 按钮自己的文字（例如「扫描中…」）不算状态行，不检查。新增页面自动纳入检查，不再手工维护白名单。
cd "$(dirname "$0")"
FILES=$(find Sources/MacOptimizer -name '*.swift' -type f \
  ! -name 'V28Panel.swift' \
  ! -name 'BatteryPower.swift' \
  ! -name 'DisplayView.swift' | sort)
if [ -z "$FILES" ]; then echo "statelint: 找不到源码文件"; exit 1; fi
BAD=$(grep -nE 'Text\("(正在|暂无|没有检测到)|Text\([A-Za-z_.]+ \? "(正在|暂无)|ProgressView\(\)\.frame\(maxWidth: \.infinity, maxHeight' $FILES)
N=$(printf '%s' "$BAD" | grep -c . || true)
if [ "$N" -gt 0 ]; then
  echo "$BAD" | sed 's/^/  ✗ /'
  echo "statelint: 0 通过, $N 失败（页面状态请用 StateLine）"; exit 1
fi
echo "statelint: 1 通过, 0 失败（页面状态均用 StateLine）"
