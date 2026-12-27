import SwiftUI
import AppKit

struct ScreenOption: Identifiable {
    let id: UInt32
    let name: String
    let hasNotch: Bool
}

struct SettingsView: View {
    @ObservedObject var state: AppState
    let actions: PlayerActions
    let screens: [ScreenOption]
    let onTargetScreenChange: (UInt32) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                    .resizable()
                    .frame(width: 40, height: 40)
                    .cornerRadius(9)
                VStack(alignment: .leading, spacing: 2) {
                    Text("SuperNotch")
                        .font(.system(size: 16, weight: .semibold))
                    Text(L("让刘海变得更有趣", "Make your notch more fun"))
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                Spacer()
            }

            Divider()

            Group {
                VStack(alignment: .leading, spacing: 3) {
                    Toggle(L("英文界面", "English Interface"), isOn: Binding(
                        get: { state.language == .english },
                        set: { state.language = $0 ? .english : .chinese }
                    ))
                    Text(L("开启后界面切换为英文；关闭则恢复简体中文。",
                           "When on, the app uses English; turn off to switch back to Simplified Chinese."))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Text(L("全局快捷键", "Global Shortcuts"))
                        .font(.system(size: 12, weight: .medium))
                    Text(L("⌃⌥N 展开 / 收起面板：不依赖鼠标，鼠标不在刘海上、或前台全屏时也能叫出面板；被快捷键打开时面板保持展开，再按一次关闭。⌃⌥S 直接打开暂存区。",
                           "⌃⌥N expands / collapses the panel without the mouse, even when the cursor is away from the notch or a full-screen app is active. When opened by shortcut, the panel stays expanded; press again to close. ⌃⌥S opens the Shelf directly."))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Toggle(L("开机时自动启动", "Launch at Login"), isOn: Binding(
                        get: { state.launchAtLogin },
                        set: { state.setLaunchAtLogin($0) }
                    ))
                    Text(L("登录 macOS 后自动在后台运行 SuperNotch（不显示 Dock 图标，只留菜单栏图标）。",
                           "Runs SuperNotch in the background after logging in to macOS (no Dock icon, just a menu bar icon)."))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let message = state.loginItemMessage {
                        HStack(spacing: 6) {
                            Text(message)
                                .font(.system(size: 10))
                                .foregroundColor(.orange)
                                .fixedSize(horizontal: false, vertical: true)
                            if state.loginItemNeedsApproval {
                                Button(L("打开登录项设置", "Open Login Items Settings")) { state.openLoginItemsSettings() }
                                    .buttonStyle(.link)
                                    .font(.system(size: 10))
                            }
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    Toggle(L("面板与刘海同色（纯黑）", "Match Panel to Notch (Pure Black)"), isOn: $state.seamlessBlack)
                    Text(L("开启后面板为不透明纯黑，与摄像头凹槽连成一体，展开时看不出凹槽边界；关闭则恢复半透明玻璃质感。",
                           "Makes the panel opaque pure black so it blends into the camera housing with no visible seam when expanded; turn off for a translucent glass look."))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Toggle(L("全屏应用时隐藏弹窗", "Hide Panel in Full-Screen Apps"), isOn: $state.disableOnFullscreen)
                    Text(L("当任意应用处于全屏（如 PowerPoint 放映幻灯片）时，即使鼠标悬停在刘海处也不弹出面板。关闭则此限制失效。",
                           "When any app is full-screen (e.g. a PowerPoint slideshow), hovering the notch won't open the panel. Turn off to disable this restriction."))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 3) {
                    Toggle(L("复制拖出后从暂存区移除", "Remove from Shelf After Copying"), isOn: $state.shelfRemoveOnDragOut)
                    Text(L("拖出规则：直接拖出＝把文件移动到目标位置；拖出时按住 ⌥ Option＝复制，原位置文件保留。移动后文件本体已搬走，暂存引用会自动清除；此开关只决定复制拖出后是否仍留在暂存区。Cmd / Shift 可多选一起拖出。",
                           "Drag-out rules: dragging out moves the file to the target; holding ⌥ Option while dragging copies it and keeps the original. After a move the original is gone, so the Shelf entry is always cleared; this switch only controls whether copied items stay in the Shelf. Use Cmd / Shift to select multiple items and drag them together."))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Text(L("网页图片：从浏览器直接拖到刘海即可暂存，图片会另存到 ~/Library/Application Support/SuperNotch/WebImages/（右键「在 Finder 中显示」可定位）。只新增文件，不改动网页或任何本地文件。放在应用支持目录而非「下载」，避免系统弹出文件夹访问授权。",
                           "Web images: drag an image straight from a browser onto the notch to stage it. The image is saved to ~/Library/Application Support/SuperNotch/WebImages/ (right-click to “Reveal in Finder”). Only new files are added; web pages and local files are never modified. It lives in Application Support rather than Downloads to avoid folder-access prompts."))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(L("悬停触发延迟", "Hover Delay"))
                        Spacer()
                        Text(String(format: "%.2f %@", state.hoverDelay, L("秒", "s")))
                            .foregroundColor(.secondary)
                            .font(.system(size: 11).monospacedDigit())
                    }
                    Slider(value: $state.hoverDelay, in: 0...0.6, step: 0.05)
                    Text(L("鼠标停在刘海上多久后展开面板。设为 0 可即时弹出。",
                           "How long the cursor must rest on the notch before the panel expands. Set to 0 for instant expansion."))
                        .font(.system(size: 10))
                        .foregroundColor(.secondary)
                }

                if !screens.isEmpty {
                    Picker(L("显示位置", "Display"), selection: Binding(
                        get: { state.targetDisplay },
                        set: { onTargetScreenChange($0) }
                    )) {
                        Text(L("自动（优先带刘海的内建屏幕）", "Automatic (prefer built-in display with notch)")).tag(UInt32(0))
                        ForEach(screens) { screen in
                            Text(screen.hasNotch ? L("\(screen.name) · 刘海", "\(screen.name) · Notch") : screen.name)
                                .tag(screen.id)
                        }
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: state.targetHasNotch ? "checkmark.circle.fill" : "info.circle.fill")
                        .foregroundColor(state.targetHasNotch ? .green : .orange)
                    Text(state.targetHasNotch
                         ? L("已在「\(state.targetScreenName)」检测到摄像头凹槽",
                             "Camera notch detected on “\(state.targetScreenName)”")
                         : L("当前屏幕没有物理刘海，面板会显示在屏幕顶部中央（覆盖菜单栏中段）",
                             "This display has no physical notch; the panel will appear centered at the top (covering the middle of the menu bar)"))
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text(L("Spotify / Apple Music 自动化权限", "Spotify / Apple Music Automation Access"))
                    .font(.system(size: 12, weight: .semibold))
                Text(L("Spotify 的切歌信息与封面来自系统通知（无需权限）；Apple Music 的曲目信息与封面需要自动化权限读取。播放/暂停、上一首/下一首、拖动进度、音量、随机/循环在两个应用里都需要「自动化」权限：首次使用时系统会分别弹窗询问，请点「好」。",
                       "Spotify track changes and artwork come from system notifications (no permission needed); Apple Music track info and artwork require Automation permission. Play/pause, previous/next, seek, volume, shuffle and repeat need Automation permission in both apps: macOS asks separately on first use — click “OK”."))
                    .font(.system(size: 10.5))
                    .foregroundColor(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Button(L("打开系统设置", "Open System Settings")) { actions.openAutomationSettings() }
                    Button(L("重新检测", "Check Again")) { actions.retryAutomation() }
                    Spacer()
                    if let message = state.statusMessage {
                        Text(L("权限异常", "Permission Issue"))
                            .font(.system(size: 10))
                            .foregroundColor(.orange)
                            .help(message)
                    }
                }
                .controlSize(.small)
            }

            Divider()

            HStack {
                Text(L("把鼠标移到屏幕顶部刘海处即可展开；移开自动收起。",
                       "Hover the notch at the top of the display to expand; move away to collapse."))
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
                Spacer()
                Text("v1.8.0")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
        }
        .padding(20)
        .frame(width: 410)
    }
}
