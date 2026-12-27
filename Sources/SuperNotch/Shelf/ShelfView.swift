import AppKit
import SwiftUI
import UniformTypeIdentifiers
import QuickLookThumbnailing
import Darwin

/// 暂存区只保存「文件位置引用」，不移动文件本体。
struct ShelfItem: Identifiable, Equatable {
    let id: UUID
    let url: URL

    init(url: URL) {
        self.id = UUID()
        self.url = url
    }

    var name: String { url.lastPathComponent }
}

/// 拖出项同时提供文件承诺与 fileURL：Finder 走承诺，在拿到目标 URL 后才由我们搬移原件；
/// Electron / Chromium 等只读 fileURL 的目标不受影响。
/// 必须直接继承 NSFilePromiseProvider（而不是包一层），否则 AppKit 不认这是有效的承诺写入者。
final class ShelfFilePromise: NSFilePromiseProvider {
    let url: URL

    init(url: URL, fileType: String, delegate: NSFilePromiseProviderDelegate) {
        self.url = url
        super.init()
        self.fileType = fileType
        self.delegate = delegate
        self.userInfo = url
    }

    override func writableTypes(for pasteboard: NSPasteboard) -> [NSPasteboard.PasteboardType] {
        super.writableTypes(for: pasteboard) + [.fileURL, NSPasteboard.PasteboardType("NSFilenamesPboardType")]
    }

    override func writingOptions(forType type: NSPasteboard.PasteboardType, pasteboard: NSPasteboard) -> NSPasteboard.WritingOptions {
        if type == .fileURL || type.rawValue == "NSFilenamesPboardType" { return [] }
        return super.writingOptions(forType: type, pasteboard: pasteboard)
    }

    override func pasteboardPropertyList(forType type: NSPasteboard.PasteboardType) -> Any? {
        if type == .fileURL { return url.absoluteString }
        if type.rawValue == "NSFilenamesPboardType" { return [url.path] }
        return super.pasteboardPropertyList(forType: type)
    }
}

/// 汇总同时进行的多个文件承诺的进度，驱动刘海面板里的进度条。
final class ShelfTransferTracker {
    weak var state: AppState?
    private let lock = NSLock()
    private var entries: [UUID: (total: Int64, copied: Int64)] = [:]
    private var generation = 0

    func begin(id: UUID, total: Int64) {
        lock.lock()
        generation += 1
        entries[id] = (max(total, 1), 0)
        let value = snapshotLocked()
        lock.unlock()
        publish(value)
    }

    func update(id: UUID, copied: Int64) {
        lock.lock()
        guard var entry = entries[id] else {
            lock.unlock()
            return
        }
        entry.copied = max(0, min(entry.total, copied))
        entries[id] = entry
        let value = snapshotLocked()
        lock.unlock()
        publish(value)
    }

    func finish(id: UUID) {
        lock.lock()
        entries.removeValue(forKey: id)
        generation += 1
        let gen = generation
        let value = snapshotLocked()
        lock.unlock()
        if value == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak self] in
                guard let self else { return }
                self.lock.lock()
                let stillEmpty = self.entries.isEmpty && self.generation == gen
                self.lock.unlock()
                if stillEmpty { self.state?.shelfTransferProgress = nil }
            }
        } else {
            publish(value)
        }
    }

    private func snapshotLocked() -> Double? {
        guard !entries.isEmpty else { return nil }
        let total = entries.values.reduce(Int64(0)) { $0 + $1.total }
        let copied = entries.values.reduce(Int64(0)) { $0 + $1.copied }
        return min(1, Double(copied) / Double(max(total, 1)))
    }

    private func publish(_ value: Double?) {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.state?.shelfTransferProgress = value ?? 0
        }
    }
}

/// copyfile 进度回调的上下文：按当前文件已复制字节累计总进度。
private final class ShelfCopyContext {
    let id = UUID()
    let totalBytes: Int64
    let progress: Progress
    let tracker: ShelfTransferTracker
    private var finishedBytes: Int64 = 0
    private var currentFileSize: Int64 = 0
    private var currentFileBase: Int64 = 0
    private var lastReported: Int64 = -1

    init(totalBytes: Int64, progress: Progress, tracker: ShelfTransferTracker) {
        self.totalBytes = max(totalBytes, 1)
        self.progress = progress
        self.tracker = tracker
    }

    func handle(what: Int32, stage: Int32, state: copyfile_state_t?, src: UnsafePointer<CChar>?) {
        if what == COPYFILE_RECURSE_FILE && stage == COPYFILE_START {
            currentFileBase = finishedBytes
            currentFileSize = src.map { Self.fileSize(path: String(cString: $0)) } ?? 0
            report(currentFileBase)
        } else if what == COPYFILE_COPY_DATA && stage == COPYFILE_PROGRESS {
            var copied: off_t = 0
            if let state { _ = copyfile_state_get(state, UInt32(COPYFILE_STATE_COPIED), &copied) }
            report(currentFileBase + Int64(copied))
        } else if what == COPYFILE_RECURSE_FILE && stage == COPYFILE_FINISH {
            finishedBytes += currentFileSize
            report(finishedBytes)
        }
    }

    func complete() {
        report(totalBytes)
    }

    private func report(_ value: Int64) {
        let clamped = max(0, min(totalBytes, value))
        if clamped != lastReported {
            lastReported = clamped
            tracker.update(id: id, copied: clamped)
        }
        progress.completedUnitCount = clamped
    }

    private static func fileSize(path: String) -> Int64 {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
              let size = attrs[.size] as? NSNumber else { return 0 }
        return size.int64Value
    }
}

private func shelfCopyfileCallback(_ what: Int32, _ stage: Int32, _ state: copyfile_state_t?,
                                   _ src: UnsafePointer<CChar>?, _ dst: UnsafePointer<CChar>?,
                                   _ ctx: UnsafeMutableRawPointer?) -> Int32 {
    guard let ctx else { return COPYFILE_CONTINUE }
    let context = Unmanaged<ShelfCopyContext>.fromOpaque(ctx).takeUnretainedValue()
    context.handle(what: what, stage: stage, state: state, src: src)
    return COPYFILE_CONTINUE
}

// MARK: - AppKit 网格视图：真缩略图、拖出、多选、右键菜单、空格预览
/// SwiftUI 的 onDrag 一次只能带一个 item，无法把多个文件一起拖给 Finder，
/// 所以这块必须用 AppKit 的 NSDraggingSession 直接写 pasteboard。
final class ShelfNSView: NSView, NSDraggingSource, NSMenuDelegate, NSFilePromiseProviderDelegate {
    weak var state: AppState? {
        didSet { transferTracker.state = state }
    }
    private let transferTracker = ShelfTransferTracker()

    private var items: [ShelfItem] = []
    private var icons: [UUID: NSImage] = [:]
    private var selection: Set<UUID> = []
    private var frames: [UUID: NSRect] = [:]
    private var pendingDragIDs: [UUID] = []
    private var mouseDownLocation: NSPoint?
    private var anchorIndex: Int = 0
    private var lastClickedID: UUID?

    // 缩略图：异步生成 + 防重复。update(items:) 会被 SwiftUI 频繁调用，先按 id 签名防抖。
    private var thumbnailsDone: Set<UUID> = []
    private var pendingThumbnails: Set<UUID> = []
    private var lastItemsSignature: [UUID] = []

    private let cellWidth: CGFloat = 76
    private let cellHeight: CGFloat = 92
    private let gap: CGFloat = 8
    private let iconSide: CGFloat = 46

    /// 历史格式的「文件列表」类型。部分 Electron / Chromium 应用（如 WorkBuddy）
    /// 只从它读文件名；只写 `public.file-url` 时无法接收。
    private static let filenamesType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    private static let promiseQueue: OperationQueue = {
        let queue = OperationQueue()
        queue.name = "SuperNotch.ShelfFilePromise"
        queue.qualityOfService = .userInitiated
        return queue
    }()
    private let promiseModeLock = NSLock()
    private var promiseCopyMode = false

    private struct OpenWithPayload {
        let fileURL: URL
        let appURL: URL
    }

    override var isFlipped: Bool { true }           // 从左上角开始排网格
    override var acceptsFirstResponder: Bool { true }   // 需要接收空格键

    /// 面板是非激活窗口，app 不在前台时第一次点击默认只用来激活窗口，
    /// 会被吞掉导致「要点两下才能选中」。这里让首次点击直接派发 mouseDown。
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func update(items: [ShelfItem]) {
        let signature = items.map(\.id)
        // progressTick 等状态变化会频繁触发 updateNSView；items 没变就别重复发缩略图请求
        if signature == lastItemsSignature {
            recalcFrames()
            return
        }
        lastItemsSignature = signature
        self.items = items
        let live = Set(signature)
        selection.formIntersection(live)
        var next: [UUID: NSImage] = [:]
        for item in items {
            // 先放通用图标占位，真缩略图异步到位后再替换
            next[item.id] = icons[item.id] ?? NSWorkspace.shared.icon(forFile: item.url.path)
        }
        icons = next
        thumbnailsDone.formIntersection(live)
        pendingThumbnails.formIntersection(live)
        recalcFrames()
        needsDisplay = true
        for item in items where !thumbnailsDone.contains(item.id) {
            generateThumbnail(for: item)
        }
    }

    private func generateThumbnail(for item: ShelfItem) {
        guard !pendingThumbnails.contains(item.id), !thumbnailsDone.contains(item.id) else { return }
        pendingThumbnails.insert(item.id)
        let scale = window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2
        let request = QLThumbnailGenerator.Request(
            fileAt: item.url,
            size: CGSize(width: iconSide, height: iconSide),
            scale: scale,
            representationTypes: [.thumbnail, .icon]
        )
        let id = item.id
        QLThumbnailGenerator.shared.generateBestRepresentation(for: request) { [weak self] rep, _ in
            let image = rep?.nsImage
            DispatchQueue.main.async {
                guard let self else { return }
                self.pendingThumbnails.remove(id)
                // 生成失败也标记完成，保留通用图标，避免对同一坏文件反复请求
                self.thumbnailsDone.insert(id)
                guard let image, self.items.contains(where: { $0.id == id }) else { return }
                self.icons[id] = image
                self.needsDisplay = true
            }
        }
    }

    private var columns: Int {
        max(1, Int((bounds.width + gap) / (cellWidth + gap)))
    }

    func requiredHeight(forWidth width: CGFloat) -> CGFloat {
        let cols = max(1, Int((width + gap) / (cellWidth + gap)))
        let rows = max(1, (items.count + cols - 1) / cols)
        return CGFloat(rows) * (cellHeight + gap) - gap + 8
    }

    private func recalcFrames() {
        let cols = columns
        var result: [UUID: NSRect] = [:]
        for (i, item) in items.enumerated() {
            let col = i % cols
            let row = i / cols
            result[item.id] = NSRect(
                x: CGFloat(col) * (cellWidth + gap),
                y: CGFloat(row) * (cellHeight + gap),
                width: cellWidth,
                height: cellHeight
            )
        }
        frames = result
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        recalcFrames()
    }

    override func draw(_ dirtyRect: NSRect) {
        super.draw(dirtyRect)
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingMiddle
        let textAttrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 10, weight: .medium),
            .foregroundColor: NSColor.white.withAlphaComponent(0.88),
            .paragraphStyle: style
        ]

        for item in items {
            guard let frame = frames[item.id] else { continue }
            let selected = selection.contains(item.id)
            let bg = NSBezierPath(roundedRect: frame.insetBy(dx: 1, dy: 1), xRadius: 9, yRadius: 9)
            (selected
                ? NSColor(calibratedRed: 0.20, green: 0.62, blue: 0.95, alpha: 0.30)
                : NSColor.white.withAlphaComponent(0.05)).setFill()
            bg.fill()
            if selected {
                NSColor.white.withAlphaComponent(0.55).setStroke()
                bg.lineWidth = 1.2
                bg.stroke()
            }

            let iconRect = NSRect(x: frame.midX - iconSide / 2, y: frame.minY + 8,
                                  width: iconSide, height: iconSide)
            if let image = icons[item.id] { drawIcon(image, in: iconRect) }

            let nameRect = NSRect(x: frame.minX + 4, y: frame.minY + 58,
                                  width: frame.width - 8, height: 28)
            (item.name as NSString).draw(in: nameRect, withAttributes: textAttrs)
        }
    }

    /// 缩略图宽高比各不相同，按比例居中绘制，避免拉伸变形
    private func drawIcon(_ image: NSImage, in box: NSRect) {
        let size = image.size
        guard size.width > 0, size.height > 0 else { return }
        let scale = min(box.width / size.width, box.height / size.height)
        let w = size.width * scale
        let h = size.height * scale
        image.draw(in: NSRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h))
    }

    private func itemID(at point: NSPoint) -> UUID? {
        for (id, frame) in frames where frame.contains(point) { return id }
        return nil
    }

    // MARK: 选中（单击 / Cmd 加选 / Shift 连选）
    override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard let id = itemID(at: point), let index = items.firstIndex(where: { $0.id == id }) else {
            selection.removeAll()
            needsDisplay = true
            return
        }
        let flags = event.modifierFlags
        lastClickedID = id
        if flags.contains(.command) {
            if selection.contains(id) { selection.remove(id) } else { selection.insert(id) }
            anchorIndex = index
        } else if flags.contains(.shift) {
            let lower = min(anchorIndex, index)
            let upper = max(anchorIndex, index)
            selection = Set(items[lower...upper].map(\.id))
        } else {
            // 若点在已选中项上，保留整组选中，方便直接一起拖走
            if !selection.contains(id) { selection = [id] }
            anchorIndex = index
        }
        // 面板是 nonactivatingPanel：点击不会自动激活 app，键盘事件（空格 / ⌘A）
        // 只会送到前台应用。这里显式激活，否则快捷键全部失效。
        window?.makeKey()
        window?.makeFirstResponder(self)
        if !NSApp.isActive {
            NSApp.activate(ignoringOtherApps: true)
            NSRunningApplication.current.activate(options: [.activateIgnoringOtherApps])
        }
        needsDisplay = true
        mouseDownLocation = event.locationInWindow
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start = mouseDownLocation else { return }
        let point = event.locationInWindow
        guard hypot(point.x - start.x, point.y - start.y) >= 5 else { return }
        mouseDownLocation = nil
        beginDrag(with: event)
    }

    override func mouseUp(with event: NSEvent) { mouseDownLocation = nil }

    // MARK: 键盘：空格预览、Esc 关闭预览、⌘A 全选
    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 0 where event.modifierFlags.contains(.command):   // ⌘A 兜底
            if !selectAllItems() { super.keyDown(with: event) }
        case 49: previewSelected()                     // 空格
        case 53: ShelfQuickLook.shared.close()          // Esc
        default: super.keyDown(with: event)
        }
    }

    /// ⌘A 的主要通路：带 Command 的按键先走 performKeyEquivalent，
    /// 没人处理才会落到 keyDown，所以两处都要接。
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        if flags == .command,
           event.charactersIgnoringModifiers?.lowercased() == "a",
           selectAllItems() {
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    @discardableResult
    private func selectAllItems() -> Bool {
        guard !items.isEmpty else { return false }
        selection = Set(items.map(\.id))
        anchorIndex = items.count - 1
        needsDisplay = true
        return true
    }

    private func previewSelected() {
        guard let state else { return }
        // 多选后空格预览最后点击的那项，而不是网格里的第一项
        let last = lastClickedID.flatMap { id in
            selection.contains(id) ? items.first(where: { $0.id == id }) : nil
        }
        guard let target = last ?? items.first(where: { selection.contains($0.id) }) else { return }
        ShelfQuickLook.shared.show(url: target.url, state: state)
    }

    // MARK: 右键菜单
    override func rightMouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        if let id = itemID(at: point), !selection.contains(id) {
            selection = [id]
            needsDisplay = true
        }
        let menu = buildContextMenu()
        // 菜单（尤其「打开方式」子菜单）可能展开到面板外，冻结收起以免打断操作
        state?.panelHold = true
        menu.delegate = self
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    func menuDidClose(_ menu: NSMenu) {
        // 预览窗口可能同时开着，别把它的冻结一起清掉
        state?.panelHold = ShelfQuickLook.shared.isVisible
    }

    private func buildContextMenu() -> NSMenu {
        let menu = NSMenu()
        let selectedItems = items.filter { selection.contains($0.id) }
        guard !selectedItems.isEmpty else {
            let empty = NSMenuItem(title: L("把文件或网页图片拖到刘海即可暂存", "Drag files or web images onto the notch to stage them"), action: nil, keyEquivalent: "")
            empty.isEnabled = false
            menu.addItem(empty)
            return menu
        }
        let urls = selectedItems.map(\.url)
        let ids = selectedItems.map(\.id)

        let preview = NSMenuItem(title: L("快速查看（空格）", "Quick Look (Space)"), action: #selector(menuQuickLook(_:)), keyEquivalent: "")
        preview.target = self
        preview.representedObject = urls.first
        menu.addItem(preview)

        let reveal = NSMenuItem(title: L("在 Finder 中显示", "Reveal in Finder"), action: #selector(menuReveal(_:)), keyEquivalent: "")
        reveal.target = self
        reveal.representedObject = urls
        menu.addItem(reveal)

        let copy = NSMenuItem(title: L("复制路径", "Copy Path"), action: #selector(menuCopyPath(_:)), keyEquivalent: "")
        copy.target = self
        copy.representedObject = urls
        menu.addItem(copy)

        menu.addItem(.separator())

        if let first = urls.first {
            let openDefault = NSMenuItem(title: L("用默认应用打开", "Open with Default App"), action: #selector(menuOpenDefault(_:)), keyEquivalent: "")
            openDefault.target = self
            openDefault.representedObject = first
            menu.addItem(openDefault)

            let openWith = NSMenuItem(title: L("打开方式", "Open With"), action: nil, keyEquivalent: "")
            let submenu = NSMenu()
            let apps = NSWorkspace.shared.urlsForApplications(toOpen: first)
            if apps.isEmpty {
                let none = NSMenuItem(title: L("无可用应用", "No Applications Available"), action: nil, keyEquivalent: "")
                none.isEnabled = false
                submenu.addItem(none)
            } else {
                for appURL in apps.prefix(15) {
                    let name = Bundle(url: appURL)?.object(forInfoDictionaryKey: "CFBundleName") as? String
                        ?? FileManager.default.displayName(atPath: appURL.path)
                    let entry = NSMenuItem(title: name, action: #selector(menuOpenWith(_:)), keyEquivalent: "")
                    entry.target = self
                    entry.representedObject = OpenWithPayload(fileURL: first, appURL: appURL)
                    submenu.addItem(entry)
                }
            }
            openWith.submenu = submenu
            menu.addItem(openWith)
        }

        menu.addItem(.separator())

        let selectAll = NSMenuItem(title: L("全选", "Select All"), action: #selector(menuSelectAll(_:)), keyEquivalent: "a")
        selectAll.target = self
        menu.addItem(selectAll)

        let removeTitle = selectedItems.count > 1
            ? L("从暂存区移除 \(selectedItems.count) 项", "Remove \(selectedItems.count) Items from Shelf")
            : L("从暂存区移除", "Remove from Shelf")
        let remove = NSMenuItem(title: removeTitle, action: #selector(menuRemove(_:)), keyEquivalent: "")
        remove.target = self
        remove.representedObject = ids
        menu.addItem(remove)
        return menu
    }

    @objc private func menuQuickLook(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL, let state else { return }
        ShelfQuickLook.shared.show(url: url, state: state)
    }

    @objc private func menuReveal(_ sender: NSMenuItem) {
        guard let urls = sender.representedObject as? [URL], !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    @objc private func menuCopyPath(_ sender: NSMenuItem) {
        guard let urls = sender.representedObject as? [URL] else { return }
        let text = urls.map(\.path).joined(separator: "\n")
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    @objc private func menuOpenDefault(_ sender: NSMenuItem) {
        guard let url = sender.representedObject as? URL else { return }
        NSWorkspace.shared.open(url)
    }

    @objc private func menuOpenWith(_ sender: NSMenuItem) {
        guard let payload = sender.representedObject as? OpenWithPayload else { return }
        let config = NSWorkspace.OpenConfiguration()
        NSWorkspace.shared.open([payload.fileURL],
                                withApplicationAt: payload.appURL,
                                configuration: config,
                                completionHandler: { _, error in
            if let error = error {
                NSLog("[SuperNotch] 打开方式失败：\(error.localizedDescription)")
            }
        })
    }

    @objc private func menuSelectAll(_ sender: NSMenuItem) {
        selectAllItems()
    }

    @objc private func menuRemove(_ sender: NSMenuItem) {
        guard let ids = sender.representedObject as? [UUID] else { return }
        state?.removeFromShelf(ids: ids)
    }

    // MARK: 拖出（可一次带出全部选中项）
    private func beginDrag(with event: NSEvent) {
        let ids = items.filter { selection.contains($0.id) }.map(\.id)
        guard !ids.isEmpty else { return }

        var draggingItems: [NSDraggingItem] = []
        for id in ids {
            guard let item = items.first(where: { $0.id == id }) else { continue }
            let isDir = (try? item.url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let fileType = isDir
                ? UTType.directory.identifier
                : (UTType(filenameExtension: item.url.pathExtension)?.identifier ?? UTType.data.identifier)
            let writer = ShelfFilePromise(url: item.url, fileType: fileType, delegate: self)
            let dragItem = NSDraggingItem(pasteboardWriter: writer)
            dragItem.draggingFrame = frames[id]
                ?? NSRect(x: 0, y: 0, width: cellWidth, height: cellHeight)
            draggingItems.append(dragItem)
        }
        guard !draggingItems.isEmpty else { return }

        pendingDragIDs = ids
        state?.dragSessionActive = true     // 冻结悬停收起，否则拖出时窗口会缩回刘海
        state?.dragOutActive = true
        let copyMode = event.modifierFlags.contains(.option)
        setPromiseCopyMode(copyMode)
        state?.dragCopyMode = copyMode
        beginDraggingSession(with: draggingItems, event: event, source: self)
    }

    private func setPromiseCopyMode(_ copy: Bool) {
        promiseModeLock.lock()
        promiseCopyMode = copy
        promiseModeLock.unlock()
    }

    private func currentPromiseCopyMode() -> Bool {
        promiseModeLock.lock()
        defer { promiseModeLock.unlock() }
        return promiseCopyMode
    }

    // MARK: NSDraggingSource
    func draggingSession(_ session: NSDraggingSession,
                         sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        // 规则交给用户：直接拖出 = 移动文件本体；拖拽时按住 ⌥ Option = 复制（原位置保留）。
        // NSEvent.modifierFlags 读的是实时按键状态，系统会在修饰键变化时重新协商 mask，
        // 所以拖拽途中按下/松开 Option 也能立刻切换，不必重新开始拖。
        //
        // 默认必须同时允许 copy + move，不能只给 move：
        // Finder 接受 move，但 Electron / Chromium 的拖放目标只协商 copy，
        // 源 mask 里没有 copy 时会直接返回 NSDragOperationNone，表现为拖不进去。
        // mask 是「源允许的操作集合」，具体选哪个由目标决定，Finder 同卷仍会选 move。
        let wantsCopy = NSEvent.modifierFlags.contains(.option)
        setPromiseCopyMode(wantsCopy)
        DispatchQueue.main.async { [weak self] in
            // 会话可能已经结束，别让迟到的回调把模式状态写回来
            guard self?.state?.dragOutActive == true else { return }
            self?.state?.dragCopyMode = wantsCopy
        }
        return wantsCopy ? .copy : [.copy, .move]
    }

    func draggingSession(_ session: NSDraggingSession,
                         endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        let ids = pendingDragIDs
        pendingDragIDs = []
        let wasCopyMode = state?.dragCopyMode ?? false
        state?.resetDragState()
        guard !operation.isEmpty, !ids.isEmpty, let state else { return }

        // 移动：暂存里记录的原路径已失效，必须清除引用（原件由文件承诺在写入目标后搬走）。
        // 复制：原位置文件还在，是否继续留在暂存区由偏好设置决定。
        let moved = operation.contains(.move) || !wasCopyMode
        if moved || state.shelfRemoveOnDragOut {
            state.removeFromShelf(ids: ids)
        }
    }

    // MARK: NSFilePromiseProviderDelegate
    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider, fileNameForType fileType: String) -> String {
        (filePromiseProvider.userInfo as? URL)?.lastPathComponent ?? "Untitled"
    }

    func operationQueue(for filePromiseProvider: NSFilePromiseProvider) -> OperationQueue {
        Self.promiseQueue
    }

    func filePromiseProvider(_ filePromiseProvider: NSFilePromiseProvider,
                             writePromiseTo url: URL,
                             completionHandler: @escaping (Error?) -> Void) {
        guard let source = filePromiseProvider.userInfo as? URL else {
            completionHandler(CocoaError(.fileNoSuchFile))
            return
        }
        let copyMode = currentPromiseCopyMode()
        let total = Self.totalBytes(at: source)
        let progress = Progress(totalUnitCount: Int64(max(total, 1)))
        progress.kind = .file
        progress.fileOperationKind = .copying
        progress.fileURL = url
        progress.publish()
        let context = ShelfCopyContext(totalBytes: total, progress: progress, tracker: transferTracker)
        transferTracker.begin(id: context.id, total: total)
        defer {
            progress.unpublish()
            transferTracker.finish(id: context.id)
        }
        do {
            if copyMode {
                try Self.copyWithProgress(from: source, to: url, context: context)
            } else {
                try Self.move(from: source, to: url, context: context)
            }
            context.complete()
            completionHandler(nil)
        } catch {
            try? FileManager.default.removeItem(at: url)
            NSLog("[SuperNotch] 文件承诺写入失败：\(source.path) -> \(url.path) \(error.localizedDescription)")
            completionHandler(error)
        }
    }

    private static func totalBytes(at url: URL) -> Int64 {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return 0 }
        if !isDirectory.boolValue {
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            return Int64(size)
        }
        var total: Int64 = 0
        if let enumerator = FileManager.default.enumerator(
            at: url,
            includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey]
        ) {
            for case let fileURL as URL in enumerator {
                let values = try? fileURL.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
                if values?.isRegularFile == true { total += Int64(values?.fileSize ?? 0) }
            }
        }
        return total
    }

    /// 移动：同卷直接改名（原子、瞬时），跨卷复制完成后删除源文件，不进废纸篓。
    private static func move(from source: URL, to destination: URL, context: ShelfCopyContext) throws {
        let srcVol = try? source.resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        let dstVol = try? destination.deletingLastPathComponent()
            .resourceValues(forKeys: [.volumeIdentifierKey]).volumeIdentifier
        if let srcVol, let dstVol, srcVol.isEqual(dstVol) {
            try FileManager.default.moveItem(at: source, to: destination)
        } else {
            try copyWithProgress(from: source, to: destination, context: context)
            try FileManager.default.removeItem(at: source)
        }
    }

    private static func copyWithProgress(from source: URL, to destination: URL, context: ShelfCopyContext) throws {
        guard let state = copyfile_state_alloc() else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(ENOMEM))
        }
        defer { copyfile_state_free(state) }
        let callback = unsafeBitCast(
            shelfCopyfileCallback as @convention(c) (
                Int32, Int32, copyfile_state_t?, UnsafePointer<CChar>?, UnsafePointer<CChar>?, UnsafeMutableRawPointer?
            ) -> Int32,
            to: UnsafeRawPointer.self
        )
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), callback)
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CTX), Unmanaged.passUnretained(context).toOpaque())
        let result = copyfile(
            source.path,
            destination.path,
            state,
            copyfile_flags_t(COPYFILE_ALL | COPYFILE_RECURSIVE)
        )
        if result != 0 {
            let code = errno
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(code),
                          userInfo: [NSLocalizedDescriptionKey: String(cString: strerror(code))])
        }
    }
}

// MARK: - SwiftUI 包装（带纵向滚动，支持任意数量）
struct ShelfContainer: NSViewRepresentable {
    @ObservedObject var state: AppState

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        let shelf = ShelfNSView(frame: .zero)
        shelf.state = state
        scroll.documentView = shelf
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let shelf = scroll.documentView as? ShelfNSView else { return }
        shelf.state = state
        shelf.update(items: state.shelfItems)
        Self.syncSize(scroll, shelf: shelf)
        // 首次布局时 contentSize 可能还是 0，布局完成后再校正一次
        DispatchQueue.main.async { [weak scroll, weak shelf] in
            guard let scroll, let shelf else { return }
            Self.syncSize(scroll, shelf: shelf)
        }
    }

    private static func syncSize(_ scroll: NSScrollView, shelf: ShelfNSView) {
        let width = max(scroll.contentSize.width, scroll.bounds.width)
        guard width > 1 else { return }
        let height = max(shelf.requiredHeight(forWidth: width), scroll.contentSize.height)
        if abs(shelf.frame.width - width) > 0.5 || abs(shelf.frame.height - height) > 0.5 {
            shelf.setFrameSize(NSSize(width: width, height: height))
            shelf.needsDisplay = true
        }
    }
}

// MARK: - 暂存页
struct ShelfPanelView: View {
    @ObservedObject var state: AppState

    private var hint: String {
        if let progress = state.shelfTransferProgress {
            return L("正在传输… \(Int((progress * 100).rounded()))%", "Transferring… \(Int((progress * 100).rounded()))%")
        }
        if let notice = state.shelfNotice { return notice }
        if state.shelfItems.isEmpty {
            return L("把文件或网页图片拖到刘海即可暂存", "Drag files or web images onto the notch to stage them")
        }
        if state.dragOutActive {
            return state.dragCopyMode
                ? L("⌥ 复制模式 · 原位置文件保留", "⌥ Copy mode · originals kept")
                : L("移动模式 · 文件将搬到目标位置", "Move mode · files will be moved to the destination")
        }
        return L("\(state.shelfItems.count) 个项目 · ⌘A 全选 · 空格预览 · ⌥ 拖出复制",
                 "\(state.shelfItems.count) items · ⌘A select all · Space to preview · ⌥ drag to copy")
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(hint)
                    .font(.system(size: 11, weight: state.dragOutActive || state.shelfTransferProgress != nil ? .medium : .regular))
                    .foregroundColor(state.dragOutActive || state.shelfTransferProgress != nil || state.shelfNotice != nil
                                     ? Color(red: 0.45, green: 0.88, blue: 0.68)
                                     : .white.opacity(0.55))
                Spacer()
                if !state.shelfItems.isEmpty {
                    Button(state.shelfClearArmed ? L("确认清空？", "Clear everything?") : L("清空", "Clear")) {
                        if state.shelfClearArmed { state.clearShelf() } else { state.armShelfClear() }
                    }
                    .buttonStyle(.plain)
                    .font(.system(size: 10.5, weight: state.shelfClearArmed ? .semibold : .regular))
                    .foregroundColor(state.shelfClearArmed
                                     ? Color(red: 0.98, green: 0.45, blue: 0.42)
                                     : .white.opacity(0.6))
                }
            }
            .padding(.horizontal, NotchLayout.sideMargin)

            if let progress = state.shelfTransferProgress {
                ProgressView(value: progress)
                    .progressViewStyle(.linear)
                    .tint(Color(red: 0.45, green: 0.88, blue: 0.68))
                    .padding(.horizontal, NotchLayout.sideMargin)
            }

            if state.shelfItems.isEmpty {
                VStack(spacing: 10) {
                    Image(systemName: "tray.and.arrow.down.fill")
                        .font(.system(size: 34))
                        .foregroundColor(.white.opacity(0.25))
                    Text(L("拖动文件、文件夹或网页图片到刘海区域", "Drag files, folders or web images to the notch"))
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.42))
                    VStack(spacing: 4) {
                        Text(L("网页图片另存到「应用程序支持/SuperNotch/WebImages」", "Web images are saved to Application Support/SuperNotch/WebImages"))
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.40))
                        Text(L("直接拖出 = 移动 · 按住 ⌥ 拖出 = 复制", "Drag out = move · Hold ⌥ while dragging = copy"))
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.38))
                        Text(L("Cmd / Shift 可多选后一起拖出", "Use Cmd / Shift to select multiple items and drag together"))
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.34))
                        Text(L("空格预览 · ⌘A 全选 · 右键更多操作", "Space to preview · ⌘A select all · Right-click for more"))
                            .font(.system(size: 10))
                            .foregroundColor(.white.opacity(0.30))
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ShelfContainer(state: state)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .padding(.horizontal, NotchLayout.sideMargin)
            }
        }
    }
}
