import Foundation

struct Track: Equatable {
    var id: String = ""
    var name: String = ""
    var artist: String = ""
    var album: String = ""
    var artworkURL: URL?
    var duration: TimeInterval = 0      // 秒
    var position: TimeInterval = 0      // 秒，采样时刻的播放位置
    var isPlaying: Bool = false
    var volume: Int = 50                // 0...100
    var shuffle: Bool = false           // 随机播放
    var repeating: Bool = false         // 循环播放
    var trackURL: URL?                  // 当前曲目链接（Spotify URI / Apple Music 地址）
    var updatedAt: Date = Date()

    // 进度条由本地时钟推算，不必每秒去问音乐应用
    func currentPosition(at now: Date = Date()) -> TimeInterval {
        let base = isPlaying
            ? position + max(0, now.timeIntervalSince(updatedAt))
            : position
        return duration > 0 ? min(max(0, base), duration) : max(0, base)
    }

    var displayName: String { name.isEmpty ? L("未在播放", "Not Playing") : name }
    var displayArtist: String { artist.isEmpty ? L("未知艺人", "Unknown Artist") : artist }

    static func == (lhs: Track, rhs: Track) -> Bool {
        lhs.id == rhs.id
            && lhs.name == rhs.name
            && lhs.artist == rhs.artist
            && lhs.artworkURL == rhs.artworkURL
            && lhs.isPlaying == rhs.isPlaying
            && abs(lhs.duration - rhs.duration) < 0.6
    }
}

struct PlayerActions {
    var togglePlayPause: () -> Void
    var previous: () -> Void
    var next: () -> Void
    var seek: (TimeInterval) -> Void
    var setVolume: (Int) -> Void
    var toggleShuffle: () -> Void
    var toggleRepeat: () -> Void
    var openInMusicApp: () -> Void
    var openSpotify: () -> Void
    var openAppleMusic: () -> Void
    var retryAutomation: () -> Void
    var openAutomationSettings: () -> Void
}

extension TimeInterval {
    /// mm:ss
    var clockString: String {
        let total = Int(max(0, self))
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
