import AppKit
import Foundation

/// 网页图片拖入落地。
///
/// 暂存区只保存「本地文件路径引用」（缩略图、Quick Look、拖出到 Finder 都依赖真实文件），
/// 而浏览器拖出来的图片只有粘贴板数据或远程 URL，没有本地本体，所以必须先落地成文件。
/// 浏览器拖图片时粘贴板通常同时带图片二进制和图片 URL：**优先用二进制**，
/// 既省掉网络请求，也避开防盗链 / 登录态导致的下载失败；只有二进制缺失时才下载。
enum WebImageDrop {
    enum Failure: LocalizedError {
        case noImage
        case notAnImage
        case tooLarge
        case downloadFailed(String)
        case writeFailed(String)

        var errorDescription: String? {
            switch self {
            case .noImage: return L("拖拽内容里没有可用的图片", "No usable image in what was dragged")
            case .notAnImage: return L("链接指向的不是图片", "The link does not point to an image")
            case .tooLarge: return L("图片超过 20 MB 上限", "Image exceeds the 20 MB limit")
            case .downloadFailed(let msg): return L("图片下载失败：\(msg)", "Image download failed: \(msg)")
            case .writeFailed(let msg): return L("图片保存失败：\(msg)", "Failed to save image: \(msg)")
            }
        }
    }

    private static let urlType = NSPasteboard.PasteboardType("public.url")
    private static let legacyURLType = NSPasteboard.PasteboardType("NSURLPboardType")
    private static let webURLsType = NSPasteboard.PasteboardType("WebURLsWithTitlesPboardType")
    private static let filenameType = NSPasteboard.PasteboardType("NSFilenamesPboardType")
    /// 单张图片上限：先看大小再读进内存，避免超大文件把内存撑爆
    private static let maxImageBytes = 20 * 1024 * 1024

    /// 粘贴板类型 → 图片扩展名。前几项是 Safari / Chrome / Firefox 拖图片时实际提供的类型。
    private static let imageTypes: [(NSPasteboard.PasteboardType, String)] = [
        (NSPasteboard.PasteboardType("public.png"), "png"),
        (NSPasteboard.PasteboardType("public.jpeg"), "jpg"),
        (NSPasteboard.PasteboardType("public.jpg"), "jpg"),
        (NSPasteboard.PasteboardType("public.tiff"), "tiff"),
        (NSPasteboard.PasteboardType("public.gif"), "gif"),
        (NSPasteboard.PasteboardType("org.webmproject.webp"), "webp"),
        (NSPasteboard.PasteboardType("public.webp"), "webp")
    ]

    /// 刘海容器需要注册的拖拽类型（本地文件 + 网页图片）。
    static let acceptedTypes: [NSPasteboard.PasteboardType] = {
        var types: [NSPasteboard.PasteboardType] = [.fileURL, filenameType]
        types += imageTypes.map { $0.0 }
        types += [urlType, legacyURLType, webURLsType, .string]
        return types
    }()

    /// 保存到应用自己的 Application Support 目录。
    /// 不放 ~/Downloads：该目录受 macOS 保护，GUI app 首次写入可能弹文件夹访问授权；
    /// 应用支持目录是 macOS 规范位置，无需额外权限。右键「在 Finder 中显示」可随时定位。
    static var saveDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base.appendingPathComponent("SuperNotch/WebImages", isDirectory: true)
    }

    /// 是否值得接收这次拖拽。普通文字、非图片内容不该显示「松手暂存」却什么都不做。
    static func canHandle(_ pasteboard: NSPasteboard) -> Bool {
        let available = Set(pasteboard.types?.map(\.rawValue) ?? [])
        if available.contains(NSPasteboard.PasteboardType.fileURL.rawValue)
            || available.contains(filenameType.rawValue) { return true }
        for (type, _) in imageTypes where available.contains(type.rawValue) { return true }
        return remoteURL(from: pasteboard) != nil
    }

    /// 未再被暂存区引用、且超过保留期的网页图片会被清理
    private static let orphanRetention: TimeInterval = 7 * 24 * 60 * 60

    /// 清理暂存区已不再引用且超过保留期的网页图片，避免 WebImages 目录只增不减。
    /// 保留期避免误删刚落地、还没来得及加入暂存区的文件。
    static func cleanupOrphans(keeping paths: Set<String>) {
        let dir = saveDirectory
        DispatchQueue.global(qos: .utility).async {
            let fm = FileManager.default
            guard let files = try? fm.contentsOfDirectory(
                at: dir,
                includingPropertiesForKeys: [.contentModificationDateKey, .isRegularFileKey]
            ) else { return }
            let cutoff = Date().addingTimeInterval(-orphanRetention)
            for file in files where !file.lastPathComponent.hasPrefix(".") {
                guard !paths.contains(file.standardizedFileURL.path) else { continue }
                let values = try? file.resourceValues(forKeys: [.contentModificationDateKey, .isRegularFileKey])
                guard values?.isRegularFile == true,
                      let modified = values?.contentModificationDate,
                      modified < cutoff else { continue }
                try? fm.removeItem(at: file)
            }
        }
    }

    /// 把粘贴板里的网页图片落地；回调保证在主线程。
    static func materialize(_ pasteboard: NSPasteboard,
                            completion: @escaping (Result<URL, Failure>) -> Void) {
        // 1) 图片二进制优先
        for (type, fallbackExt) in imageTypes {
            guard let data = pasteboard.data(forType: type), !data.isEmpty else { continue }
            guard data.count <= maxImageBytes else {
                finish(.failure(.tooLarge), completion)
                return
            }
            let ext = imageExtension(of: data) ?? fallbackExt
            do {
                let saved = try save(data: data, ext: ext, baseName: suggestedBaseName(from: pasteboard))
                finish(.success(saved), completion)
            } catch {
                finish(.failure(.writeFailed(error.localizedDescription)), completion)
            }
            return
        }

        // 2) 只有远程 URL → 下载
        guard let remote = remoteURL(from: pasteboard) else {
            finish(.failure(.noImage), completion)
            return
        }
        var request = URLRequest(url: remote, timeoutInterval: 15)
        request.setValue(
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Safari/605.1.15",
            forHTTPHeaderField: "User-Agent"
        )
        // downloadTask 先流式落到临时文件，读完大小再进内存；dataTask 会直接把整个响应堆进内存
        URLSession.shared.downloadTask(with: request) { tmpURL, response, error in
            if let error {
                finish(.failure(.downloadFailed(error.localizedDescription)), completion)
                return
            }
            let status = (response as? HTTPURLResponse)?.statusCode ?? -1
            guard (200...299).contains(status), let tmpURL else {
                finish(.failure(.downloadFailed("HTTP \(status)")), completion)
                return
            }
            let attrs = try? FileManager.default.attributesOfItem(atPath: tmpURL.path)
            let size = (attrs?[.size] as? NSNumber)?.intValue ?? 0
            guard size > 0 else {
                finish(.failure(.downloadFailed(L("响应为空", "Empty response"))), completion)
                return
            }
            guard size <= maxImageBytes else {
                finish(.failure(.tooLarge), completion)
                return
            }
            guard let data = try? Data(contentsOf: tmpURL) else {
                finish(.failure(.downloadFailed(L("无法读取下载内容", "Unable to read downloaded content"))), completion)
                return
            }
            guard let ext = imageExtension(of: data)
                    ?? contentTypeExtension(response as? HTTPURLResponse) else {
                finish(.failure(.notAnImage), completion)
                return
            }
            do {
                let saved = try save(data: data, ext: ext, baseName: suggestedBaseName(from: remote))
                finish(.success(saved), completion)
            } catch {
                finish(.failure(.writeFailed(error.localizedDescription)), completion)
            }
        }.resume()
    }

    private static func finish(_ result: Result<URL, Failure>,
                               _ completion: @escaping (Result<URL, Failure>) -> Void) {
        if Thread.isMainThread { completion(result) }
        else { DispatchQueue.main.async { completion(result) } }
    }

    // MARK: - 远程 URL 提取

    private static func remoteURL(from pasteboard: NSPasteboard) -> URL? {
        func valid(_ url: URL?) -> URL? {
            guard let url, let scheme = url.scheme?.lowercased(),
                  scheme == "http" || scheme == "https" else { return nil }
            return url
        }
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [:]) as? [NSURL] {
            for url in urls { if let hit = valid(url as URL) { return hit } }
        }
        for type in [urlType, legacyURLType] {
            if let raw = pasteboard.string(forType: type)?
                .trimmingCharacters(in: .whitespacesAndNewlines),
               let hit = valid(URL(string: raw)) { return hit }
        }
        // Safari 的 WebURLsWithTitlesPboardType: [[urls...], [titles...]]
        if let data = pasteboard.data(forType: webURLsType),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           let pairs = plist as? [Any],
           let urls = pairs.first as? [String], let first = urls.first,
           let hit = valid(URL(string: first)) { return hit }
        if let raw = pasteboard.string(forType: .string)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           let hit = valid(URL(string: raw)) { return hit }
        return nil
    }

    // MARK: - 文件名与格式

    private static func suggestedBaseName(from pasteboard: NSPasteboard) -> String? {
        if let remote = remoteURL(from: pasteboard) { return suggestedBaseName(from: remote) }
        // 浏览器可能同时给了链接标题，用它比 "网页图片" 更好认
        if let data = pasteboard.data(forType: webURLsType),
           let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
           let pairs = plist as? [Any], pairs.count > 1,
           let titles = pairs[1] as? [String], let title = titles.first, !title.isEmpty {
            return title
        }
        return nil
    }

    private static func suggestedBaseName(from url: URL) -> String? {
        let last = url.lastPathComponent.removingPercentEncoding ?? url.lastPathComponent
        guard !last.isEmpty else { return nil }
        let name = (last as NSString).deletingPathExtension
        return name.isEmpty ? nil : name
    }

    /// 用文件头判断真实格式，避免扩展名与内容不符导致缩略图 / Quick Look 失败。
    private static func imageExtension(of data: Data) -> String? {
        let b = [UInt8](data.prefix(16))
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "png" }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "jpg" }
        if b.starts(with: [0x47, 0x49, 0x46, 0x38]) { return "gif" }
        if b.starts(with: [0x49, 0x49, 0x2A, 0x00])
            || b.starts(with: [0x4D, 0x4D, 0x00, 0x2A]) { return "tiff" }
        if b.count >= 12, b.starts(with: [0x52, 0x49, 0x46, 0x46]),
           Array(b[8...11]) == [0x57, 0x45, 0x42, 0x50] { return "webp" }
        return nil
    }

    private static func contentTypeExtension(_ response: HTTPURLResponse?) -> String? {
        guard let mime = response?.value(forHTTPHeaderField: "Content-Type")?.lowercased() else { return nil }
        if mime.contains("image/png") { return "png" }
        if mime.contains("image/jpeg") { return "jpg" }
        if mime.contains("image/gif") { return "gif" }
        if mime.contains("image/webp") { return "webp" }
        if mime.contains("image/tiff") { return "tiff" }
        return nil
    }

    private static func save(data: Data, ext: String, baseName: String?) throws -> URL {
        let fm = FileManager.default
        let dir = saveDirectory
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let safe = sanitize(baseName?.isEmpty == false ? baseName! : L("网页图片", "Web Image"))
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd-HHmmss"
        let stamp = formatter.string(from: Date())
        // .withoutOverwriting 由文件系统原子抢占文件名：粘贴板路径和下载回调可能
        // 同一秒并发保存同名文件，先 fileExists 再写会被另一条路径插队覆盖。
        var index = 1
        while true {
            let suffix = index == 1 ? "" : "-\(index)"
            let candidate = dir.appendingPathComponent("\(safe)-\(stamp)\(suffix).\(ext)")
            do {
                try data.write(to: candidate, options: .withoutOverwriting)
                return candidate
            } catch let error as NSError where error.domain == NSCocoaErrorDomain
                        && error.code == NSFileWriteFileExistsError {
                index += 1
            }
        }
    }

    private static func sanitize(_ raw: String) -> String {
        var name = raw
        for illegal in ["/", ":", "\\", "\0", "\n", "\r", "?", "*", "\"", "<", ">", "|"] {
            name = name.replacingOccurrences(of: illegal, with: "-")
        }
        name = name.trimmingCharacters(in: CharacterSet(charactersIn: ". "))
        if name.isEmpty { name = L("网页图片", "Web Image") }
        if name.count > 50 { name = String(name.prefix(50)) }
        return name
    }
}
