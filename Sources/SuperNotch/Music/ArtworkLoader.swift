import Foundation
import AppKit

final class ArtworkCache {
    static let shared = ArtworkCache()
    private let cache = NSCache<NSString, NSImage>()

    private init() {
        cache.countLimit = 60
    }

    func image(forKey key: String) -> NSImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ image: NSImage, forKey key: String) {
        cache.setObject(image, forKey: key as NSString)
    }
}

enum ArtworkLoader {
    /// Spotify 封面是公开 https 图片；Apple Music 封面由 AppleScript 落到本地临时文件。
    static func load(_ url: URL, completion: @escaping (NSImage?) -> Void) {
        if url.isFileURL {
            completion(NSImage(contentsOf: URL(fileURLWithPath: url.path)))
            return
        }
        var request = URLRequest(url: url, cachePolicy: .returnCacheDataElseLoad, timeoutInterval: 12)
        request.setValue("SuperNotch/1.0", forHTTPHeaderField: "User-Agent")
        URLSession.shared.dataTask(with: request) { data, _, _ in
            let image = data.flatMap { NSImage(data: $0) }
            completion(image)
        }.resume()
    }
}
