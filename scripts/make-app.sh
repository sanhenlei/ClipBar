#!/bin/bash
# 构建并更新 ClipBar.app：swift build -c release 后替换 app 包内可执行文件
# 优先更新 /Applications/ClipBar.app（用户实际运行的副本）；不存在则在项目下重建完整包
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release ${BUILD_ARGS:-}
DEST=/Applications/ClipBar.app
if [ ! -d "$DEST" ]; then
    DEST="$(pwd)/ClipBar.app"
    mkdir -p "$DEST/Contents/MacOS" "$DEST/Contents/Resources"
    [ -f "$DEST/Contents/Info.plist" ] || cp scripts/Info.plist "$DEST/Contents/Info.plist"
    [ -f "$DEST/Contents/Resources/AppIcon.icns" ] || cp scripts/icons/AppIcon.icns "$DEST/Contents/Resources/"
fi
cp .build/release/ClipBar "$DEST/Contents/MacOS/ClipBar"
cp scripts/Info.plist "$DEST/Contents/Info.plist" # 刷新包内 plist（CI 注入版本号后需同步进来）
# Sparkle 打包：SwiftPM 只链接不拷框架，需手动入包 + 补 rpath；替换二进制后必须 ad-hoc 重签（arm64 不签无法启动）
mkdir -p "$DEST/Contents/Frameworks"
rm -rf "$DEST/Contents/Frameworks/Sparkle.framework"
cp -R .build/release/Sparkle.framework "$DEST/Contents/Frameworks/"
install_name_tool -add_rpath @executable_path/../Frameworks "$DEST/Contents/MacOS/ClipBar" 2>/dev/null || true
SIGN_ID="${CODESIGN_IDENTITY:-ClipBar Code Signing}"
if [ -n "${CODESIGN_KEYCHAIN:-}" ]; then
    HAS_IDENTITY=$(security find-identity -p codesigning "$CODESIGN_KEYCHAIN" | grep -Fq "\"$SIGN_ID\"" && echo 1 || echo 0)
else
    HAS_IDENTITY=$(security find-identity -p codesigning | grep -Fq "\"$SIGN_ID\"" && echo 1 || echo 0)
fi
if [ "$HAS_IDENTITY" = "1" ]; then
    SIGN_ARGS=(--force --deep --sign "$SIGN_ID")
    [ -n "${CODESIGN_KEYCHAIN:-}" ] && SIGN_ARGS+=(--keychain "$CODESIGN_KEYCHAIN")
    codesign "${SIGN_ARGS[@]}" "$DEST"
    echo "🔐 已使用证书签名: $SIGN_ID"
elif [ "${REQUIRE_CODESIGN:-0}" = "1" ]; then
    echo "❌ 找不到代码签名证书: $SIGN_ID" >&2
    exit 1
else
    echo "⚠️ 未找到证书「$SIGN_ID」，回退为 ad-hoc 签名（更新后辅助功能权限需重新授权）"
    codesign --force --deep -s - "$DEST"
fi
touch "$DEST" # 更新包目录时间戳，Finder 里可见最新构建时间
echo "✅ ClipBar.app 已更新: $DEST"
