import AppKit
import Foundation
import Combine

/// 一次可用更新的信息，供更新提示框展示与后续下载。
struct UpdateInfo: Identifiable {
    let id = UUID()
    let version: String
    let notes: String
    let dmg: URL
    let pageURL: URL
}

/// 基于 GitHub Releases 的轻量更新器：每天检查一次最新版本，发现更新时通知界面弹窗；下载 DMG（带进度），下载完成后等用户确认再替换当前应用并重启。
/// shortcut: 安装包只靠 HTTPS + GitHub 发布权限保证可信，未做独立签名校验；改用 Developer ID 签名后应校验 TeamIdentifier。
final class Updater: ObservableObject {
    static let shared = Updater()
    static let homepageURL = URL(string: "https://github.com/taumini/SuperNotch")!
    static let fallbackReleasePageURL = URL(string: "https://github.com/taumini/SuperNotch/releases/latest")!
    /// 仅供本地测试替换接口地址
    private static let releasesURL: URL = {
        let override = ProcessInfo.processInfo.environment["SN_UPDATE_API"]
        return URL(string: override ?? "https://api.github.com/repos/taumini/SuperNotch/releases/latest")!
    }()

    enum Phase: Equatable {
        case idle
        case checking
        case upToDate
        case available(String)
        case downloading(String, Double) // 0...1
        case downloaded(String)
        case installing(String)
        case failed(String)
    }

    @Published private(set) var phase: Phase = .idle
    /// 最近一次成功读取到的 Release 页面地址，用于失败时的「手动更新」
    @Published private(set) var releasePageURL: URL?

    /// 自动检查发现新版本时回调（用于弹出更新提示框）
    var onUpdateFound: ((UpdateInfo) -> Void)?

    /// 上次自动/手动检查的时间，用于「每天检查一次」
    private static let lastCheckKey = "SN.lastUpdateCheck"
    private static let checkInterval: TimeInterval = 24 * 60 * 60

    private struct Release: Decodable {
        let tagName: String
        let htmlURL: URL
        let body: String?
        let assets: [Asset]

        struct Asset: Decodable {
            let name: String
            let browserDownloadURL: URL

            enum CodingKeys: String, CodingKey {
                case name
                case browserDownloadURL = "browser_download_url"
            }
        }

        enum CodingKeys: String, CodingKey {
            case tagName = "tag_name"
            case htmlURL = "html_url"
            case body
            case assets
        }

        var version: String { tagName.trimmingCharacters(in: CharacterSet(charactersIn: "vV")) }
        var notes: String { (body ?? "").trimmingCharacters(in: .whitespacesAndNewlines) }

        var dmgURL: URL? {
            let expected = "SuperNotch-\(version).dmg"
            return assets.first { $0.name == expected }?.browserDownloadURL
                ?? assets.first { $0.name.lowercased().hasSuffix(".dmg") }?.browserDownloadURL
        }
    }

    private struct APIError: Decodable { let message: String }

    private enum UpdateError: LocalizedError {
        case noAsset
        case noApp
        case badApp
        case http(Int, String?)
        case mount(String)
        case install(String)

        var errorDescription: String? {
            switch self {
            case .noAsset:
                return "发布页没有可用的 DMG 安装包"
            case .noApp:
                return "安装包里没有 SuperNotch 应用"
            case .badApp:
                return "安装包内容校验失败"
            case .http(let code, let message):
                return "GitHub 返回 HTTP \(code)"
                    + (message.map { "：\($0)" } ?? "")
            case .mount(let detail):
                return "挂载 DMG 失败：\(detail)"
            case .install(let detail):
                return "替换应用失败：\(detail)"
            }
        }
    }

    private var pending: UpdateInfo?
    private var workDir: URL?
    private var downloadedDMG: URL?
    private var lastBackup: URL?

    nonisolated static var currentVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    var isBusy: Bool {
        switch phase {
        case .checking, .downloading, .installing: return true
        default: return false
        }
    }

    /// 设置页/提示框主按钮：可用→下载，已下载→安装，否则检查更新。
    @MainActor func primaryAction() {
        switch phase {
        case .available:
            beginDownload()
        case .downloaded:
            installDownloaded()
        case .checking, .downloading, .installing:
            break
        default:
            checkForUpdates()
        }
    }

    @MainActor func checkForUpdates() {
        guard !isBusy else { return }
        UserDefaults.standard.set(Date(), forKey: Self.lastCheckKey)
        phase = .checking
        Task { @MainActor in
            do {
                let release = try await fetchLatest()
                releasePageURL = release.htmlURL
                if Self.isNewer(release.version, than: Self.currentVersion), let dmg = release.dmgURL {
                    pending = UpdateInfo(version: release.version, notes: release.notes, dmg: dmg, pageURL: release.htmlURL)
                    phase = .available(release.version)
                    NSLog("[SuperNotch] 检查更新：发现新版本 v\(release.version)（当前 v\(Self.currentVersion)）")
                } else {
                    pending = nil
                    phase = .upToDate
                    NSLog("[SuperNotch] 检查更新：已是最新版本 v\(Self.currentVersion)")
                }
            } catch {
                let detail = Self.describe(error)
                phase = .failed(detail)
                NSLog("[SuperNotch] 检查更新失败：\(detail)")
            }
        }
    }

    /// 自动检查：开启「自动更新」时每 24 小时最多检查一次（由启动与定时器共同触发），发现新版本时回调界面弹窗。
    /// 检查失败或已是最新都记录时间，避免反复请求 GitHub。
    @MainActor func autoCheckIfDue() {
        let enabled = (UserDefaults.standard.object(forKey: AppState.autoUpdateKey) as? Bool) ?? true
        guard enabled, !isBusy else { return }
        if case .downloaded = phase { return }
        let defaults = UserDefaults.standard
        if let last = defaults.object(forKey: Self.lastCheckKey) as? Date,
           Date().timeIntervalSince(last) < Self.checkInterval {
            return
        }
        defaults.set(Date(), forKey: Self.lastCheckKey)
        phase = .checking
        Task { @MainActor in
            do {
                let release = try await fetchLatest()
                releasePageURL = release.htmlURL
                guard Self.isNewer(release.version, than: Self.currentVersion) else {
                    pending = nil
                    phase = .upToDate
                    NSLog("[SuperNotch] 自动检查更新：已是最新版本 v\(Self.currentVersion)")
                    return
                }
                guard let dmg = release.dmgURL else { throw UpdateError.noAsset }
                let info = UpdateInfo(version: release.version, notes: release.notes, dmg: dmg, pageURL: release.htmlURL)
                pending = info
                phase = .available(release.version)
                NSLog("[SuperNotch] 自动检查更新：发现新版本 v\(release.version)，弹出提示")
                onUpdateFound?(info)
            } catch {
                let detail = Self.describe(error)
                phase = .failed(detail)
                NSLog("[SuperNotch] 自动检查更新失败：\(detail)")
            }
        }
    }

    /// 提示框里点击「更新」或设置页点击「下载更新」后开始下载。
    @MainActor func beginDownload() {
        guard let pending, !isBusy else { return }
        startDownload(pending)
    }

    @MainActor private func startDownload(_ next: UpdateInfo) {
        Task { @MainActor in
            await download(next)
        }
    }

    @MainActor private func download(_ next: UpdateInfo) async {
        cleanupWorkDir()
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SuperNotchUpdate-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        } catch {
            phase = .failed(Self.describe(error))
            return
        }
        workDir = dir
        phase = .downloading(next.version, 0)
        do {
            let dmg = try await downloadFile(from: next.dmg, into: dir) { [weak self] progress in
                guard let self, case .downloading(let v, _) = self.phase else { return }
                self.phase = .downloading(v, progress)
            }
            downloadedDMG = dmg
            phase = .downloaded(next.version)
            NSLog("[SuperNotch] 更新 v\(next.version) 下载完成，等待用户确认安装")
        } catch {
            cleanupWorkDir()
            let detail = Self.describe(error)
            phase = .failed(detail)
            NSLog("[SuperNotch] 下载更新失败：\(detail)")
        }
    }

    @MainActor func installDownloaded() {
        guard let pending, let dmg = downloadedDMG, !isBusy else { return }
        let dir = workDir ?? dmg.deletingLastPathComponent()
        phase = .installing(pending.version)
        Task { @MainActor in
            do {
                try await install(from: dmg, expectedVersion: pending.version, tempDir: dir)
                NSLog("[SuperNotch] 更新 v\(pending.version) 安装完成，准备重启")
                cleanupWorkDir()
                relaunch(afterRemoving: lastBackup)
            } catch {
                cleanupWorkDir()
                let detail = Self.describe(error)
                phase = .failed(detail)
                NSLog("[SuperNotch] 安装更新失败：\(detail)")
            }
        }
    }

    private func cleanupWorkDir() {
        if let workDir { try? FileManager.default.removeItem(at: workDir) }
        workDir = nil
        downloadedDMG = nil
    }

    @MainActor private func install(from dmg: URL, expectedVersion: String, tempDir: URL) async throws {
        let mount = tempDir.appendingPathComponent("mnt", isDirectory: true)
        try FileManager.default.createDirectory(at: mount, withIntermediateDirectories: true)
        let (attachStatus, attachOut) = try await Self.runProcess(
            "/usr/bin/hdiutil",
            ["attach", "-nobrowse", "-readonly", "-noautoopen", "-mountpoint", mount.path, dmg.path]
        )
        guard attachStatus == 0 else {
            throw UpdateError.mount(Self.trimmed(attachOut))
        }
        defer { Self.detachQuietly(mount) }

        let entries = try FileManager.default.contentsOfDirectory(at: mount, includingPropertiesForKeys: nil)
        guard let newApp = entries.first(where: { $0.lastPathComponent == "SuperNotch.app" })
            ?? entries.first(where: { $0.pathExtension == "app" }) else {
            throw UpdateError.noApp
        }
        guard let info = Bundle(url: newApp)?.infoDictionary,
              let bundleID = info["CFBundleIdentifier"] as? String,
              bundleID == Bundle.main.bundleIdentifier,
              let version = info["CFBundleShortVersionString"] as? String,
              version == expectedVersion else {
            throw UpdateError.badApp
        }

        let currentApp = Bundle.main.bundleURL.standardizedFileURL
        let parent = currentApp.deletingLastPathComponent()
        let suffix = UUID().uuidString
        let staged = parent.appendingPathComponent(".SuperNotch.staged-\(suffix).app")
        let backup = parent.appendingPathComponent(".SuperNotch.backup-\(suffix).app")
        let (dittoStatus, dittoOut) = try await Self.runProcess("/usr/bin/ditto", [newApp.path, staged.path])
        guard dittoStatus == 0 else {
            try? FileManager.default.removeItem(at: staged)
            throw UpdateError.install(Self.trimmed(dittoOut) + " (ditto \(dittoStatus))")
        }
        do {
            try FileManager.default.moveItem(at: currentApp, to: backup)
        } catch {
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        do {
            try FileManager.default.moveItem(at: staged, to: currentApp)
        } catch {
            try? FileManager.default.moveItem(at: backup, to: currentApp)
            try? FileManager.default.removeItem(at: staged)
            throw error
        }
        lastBackup = backup
    }

    private func relaunch(afterRemoving backup: URL?) {
        func quote(_ url: URL) -> String {
            "'" + url.path.replacingOccurrences(of: "'", with: "'\\''") + "'"
        }
        var script = "sleep 0.8;"
        if let backup { script += " /bin/rm -rf \(quote(backup));" }
        script += " /usr/bin/open -n \(quote(Bundle.main.bundleURL))"
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", script]
        try? process.run()
        NSApp.terminate(nil)
    }

    // MARK: - 下载

    /// 带进度的文件下载：委托回调跑在后台队列，进度与结果分别投递回主线程和 continuation。
    private func downloadFile(
        from url: URL,
        into dir: URL,
        onProgress: @escaping @MainActor (Double) -> Void
    ) async throws -> URL {
        let delegate = DownloadDelegate(directory: dir)
        let session = URLSession(configuration: .default, delegate: delegate, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<URL, Error>) in
            delegate.onProgress = { value in
                Task { @MainActor in onProgress(value) }
            }
            delegate.onFinish = { result in
                continuation.resume(with: result)
            }
            session.downloadTask(with: url).resume()
        }
    }

    private final class DownloadDelegate: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
        private let directory: URL
        var onProgress: ((Double) -> Void)?
        var onFinish: ((Result<URL, Error>) -> Void)?
        private var finished = false

        init(directory: URL) {
            self.directory = directory
        }

        func urlSession(
            _ session: URLSession,
            downloadTask: URLSessionDownloadTask,
            didWriteData bytesWritten: Int64,
            totalBytesWritten: Int64,
            totalBytesExpectedToWrite: Int64
        ) {
            guard totalBytesExpectedToWrite > 0 else { return }
            let value = min(1, Double(totalBytesWritten) / Double(totalBytesExpectedToWrite))
            onProgress?(value)
        }

        func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
            if let http = downloadTask.response as? HTTPURLResponse, http.statusCode != 200 {
                finish(.failure(UpdateError.http(http.statusCode, nil)))
                return
            }
            let name = downloadTask.originalRequest?.url?.lastPathComponent ?? "update.dmg"
            let dest = directory.appendingPathComponent(name)
            do {
                try? FileManager.default.removeItem(at: dest)
                try FileManager.default.moveItem(at: location, to: dest)
                finish(.success(dest))
            } catch {
                finish(.failure(error))
            }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            if let error { finish(.failure(error)) }
        }

        private func finish(_ result: Result<URL, Error>) {
            guard !finished else { return }
            finished = true
            onFinish?(result)
        }
    }

    // MARK: - 网络与版本比较

    private func fetchLatest() async throws -> Release {
        var request = URLRequest(url: Self.releasesURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("SuperNotch/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard status == 200 else {
            let message = (try? JSONDecoder().decode(APIError.self, from: data))?.message
            throw UpdateError.http(status, message)
        }
        return try JSONDecoder().decode(Release.self, from: data)
    }

    /// 比较点分版本号（忽略前导 v），不支持的格式按 0 处理。
    nonisolated static func isNewer(_ remote: String, than local: String) -> Bool {
        func parts(_ raw: String) -> [Int] {
            raw.trimmingCharacters(in: CharacterSet(charactersIn: "vV"))
                .split(separator: ".")
                .map { Int($0.prefix(while: { $0.isNumber })) ?? 0 }
        }
        let r = parts(remote)
        let l = parts(local)
        for i in 0..<max(r.count, l.count) {
            let a = i < r.count ? r[i] : 0
            let b = i < l.count ? l[i] : 0
            if a != b { return a > b }
        }
        return false
    }

    // MARK: - 辅助

    private static func describe(_ error: Error) -> String {
        if let updateError = error as? UpdateError {
            return updateError.errorDescription ?? "\(updateError)"
        }
        return error.localizedDescription
    }

    private static func trimmed(_ text: String) -> String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func runProcess(_ path: String, _ arguments: [String]) async throws -> (Int32, String) {
        try await withCheckedThrowingContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: path)
            process.arguments = arguments
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.terminationHandler = { proc in
                let data = pipe.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: (proc.terminationStatus, String(decoding: data, as: UTF8.self)))
            }
            do {
                try process.run()
            } catch {
                continuation.resume(throwing: error)
            }
        }
    }

    private static func detachQuietly(_ mount: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        process.arguments = ["detach", mount.path, "-quiet", "-force"]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }
}
