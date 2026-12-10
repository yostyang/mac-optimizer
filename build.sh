#!/bin/bash
# 编译通用版（Apple 芯片 + Intel）并打包 DMG
set -e
# SWIFTFLAGS：可选的额外编译参数（例如在受限沙盒里编译时传 -disable-sandbox）
# DEV_FAST=1：开发快速编译模式（仅本机架构 + -Onone + 跳过 DMG），发布或完整测速仍走默认通用 -O 编译
SWIFTFLAGS="${SWIFTFLAGS:-}"
DEV_FAST="${DEV_FAST:-}"
cd "$(dirname "$0")"
# 主程序 = Sources 下全部 .swift，除了助手入口和两个独立小工具；新增文件不用再登记。
# 2.19 起源码按目录拆开，仍然一次 swiftc 编成同一个模块。发布版再排除 *Tests.swift。
# 测试包用 MOTEST=1 编译并定义 MO_TESTS。
SRC=$(find Sources -name '*.swift' -type f | sed 's|^\./||' | grep -vxE 'Sources/ChargeHelper/ChargeHelper\.swift|Sources/Tools/icon\.swift|Sources/Tools/MeasureWindows\.swift' | sort | tr '\n' ' ')
if [ -n "${MOTEST:-}" ]; then
  SWIFTFLAGS="-D MO_TESTS${SWIFTFLAGS:+ $SWIFTFLAGS}"
else
  SRC=$(printf '%s' "$SRC" | tr ' ' '\n' | grep -vx '.*Tests\.swift' | tr '\n' ' ')
fi
HCORE=$(find Sources -name 'ChargeCore.swift' -type f | head -1)
HDNS=$(find Sources -name 'DNSCore.swift' -type f | head -1)
HHELPER=$(find Sources -name 'ChargeHelper.swift' -type f | head -1)
HSRC="$HCORE $HDNS $HHELPER"
if [ -n "$DEV_FAST" ]; then
  HOST_ARCH=$(uname -m)
  swiftc $SWIFTFLAGS -Onone -parse-as-library -swift-version 5 -strict-concurrency=complete -target "${HOST_ARCH}-apple-macos13" $SRC -o MacOptimizer
  NODMG=1
else
  # 两个架构并行编译；任一失败即停止
  swiftc $SWIFTFLAGS -O -parse-as-library -swift-version 5 -strict-concurrency=complete -target arm64-apple-macos13 $SRC -o mo_arm & PA=$!
  swiftc $SWIFTFLAGS -O -parse-as-library -swift-version 5 -strict-concurrency=complete -target x86_64-apple-macos13 $SRC -o mo_x86 & PX=$!
  wait $PA; wait $PX
  lipo -create mo_arm mo_x86 -output MacOptimizer
fi
# 充电助手：自签名（无 Team ID）时，macOS 按助手的 cdhash 记录用户授权（launchd LWCR）。
# 助手二进制只要变一个字节，升级后就要用户重新允许。所以只有助手源码变化时才重新编译/签名，
# 否则复用缓存里已签名的同一份文件（cdhash 不变，授权保留）。
HKEY=$(cat $HSRC com.yost.macoptimizer.chargehelper.plist | shasum | cut -c1-16)
HCACHE="helper-cache/$HKEY"
if [ ! -f "$HCACHE/MacOptimizerChargeHelper" ]; then
  swiftc $SWIFTFLAGS -O -parse-as-library -swift-version 5 -target arm64-apple-macos13 $HSRC -o ch_arm
  swiftc $SWIFTFLAGS -O -parse-as-library -swift-version 5 -target x86_64-apple-macos13 $HSRC -o ch_x86
  lipo -create ch_arm ch_x86 -output MacOptimizerChargeHelper
  HNEW=1
else
  cp "$HCACHE/MacOptimizerChargeHelper" MacOptimizerChargeHelper; HNEW=0
  echo "充电助手源码未变：复用已签名助手 ${HKEY}（升级不需要重新授权）"
fi
A="build/Mac一键优化.app"; rm -rf build; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources" "$A/Contents/Library/LaunchDaemons"
cp MacOptimizer MacOptimizerChargeHelper "$A/Contents/MacOS/"; cp com.yost.macoptimizer.chargehelper.plist "$A/Contents/Library/LaunchDaemons/"; cp AppIcon.icns "$A/Contents/Resources/"; cp Info.plist "$A/Contents/"
if [ -d Resources/split-net ]; then cp -R Resources/split-net "$A/Contents/Resources/split-net"; chmod 755 "$A/Contents/Resources/split-net/lib/mac/apply.sh" "$A/Contents/Resources/split-net/lib/mac/uninstall.sh" "$A/Contents/Resources/split-net/lib/mac/split-net-direct"; fi
# 仓库在 iCloud 同步的「文稿」目录里时，文件提供程序会给包目录加 FinderInfo 扩展属性，codesign 会拒签；签名前清掉
xattr -cr "$A" 2>/dev/null || true
# 固定自签名证书：登录项、通知授权在更新后保持有效；没有证书时退回临时签名
KC="$HOME/.filebutler-signing/signing.keychain-db"
if [ -f "$KC" ] && [ -f "$HOME/.filebutler-signing/pass" ]; then
  # 证书已可用时，security unlock-keychain 可能返回参数错误；以实际签名结果为准。
  security unlock-keychain -p "$(cat "$HOME/.filebutler-signing/pass")" "$KC" >/dev/null 2>&1 || true
  # 先单独签助手（自己的标识），再签 App（不用 --deep，避免覆盖助手标识）
  if [ "$HNEW" = 1 ]; then
    codesign --force --options runtime --keychain "$KC" -s "FileButler Local Signing" -i com.yost.macoptimizer.chargehelper "$A/Contents/MacOS/MacOptimizerChargeHelper"
    mkdir -p "$HCACHE"; cp "$A/Contents/MacOS/MacOptimizerChargeHelper" "$HCACHE/"
    echo "⚠️ 充电助手源码有变化：新助手需要用户在「登录项与扩展」里重新允许一次"
  fi
  codesign --force --keychain "$KC" -s "FileButler Local Signing" -i com.yost.macoptimizer "$A"
else
  codesign --force -s - -i com.yost.macoptimizer.chargehelper "$A/Contents/MacOS/MacOptimizerChargeHelper"; codesign --force -s - "$A"
fi
# 复测可复用同一签名包，但必须核对源码、构建参数与二进制；避免改过代码后误测旧包。
shasum -a 256 $SRC "$HHELPER" AppIcon.icns Info.plist com.yost.macoptimizer.chargehelper.plist build.sh > build/source.sha256
if [ -n "$DEV_FAST" ]; then
  printf '%s dev_fast=1\n' "$SWIFTFLAGS" > build/swiftflags.txt
else
  printf '%s\n' "$SWIFTFLAGS" > build/swiftflags.txt
fi
shasum -a 256 "$A/Contents/MacOS/MacOptimizer" "$A/Contents/MacOS/MacOptimizerChargeHelper" > build/binaries.sha256
# NODMG=1：只编译签名、不打包 DMG（测试用，受限沙盒里 hdiutil 不可用）
if [ -n "${NODMG:-}" ]; then echo "完成：build/Mac一键优化.app（跳过 DMG）"; exit 0; fi
# 在非同步的临时目录里打包，避免 iCloud 文件提供程序给包加回 FinderInfo（codesign --strict 会判为不合规）
STAGE=$(mktemp -d); ditto --noextattr "$A" "$STAGE/Mac一键优化.app"; xattr -cr "$STAGE/Mac一键优化.app"; ln -s /Applications "$STAGE/Applications"
codesign --verify --strict "$STAGE/Mac一键优化.app"
hdiutil create -volname "Mac一键优化" -srcfolder "$STAGE" -ov -format UDZO "build/Mac一键优化.dmg" >/dev/null; rm -rf "$STAGE"
echo "完成：build/Mac一键优化.dmg"
