#!/bin/bash
# 构建并更新 ClipBar.app：swift build -c release 后替换 app 包内可执行文件
set -euo pipefail
cd "$(dirname "$0")/.."
swift build -c release
cp .build/release/ClipBar ClipBar.app/Contents/MacOS/ClipBar
touch ClipBar.app # 更新包目录时间戳，Finder 里可见最新构建时间
echo "✅ ClipBar.app 已更新: $(pwd)/ClipBar.app"
