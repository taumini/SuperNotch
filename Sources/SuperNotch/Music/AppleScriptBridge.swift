import Foundation

/// 通过 AppleScript 读取 Spotify / Apple Music 曲目与控制播放。
/// 所有调用在一条串行队列上执行；每个播放源一个实例，权限拒绝状态互不影响。
final class AppleScriptBridge {
    let source: MusicSource
    private let queue = DispatchQueue(label: "com.supernotch.applescript", qos: .userInitiated)
    private static let sep = "~~||~~"
    /// Apple Music 封面由 AppleScript 写到这个固定文件，再作为 file URL 交给 ArtworkLoader
    private static let appleMusicArtworkPath = NSTemporaryDirectory() + "supernotch-music-artwork"

    /// 是否已经被系统拒绝自动化权限（避免每几秒弹一次失败提示）
    private(set) var automationDenied = false
    private let lock = NSLock()

    init(source: MusicSource) {
        self.source = source
    }

    private func setDenied(_ value: Bool) {
        lock.lock(); automationDenied = value; lock.unlock()
    }

    var isDenied: Bool {
        lock.lock(); defer { lock.unlock() }
        return automationDenied
    }

    func resetDenied() { setDenied(false) }

    // MARK: - 底层执行
    private func run(_ source: String, completion: @escaping (Result<String, Error>) -> Void) {
        queue.async {
            var errorInfo: NSDictionary?
            let script = NSAppleScript(source: source)
            let output = script?.executeAndReturnError(&errorInfo)
            if let errorInfo {
                let code = errorInfo["NSAppleScriptErrorNumber"] as? Int ?? -1
                let message = errorInfo["NSAppleScriptErrorMessage"] as? String ?? L("AppleScript 执行失败", "AppleScript execution failed")
                // -1743/-1744 未授权、-1719 需要认证、-10004 权限违例
                if [-1743, -1744, -1719, -10004, -10005].contains(code) {
                    self.setDenied(true)
                }
                let error = NSError(
                    domain: "SuperNotch.Music",
                    code: code,
                    userInfo: [NSLocalizedDescriptionKey: "\(message) (\(code))"]
                )
                completion(.failure(error))
            } else {
                completion(.success(output?.stringValue ?? ""))
            }
        }
    }

    // MARK: - 读取当前播放
    func fetchNowPlaying(completion: @escaping (Result<Track, Error>) -> Void) {
        switch source {
        case .spotify:
            fetchSpotify(completion: completion)
        case .appleMusic:
            fetchAppleMusic(completion: completion)
        }
    }

    private func finish(_ result: Result<String, Error>, completion: @escaping (Result<Track, Error>) -> Void) {
        switch result {
        case .failure(let error):
            completion(.failure(error))
        case .success(let raw):
            let parts = raw.components(separatedBy: Self.sep)
            if parts.first == "ERR" || parts.count < 12 {
                let reason = parts.count > 1 ? parts[1] : L("\(source.displayName) 当前没有可读取的曲目", "\(source.displayName) has no readable track")
                completion(.failure(NSError(
                    domain: "SuperNotch.Music", code: -100,
                    userInfo: [NSLocalizedDescriptionKey: reason]
                )))
                return
            }
            let stateText = parts[5].lowercased()
            var track = Track()
            track.id = parts[0].isEmpty ? "\(parts[1])|\(parts[2])" : parts[0]
            track.name = parts[1]
            track.artist = parts[2]
            track.album = parts[3]
            let artworkLocation = parts[4].trimmingCharacters(in: .whitespacesAndNewlines)
            if artworkLocation.hasPrefix("/") {
                // 固定文件路径 + query 里的曲目 id：文件可复用，同时让缓存 key 随曲目变化
                let id = track.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? track.id
                track.artworkURL = URL(string: "file://\(artworkLocation)?id=\(id)")
            } else {
                track.artworkURL = URL(string: artworkLocation)
            }
            track.isPlaying = stateText.contains("play")
            track.position = Self.number(parts[6])
            var duration = Self.number(parts[7])
            if duration > 10_000 { duration /= 1000 }   // 毫秒 → 秒
            track.duration = duration
            track.position = min(track.position, max(0, duration))
            track.volume = Int(Self.number(parts[8]))
            track.shuffle = parts[9].lowercased() == "true"
            track.repeating = parts[10].lowercased() == "true"
            let rawURL = parts[11].trimmingCharacters(in: .whitespacesAndNewlines)
            if let url = URL(string: rawURL), url.scheme != nil { track.trackURL = url }
            track.updatedAt = Date()
            self.setDenied(false)
            completion(.success(track))
        }
    }

    private func fetchSpotify(completion: @escaping (Result<Track, Error>) -> Void) {
        let sep = Self.sep
        let source = """
        tell application "Spotify"
            try
                set t to current track
                set aURL to ""
                try
                    set aURL to (artwork url of t) as text
                end try
                set theState to (player state as text)
                set thePos to (player position as text)
                -- 某些 Spotify 版本返回秒、某些返回毫秒，原样返回交给 Swift 归一化
                set theDur to ((duration of t) as text)
                set theVol to (sound volume as text)
                set theShuf to (shuffling as text)
                set theRep to (repeating as text)
                set theSpotURL to ""
                try
                    set theSpotURL to (spotify url of t) as text
                end try
                return ((id of t) as text) & "\(sep)" & ((name of t) as text) & "\(sep)" & ((artist of t) as text) & "\(sep)" & ((album of t) as text) & "\(sep)" & aURL & "\(sep)" & theState & "\(sep)" & thePos & "\(sep)" & theDur & "\(sep)" & theVol & "\(sep)" & theShuf & "\(sep)" & theRep & "\(sep)" & theSpotURL
            on error errMsg
                return "ERR" & "\(sep)" & errMsg
            end try
        end tell
        """
        run(source) { [weak self] result in
            self?.finish(result, completion: completion)
        }
    }

    private func fetchAppleMusic(completion: @escaping (Result<Track, Error>) -> Void) {
        let sep = Self.sep
        let path = Self.appleMusicArtworkPath
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        // 封面原始数据经 AppleScript 写到临时文件；其余字段拼成文本返回，格式与 Spotify 分支一致
        let source = """
        tell application "Music"
            try
                set t to current track
                set artPath to ""
                try
                    set artData to raw data of artwork 1 of t
                    set f to open for access (POSIX file "\(path)") with write permission
                    set eof f to 0
                    write artData to f
                    close access f
                    set artPath to "\(path)"
                on error
                    try
                        close access (POSIX file "\(path)")
                    end try
                end try
                set theID to ""
                try
                    set theID to (persistent ID of t) as text
                end try
                set theState to (player state as text)
                set thePos to (player position as text)
                set theDur to (duration of t) as text
                set theVol to (sound volume as text)
                set theShuf to (shuffle enabled as text)
                set theRep to (((song repeat as text) is not "off") as text)
                set theURL to ""
                try
                    set theURL to (address of t) as text
                end try
                return theID & "\(sep)" & ((name of t) as text) & "\(sep)" & ((artist of t) as text) & "\(sep)" & ((album of t) as text) & "\(sep)" & artPath & "\(sep)" & theState & "\(sep)" & thePos & "\(sep)" & theDur & "\(sep)" & theVol & "\(sep)" & theShuf & "\(sep)" & theRep & "\(sep)" & theURL
            on error errMsg
                return "ERR" & "\(sep)" & errMsg
            end try
        end tell
        """
        run(source) { [weak self] result in
            self?.finish(result, completion: completion)
        }
    }

    // MARK: - 控制
    func command(_ appleScript: String, completion: ((Result<Void, Error>) -> Void)? = nil) {
        run(appleScript) { result in
            switch result {
            case .success: completion?(.success(()))
            case .failure(let error): completion?(.failure(error))
            }
        }
    }

    private var tell: String { "tell application \"\(source.scriptAppName)\" to " }

    func togglePlayPause(completion: ((Result<Void, Error>) -> Void)? = nil) {
        command(tell + "playpause", completion: completion)
    }

    func nextTrack(completion: ((Result<Void, Error>) -> Void)? = nil) {
        command(tell + "next track", completion: completion)
    }

    func previousTrack(completion: ((Result<Void, Error>) -> Void)? = nil) {
        command(tell + "previous track", completion: completion)
    }

    func seek(to seconds: TimeInterval, completion: ((Result<Void, Error>) -> Void)? = nil) {
        let value = Int(max(0, seconds))
        command(tell + "set player position to \(value)", completion: completion)
    }

    func setVolume(_ value: Int, completion: ((Result<Void, Error>) -> Void)? = nil) {
        let clamped = min(max(value, 0), 100)
        command(tell + "set sound volume to \(clamped)", completion: completion)
    }

    func toggleShuffle(completion: ((Result<Void, Error>) -> Void)? = nil) {
        switch source {
        case .spotify:
            command(tell + "set shuffling to not shuffling", completion: completion)
        case .appleMusic:
            command(tell + "set shuffle enabled to not shuffle enabled", completion: completion)
        }
    }

    func toggleRepeat(completion: ((Result<Void, Error>) -> Void)? = nil) {
        switch source {
        case .spotify:
            command(tell + "set repeating to not repeating", completion: completion)
        case .appleMusic:
            command("""
            tell application "Music"
                if song repeat is off then
                    set song repeat to all
                else
                    set song repeat to off
                end if
            end tell
            """, completion: completion)
        }
    }

    // AppleScript 在某些区域设置下会输出逗号小数
    private static func number(_ text: String) -> Double {
        Double(text.replacingOccurrences(of: ",", with: ".")
            .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    }
}
