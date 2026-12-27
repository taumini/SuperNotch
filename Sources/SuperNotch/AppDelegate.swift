import AppKit
import SwiftUI
import Combine

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let state = AppState()
    private lazy var monitor = MusicMonitor(state: state)
    private var notchController: NotchWindowController?
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var screenObserver: NSObjectProtocol?
    private var isPinned = false
    private var hotKeys: GlobalHotKeyManager?
    private var languageCancellable: AnyCancellable?

    // MARK: - 启动
    func applicationDidFinishLaunching(_ notification: Notification) {
        setupStatusItem()
        languageCancellable = state.$language.sink { [weak self] _ in
            self?.refreshLocalizedChrome()
        }
        let screen = resolvedScreen()
        notchController = NotchWindowController(
            state: state,
            actions: monitor.makeActions(),
            screen: screen
        )
        monitor.start()
        setupHotKeys()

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
            button.toolTip = L("SuperNotch — 悬停刘海查看 Spotify / Apple Music / 暂存文件",
                               "SuperNotch — Hover the notch for Spotify / Apple Music / Shelf")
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
            nowPlaying = "  " + L("Spotify / Apple Music 未运行", "Spotify / Apple Music Not Running")
        } else if let track = state.track {
            nowPlaying = "  \(track.isPlaying ? "▶" : "⏸")  \(track.name) — \(track.artist)"
        } else {
            nowPlaying = "  " + L("等待播放…", "Waiting for playback…")
        }
        let info = NSMenuItem(title: String(nowPlaying.prefix(48)), action: nil, keyEquivalent: "")
        info.isEnabled = false
        menu.addItem(info)

        menu.addItem(.separator())

        let pin = menuItem(L("保持面板展开", "Keep Panel Expanded"), action: #selector(togglePin(_:)))
        pin.state = isPinned ? .on : .off
        menu.addItem(pin)
        menu.addItem(menuItem(L("打开暂存区", "Open Shelf"), action: #selector(showShelf)))
        menu.addItem(menuItem(L("在 \(state.activeMusicSource.displayName) 中打开", "Open in \(state.activeMusicSource.displayName)"),
                              action: #selector(openInMusicMenu)))
        menu.addItem(menuItem(L("偏好设置…", "Settings…"), action: #selector(openSettings)))

        let displayMenu = NSMenu()
        let auto = menuItem(L("自动（优先刘海屏幕）", "Automatic (prefer notch display)"), action: #selector(selectScreen(_:)), object: NSNumber(value: UInt32(0)))
        auto.state = state.targetDisplay == 0 ? .on : .off
        displayMenu.addItem(auto)
        displayMenu.addItem(.separator())
        for option in screenOptions() {
            let entry = menuItem(
                option.hasNotch ? L("\(option.name) · 刘海", "\(option.name) · Notch") : option.name,
                action: #selector(selectScreen(_:)),
                object: NSNumber(value: option.id)
            )
            entry.state = state.targetDisplay == option.id ? .on : .off
            displayMenu.addItem(entry)
        }
        let displayItem = NSMenuItem(title: L("显示位置", "Display"), action: nil, keyEquivalent: "")
        displayItem.submenu = displayMenu
        menu.addItem(displayItem)

        menu.addItem(.separator())
        menu.addItem(menuItem(L("退出 SuperNotch", "Quit SuperNotch"), action: #selector(quit), keyEquivalent: "q"))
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

    /// 语言切换后同步那些不会自动重绘的原生窗口元素
    private func refreshLocalizedChrome() {
        settingsWindow?.title = L("SuperNotch 设置", "SuperNotch Settings")
        statusItem?.button?.toolTip = L("SuperNotch — 悬停刘海查看 Spotify / Apple Music / 暂存文件",
                                        "SuperNotch — Hover the notch for Spotify / Apple Music / Shelf")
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
            screens: screenOptions()
        ) { [weak self] id in
            self?.changeTargetDisplay(id)
        }
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 410, height: 620),
            styleMask: [.titled, .closable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        window.title = L("SuperNotch 设置", "SuperNotch Settings")
        window.contentViewController = NSHostingController(rootView: root)
        window.isReleasedWhenClosed = false
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        settingsWindow = window
    }
}
