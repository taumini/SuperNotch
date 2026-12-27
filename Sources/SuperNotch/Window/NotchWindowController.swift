import AppKit
import SwiftUI
import QuartzCore
import CoreGraphics

/// 无边框、透明、置顶的面板。使用 nonactivatingPanel，点击控制按钮不会把焦点从当前应用抢走。
private final class NotchPanel: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

/// 容器上的 trackingArea 只用来「立刻唤醒一次判定」，真正的悬停状态由下面的
/// NSEvent.mouseLocation 轮询决定 —— 后者不需要辅助功能权限，全屏/非活跃应用下同样可靠。
/// 同时它也是整个窗口的拖放接收者：收起态（刘海条）也能直接拖文件进来。
private final class NotchContainerView: NSView {
    var onPointerEvent: (() -> Void)?
    var onFilesDropped: (([URL]) -> Void)?
    var onDragStateChange: ((_ active: Bool, _ hovering: Bool) -> Void)?
    var onDropNotice: ((String) -> Void)?
    private var trackingArea: NSTrackingArea?

    /// 本地文件 + 网页图片：可接收的粘贴板类型统一由 WebImageDrop 定义
    private static let draggedTypes: [NSPasteboard.PasteboardType] = WebImageDrop.acceptedTypes

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        registerForDraggedTypes(Self.draggedTypes)
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        registerForDraggedTypes(Self.draggedTypes)
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingArea { removeTrackingArea(trackingArea) }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingArea = area
    }

    override func mouseEntered(with event: NSEvent) { onPointerEvent?() }
    override func mouseExited(with event: NSEvent) { onPointerEvent?() }

    // MARK: NSDraggingDestination —— 拖入文件/文件夹
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        // 普通文字、非图片链接不该显示「松手暂存」却什么都不做
        guard WebImageDrop.canHandle(sender.draggingPasteboard) else { return [] }
        onDragStateChange?(true, true)
        return .copy
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        WebImageDrop.canHandle(sender.draggingPasteboard) ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onDragStateChange?(false, false)
    }

    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { true }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pasteboard = sender.draggingPasteboard
        let urls = Self.fileURLs(from: pasteboard)
        onDragStateChange?(false, false)

        // 1) 本地文件：保持原有行为（只存路径引用，不移动文件本体）
        if !urls.isEmpty {
            onFilesDropped?(urls)
            return true
        }

        // 2) 网页图片：落地成真实文件后再加入暂存区（异步，下载可能耗时）
        guard WebImageDrop.canHandle(pasteboard) else { return false }
        onDropNotice?(L("正在保存网页图片…", "Saving web image…"))
        WebImageDrop.materialize(pasteboard) { [weak self] result in
            switch result {
            case .success(let saved):
                self?.onFilesDropped?([saved])
                self?.onDropNotice?(L("已暂存网页图片：\(saved.lastPathComponent)", "Web image staged: \(saved.lastPathComponent)"))
            case .failure(let error):
                self?.onDropNotice?(error.localizedDescription)
                NSLog("[SuperNotch] 网页图片暂存失败：\(error.localizedDescription)")
            }
        }
        return true
    }

    private static func fileURLs(from pasteboard: NSPasteboard) -> [URL] {
        var urls: [URL] = []
        if let nsurls = pasteboard.readObjects(
            forClasses: [NSURL.self],
            options: [.urlReadingFileURLsOnly: true]
        ) as? [NSURL] {
            urls = nsurls.map { $0 as URL }
        }
        if urls.isEmpty,
           let names = pasteboard.propertyList(
            forType: NSPasteboard.PasteboardType("NSFilenamesPboardType")
           ) as? [String] {
            urls = names.map { URL(fileURLWithPath: $0) }
        }
        return urls.filter(\.isFileURL)
    }

    override func concludeDragOperation(_ sender: NSDraggingInfo?) {
        onDragStateChange?(false, false)
    }
}

final class NotchWindowController: NSObject {
    private let state: AppState
    private let actions: PlayerActions

    private var geometry: NotchGeometry
    private var panel: NotchPanel!
    private var progressTimer: Timer?
    private var mousePollTimer: Timer?
    private var hoverSince: Date?
    private var hoverLeftSince: Date?     // 悬停计时宽限：抵抗边缘抖动/指针漂移
    private var exitSince: Date?
    private var isAnimating = false
    private var animatingSince: Date?      // 动画看门狗：completion 丢失时强制复位
    private var dragIdleSince: Date?       // 鼠标已松开但拖拽标志仍为 true 的持续时间
    /// 状态机唯一真相源：窗口「应该」是展开还是收起。
    /// 绝不从 panel.frame 反推 —— 窗口可能被 SwiftUI 内容撑高或停在动画中间态。
    private var targetExpanded = false
    private var pinned = false
    /// 全局快捷键强制收起后抑制悬停展开，直到鼠标离开判定区一次。
    /// 否则鼠标恰好停在刘海上时按快捷键，0.1s 后 pollMouse 又把它打开，看起来像关不掉。
    private var suppressHover = false

    private let expandedWidth = NotchLayout.expandedWidth
    private let expandedHeight = NotchLayout.expandedHeight
    private let collapseGrace: TimeInterval = 0.32

    init(state: AppState, actions: PlayerActions, screen: NSScreen) {
        self.state = state
        self.actions = actions
        self.geometry = NotchGeometry(screen: screen)
        super.init()
        publishGeometry()
        buildWindow()
        startTimers()
    }

    deinit {
        progressTimer?.invalidate()
        mousePollTimer?.invalidate()
    }

    // MARK: - 构建窗口
    private func buildWindow() {
        let rect = geometry.collapsedFrame()
        let window = NotchPanel(
            contentRect: rect,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        window.isOpaque = false
        window.backgroundColor = .clear
        // 纯黑面板与硬件刘海一样是干净的硬边；NSWindow 的窗口级阴影会在浅色
        // 壁纸上糊出一圈灰晕，反而让凹槽更显眼。阴影改由 SwiftUI 在玻璃模式下绘制。
        window.hasShadow = false
        window.level = SNWindowLevel.notchPanel
        window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        window.isMovable = false
        window.hidesOnDeactivate = false
        window.acceptsMouseMovedEvents = true
        window.ignoresMouseEvents = false
        window.isReleasedWhenClosed = false
        window.animationBehavior = .none
        window.appearance = NSAppearance(named: .darkAqua)

        let container = NotchContainerView(frame: NSRect(origin: .zero, size: rect.size))
        container.wantsLayer = true
        container.onPointerEvent = { [weak self] in self?.pollMouse() }
        container.onDragStateChange = { [weak self] active, _ in
            guard let self else { return }
            // 从暂存区拖出时鼠标会经过本容器（它同时也是 drop destination），
            // 这些回调属于同一条拖出会话，不能反过来把会话标志清掉、更不能显示「松手暂存」。
            guard !self.state.dragOutActive else { return }
            if active {
                self.state.dragSessionActive = true
                self.state.dragHovering = true
            } else {
                self.state.resetDragState()
            }
        }
        container.onDropNotice = { [weak self] message in
            self?.state.showShelfNotice(message)
        }
        container.onFilesDropped = { [weak self] urls in
            guard let self else { return }
            self.state.resetDragState()     // 拖入完成：无论回调顺序如何，状态必须干净
            self.state.addToShelf(urls: urls)
            self.state.shelfMode = true
            self.hoverSince = nil
            self.exitSince = nil
            self.dragIdleSince = nil
            if !self.state.isExpanded { self.setExpanded(true) }
        }

        let hosting = NSHostingView(rootView: NotchPanelView(state: state, actions: actions))
        hosting.translatesAutoresizingMaskIntoConstraints = false
        hosting.appearance = NSAppearance(named: .darkAqua)
        container.addSubview(hosting)
        NSLayoutConstraint.activate([
            hosting.leadingAnchor.constraint(equalTo: container.leadingAnchor),
            hosting.trailingAnchor.constraint(equalTo: container.trailingAnchor),
            hosting.topAnchor.constraint(equalTo: container.topAnchor),
            hosting.bottomAnchor.constraint(equalTo: container.bottomAnchor)
        ])

        window.contentView = container
        window.orderFrontRegardless()
        panel = window
    }

    private func publishGeometry() {
        state.contentTopInset = geometry.contentTopInset
        state.targetHasNotch = geometry.hasNotch
        state.targetScreenName = geometry.screen.displayName
    }

    // MARK: - 屏幕切换 / 可见性
    func move(to screen: NSScreen) {
        geometry = NotchGeometry(screen: screen)
        publishGeometry()
        targetExpanded = false
        state.isExpanded = false
        state.resetDragState()
        isAnimating = false
        animatingSince = nil
        dragIdleSince = nil
        hoverSince = nil
        exitSince = nil
        panel.setFrame(geometry.collapsedFrame(), display: true)
        panel.orderFrontRegardless()
        panel.invalidateShadow()
    }

    /// 菜单栏「打开暂存区」：切到暂存页并让面板常驻，方便从容拖入/拖出
    func showShelf() {
        state.shelfMode = true
        hoverSince = nil
        exitSince = nil
        if !state.isExpanded { setExpanded(true) }
    }

    /// 菜单栏里「保持面板展开」，也是 --pinned 启动参数使用的入口
    func setPinned(_ value: Bool) {
        pinned = value
        if value {
            suppressHover = false
            hoverSince = nil
            exitSince = nil
            if !state.isExpanded { setExpanded(true) }
        } else {
            pollMouse()
        }
    }

    /// 供全局快捷键判断当前是否已经打开（读状态机真相源，不读窗口 frame）
    var isExpandedNow: Bool { targetExpanded }

    /// 全局快捷键强制关闭：解钉并立即收起，同时抑制悬停展开直到鼠标离开一次。
    func forceCollapse() {
        pinned = false
        suppressHover = true
        hoverSince = nil
        hoverLeftSince = nil
        exitSince = nil
        if targetExpanded { setExpanded(false) }
    }

    // MARK: - 悬停状态机（唯一的判定入口）
    private func pollMouse() {
        // 动画 completion 偶尔丢失，会让 isAnimating 永久为 true；超时强制复位并对齐窗口。
        if isAnimating, let began = animatingSince,
           Date().timeIntervalSince(began) > 1.2 {
            NSLog("[SuperNotch] 展开动画回调超时，已强制复位")
            isAnimating = false
            animatingSince = nil
            panel.setFrame(currentTargetFrame(), display: true)
        }

        let mouseDown = NSEvent.pressedMouseButtons != 0
        // 关键：只有鼠标主键真的按住时才允许「拖拽会话」冻结状态机。
        // 鼠标一松开就无条件清标志 —— 任何结束回调漏掉都不可能永久卡死悬停。
        if state.dragSessionActive && !mouseDown {
            state.resetDragState()
            dragIdleSince = nil
        }

        // 预览窗口 / 右键菜单打开时冻结收起，否则鼠标一移开刘海，面板缩回会打断操作
        guard !pinned, !state.panelHold, !isAnimating, state.shelfTransferProgress == nil else { return }
        if state.dragSessionActive && mouseDown { return }

        let point = NSEvent.mouseLocation   // AppKit 全局坐标，左下角原点，无需权限
        // 判定区域永远用「几何目标 frame」，绝不读 panel.frame：
        // 暂存页内容可能把窗口撑高、或窗口停在动画中间态，用实际尺寸会把
        // 收起态误判成已展开，导致此后再也不触发展开（只在有暂存文件时出现）。
        let hitFrame = currentTargetFrame()
        let inside = hitFrame.insetBy(dx: -3, dy: -3).contains(point)
        let now = Date()

        if inside {
            hoverLeftSince = nil
            exitSince = nil
            if suppressHover {
                // 快捷键刚关闭面板，鼠标还没离开判定区：不要自动重新展开
                hoverSince = nil
            } else if targetExpanded {
                hoverSince = nil
            } else {
                if hoverSince == nil { hoverSince = now; hoverLeftSince = nil }
                if now.timeIntervalSince(hoverSince!) >= state.hoverDelay {
                    // 全屏应用运行时，按设置禁止弹出
                    if state.disableOnFullscreen, frontmostAppIsFullscreen() {
                        return
                    }
                    hoverSince = nil
                    setExpanded(true)
                }
            }
        } else {
            suppressHover = false
            // 鼠标在刘海边缘抖动或系统指针漂移时，给 0.2s 宽限再清零计时。
            // 否则 hoverDelay 较长（如 0.6s）时计时被反复打断，看起来就是「永不弹出」。
            if hoverSince != nil {
                if hoverLeftSince == nil { hoverLeftSince = now }
                if now.timeIntervalSince(hoverLeftSince!) > 0.2 {
                    hoverSince = nil
                    hoverLeftSince = nil
                }
            }
            if targetExpanded {
                if exitSince == nil { exitSince = now }
                if now.timeIntervalSince(exitSince!) >= collapseGrace {
                    exitSince = nil
                    setExpanded(false)
                }
            } else {
                exitSince = nil
            }
        }
    }

    private func currentTargetFrame() -> NSRect {
        targetExpanded
            ? geometry.expandedFrame(width: expandedWidth, height: expandedHeight)
            : geometry.collapsedFrame()
    }

    // MARK: - 全屏检测（权限无关，使用 CoreGraphics 窗口列表）
    /// 前台应用是否正在刘海所在屏幕上全屏（窗口铺满整块屏幕，菜单栏被遮挡）。
    private func frontmostAppIsFullscreen() -> Bool {
        guard let frontmost = NSWorkspace.shared.frontmostApplication else { return false }
        let screenFrame = geometry.screen.frame
        let pid = frontmost.processIdentifier
        // 访达（Finder）永远持有一个铺满整屏、layer 为负的「桌面」窗口。
        // 若把它算进全屏判定，前台是访达时会被误判成全屏应用，悬停刘海便永不弹出。
        // 因此：① 用 excludeDesktopElements 去掉壁纸/桌面图标/程序坞等桌面元素；
        //      ② 再跳过 layer < 0 的伪窗口，只认真正的应用窗口（v1.3.4 修复）。
        guard let list = CGWindowListCopyWindowInfo(
            [.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID
        ) as? [[String: Any]] else { return false }

        // CGWindowListCopyWindowInfo 的 kCGWindowBounds 是 Quartz 全局坐标（原点左上、Y 向下），
        // 而 NSScreen 是 AppKit 全局坐标（原点左下、Y 向上）。两者 Y 轴相反，需先翻转。
        let topAppKit = NSScreen.screens
            .map { $0.frame.origin.y + $0.frame.height }
            .max() ?? 0

        let tol: CGFloat = 8
        for win in list {
            guard let ownerPid = win[kCGWindowOwnerPID as String] as? Int, ownerPid == pid else { continue }
            // 桌面层（layer < 0）不是应用窗口，不能用于全屏判定。
            if let layer = win[kCGWindowLayer as String] as? Int, layer < 0 { continue }
            guard let b = win[kCGWindowBounds as String] as? [String: CGFloat],
                  let x = b["X"], let y = b["Y"],
                  let w = b["Width"], let h = b["Height"] else { continue }
            // 转为 AppKit 全局坐标
            let appMinX = x
            let appMinY = topAppKit - (y + h)
            let appMaxX = x + w
            let appMaxY = appMinY + h
            let screenMaxX = screenFrame.origin.x + screenFrame.width
            let screenMaxY = screenFrame.origin.y + screenFrame.height
            // 必须铺满整块屏幕（横向贴左右边、纵向覆盖菜单栏区）
            if abs(appMinX - screenFrame.origin.x) <= tol &&
               abs(appMaxX - screenMaxX) <= tol &&
               abs(appMinY - screenFrame.origin.y) <= tol &&
               abs(appMaxY - screenMaxY) <= tol {
                return true
            }
        }
        return false
    }

    private func setExpanded(_ expanded: Bool) {
        guard expanded != targetExpanded else { return }
        targetExpanded = expanded
        state.isExpanded = expanded       // 仅供 SwiftUI 决定显示哪套内容
        isAnimating = true
        animatingSince = Date()
        let target = currentTargetFrame()

        NSAnimationContext.runAnimationGroup({ context in
            context.duration = expanded ? 0.42 : 0.30
            context.allowsImplicitAnimation = true
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.22, 1.0, 0.36, 1.0)
            panel.animator().setFrame(target, display: true)
        }, completionHandler: { [weak self] in
            guard let self else { return }
            self.isAnimating = false
            self.animatingSince = nil
            self.panel.invalidateShadow()
            self.pollMouse()
        })
    }

    // MARK: - 定时器
    private func startTimers() {
        let mouse = Timer(timeInterval: 0.10, repeats: true) { [weak self] _ in
            self?.pollMouse()
        }
        RunLoop.main.add(mouse, forMode: .common)
        mousePollTimer = mouse

        let progress = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.state.isExpanded else { return }
                self.state.progressTick = Date()
            }
        }
        RunLoop.main.add(progress, forMode: .common)
        progressTimer = progress
    }
}
