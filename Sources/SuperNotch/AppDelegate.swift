import AppKit
import SwiftUI

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate, NSWindowDelegate {
    private let state = AppState()
    private lazy var monitor = MusicMonitor(state: state)
    private var notchController: NotchWindowController?
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var updateWindow: NSWindow?
    private var updateTimer: Timer?
    private var screenObserver: NSObjectProtocol?
    private var isPinned = false
    private var hotKeys: GlobalHotKeyManager?

    // MARK: - 启动
    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        let screen = resolvedScreen()
        notchController = NotchWindowController(
            state: state,
            actions: monitor.makeActions(),
            screen: screen
        )
        monitor.start()
        setupHotKeys()
        Updater.shared.onUpdateFound = { [weak self] info in self?.showUpdatePrompt(info) }
        // 启动 3 秒后检查一次，此后每 30 分钟确认是否已满 24 小时（实际每天最多请求 GitHub 一次）
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) {
            Task { @MainActor in Updater.shared.autoCheckIfDue() }
        }
        updateTimer = Timer.scheduledTimer(withTimeInterval: 30 * 60, repeats: true) { _ in
            Task { @MainActor in Updater.shared.autoCheckIfDue() }
        }

        let arguments = Set(CommandLine.arguments.dropFirst())
        if arguments.contains("--diagnose") {
            let geometry = NotchGeometry(screen: screen)
            let report = """
            [SuperNotch] screen=\(geometry.screen.displayName) frame=\(geometry.screen.frame)
              hasNotch=\(geometry.hasNotch) notch=\(geometry.notchWidth) x \(geometry.notchHeight)
              collapsed=\(geometry.collapsedFrame())
              expanded=\(geometry.expandedFrame(width: NotchLayout.expandedWidth, height: NotchLayout.expandedHeight))
              musicRunning=\(monitor.isRunning)\n
            """
            FileHandle.standardError.write(Data(report.utf8))
        }
        if arguments.contains("--pinned") {
            isPinned = true
            notchController?.setPinned(true)
        }
        // 调试用：启动即打开设置窗口（--settings 或环境变量 SN_SHOW_SETTINGS=1）
        if arguments.contains("--settings")
            || ProcessInfo.processInfo.environment["SN_SHOW_SETTINGS"] == "1" {
            try? CommandLine.arguments.joined(separator: " ")
                .write(toFile: "/tmp/sn-args.txt", atomically: true, encoding: .utf8)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                // 调试窗口需要能被截图，临时允许激活到前台
                NSApp.setActivationPolicy(.regular)
                self?.openSettings()
                NSRunningApplication.current.activate(options: [.activateIgnoringOtherApps])
            }
        }

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.handleScreenChange()
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }

    func applicationWillTerminate(_ notification: Notification) {
        monitor.stop()
        if let screenObserver {
            NotificationCenter.default.removeObserver(screenObserver)
        }
    }

    // MARK: - 目标屏幕
    private func resolvedScreen() -> NSScreen {
        let screens = NSScreen.screens
        if state.targetDisplay != 0,
           let selected = screens.first(where: { $0.displayID == state.targetDisplay }) {
            return selected
        }
        if let notch = screens.first(where: { NotchGeometry(screen: $0).hasNotch }) {
            return notch
        }
        return NSScreen.main ?? screens.first ?? NSScreen.screens[0]
    }

    private func handleScreenChange() {
        notchController?.move(to: resolvedScreen())
        // 刷新设置窗口里的显示器列表
        if let window = settingsWindow, window.isVisible {
            settingsWindow = nil
            window.close()
            openSettings()
        }
    }

    private func changeTargetDisplay(_ id: UInt32) {
        state.targetDisplay = id
        notchController?.move(to: resolvedScreen())
    }

    private func screenOptions() -> [ScreenOption] {
        NSScreen.screens.map {
            ScreenOption(id: $0.displayID, name: $0.displayName,
                         hasNotch: NotchGeometry(screen: $0).hasNotch)
        }
    }

    // MARK: - 菜单栏
    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            // 菜单栏用「刘海剪影」模板图，由系统按菜单栏外观着色；缺资源时回退系统符号
            let image: NSImage?
            if let url = Bundle.main.url(forResource: "MenuBarIcon", withExtension: "png"),
               let custom = NSImage(contentsOf: url) {
                custom.size = NSSize(width: 22, height: 14)   // 源图是 2 倍图
                custom.isTemplate = true
                image = custom
            } else {
                image = NSImage(systemSymbolName: "music.note", accessibilityDescription: "SuperNotch")
                    ?? NSImage(systemSymbolName: "headphones", accessibilityDescription: "SuperNotch")
                image?.isTemplate = true
            }
            button.image = image
            button.toolTip = "SuperNotch — 悬停刘海查看 Spotify / Apple Music / 暂存文件"
        }
        let menu = NSMenu()
        menu.delegate = self
        item.menu = menu
        statusItem = item
    }

    func menuWillOpen(_ menu: NSMenu) {
        menu.removeAllItems()

        let header = NSMenuItem(title: "SuperNotch", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)

        let nowPlaying: String
        if !state.musicRunning {
            nowPlaying = "  " + "Spotify / Apple Music 未运行"
        } else if let track = state.track {
            nowPlaying = "  \(track.isPlaying ? "▶" : "⏸")  \(track.name) — \(track.artist)"
        } else {
            nowPlaying = "  " + "等待播放…"
        }
        let info = NSMenuItem(title: String(nowPlaying.prefix(48)), action: nil, keyEquivalent: "")
        info.isEnabled = false
        menu.addItem(info)

        menu.addItem(.separator())

        let pin = menuItem("保持面板展开", action: #selector(togglePin(_:)))
        pin.state = isPinned ? .on : .off
        menu.addItem(pin)
        menu.addItem(menuItem("打开暂存区", action: #selector(showShelf)))
        menu.addItem(menuItem("在 \(state.activeMusicSource.displayName) 中打开",
                              action: #selector(openInMusicMenu)))
        menu.addItem(menuItem("偏好设置…", action: #selector(openSettings)))

        let displayMenu = NSMenu()
        let auto = menuItem("自动（优先刘海屏幕）", action: #selector(selectScreen(_:)), object: NSNumber(value: UInt32(0)))
        auto.state = state.targetDisplay == 0 ? .on : .off
        displayMenu.addItem(auto)
        displayMenu.addItem(.separator())
        for option in screenOptions() {
            let entry = menuItem(
                option.hasNotch ? "\(option.name) · 刘海" : option.name,
                action: #selector(selectScreen(_:)),
                object: NSNumber(value: option.id)
            )
            entry.state = state.targetDisplay == option.id ? .on : .off
            displayMenu.addItem(entry)
        }
        let displayItem = NSMenuItem(title: "显示位置", action: nil, keyEquivalent: "")
        displayItem.submenu = displayMenu
        menu.addItem(displayItem)

        menu.addItem(.separator())
        menu.addItem(menuItem("退出 SuperNotch", action: #selector(quit), keyEquivalent: "q"))
    }

    private func menuItem(_ title: String, action: Selector,
                          object: Any? = nil, keyEquivalent: String = "") -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: keyEquivalent)
        item.target = self
        item.representedObject = object
        return item
    }

    // MARK: - 全局快捷键
    private func setupHotKeys() {
        let manager = GlobalHotKeyManager()
        manager.register(id: 1, keyCode: SNHotKey.panelToggle,
                         modifiers: SNHotKey.modifiers) { [weak self] in
            self?.hotKeyTogglePanel()
        }
        manager.register(id: 2, keyCode: SNHotKey.shelf,
                         modifiers: SNHotKey.modifiers) { [weak self] in
            self?.showShelf()
        }
        hotKeys = manager
    }

    /// ⌃⌥N：不依赖鼠标开关面板。已打开就收起，未打开就展开并钉住
    /// —— 快捷键触发时鼠标通常在别处，不钉住会被悬停状态机立刻收回。
    private func hotKeyTogglePanel() {
        guard let controller = notchController else { return }
        if isPinned || controller.isExpandedNow {
            isPinned = false
            controller.forceCollapse()
        } else {
            isPinned = true
            controller.setPinned(true)
        }
    }

    @objc private func togglePin(_ sender: NSMenuItem) {
        isPinned.toggle()
        notchController?.setPinned(isPinned)
    }

    /// 从菜单栏打开暂存区：切到暂存页并钉住面板，避免鼠标还没移过去就收起
    @objc private func showShelf() {
        state.shelfMode = true
        notchController?.showShelf()
        if !isPinned {
            isPinned = true
            notchController?.setPinned(true)
        }
    }

    @objc private func openInMusicMenu() {
        monitor.makeActions().openInMusicApp()
    }

    @objc private func selectScreen(_ sender: NSMenuItem) {
        guard let number = sender.representedObject as? NSNumber else { return }
        changeTargetDisplay(number.uint32Value)
    }

    @objc private func quit() {
        NSApp.terminate(nil)
    }

    private func showUpdatePrompt(_ info: UpdateInfo) {
        if let window = updateWindow, window.isVisible {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let root = UpdatePromptView(updater: .shared, info: info) { [weak self] in
            self?.updateWindow?.close()
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 400, height: 360),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.title = "软件更新"
        window.contentViewController = NSHostingController(rootView: root)
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        updateWindow = window
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === updateWindow { updateWindow = nil }
        if window === settingsWindow { settingsWindow = nil }
    }

    @objc private func openSettings() {
        // 用户可能在「系统设置 › 登录项」里改过状态，每次打开都以系统实际状态刷新
        state.refreshLaunchAtLogin()
        if let window = settingsWindow, window.isVisible {
            window.makeKeyAndOrderFront(nil)
            NSApp.activate(ignoringOtherApps: true)
            return
        }
        let root = SettingsView(
            state: state,
            actions: monitor.makeActions(),
            screens: screenOptions(),
            updater: .shared
        ) { [weak self] id in
            self?.changeTargetDisplay(id)
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 410, height: 620),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = "SuperNotch 设置"
        window.contentViewController = NSHostingController(rootView: root)
        window.delegate = self
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow = window
    }
}
