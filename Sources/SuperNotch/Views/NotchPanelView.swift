import SwiftUI
import AppKit

enum NotchLayout {
    /// 封面边长：几乎充满界面宽度（两侧各留 sideMargin 间距）
    static let coverSide: CGFloat = 340
    /// 封面/文本/控件与界面左右边缘的间距
    static let sideMargin: CGFloat = 22
    /// 界面宽度由封面尺寸推导：封面 + 两侧边距
    static let expandedWidth: CGFloat = coverSide + sideMargin * 2
    /// 界面高度：顶部留白 + 模式切换行 + 封面 + 文本 + 进度条 + 控制行 + 底部间距
    static let expandedHeight: CGFloat = 620
}

/// 上边直角、下边大圆角 —— 视觉上像是从摄像头凹槽「长」出来的一块面板。
struct NotchShape: Shape {
    var radius: CGFloat

    func path(in rect: CGRect) -> Path {
        let r = max(0, min(radius, rect.height / 2, rect.width / 2))
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - r))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - r, y: rect.maxY),
                          control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + r, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.maxY - r),
                          control: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

struct GlassBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .popover
        view.blendingMode = .withinWindow
        view.state = .active
        view.appearance = NSAppearance(named: .darkAqua)
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

// MARK: - 主面板
struct NotchPanelView: View {
    @ObservedObject var state: AppState
    let actions: PlayerActions

    var body: some View {
        GeometryReader { geo in
            let radius = min(22, geo.size.height * 0.36)
            ZStack(alignment: .top) {
                ZStack {
                    if state.seamlessBlack {
                        // 硬件凹槽本身是纯黑（#000）。面板用完全不透明的同一纯黑填充，
                        // 展开后与凹槽连成一片，凹槽的边界就「消失」了。
                        Color.black
                    } else {
                        Color.black.opacity(0.88)
                        GlassBackground().opacity(0.35)
                        LinearGradient(
                            colors: [Color.white.opacity(0.10), Color.clear],
                            startPoint: .top, endPoint: .bottom
                        )
                    }
                }
                .mask(NotchShape(radius: radius))
                // 纯黑模式不描边、不投影：硬件刘海的边缘本身就是干净利落的硬边。
                .shadow(
                    color: state.seamlessBlack ? .clear : Color.black.opacity(0.45),
                    radius: state.seamlessBlack ? 0 : 12,
                    y: state.seamlessBlack ? 0 : 5
                )
                .overlay(
                    NotchShape(radius: radius)
                        .stroke(
                            state.seamlessBlack ? Color.clear : Color.white.opacity(0.14),
                            lineWidth: 1
                        )
                )
                // 有文件拖到刘海上时，整块面板亮起绿色描边作为放置反馈
                .overlay(
                    NotchShape(radius: radius)
                        .stroke(
                            Color(red: 0.30, green: 0.85, blue: 0.55)
                                .opacity(state.dragHovering ? 0.95 : 0),
                            lineWidth: 2
                        )
                )

                if state.isExpanded {
                    expandedContent
                        .frame(width: NotchLayout.expandedWidth,
                               height: NotchLayout.expandedHeight,
                               alignment: .top)
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
                        .clipped()
                        .transition(.opacity)
                } else {
                    collapsedContent(size: geo.size)
                        .transition(.opacity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .top)
        }
        .animation(.easeInOut(duration: 0.20), value: state.isExpanded)
    }

    // MARK: 展开态
    private var expandedContent: some View {
        VStack(spacing: 0) {
            Spacer().frame(height: state.contentTopInset + 2)

            // 播放 / 暂存 两页切换
            HStack(spacing: 8) {
                ModeTab(title: L("播放", "Player"), icon: "music.note", badge: 0,
                        selected: !state.shelfMode) { state.shelfMode = false }
                ModeTab(title: L("暂存", "Shelf"), icon: "tray.and.arrow.down",
                        badge: state.shelfItems.count,
                        selected: state.shelfMode) { state.shelfMode = true }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, NotchLayout.sideMargin)

            Spacer().frame(height: 10)

            Group {
                if state.shelfMode {
                    ShelfPanelView(state: state)
                } else {
                    playerContent
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)

            Spacer().frame(height: 10)
        }
        .frame(width: NotchLayout.expandedWidth, height: NotchLayout.expandedHeight)
    }

    /// 播放器页 —— 保留原布局
    private var playerContent: some View {
        VStack(spacing: 0) {
            if !state.musicRunning {
                noMusicView
            } else {
                VStack(spacing: 12) {
                    // 大封面：居中显示，边长几乎充满界面宽度（两侧各留 sideMargin）
                    AlbumArtView(image: state.artwork, side: NotchLayout.coverSide, corner: 22)
                        .shadow(color: .black.opacity(0.55), radius: 18, y: 6)

                    // 曲目信息：居中，最大宽度与封面一致
                    VStack(spacing: 3) {
                        Text(state.track?.displayName ?? L("未在播放", "Not Playing"))
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundColor(.white)
                            .lineLimit(1)
                            .frame(maxWidth: NotchLayout.coverSide)
                        Text(state.track?.displayArtist ?? "—")
                            .font(.system(size: 12))
                            .foregroundColor(.white.opacity(0.6))
                            .lineLimit(1)
                            .frame(maxWidth: NotchLayout.coverSide)
                    }

                    // 进度条
                    ProgressBar(
                        track: state.track,
                        tick: state.progressTick,
                        preview: state.seekPreview,
                        onPreviewChange: { state.seekPreview = $0 },
                        onSeek: { seconds in
                            state.seekPreview = nil
                            actions.seek(seconds)
                        },
                        state: state
                    )
                    .padding(.horizontal, NotchLayout.sideMargin)

                    // 播放控制：全部放在封面下方
                    HStack(spacing: 18) {
                        ControlButton(id: "prev", systemName: "backward.fill", size: 16,
                                      state: state, action: actions.previous)
                        ControlButton(id: "play", systemName: state.track?.isPlaying == true ? "pause.fill" : "play.fill",
                                      size: 21, prominent: true,
                                      state: state, action: actions.togglePlayPause)
                        ControlButton(id: "next", systemName: "forward.fill", size: 16,
                                      state: state, action: actions.next)
                        ControlButton(id: "shuffle", systemName: "shuffle", size: 15,
                                      active: state.track?.shuffle == true,
                                      state: state, action: actions.toggleShuffle)
                        ControlButton(id: "repeat", systemName: "repeat", size: 15,
                                      active: state.track?.repeating == true,
                                      state: state, action: actions.toggleRepeat)

                        Spacer(minLength: 4)

                        HStack(spacing: 6) {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.system(size: 10))
                                .foregroundColor(.white.opacity(0.42))
                            Slider(
                                value: Binding(
                                    get: { Double(state.track?.volume ?? 50) },
                                    set: { actions.setVolume(Int($0)) }
                                ),
                                in: 0...100
                            )
                            .controlSize(.mini)
                            .frame(width: 58)
                        }
                    }
                    .padding(.horizontal, NotchLayout.sideMargin)

                    if let message = state.statusMessage {
                        Button(action: actions.openAutomationSettings) {
                            HStack(spacing: 4) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.system(size: 9))
                                Text(L("需要授权 · 点击开启", "Access Required · Click to Allow"))
                                    .font(.system(size: 9.5))
                            }
                            .foregroundColor(.orange.opacity(0.95))
                        }
                        .buttonStyle(.plain)
                        .lineLimit(1)
                        .help(message)
                    }
                }
            }

            Spacer(minLength: 0)
        }
    }

    private var noMusicView: some View {
        VStack(spacing: 9) {
            MusicMark()
            Text(L("Spotify / Apple Music 未运行", "Spotify / Apple Music Not Running"))
                .font(.system(size: 12.5, weight: .medium))
                .foregroundColor(.white.opacity(0.86))
            HStack(spacing: 8) {
                Button(L("启动 Spotify", "Open Spotify"), action: actions.openSpotify)
                    .tint(Color(red: 0.11, green: 0.73, blue: 0.36))
                Button(L("启动 Apple Music", "Open Apple Music"), action: actions.openAppleMusic)
                    .tint(Color(red: 0.98, green: 0.32, blue: 0.38))
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.small)
        }
        .frame(maxWidth: .infinity, minHeight: 76)
    }

    // MARK: 收起态（凹槽左右两侧露出一点封面和小均衡器）
    private func collapsedContent(size: CGSize) -> some View {
        let side = max(14, min(20, size.height - 10))
        return ZStack {
            HStack(spacing: 5) {
                AlbumArtView(image: state.artwork, side: side, corner: 4)
                    .opacity(state.artwork == nil ? 0.35 : 0.95)
                Spacer(minLength: 0)
                MiniEqualizer(playing: state.track?.isPlaying == true)
                Spacer(minLength: 0)
                Image(systemName: state.track?.isPlaying == true ? "waveform" : "music.note")
                    .font(.system(size: 9, weight: .semibold))
                    .foregroundColor(.white.opacity(0.45))
            }
            .padding(.horizontal, 9)

            if state.dragHovering {
                Color.black.opacity(0.78)
                HStack(spacing: 5) {
                    Image(systemName: "plus.circle.fill")
                    Text(L("松手暂存", "Drop to Stage"))
                }
                .font(.system(size: 10.5, weight: .medium))
                .foregroundColor(.white)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

// MARK: - 子组件
/// 播放 / 暂存 分页按钮
struct ModeTab: View {
    let title: String
    let icon: String
    let badge: Int
    let selected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 5) {
                Image(systemName: icon)
                    .font(.system(size: 10.5, weight: .semibold))
                Text(title)
                    .font(.system(size: 11, weight: selected ? .semibold : .medium))
                if badge > 0 {
                    Text("\(badge)")
                        .font(.system(size: 9, weight: .bold).monospacedDigit())
                        .foregroundColor(.white.opacity(0.85))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.white.opacity(selected ? 0.24 : 0.10)))
                }
            }
            .foregroundColor(.white.opacity(selected ? 1 : 0.52))
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color.white.opacity(selected ? 0.16 : 0.05)))
        }
        .buttonStyle(.plain)
    }
}

struct AlbumArtView: View {
    let image: NSImage?
    var side: CGFloat
    var corner: CGFloat

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                ZStack {
                    LinearGradient(
                        colors: [Color(white: 0.17), Color(white: 0.07)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                    Image(systemName: "music.note")
                        .font(.system(size: side * 0.38))
                        .foregroundColor(.white.opacity(0.5))
                }
            }
        }
        .frame(width: side, height: side)
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: corner, style: .continuous)
                .stroke(Color.white.opacity(0.14), lineWidth: 0.5)
        )
        .shadow(color: .black.opacity(0.45), radius: 8, y: 3)
    }
}

struct MusicMark: View {
    var body: some View {
        ZStack {
            Circle()
                .fill(LinearGradient(
                    colors: [Color(red: 0.98, green: 0.36, blue: 0.44),
                             Color(red: 0.90, green: 0.22, blue: 0.35)],
                    startPoint: .top, endPoint: .bottom
                ))
                .frame(width: 22, height: 22)
            Image(systemName: "music.note")
                .font(.system(size: 11, weight: .bold))
                .foregroundColor(.white)
        }
    }
}

struct MiniEqualizer: View {
    let playing: Bool
    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.white.opacity(playing ? 0.75 : 0.28))
                    .frame(width: 2, height: playing ? [5, 9, 7, 11][index] : 3)
            }
        }
        .frame(height: 12)
    }
}

/// 用 ButtonStyle 的 isPressed 做反馈，不需要 @State 宏
struct NotchButtonStyle: ButtonStyle {
    var prominent: Bool = false
    var diameter: CGFloat = 32
    var active: Bool = false
    var hovered: Bool = false

    func makeBody(configuration: Configuration) -> some View {
        let pressed = configuration.isPressed
        // 按下 > 激活态 > 悬停 > 默认，优先级从高到低决定底色
        var alpha: Double
        if active {
            alpha = pressed ? 0.62 : 0.36
        } else if hovered {
            alpha = prominent ? 0.30 : 0.22
        } else {
            alpha = prominent ? (pressed ? 0.34 : 0.16) : (pressed ? 0.24 : 0.08)
        }
        let fill = active
            ? Color(red: 0.11, green: 0.73, blue: 0.36).opacity(alpha)
            : Color.white.opacity(alpha)
        return configuration.label
            .frame(width: diameter, height: diameter)
            .background(Circle().fill(fill))
            .overlay(
                Circle()
                    .stroke(
                        active ? Color.clear : Color.white.opacity(hovered ? 0.5 : 0),
                        lineWidth: 1.4
                    )
            )
            .contentShape(Circle())
            .scaleEffect(pressed ? 0.90 : (hovered ? 1.20 : 1.0))
    }
}

struct ControlButton: View {
    let id: String
    let systemName: String
    var size: CGFloat
    var prominent: Bool = false
    var active: Bool = false
    @ObservedObject var state: AppState
    let action: () -> Void

    private var hovered: Bool { state.hoveredButton == id }

    var body: some View {
        Button(action: action) {
            Image(systemName: systemName)
                .font(.system(size: size, weight: .semibold))
                .foregroundColor(active ? Color(red: 0.30, green: 0.85, blue: 0.55) : .white)
        }
        .buttonStyle(NotchButtonStyle(prominent: prominent, diameter: prominent ? 42 : 32, active: active, hovered: hovered))
        .onHover { inside in
            if inside {
                state.hoveredButton = id
            } else if state.hoveredButton == id {
                state.hoveredButton = nil
            }
        }
        .accessibilityLabel(systemName)
    }
}

struct ProgressBar: View {
    let track: Track?
    let tick: Date
    let preview: TimeInterval?
    let onPreviewChange: (TimeInterval?) -> Void
    let onSeek: (TimeInterval) -> Void
    @ObservedObject var state: AppState

    var body: some View {
        let duration = max(1, track?.duration ?? 1)
        let current = preview ?? track?.currentPosition(at: tick) ?? 0
        let ratio = CGFloat(min(max(current / duration, 0), 1))
        let hovered = state.hoverProgress

        return VStack(spacing: 3) {
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(hovered ? 0.30 : 0.16))
                        .frame(height: hovered ? 5 : 4)
                    Capsule()
                        .fill(Color.white.opacity(hovered ? 1.0 : 0.92))
                        .frame(width: max(0, geo.size.width * ratio), height: hovered ? 5 : 4)
                    Circle()
                        .fill(Color.white)
                        .frame(width: hovered ? 10 : 7, height: hovered ? 10 : 7)
                        .offset(x: max(0, geo.size.width * ratio - (hovered ? 5 : 3.5)))
                        .opacity(preview == nil ? (hovered ? 1 : 0.65) : 1)
                }
                .frame(height: hovered ? 14 : 10)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            onPreviewChange(clamped(value, width: geo.size.width, duration: duration))
                        }
                        .onEnded { value in
                            onSeek(clamped(value, width: geo.size.width, duration: duration))
                        }
                )
                .onHover { inside in state.hoverProgress = inside }
            }
            .frame(height: 14)

            HStack {
                Text(current.clockString)
                Spacer()
                Text((track?.duration ?? 0).clockString)
            }
            .font(.system(size: 9.5, weight: .medium).monospacedDigit())
            .foregroundColor(.white.opacity(hovered ? 0.7 : 0.48))
        }
    }

    private func clamped(_ value: DragGesture.Value, width: CGFloat, duration: TimeInterval) -> TimeInterval {
        Double(min(max(value.location.x / max(1, width), 0), 1)) * duration
    }
}
