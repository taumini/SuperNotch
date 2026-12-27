import AppKit
import CoreGraphics
import QuickLookUI

/// 暂存区 Quick Look 预览窗口。
/// 用独立的 NSWindow + QLPreviewView，而不是系统单例 QLPreviewPanel：
/// 窗口何时关闭完全可控，才能同步解冻刘海面板的悬停状态机。
final class ShelfQuickLook: NSObject, NSWindowDelegate {
    static let shared = ShelfQuickLook()

    var isVisible: Bool { window?.isVisible == true }

    private var window: NSWindow?
    private var previewView: QLPreviewView?
    private weak var state: AppState?
    private var keyMonitor: Any?

    private override init() { super.init() }

    func show(url: URL, state: AppState) {
        self.state = state
        if window == nil { buildWindow() }
        guard let window, let previewView else { return }

        window.title = url.lastPathComponent
        // NSURL 在 QuickLookUI 里已通过 category 遵循 QLPreviewItem
        previewView.previewItem = url as NSURL
        // 预览窗口在屏幕中央，鼠标离开刘海判定区；不冻结的话面板 0.32s 后就会收起
        state.panelHold = true
        installKeyMonitor()

        window.center()
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func close() {
        window?.close()
    }

    private func buildWindow() {
        let win = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 760, height: 600),
            styleMask: [.titled, .closable, .resizable, .miniaturizable],
            backing: .buffered,
            defer: false
        )
        win.isReleasedWhenClosed = false
        win.minSize = NSSize(width: 420, height: 320)
        // 必须高于刘海面板（SNWindowLevel.notchPanel），否则预览内容会被面板盖住。
        // 同时高于其它应用的普通窗口，切到别的应用时预览也不会沉到后面。
        win.level = SNWindowLevel.quickLook
        win.hidesOnDeactivate = false
        win.delegate = self

        // ObjC 的 initWithFrame:style: 在 Swift 里是可失败构造器
        guard let view = QLPreviewView(frame: win.contentView?.bounds ?? .zero, style: .normal) else { return }
        view.autoresizingMask = [.width, .height]
        win.contentView?.addSubview(view)

        window = win
        previewView = view
    }

    /// Esc 关闭预览窗口（预览窗口是 key window，事件不会到达暂存网格）
    private func installKeyMonitor() {
        guard keyMonitor == nil else { return }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard self?.window?.isVisible == true, event.keyCode == 53 else { return event }
            self?.close()
            return nil
        }
    }

    func windowWillClose(_ notification: Notification) {
        if let monitor = keyMonitor {
            NSEvent.removeMonitor(monitor)
            keyMonitor = nil
        }
        previewView?.previewItem = nil
        window = nil
        previewView = nil
        // 右键菜单还开着时别解冻，否则菜单操作中途面板会收起（menuDidClose 会再收尾）
        state?.panelHold = NSApp.windows.contains { $0.isVisible && $0.level == .popUpMenu }
        state = nil
    }
}
