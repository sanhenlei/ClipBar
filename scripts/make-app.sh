#!/bin/bash
# 构建并更新 ClipBar.app：swift build -c release 后替换 app 包内可执行文件
# 优先更新 /Applications/ClipBar.app（用户实际运行的副本）；不存在则在项目下重建完整包
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
DEST=/Applications/ClipBar.app
if [ ! -d "$DEST" ]; then
    DEST="$(pwd)/ClipBar.app"
    mkdir -p "$DEST/Contents/MacOS" "$DEST/Contents/Resources"
    [ -f "$DEST/Contents/Info.plist" ] || cp scripts/Info.plist "$DEST/Contents/Info.plist"
    [ -f "$DEST/Contents/Resources/AppIcon.icns" ] || cp scripts/icons/AppIcon.icns "$DEST/Contents/Resources/"
fi
cp .build/release/ClipBar "$DEST/Contents/MacOS/ClipBar"
touch "$DEST" # 更新包目录时间戳，Finder 里可见最新构建时间
echo "✅ ClipBar.app 已更新: $DEST"
