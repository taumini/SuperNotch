#!/bin/bash
# 把某个候选方案转成标准 macOS 图标。
# 用法：./Resources/make-icon.sh [A|B|C]   默认 A
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SCHEME="${1:-A}"
PNG="$ROOT/Resources/Icons/Icon-$SCHEME.png"

if [ ! -f "$PNG" ]; then
    echo "找不到 $PNG，请先运行：swift Resources/generate-icon.swift Resources/Icons" >&2
    exit 1
fi

SET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$SET"

# 尺寸:文件名 —— iconutil 要求成套的 1x/2x 命名
for spec in \
    "16:icon_16x16.png" \
    "32:icon_16x16@2x.png" \
    "32:icon_32x32.png" \
    "64:icon_32x32@2x.png" \
    "128:icon_128x128.png" \
    "256:icon_128x128@2x.png" \
    "256:icon_256x256.png" \
    "512:icon_256x256@2x.png" \
    "512:icon_512x512.png" \
    "1024:icon_512x512@2x.png"
do
    size="${spec%%:*}"
    name="${spec#*:}"
    sips -z "$size" "$size" "$PNG" --out "$SET/$name" >/dev/null
done

iconutil -c icns "$SET" -o "$ROOT/Resources/AppIcon.icns"
echo "✅ 方案 $SCHEME → $ROOT/Resources/AppIcon.icns"
echo "   重新运行 ./build.sh 后图标会进入 .app bundle。"
