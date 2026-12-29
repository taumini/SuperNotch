import SwiftUI
import AppKit

struct ScreenOption: Identifiable {
    let id: UInt32
    let name: String
    let hasNotch: Bool
}

/// 设置项右侧的问号图标，悬停显示说明，避免长段说明把窗口撑高。
private struct HelpTip: View {
    let text: String

    var body: some View {
        Image(systemName: "questionmark.circle")
            .font(.system(size: 12))
            .foregroundColor(.secondary)
            .help(text)
            .accessibilityLabel(text)
    }
}

struct SettingsView: View {
    @ObservedObject var state: AppState
    let actions: PlayerActions
    let screens: [ScreenOption]
    @ObservedObject var updater: Updater
    let onTargetScreenChange: (UInt32) -> Void

    private var updateButtonTitle: String {
        switch updater.phase {
        case .checking: return "正在检查…"
        case .downloading: return "正在下载…"
        case .downloaded: return "安装并重启"
        case .installing: return "正在安装…"
        case .available: return "下载更新"
        default: return "检查更新"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(nsImage: NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath))
                    .resizable()
                    .frame(width: 40, height: 40)
                    .cornerRadius(9)
                VStack(alignment: .leading, spacing: 2) {
                    Text("SuperNotch")
                        .font(.system(size: 16, weight: .semibold))
                    Text("让刘海变得更有趣")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                }
                Spacer()
            }

            Divider()

            VStack(alignment: .leading, spacing: 9) {
                HStack {
                    Text("全局快捷键")
                    Text("⌃⌥N / ⌃⌥S")
                        .font(.system(size: 11))
                        .foregroundColor(.secondary)
                    Spacer()
                    HelpTip(text: "⌃⌥N 展开 / 收起面板：不依赖鼠标，鼠标不在刘海上、或前台全屏时也能叫出面板；被快捷键打开时面板保持展开，再按一次关闭。⌃⌥S 直接打开暂存区。")
                }

                HStack {
                    Toggle("开机时自动启动", isOn: Binding(
                        get: { state.launchAtLogin },
                        set: { state.setLaunchAtLogin($0) }
                    ))
                    Spacer()
                    HelpTip(text: "登录 macOS 后自动在后台运行 SuperNotch（不显示 Dock 图标，只留菜单栏图标）。")
                }
                if let message = state.loginItemMessage {
                    HStack(spacing: 6) {
                        Text(message)
                            .font(.system(size: 10))
                            .foregroundColor(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                        if state.loginItemNeedsApproval {
                            Button("打开登录项设置") { state.openLoginItemsSettings() }
                                .buttonStyle(.link)
                                .font(.system(size: 10))
                        }
                    }
                }

                HStack {
                    Toggle("面板与刘海同色（纯黑）", isOn: $state.seamlessBlack)
                    Spacer()
                    HelpTip(text: "开启后面板为不透明纯黑，与摄像头凹槽连成一体，展开时看不出凹槽边界；关闭则恢复半透明玻璃质感。")
                }

                HStack {
                    Toggle("全屏应用时隐藏弹窗", isOn: $state.disableOnFullscreen)
                    Spacer()
                    HelpTip(text: "当任意应用处于全屏（如 PowerPoint 放映幻灯片）时，即使鼠标悬停在刘海处也不弹出面板。关闭则此限制失效。")
                }

                HStack {
                    Toggle("复制拖出后从暂存区移除", isOn: $state.shelfRemoveOnDragOut)
                    Spacer()
                    HelpTip(text: "拖出规则：直接拖出＝把文件移动到目标位置；拖出时按住 ⌥ Option＝复制，原位置文件保留。移动后文件本体已搬走，暂存引用会自动清除；此开关只决定复制拖出后是否仍留在暂存区。Cmd / Shift 可多选一起拖出。\n\n网页图片：从浏览器直接拖到刘海即可暂存，图片会另存到 ~/Library/Application Support/SuperNotch/WebImages/（右键「在 Finder 中显示」可定位）。只新增文件，不改动网页或任何本地文件。放在应用支持目录而非「下载」，避免系统弹出文件夹访问授权。")
                }

                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("悬停触发延迟")
                        Spacer()
                        Text(String(format: "%.2f %@", state.hoverDelay, "秒"))
                            .foregroundColor(.secondary)
                            .font(.system(size: 11).monospacedDigit())
                        HelpTip(text: "鼠标停在刘海上多久后展开面板。设为 0 可即时弹出。")
                    }
                    Slider(value: $state.hoverDelay, in: 0...0.6, step: 0.05)
                }

                if !screens.isEmpty {
                    HStack {
                        Picker("显示位置", selection: Binding(
                            get: { state.targetDisplay },
                            set: { onTargetScreenChange($0) }
                        )) {
                            Text("自动（优先带刘海的内建屏幕）").tag(UInt32(0))
                            ForEach(screens) { screen in
                                Text(screen.hasNotch ? "\(screen.name) · 刘海" : screen.name)
                                    .tag(screen.id)
                            }
                        }
                        HelpTip(text: "选择在哪个屏幕显示刘海面板；「自动」优先使用带刘海的内建屏幕。")
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: state.targetHasNotch ? "checkmark.circle.fill" : "info.circle.fill")
                        .foregroundColor(state.targetHasNotch ? .green : .orange)
                    Text(state.targetHasNotch
                         ? "已在「\(state.targetScreenName)」检测到摄像头凹槽"
                         : "当前屏幕没有物理刘海，面板会显示在屏幕顶部中央（覆盖菜单栏中段）")
                        .font(.system(size: 10.5))
                        .foregroundColor(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 4) {
                    Text("Spotify / Apple Music 自动化权限")
                        .font(.system(size: 12, weight: .semibold))
                    HelpTip(text: "Spotify 的切歌信息与封面来自系统通知（无需权限）；Apple Music 的曲目信息与封面需要自动化权限读取。播放/暂停、上一首/下一首、拖动进度、音量、随机/循环在两个应用里都需要「自动化」权限：首次使用时系统会分别弹窗询问，请点「好」。")
                }
                HStack {
                    Button("打开系统设置") { actions.openAutomationSettings() }
                    Button("重新检测") { actions.retryAutomation() }
                    Spacer()
                    if let message = state.statusMessage {
                        Text("权限异常")
                            .font(.system(size: 10))
                            .foregroundColor(.orange)
                            .help(message)
                    }
                }
                .controlSize(.small)
            }

            Divider()

            VStack(alignment: .leading, spacing: 8) {
                Text("软件更新")
                    .font(.system(size: 12, weight: .semibold))
                HStack {
                    Toggle("自动更新", isOn: $state.autoUpdate)
                    Spacer()
                    HelpTip(text: "每天检查一次 GitHub Releases，发现新版本时弹窗提示「更新 / 忽略」；点击更新后下载，下载完成点「安装并重启」即可。关闭后仍可手动点击「检查更新」。")
                }
                HStack(spacing: 8) {
                    Button(updateButtonTitle) { updater.primaryAction() }
                        .controlSize(.small)
                        .disabled(updater.isBusy)
                    Button("项目主页") { NSWorkspace.shared.open(Updater.homepageURL) }
                        .controlSize(.small)
                    if case .failed = updater.phase {
                        Button("手动更新") {
                            NSWorkspace.shared.open(updater.releasePageURL ?? Updater.fallbackReleasePageURL)
                        }
                        .controlSize(.small)
                    }
                    Spacer()
                }
                updateDetail
            }

            Divider()

            HStack {
                Spacer()
                Text("v1.9.0")
                    .font(.system(size: 10))
                    .foregroundColor(.secondary)
            }
        }
        .padding(20)
        .frame(width: 410, alignment: .leading)
    }

    @ViewBuilder
    private var updateDetail: some View {
        switch updater.phase {
        case .idle:
            EmptyView()
        case .checking:
            Text("正在检查 GitHub 上的最新版本…")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        case .upToDate:
            Text("已是最新版本（v\(Updater.currentVersion)）")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
        case .available(let version):
            Text("发现新版本 v\(version)（当前 v\(Updater.currentVersion)）")
                .font(.system(size: 10))
                .foregroundColor(.green)
        case .downloading(_, let progress):
            HStack(spacing: 8) {
                ProgressView(value: progress)
                    .frame(width: 200)
                Text("\(Int((progress * 100).rounded()))%")
                    .font(.system(size: 10).monospacedDigit())
                    .foregroundColor(.secondary)
            }
        case .downloaded(let version):
            Text("v\(version) 已下载，点击「安装并重启」完成更新。")
                .font(.system(size: 10))
                .foregroundColor(.green)
                .fixedSize(horizontal: false, vertical: true)
        case .installing(let version):
            Text("正在安装 v\(version)，完成后会自动重启…")
                .font(.system(size: 10))
                .foregroundColor(.secondary)
        case .failed(let detail):
            Text("更新失败：\(detail)")
                .font(.system(size: 10))
                .foregroundColor(.orange)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
