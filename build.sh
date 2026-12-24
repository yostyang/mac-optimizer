#!/bin/bash
# 编译通用版（Apple 芯片 + Intel）并打包 DMG
set -e
# SWIFTFLAGS：可选的额外编译参数（例如在受限沙盒里编译时传 -disable-sandbox）
# DEV_FAST=1：开发快速编译模式（仅本机架构 + -Onone + 跳过 DMG），发布或完整测速仍走默认通用 -O 编译
# ENABLE_SPLIT_NET=0：商业发行版默认关闭 split-net（不打包第三方规则数据，隐藏分流优化入口）；个人/社区构建可传 ENABLE_SPLIT_NET=1
SWIFTFLAGS="${SWIFTFLAGS:-}"
DEV_FAST="${DEV_FAST:-}"
ENABLE_SPLIT_NET="${ENABLE_SPLIT_NET:-0}"
cd "$(dirname "$0")"
python3 -B checks/project_contracts.py
MIN_MACOS=$(/usr/libexec/PlistBuddy -c 'Print :LSMinimumSystemVersion' Info.plist)
# 兼容仅安装 CommandLineTools 且默认 SDK 指向 MacOSX27+ 时缺少 SwiftUIMacros 插件的情况
if [[ "$SWIFTFLAGS" != *"-sdk "* ]]; then
  DEFAULT_SDK=$(xcrun --show-sdk-path 2>/dev/null || true)
  RESOLVED_SDK=$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$DEFAULT_SDK" 2>/dev/null || echo "$DEFAULT_SDK")
  FALLBACK_SDK="/Library/Developer/CommandLineTools/SDKs/MacOSX26.5.sdk"
  if [[ "$RESOLVED_SDK" == *"MacOSX27"* ]] && [ -d "$FALLBACK_SDK" ] && [ ! -f "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]; then
    SWIFTFLAGS="-sdk $FALLBACK_SDK${SWIFTFLAGS:+ $SWIFTFLAGS}"
  fi
fi
# 应用的最低系统版本来自安装包配置，编译器负责检查 API 可用性与并发告警。
APP_FLAGS=(-parse-as-library -swift-version 5 -strict-concurrency=complete -warnings-as-errors)
verify_universal() {
  local architectures
  architectures=$(lipo -archs "$1") || return 1
  case "$architectures" in
    'arm64 x86_64'|'x86_64 arm64') return 0 ;;
    *) printf '%s 缺少通用架构（实际：%s）\n' "$1" "$architectures" >&2; return 1 ;;
  esac
}
# 主程序 = Sources 下全部 .swift，除了助手入口和两个独立小工具；新增文件不用再登记。
# 2.19 起源码按目录拆开，仍然一次 swiftc 编成同一个模块。发布版再排除 *Tests.swift。
# 测试包用 MOTEST=1 编译并定义 MO_TESTS。
SRC=$(find Sources -name '*.swift' -type f | sed 's|^\./||' | grep -vxE 'Sources/ChargeHelper/ChargeHelper\.swift|Sources/Tools/icon\.swift|Sources/Tools/MeasureWindows\.swift' | sort | tr '\n' ' ')
if [ -n "${MOTEST:-}" ]; then
  SWIFTFLAGS="-D MO_TESTS${SWIFTFLAGS:+ $SWIFTFLAGS}"
else
  SRC=$(printf '%s' "$SRC" | tr ' ' '\n' | grep -vx '.*Tests\.swift' | tr '\n' ' ')
fi
if [ "$ENABLE_SPLIT_NET" = "1" ]; then
  SWIFTFLAGS="-D ENABLE_SPLIT_NET${SWIFTFLAGS:+ $SWIFTFLAGS}"
fi
if [ "${DEV_UNLOCK_PRO:-0}" = "1" ]; then
  SWIFTFLAGS="-D DEV_UNLOCK_PRO${SWIFTFLAGS:+ $SWIFTFLAGS}"
fi
# 正式签名证书注入（DEVELOPER_ID 非空时自动解析证书 SHA-1 并写入 BuildSigning.swift；未提供时保持默认本地自签名证书）
DEVELOPER_ID="${DEVELOPER_ID:-}"
NOTARY_PROFILE="${NOTARY_PROFILE:-}"
SIGNING_CERT_SHA1="${SIGNING_CERT_SHA1:-}"
BUILD_SIGNING_FILE="Sources/MacOptimizer/Devices/BuildSigning.swift"
if [ -n "$DEVELOPER_ID" ]; then
  if [ -z "$SIGNING_CERT_SHA1" ]; then
    SIGNING_CERT_SHA1=$(security find-certificate -c "$DEVELOPER_ID" -Z -a 2>/dev/null | awk '/SHA-1 hash:/ {print tolower($3); exit}')
  fi
  if [[ ! "$SIGNING_CERT_SHA1" =~ ^[0-9a-f]{40}$ ]]; then
    echo "❌ 无法从钥匙串解析 DEVELOPER_ID「$DEVELOPER_ID」的 SHA-1 指纹，请检查证书或通过 SIGNING_CERT_SHA1 显式传入" >&2
    exit 1
  fi
  cat > "$BUILD_SIGNING_FILE" <<EOF
// 编译期签名证书配置（由 build.sh 在正式 Developer ID 构建时自动更新；开发模式默认本地自签名证书 SHA-1）
enum BuildSigning {
    static let certLeafSHA1 = "$SIGNING_CERT_SHA1"
}
EOF
  echo "已注入正式签名证书指纹：$SIGNING_CERT_SHA1"
fi

HCORE=$(find Sources -name 'ChargeCore.swift' -type f | head -1)
HBUILD_SIGNING=$(find Sources -name 'BuildSigning.swift' -type f | head -1)
HDNS=$(find Sources -name 'DNSCore.swift' -type f | head -1)
HHELPER=$(find Sources -name 'ChargeHelper.swift' -type f | head -1)
HSRC="$HCORE $HBUILD_SIGNING $HDNS $HHELPER"
if [ -n "$DEV_FAST" ]; then
  HOST_ARCH=$(uname -m)
  swiftc $SWIFTFLAGS -Onone "${APP_FLAGS[@]}" -target "${HOST_ARCH}-apple-macos$MIN_MACOS" $SRC -o MacOptimizer
  NODMG=1
elif [ -n "${TEST_FAST_ARCH:-}" ]; then
  # 测试构建快速路径：仅编本机架构 + -Osize + 跳过 DMG（省去交叉编译与 hdiutil 耗时）
  HOST_ARCH=$(uname -m)
  swiftc $SWIFTFLAGS -Osize -whole-module-optimization -Xlinker -dead_strip "${APP_FLAGS[@]}" -target "${HOST_ARCH}-apple-macos$MIN_MACOS" $SRC -o MacOptimizer
  NODMG=1
else
  # 两个架构并行编译；任一失败即停止（-Osize + -whole-module-optimization + -dead_strip 减小体积并加速冷启动）
  swiftc $SWIFTFLAGS -Osize -whole-module-optimization -Xlinker -dead_strip "${APP_FLAGS[@]}" -target "arm64-apple-macos$MIN_MACOS" $SRC -o mo_arm & PA=$!
  swiftc $SWIFTFLAGS -Osize -whole-module-optimization -Xlinker -dead_strip "${APP_FLAGS[@]}" -target "x86_64-apple-macos$MIN_MACOS" $SRC -o mo_x86 & PX=$!
  wait $PA; wait $PX
  lipo -create mo_arm mo_x86 -output MacOptimizer
  verify_universal MacOptimizer
  strip -x MacOptimizer 2>/dev/null || true
fi
# 充电助手：自签名（无 Team ID）时，macOS 按助手的 cdhash 记录用户授权（launchd LWCR）。
# 助手二进制只要变一个字节，升级后就要用户重新允许。所以只有助手源码/证书变化时才重新编译/签名，
# 否则复用缓存里已签名的同一份文件（cdhash 不变，授权保留）。
HKEY=$(cat $HSRC com.yost.macoptimizer.chargehelper.plist | shasum | cut -c1-16)
[ -n "$DEVELOPER_ID" ] && HKEY="devid-${HKEY}"
HCACHE="helper-cache/$HKEY"
if [ ! -f "$HCACHE/MacOptimizerChargeHelper" ]; then
  swiftc $SWIFTFLAGS -O -parse-as-library -swift-version 5 -target "arm64-apple-macos$MIN_MACOS" $HSRC -o ch_arm
  swiftc $SWIFTFLAGS -O -parse-as-library -swift-version 5 -target "x86_64-apple-macos$MIN_MACOS" $HSRC -o ch_x86
  lipo -create ch_arm ch_x86 -output MacOptimizerChargeHelper
  HNEW=1
else
  cp "$HCACHE/MacOptimizerChargeHelper" MacOptimizerChargeHelper; HNEW=0
  echo "充电助手源码未变：复用已签名助手 ${HKEY}（升级不需要重新授权）"
fi
verify_universal MacOptimizerChargeHelper
A="build/Mac一键优化.app"; rm -rf build; mkdir -p "$A/Contents/MacOS" "$A/Contents/Resources" "$A/Contents/Library/LaunchDaemons"
cp MacOptimizer MacOptimizerChargeHelper "$A/Contents/MacOS/"; cp com.yost.macoptimizer.chargehelper.plist "$A/Contents/Library/LaunchDaemons/"; cp AppIcon.icns "$A/Contents/Resources/"; cp Info.plist "$A/Contents/"
if [ -f THIRD_PARTY_NOTICES.txt ]; then cp THIRD_PARTY_NOTICES.txt "$A/Contents/Resources/THIRD_PARTY_NOTICES.txt"; fi
if [ "$ENABLE_SPLIT_NET" = "1" ] && [ -d Resources/split-net ]; then cp -R Resources/split-net "$A/Contents/Resources/split-net"; chmod 755 "$A/Contents/Resources/split-net/lib/mac/apply.sh" "$A/Contents/Resources/split-net/lib/mac/uninstall.sh" "$A/Contents/Resources/split-net/lib/mac/split-net-direct"; fi
# 仓库在 iCloud 同步的「文稿」目录里时，文件提供程序会给包目录加 FinderInfo 扩展属性，codesign 会拒签；签名前清掉
xattr -cr "$A" 2>/dev/null || true
# 签名优先级：1) 正式 Developer ID（含 Hardened Runtime + Timestamp） -> 2) 本地固定自签名 -> 3) 临时 ad-hoc 签名
KC="$HOME/.filebutler-signing/signing.keychain-db"
if [ -n "$DEVELOPER_ID" ]; then
  if [ "$HNEW" = 1 ]; then
    codesign --force --options runtime --timestamp -s "$DEVELOPER_ID" -i com.yost.macoptimizer.chargehelper "$A/Contents/MacOS/MacOptimizerChargeHelper"
    mkdir -p "$HCACHE"; cp "$A/Contents/MacOS/MacOptimizerChargeHelper" "$HCACHE/"
  fi
  codesign --force --options runtime --timestamp -s "$DEVELOPER_ID" -i com.yost.macoptimizer "$A"
elif [ -f "$KC" ] && [ -f "$HOME/.filebutler-signing/pass" ]; then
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
if [ -n "$DEVELOPER_ID" ]; then
  codesign --force --timestamp -s "$DEVELOPER_ID" "build/Mac一键优化.dmg"
  if [ -n "$NOTARY_PROFILE" ]; then
    echo "正在提交 Apple 公证（profile: $NOTARY_PROFILE）…"
    xcrun notarytool submit "build/Mac一键优化.dmg" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "build/Mac一键优化.dmg"
    xcrun stapler validate "build/Mac一键优化.dmg"
    echo "✅ Apple 公证并装订票据完成：build/Mac一键优化.dmg"
  fi
fi
shasum -a 256 "build/Mac一键优化.dmg" > "build/SHA256SUMS.txt"
echo "完成：build/Mac一键优化.dmg"
