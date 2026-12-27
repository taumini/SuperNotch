import Foundation
import AppKit
import SwiftUI
import ServiceManagement

final class AppState: ObservableObject {
    private let defaults = UserDefaults.standard

    // MARK: - 播放状态
    @Published private(set) var track: Track?
    @Published var artwork: NSImage?
    @Published var musicRunning: Bool = false
    /// 当前显示的是哪个播放源（Spotify / Apple Music），用于文案与「在 … 中打开」
    @Published var activeMusicSource: MusicSource = .spotify
    @Published var statusMessage: String?
    @Published var progressTick: Date = Date()
    /// 拖动进度条时的临时预览值（放在 ObservableObject 里，避免使用 @State 宏）
    @Published var seekPreview: TimeInterval?
    /// 当前鼠标悬停的控制按钮 id（用于高亮）；nil 表示无
    @Published var hoveredButton: String?
    /// 鼠标是否悬停在进度条上（用于高亮）
    @Published var hoverProgress: Bool = false

    // MARK: - 文件暂存区
    /// 只保存文件位置引用，不移动文件本体；路径持久化，重启后仍在
    @Published var shelfItems: [ShelfItem] = [] {
        didSet { persistShelf() }
    }
    /// true = 展开面板显示「暂存」页；false = 显示「播放」页
    @Published var shelfMode: Bool = false
    /// 当前有拖拽会话（拖入或拖出），期间冻结悬停收起，避免拖拽途中窗口缩回
    @Published var dragSessionActive: Bool = false
    /// 当前是否正在从暂存区「拖出」（区别于拖入），用于面板显示拖出模式
    @Published var dragOutActive: Bool = false
    /// 拖出是否为「复制模式」（按住 ⌥ Option）；false = 移动模式
    @Published var dragCopyMode: Bool = false
    /// 有文件正拖到刘海上（用于高亮提示）
    @Published var dragHovering: Bool = false
    /// 网页图片落地过程的瞬时提示（保存中 / 成功 / 失败），3 秒后自动消失
    @Published var shelfNotice: String?
    /// 拖出文件正在写入目标时的总进度（0...1）；nil 表示当前没有传输
    @Published var shelfTransferProgress: Double?
    /// 复制拖出成功后也从暂存区移除引用；移动拖出时文件本体已搬走，引用始终清除
    @Published var shelfRemoveOnDragOut: Bool {
        didSet { defaults.set(shelfRemoveOnDragOut, forKey: Keys.shelfRemoveOnDragOut) }
    }

    // MARK: - 面板状态
    @Published var isExpanded: Bool = false
    /// Quick Look 预览窗口或右键菜单打开期间冻结收起：此时鼠标往往已移出刘海判定区，
    /// 若照常收起会销毁暂存网格，操作被中途打断。
    @Published var panelHold: Bool = false
    /// 当前目标屏幕的刘海高度，面板内容需要避开
    @Published var contentTopInset: CGFloat = 30
    @Published var targetHasNotch: Bool = false
    @Published var targetScreenName: String = L("自动", "Auto")

    // MARK: - 语言
    /// 界面语言，改动后立即持久化并触发界面重绘
    @Published var language: AppLanguage = L10n.current {
        didSet { defaults.set(language.rawValue, forKey: Keys.language) }
    }

    // MARK: - 偏好设置
    @Published var hoverDelay: Double {
        didSet { defaults.set(hoverDelay, forKey: Keys.hoverDelay) }
    }
    /// 0 = 自动选择（优先带刘海的内建屏幕）；否则为 CGDirectDisplayID
    @Published var targetDisplay: UInt32 {
        didSet { defaults.set(Int(targetDisplay), forKey: Keys.targetDisplay) }
    }
    @Published private(set) var launchAtLogin: Bool = false
    /// 开机启动操作的反馈：需要系统允许、注册失败等
    @Published var loginItemMessage: String?
    /// true = 面板纯黑不透明，与硬件刘海同色（默认）；false = 半透明玻璃质感
    @Published var seamlessBlack: Bool {
        didSet { defaults.set(seamlessBlack, forKey: Keys.seamlessBlack) }
    }
    /// true = 当任意全屏应用（如 PPT 放映）运行时，悬停刘海也不弹出面板（默认开启）
    @Published var disableOnFullscreen: Bool {
        didSet { defaults.set(disableOnFullscreen, forKey: Keys.disableOnFullscreen) }
    }

    private enum Keys {
        static let hoverDelay = "SN.hoverDelay"
        static let targetDisplay = "SN.targetDisplay"
        static let seamlessBlack = "SN.seamlessBlack"
        static let disableOnFullscreen = "SN.disableOnFullscreen"
        static let shelfPaths = "SN.shelfPaths"
        static let shelfRemoveOnDragOut = "SN.shelfRemoveOnDragOut"
        static let language = "SN.language"
    }

    private var artworkKey: String?

    init() {
        let savedDelay = defaults.object(forKey: Keys.hoverDelay) as? Double
        hoverDelay = savedDelay.map { min(max($0, 0), 0.6) } ?? 0.12
        targetDisplay = UInt32(defaults.integer(forKey: Keys.targetDisplay))
        seamlessBlack = (defaults.object(forKey: Keys.seamlessBlack) as? Bool) ?? true
        disableOnFullscreen = (defaults.object(forKey: Keys.disableOnFullscreen) as? Bool) ?? true
        shelfRemoveOnDragOut = (defaults.object(forKey: Keys.shelfRemoveOnDragOut) as? Bool) ?? true
        // 以系统实际状态初始化开机启动开关
        launchAtLogin = (SMAppService.mainApp.status == .enabled)
        // 恢复暂存区：路径失效（文件已被移走/删除）的项直接丢弃
        let savedPaths = defaults.stringArray(forKey: Keys.shelfPaths) ?? []
        shelfItems = savedPaths.compactMap { path in
            FileManager.default.fileExists(atPath: path)
                ? ShelfItem(url: URL(fileURLWithPath: path))
                : nil
        }
        persistShelf()   // 启动时也清一遍过期的网页图片
    }

    // MARK: - 暂存区操作
    /// 显示暂存区瞬时提示。只有定时到期时文本仍相同才清除，避免旧定时器抹掉新提示。
    func showShelfNotice(_ text: String) {
        shelfNotice = text
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard self?.shelfNotice == text else { return }
            self?.shelfNotice = nil
        }
    }

    /// 统一复位所有拖拽会话状态。正常结束、拖入完成、以及悬停状态机的
    /// 看门狗兜底都走这里，避免任何一条回调漏掉就永久冻结 pollMouse。
    func resetDragState() {
        dragSessionActive = false
        dragOutActive = false
        dragCopyMode = false
        dragHovering = false
    }

    func addToShelf(urls: [URL]) {
        var result = shelfItems
        for url in urls {
            guard url.isFileURL,
                  FileManager.default.fileExists(atPath: url.path) else { continue }
            let normalized = url.standardizedFileURL
            guard !result.contains(where: { $0.url.standardizedFileURL == normalized }) else { continue }
            result.append(ShelfItem(url: normalized))
        }
        guard result.count != shelfItems.count else { return }
        shelfItems = result
    }

    func removeFromShelf(ids: [UUID]) {
        guard !ids.isEmpty else { return }
        shelfItems = shelfItems.filter { !ids.contains($0.id) }
    }

    /// 「清空」二次确认：先点一次变成「确认清空？」，3 秒内再点才真的清空。
    /// 不用 NSAlert：模态弹窗层级低于刘海面板，会被面板盖住。
    @Published var shelfClearArmed: Bool = false
    private var shelfClearToken = 0

    func armShelfClear() {
        shelfClearArmed = true
        shelfClearToken += 1
        let token = shelfClearToken
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
            guard let self, self.shelfClearToken == token else { return }
            self.shelfClearArmed = false
        }
    }

    func clearShelf() {
        shelfClearArmed = false
        shelfClearToken += 1
        guard !shelfItems.isEmpty else { return }
        shelfItems = []
    }

    private func persistShelf() {
        let paths = shelfItems.map { $0.url.path }
        defaults.set(paths, forKey: Keys.shelfPaths)
        WebImageDrop.cleanupOrphans(keeping: Set(paths))
    }

    // MARK: - 曲目更新 + 封面缓存
    func apply(_ newTrack: Track) {
        let previous = track
        var adjusted = newTrack

        // 新版 Spotify 的分布式通知不带封面 URL，只有 AppleScript 轮询才有。
        // 同一首歌的通知到来时沿用已拿到的封面，避免封面闪一下又消失。
        if adjusted.artworkURL == nil, let previous, let url = previous.artworkURL,
           (previous.id == adjusted.id && !previous.id.isEmpty)
            || (previous.name == adjusted.name && previous.artist == adjusted.artist
                && !adjusted.name.isEmpty) {
            adjusted.artworkURL = url
        }

        track = adjusted
        let key = adjusted.artworkURL?.absoluteString ?? adjusted.id
        guard !key.isEmpty else {
            artworkKey = nil
            artwork = nil
            return
        }
        guard key != artworkKey else { return }
        artworkKey = key
        artwork = ArtworkCache.shared.image(forKey: key)
        guard artwork == nil, let url = adjusted.artworkURL else { return }

        ArtworkLoader.load(url) { [weak self] image in
            guard let image else { return }
            ArtworkCache.shared.store(image, forKey: key)
            DispatchQueue.main.async {
                guard self?.artworkKey == key else { return }
                self?.artwork = image
            }
        }
    }

    func clear() {
        track = nil
        artwork = nil
        artworkKey = nil
        musicRunning = false
    }

    func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            // 失败时不改开关状态，把原因显示在设置页
            loginItemMessage = L("设置失败：\(error.localizedDescription)",
                                 "Couldn't change the setting: \(error.localizedDescription)")
        }
        refreshLaunchAtLogin()
    }

    /// 以系统实际状态为准刷新开关：用户在「系统设置 › 登录项」里改动过，或
    /// 注册后需要人工允许（requiresApproval），都要如实反映出来。
    func refreshLaunchAtLogin() {
        switch SMAppService.mainApp.status {
        case .enabled:
            launchAtLogin = true
            loginItemMessage = nil
        case .requiresApproval:
            launchAtLogin = false
            loginItemMessage = L("已登记，尚需在「系统设置 › 通用 › 登录项」中允许 SuperNotch。",
                                 "Registered — still needs your approval in System Settings › General › Login Items.")
        case .notFound:
            launchAtLogin = false
            loginItemMessage = L("系统未找到登录项，请把 App 放到「应用程序」文件夹后重试。",
                                 "Login item not found. Move the app to the Applications folder and try again.")
        default:
            // .notRegistered：正常未开启
            launchAtLogin = false
            if loginItemMessage?.hasPrefix("已登记") == true
                || loginItemMessage?.hasPrefix("Registered") == true { loginItemMessage = nil }
        }
    }

    /// 直接跳到系统设置的「登录项」面板，处理 requiresApproval
    func openLoginItemsSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }

    /// 当前是否等待系统允许
    var loginItemNeedsApproval: Bool {
        SMAppService.mainApp.status == .requiresApproval
    }
}
