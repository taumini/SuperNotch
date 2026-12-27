# SuperNotch

Turn your MacBook's notch into an always-there panel: hover to control Spotify / Apple Music, or drop files onto it to stage them and drag them out elsewhere.

把 MacBook 的刘海变成一个常驻面板：悬停即可控制 Spotify / Apple Music，也可以把文件先丢进「暂存区」再拖出到别处。

macOS 13+ · arm64 · menu-bar-only app (no Dock icon) ｜ 支持 macOS 13+，arm64，纯菜单栏应用（不占 Dock）。

[中文](#中文) · [English](#english)

---

## 中文

### 功能

- **刘海音乐控制**：悬停刘海展开面板，显示封面、曲目信息、进度条，支持播放/暂停、上一首/下一首、拖动进度、音量、随机、循环。支持 Spotify 与 Apple Music 两个播放源。
- **文件暂存区**：把文件、文件夹或网页图片拖到刘海即可暂存（只保存路径引用，不移动原文件）。拖出时直接拖出＝移动，按住 ⌥＝复制；支持多选、空格快速查看、右键菜单。
- **网页图片**：从浏览器拖图片到刘海，图片另存到 `~/Library/Application Support/SuperNotch/WebImages/` 后加入暂存区。
- **全局快捷键**：`⌃⌥N` 展开 / 收起面板，`⌃⌥S` 直接打开暂存区，不依赖鼠标。
- **设置**：开机自启、面板与刘海同色（纯黑）、全屏应用时隐藏弹窗、悬停延迟、显示位置、中英文界面切换。

### 安装

从 [Releases](../../releases) 下载 `SuperNotch-<版本>.dmg`，把 `SuperNotch.app` 拖进「应用程序」文件夹即可。

首次使用控制 Spotify / Apple Music 时，系统会分别弹窗申请「自动化」权限，请点击「好」（或到 系统设置 → 隐私与安全性 → 自动化 中勾选）。

### 从源码构建

只需 macOS 命令行工具（Command Line Tools）：

```bash
bash build.sh
```

脚本会编译 release 版本、组装 `dist/SuperNotch.app`、做 ad-hoc 签名，并生成 `dist/SuperNotch-<版本>.dmg`。

修改版本号时需同时改 `Resources/Info.plist` 与 `Sources/SuperNotch/Views/SettingsView.swift` 里的版本显示，脚本会校验两者一致。

### 快捷键

| 快捷键 | 作用 |
|---|---|
| `⌃⌥N` | 展开 / 收起刘海面板 |
| `⌃⌥S` | 打开暂存区 |
| `空格` | 暂存区内快速查看选中项 |
| `⌘A` | 暂存区内全选 |
| `⌥`（拖出时按住） | 复制而非移动 |

### 目录结构

```
Sources/SuperNotch/   Swift 源码（AppDelegate、视图、音乐、暂存区、窗口控制）
Resources/            Info.plist、图标、英文权限文案
build.sh              编译 + 组装 + 签名 + 打 DMG
make-dmg.sh           生成并校验分发包
```

### 许可证

[MIT](LICENSE)

---

## English

### Features

- **Notch music controls**: Hover over the notch to expand the panel — artwork, track info and a progress bar, with play/pause, previous/next, seek, volume, shuffle and repeat. Works with both Spotify and Apple Music.
- **File shelf**: Drag files, folders or web images onto the notch to stage them (only a path reference is stored; original files stay put). Drag out to move, hold ⌥ to copy. Multi-select, Space for Quick Look, and a right-click menu are all supported.
- **Web images**: Drag an image from a browser onto the notch; it is saved to `~/Library/Application Support/SuperNotch/WebImages/` and added to the shelf.
- **Global hotkeys**: `⌃⌥N` expands / collapses the panel, `⌃⌥S` opens the shelf directly — no mouse needed.
- **Settings**: Launch at login, match the notch colour (pure black), hide the panel over full-screen apps, hover delay, display selection, and Chinese/English interface switch.

### Installation

Download `SuperNotch-<version>.dmg` from [Releases](../../releases) and drag `SuperNotch.app` into your Applications folder.

The first time you control Spotify or Apple Music, macOS asks for Automation permission for each app. Click OK — or enable SuperNotch under System Settings → Privacy & Security → Automation.

### Build from Source

You only need the macOS Command Line Tools:

```bash
bash build.sh
```

The script builds the release binary, assembles `dist/SuperNotch.app`, applies an ad-hoc signature and produces `dist/SuperNotch-<version>.dmg`.

When bumping the version, update both `Resources/Info.plist` and the version label in `Sources/SuperNotch/Views/SettingsView.swift`; the script checks that the two match.

### Shortcuts

| Shortcut | Action |
|---|---|
| `⌃⌥N` | Expand / collapse the notch panel |
| `⌃⌥S` | Open the shelf |
| `Space` | Quick Look the selected shelf item |
| `⌘A` | Select all items in the shelf |
| `⌥` (hold while dragging out) | Copy instead of moving |

### Project Structure

```
Sources/SuperNotch/   Swift sources (AppDelegate, views, music, shelf, window control)
Resources/            Info.plist, icons, English permission strings
build.sh              Build + assemble + sign + package DMG
make-dmg.sh           Generate and verify the distributable
```

### License

[MIT](LICENSE)
