#!/bin/bash
# 用 SwiftPM 编译并组装成可双击运行的 SuperNotch.app（无需 Xcode）
# 每次打包成功后会自动生成对应版本的分享 DMG，并删除旧版本 DMG。
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
cd "$ROOT"

# ── 版本一致性预检 ────────────────────────────────────────────────
# 版本号要手改两处：Resources/Info.plist 与设置页的 Text("vX.Y.Z")。
# 在最开始就拦截不一致，避免打出一个「设置页仍显示旧版本」的包。
PLIST_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$ROOT/Resources/Info.plist" 2>/dev/null || true)"
UI_VERSION=""
version_pattern='Text\("v([0-9][0-9.]*)"\)'
while IFS= read -r line; do
    if [[ "$line" =~ $version_pattern ]]; then
        UI_VERSION="${BASH_REMATCH[1]}"
        break
    fi
done < "$ROOT/Sources/SuperNotch/Views/SettingsView.swift"

if [ -z "$PLIST_VERSION" ] || [ -z "$UI_VERSION" ]; then
    echo "❌ 无法读取版本号：Info.plist='${PLIST_VERSION}'，设置页='${UI_VERSION}'" >&2
    exit 1
fi
if [ "$PLIST_VERSION" != "$UI_VERSION" ]; then
    # 变量后紧跟中文标点时必须用 ${}，否则 bash 会把多字节字符吞进变量名
    echo "❌ 版本号不一致：Info.plist=${PLIST_VERSION}，设置页=v${UI_VERSION}" >&2
    echo "   请同时修改 Resources/Info.plist 与 Sources/SuperNotch/Views/SettingsView.swift" >&2
    exit 1
fi
echo "▸ [1/6] 版本一致性校验通过：v${PLIST_VERSION}"

echo "▸ [2/6] swift build -c release"
# 第一个 --disable-sandbox 是 SwiftPM 的（编译 Package.swift 时用）；
# -Xswiftc 那个传给编译器，关掉宏插件服务的 seatbelt —— macOS 27 起 sandbox-exec 被禁，
# 不传会导致 @State/@Observable/#Preview 等宏报 "produced malformed response"。
swift build -c release --disable-sandbox -Xswiftc -disable-sandbox

BIN="$(swift build -c release --disable-sandbox -Xswiftc -disable-sandbox --show-bin-path)/SuperNotch"
APP="$ROOT/dist/SuperNotch.app"
MACOS="$APP/Contents/MacOS"
RES="$APP/Contents/Resources"

echo "▸ [3/6] 组装 .app bundle"
mkdir -p "$MACOS" "$RES"
cp -f "$BIN" "$MACOS/SuperNotch"
chmod 755 "$MACOS/SuperNotch"
cp -f "$ROOT/Resources/Info.plist" "$APP/Contents/Info.plist"
# 应用图标与菜单栏模板图标（缺文件时跳过，便于纯命令行构建）
for asset in "Resources/AppIcon.icns" "Resources/Icons/MenuBarIcon.png"; do
    if [ -f "$ROOT/$asset" ]; then cp -f "$ROOT/$asset" "$RES/"; fi
done
for lproj in "$ROOT"/Resources/*.lproj; do
    if [ -d "$lproj" ]; then cp -R "$lproj" "$RES/"; fi
done
printf 'APPL????' > "$APP/Contents/PkgInfo"
plutil -lint "$APP/Contents/Info.plist" >/dev/null

echo "▸ [4/6] ad-hoc 签名（自动化权限需要稳定的代码标识）"
xattr -cr "$APP" 2>/dev/null || true
codesign --force --sign - --identifier "com.supernotch.app" --strip-disallowed-xattrs "$APP"

echo "▸ [5/6] 校验"
codesign -dv "$APP" 2>&1 | head -4
BUNDLE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
echo "   bundle 版本：v${BUNDLE_VERSION}"

echo "▸ [6/6] 生成 DMG 分发包（自动清理旧版本）"
bash "$ROOT/make-dmg.sh"

echo ""
echo "✅ 完成：$APP"
echo "   运行：open \"$APP\""
echo "   首次使用请在系统弹窗中允许「SuperNotch 控制 Spotify / 音乐」。"
