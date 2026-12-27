import AppKit
import Carbon.HIToolbox

/// 全局快捷键（Carbon Hot Key API）。
///
/// 不用 `NSEvent.addGlobalMonitorForEvents`：那个需要「输入监控」TCC 授权，
/// 首次使用会弹权限框，而且只能监听、拦不住事件。`RegisterEventHotKey` 由系统
/// 在热键层拦截，不需要任何权限，也不会和普通键盘监听抢事件。
///
/// 回调是 C 函数指针，无法捕获上下文，所以通过 `current` 单例把事件转回 Swift。
final class GlobalHotKeyManager {
    /// C 回调里唯一能拿到的入口。用 weak 避免自我循环持有。
    fileprivate static weak var current: GlobalHotKeyManager?

    private var eventHandler: EventHandlerRef?
    private var hotKeyRefs: [EventHotKeyRef] = []
    private var actions: [UInt32: () -> Void] = [:]
    /// 四个字符的签名，用于区分本 app 注册的热键
    private static let signature: OSType = 0x534E_484B   // "SNHK"

    init() {
        GlobalHotKeyManager.current = self
        installHandler()
    }

    deinit {
        if let eventHandler {
            RemoveEventHandler(eventHandler)
        }
        hotKeyRefs.forEach { UnregisterEventHotKey($0) }
    }

    /// 注册一个热键。返回 false 表示已被其它应用占用（`eventHotKeyExistsErr`）。
    @discardableResult
    func register(id: UInt32, keyCode: UInt32, modifiers: UInt32,
                  action: @escaping () -> Void) -> Bool {
        actions[id] = action
        let hotKeyID = EventHotKeyID(signature: Self.signature, id: id)
        var ref: EventHotKeyRef?
        let status = RegisterEventHotKey(
            keyCode, modifiers, hotKeyID, GetEventDispatcherTarget(), 0, &ref
        )
        guard status == noErr, let ref else {
            actions[id] = nil
            NSLog("[SuperNotch] 快捷键注册失败 id=\(id) status=\(status)")
            return false
        }
        hotKeyRefs.append(ref)
        return true
    }

    private func installHandler() {
        var eventType = EventTypeSpec(
            eventClass: OSType(kEventClassKeyboard),
            eventKind: UInt32(kEventHotKeyPressed)
        )
        InstallEventHandler(
            GetEventDispatcherTarget(),
            hotKeyEventHandler,
            1,
            &eventType,
            nil,
            &eventHandler
        )
    }

    fileprivate func handle(id: UInt32) {
        // 热键回调可能不在主线程，所有 UI 操作统一回主线程
        DispatchQueue.main.async { [weak self] in
            self?.actions[id]?()
        }
    }
}

/// C 函数指针，不能捕获任何上下文，只能走 `GlobalHotKeyManager.current`。
private func hotKeyEventHandler(_ call: EventHandlerCallRef?,
                                _ event: EventRef?,
                                _ userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }
    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )
    guard status == noErr else { return status }
    GlobalHotKeyManager.current?.handle(id: hotKeyID.id)
    return noErr
}

/// 快捷键定义集中在这里，避免 AppDelegate 到处 import Carbon。
/// 选 ⌃⌥ 而不是 ⌥⌘：⌥⌘N 在 Chrome 是「新建无痕窗口」，
/// 全局注册会把这个常用快捷键抢走。
enum SNHotKey {
    static let modifiers = UInt32(controlKey | optionKey)
    static let panelToggle = UInt32(kVK_ANSI_N)   // ⌃⌥N
    static let shelf = UInt32(kVK_ANSI_S)         // ⌃⌥S
}

