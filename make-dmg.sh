#!/bin/bash
# 生成当前版本的分享 DMG，并清理 dist/ 里其它版本的旧 DMG。
# 由 build.sh 在打包成功后自动调用，也可单独运行：bash make-dmg.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
DIST="$ROOT/dist"
APP="$DIST/SuperNotch.app"

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Resources/Info.plist" 2>/dev/null || true)"
if [ -z "${VERSION}" ]; then
    echo "❌ 无法从 Resources/Info.plist 读取版本号" >&2
    exit 1
fi
if [ ! -d "$APP" ]; then
    echo "❌ 找不到 ${APP}，请先运行 ./build.sh" >&2
    exit 1
fi
BUNDLE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || true)"
if [ "${BUNDLE_VERSION}" != "${VERSION}" ]; then
    echo "❌ app 版本与源码版本不一致：bundle=${BUNDLE_VERSION}，源码=${VERSION}" >&2
    echo "   请先运行 ./build.sh 重新打包" >&2
    exit 1
fi

DMG="$DIST/SuperNotch-${VERSION}.dmg"
STAGE="$(mktemp -d /tmp/supernotch-dmg-stage.XXXXXX)"
MNT="$(mktemp -d /tmp/supernotch-dmg-mnt.XXXXXX)"
cleanup() {
    # 只清理本脚本自建的 /tmp 临时目录；若镜像仍挂载则先卸载
    hdiutil detach "$MNT" >/dev/null 2>&1 || true
    rm -rf "$STAGE" "$MNT" 2>/dev/null || true
}
trap cleanup EXIT

echo "▸ 组装 DMG staging（v${VERSION}）"
cp -Rp "$APP" "$STAGE/"
ln -s /Applications "$STAGE/Applications"
# 去掉副本上的 detritus（FinderInfo 等），避免把无关扩展属性打进镜像
xattr -cr "$STAGE/SuperNotch.app" 2>/dev/null || true

echo "▸ 生成 ${DMG}"
hdiutil create -volname "SuperNotch ${VERSION}" -fs HFS+ -srcfolder "$STAGE" -ov -format UDZO "$DMG"

echo "▸ 挂载校验"
hdiutil attach -mountpoint "$MNT" -nobrowse -readonly "$DMG" >/dev/null
if [ ! -f "$MNT/SuperNotch.app/Contents/MacOS/SuperNotch" ] || [ ! -L "$MNT/Applications" ]; then
    echo "❌ DMG 内容校验失败" >&2
    exit 1
fi
DMG_APP_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$MNT/SuperNotch.app/Contents/Info.plist")"
if [ "${DMG_APP_VERSION}" != "${VERSION}" ]; then
    echo "❌ DMG 内 app 版本不符：${DMG_APP_VERSION}" >&2
    exit 1
fi
codesign -dv "$MNT/SuperNotch.app" 2>&1 | head -3
hdiutil detach "$MNT" >/dev/null

# 只有新 DMG 完整生成并校验通过，才删除其它版本的旧 DMG
echo "▸ 清理旧版本 DMG"
found_old=0
while IFS= read -r old; do
    [ -n "$old" ] || continue
    echo "   删除：${old}"
    rm -f "$old"
    found_old=1
done < <(find "$DIST" -maxdepth 1 -type f -name 'SuperNotch-*.dmg' ! -name "SuperNotch-${VERSION}.dmg" -print)
if [ "${found_old}" -eq 0 ]; then echo "   无旧版本 DMG"; fi

echo "✅ 分享包：${DMG}（$(du -h "$DMG" | cut -f1)）"
