#!/bin/bash
# 打包 ClipBar.dmg：staging 放 app + Applications 软链（拖拽安装布局），UDZO 压缩
set -euo pipefail
cd "$(dirname "$0")/.."
[ "${SKIP_APP_BUILD:-0}" = "1" ] || ./scripts/make-app.sh # 先刷出最新构建
SRC=/Applications/ClipBar.app
[ -d "$SRC" ] || SRC="$(pwd)/ClipBar.app"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
cp -R "$SRC" "$STAGE/ClipBar.app"
ln -s /Applications "$STAGE/Applications"
hdiutil create -volname ClipBar -srcfolder "$STAGE" -ov -format UDZO "$(pwd)/ClipBar.dmg" -quiet
echo "✅ ClipBar.dmg 已生成: $(pwd)/ClipBar.dmg"
