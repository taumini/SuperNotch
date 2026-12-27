import Foundation
import AppKit

/// 统一管理 Spotify 与 Apple Music：
/// - Spotify：分布式通知即时更新（无需权限）+ AppleScript 兜底轮询补封面/进度/音量；
/// - Apple Music：系统播放通知只触发刷新，曲目、封面与控制都走 AppleScript（首次需「自动化」授权）。
/// 两个应用同时运行时优先显示正在播放的那个；停着的保持上一次使用的来源。
final class MusicMonitor {
    private let state: AppState
    private let bridges: [MusicSource: AppleScriptBridge]
    private var activeSource: MusicSource = .spotify

    private var distributedObservers: [NSObjectProtocol] = []
    private var workspaceObservers: [NSObjectProtocol] = []
    private var pollTimer: Timer?
    private var pendingRefresh: DispatchWorkItem?
    private var volumeWork: DispatchWorkItem?

    init(state: AppState) {
        self.state = state
        bridges = Dictionary(uniqueKeysWithValues: MusicSource.allCases.map {
            ($0, AppleScriptBridge(source: $0))
        })
    }

    var isRunning: Bool { MusicSource.allCases.contains { $0.isRunning } }

    // MARK: - 生命周期
    func start() {
        let center = DistributedNotificationCenter.default()
        let names: [(String, MusicSource)] = [
            ("com.spotify.client.PlaybackStateChanged", .spotify),
            ("com.spotify.client.PlaybackStateChangedNotification", .spotify),
            ("com.apple.Music.playerInfo", .appleMusic),
            ("com.apple.iTunes.playerInfo", .appleMusic)
        ]
        for (name, source) in names {
            let observer = center.addObserver(
                forName: Notification.Name(name),
                object: nil,
                queue: nil
            ) { [weak self] note in
                self?.handlePlaybackNotification(source: source, userInfo: note.userInfo)
            }
            distributedObservers.append(observer)
        }

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification,
                     NSWorkspace.didTerminateApplicationNotification] {
            let observer = workspace.addObserver(
                forName: name, object: nil, queue: .main
            ) { [weak self] note in
                guard let self else { return }
                if name == NSWorkspace.didLaunchApplicationNotification,
                   let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                   let bundle = app.bundleIdentifier,
                   let source = MusicSource.allCases.first(where: { $0.bundleIdentifier == bundle }) {
                    self.activeSource = source
                }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) {
                    self.poll()
                }
            }
            workspaceObservers.append(observer)
        }

        if let running = MusicSource.allCases.first(where: { $0.isRunning }) {
            activeSource = running
        }
        state.musicRunning = isRunning
        state.activeMusicSource = activeSource
        if isRunning { poll() }
        startPolling()
    }

    func stop() {
        let center = DistributedNotificationCenter.default()
        distributedObservers.forEach { center.removeObserver($0) }
        let workspace = NSWorkspace.shared.notificationCenter
        workspaceObservers.forEach { workspace.removeObserver($0) }
        pollTimer?.invalidate()
        pollTimer = nil
    }

    private func startPolling() {
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in
            self?.poll()
        }
        RunLoop.main.add(timer, forMode: .common)
        pollTimer = timer
    }

    // MARK: - 分布式通知
    private func handlePlaybackNotification(source: MusicSource, userInfo raw: [AnyHashable: Any]?) {
        guard source == .spotify, let info = raw as? [String: Any] else {
            // Apple Music 通知字段不固定，只当作「有变化」信号，交给 AppleScript 拉准确状态
            DispatchQueue.main.async { [weak self] in
                self?.activeSource = source
                self?.refreshSoon()
            }
            return
        }

        let name = info["Name"] as? String ?? ""
        let artist = info["Artist"] as? String ?? ""
        let album = info["Album"] as? String ?? ""
        let stateText = (info["Player State"] as? String)?.lowercased() ?? "stopped"
        let id = (info["Track ID"] as? String)
            ?? (info["URI"] as? String)
            ?? (name + "|" + artist)

        var duration = number(info["Duration"])
        if duration > 10_000 { duration /= 1000 }   // Spotify 通知里是毫秒
        var position = number(info["Playback Position"])
        if duration > 0 && position > duration * 1.5 { position /= 1000 }

        var track = Track()
        track.id = id
        track.name = name
        track.artist = artist
        track.album = album
        track.artworkURL = (info["Artwork URL"] as? String).flatMap { URL(string: $0) }
        track.duration = duration
        track.position = position
        track.isPlaying = stateText.contains("play")
        track.volume = 50
        track.updatedAt = Date()

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            let previous = self.state.track
            let trackChanged = previous.map {
                $0.name != name || $0.artist != artist
            } ?? true

            self.activeSource = .spotify
            self.state.activeMusicSource = .spotify
            self.state.musicRunning = true
            track.volume = previous?.volume ?? 50
            self.state.apply(track)

            // 通知里没有封面 URL，换歌时立刻补一次 AppleScript 查询
            if trackChanged, track.artworkURL == nil {
                self.refreshSoon()
            }
        }
    }

    private func number(_ value: Any?) -> Double {
        if let n = value as? NSNumber { return n.doubleValue }
        if let s = value as? String {
            return Double(s.replacingOccurrences(of: ",", with: ".")
                .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        }
        return 0
    }

    // MARK: - AppleScript 轮询
    func poll() {
        let running = MusicSource.allCases.filter { $0.isRunning }
        guard !running.isEmpty else {
            DispatchQueue.main.async { [weak self] in self?.state.clear() }
            return
        }
        let group = DispatchGroup()
        let lock = NSLock()
        var results: [MusicSource: Result<Track, Error>] = [:]
        for source in running {
            guard let bridge = bridges[source], !bridge.isDenied else { continue }
            group.enter()
            bridge.fetchNowPlaying { result in
                lock.lock()
                results[source] = result
                lock.unlock()
                group.leave()
            }
        }
        group.notify(queue: .main) { [weak self] in
            self?.apply(results: results, running: running)
        }
    }

    private func apply(results: [MusicSource: Result<Track, Error>], running: [MusicSource]) {
        if !running.contains(activeSource) { activeSource = running[0] }
        state.activeMusicSource = activeSource
        state.musicRunning = true

        var tracks: [MusicSource: Track] = [:]
        for (source, result) in results {
            if case .success(let track) = result { tracks[source] = track }
        }
        if tracks.isEmpty {
            if let denied = running.first(where: { bridges[$0]?.isDenied == true }) {
                state.statusMessage = L(
                    "自动化权限未开启：系统设置 → 隐私与安全性 → 自动化 → 勾选 SuperNotch 控制 \(denied.displayName)",
                    "Automation permission is off: System Settings → Privacy & Security → Automation → enable SuperNotch controlling \(denied.displayName)")
            }
            return
        }

        let chosen: MusicSource
        if let current = tracks[activeSource], current.isPlaying {
            chosen = activeSource
        } else if let playing = MusicSource.allCases.first(where: { tracks[$0]?.isPlaying == true }) {
            chosen = playing
        } else if tracks[activeSource] != nil {
            chosen = activeSource
        } else {
            chosen = MusicSource.allCases.first { tracks[$0] != nil } ?? activeSource
        }
        activeSource = chosen
        state.activeMusicSource = chosen
        state.musicRunning = true
        state.statusMessage = nil
        if let track = tracks[chosen] { state.apply(track) }
    }

    private func refreshSoon() {
        pendingRefresh?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.poll() }
        pendingRefresh = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7, execute: item)
    }

    // MARK: - 播放控制
    private func run(_ call: @escaping (AppleScriptBridge, @escaping (Result<Void, Error>) -> Void) -> Void) {
        let source = activeSource
        guard let bridge = bridges[source] else { return }
        call(bridge) { [weak self] result in self?.finish(result, source: source) }
    }

    func togglePlayPause() {
        guard isRunning else { openApp(activeSource); return }
        optimistic { $0.isPlaying.toggle() }
        run { $0.togglePlayPause(completion: $1) }
    }

    func nextTrack() {
        guard isRunning else { return }
        run { $0.nextTrack(completion: $1) }
    }

    func previousTrack() {
        guard isRunning else { return }
        // 播放超过 3 秒时，「上一首」通常意味着从头开始
        if let t = state.track, t.currentPosition() > 3 {
            seek(to: 0)
        } else {
            run { $0.previousTrack(completion: $1) }
        }
    }

    func seek(to seconds: TimeInterval) {
        guard isRunning else { return }
        optimistic { t in
            t.position = seconds
            t.updatedAt = Date()
        }
        run { $0.seek(to: seconds, completion: $1) }
    }

    func setVolume(_ value: Int) {
        guard isRunning else { return }
        optimistic { $0.volume = value }
        // Slider 拖动期间会连续触发，做防抖避免向音乐应用刷 Apple Event
        volumeWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            self?.run { $0.setVolume(value, completion: $1) }
        }
        volumeWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.18, execute: work)
    }

    func toggleShuffle() {
        guard isRunning else { return }
        optimistic { $0.shuffle.toggle() }
        run { $0.toggleShuffle(completion: $1) }
    }

    func toggleRepeat() {
        guard isRunning else { return }
        optimistic { $0.repeating.toggle() }
        run { $0.toggleRepeat(completion: $1) }
    }

    /// 在音乐应用中打开当前曲目：Spotify 优先 spotify: URI，再回退 web URL；
    /// Apple Music 直接激活应用（曲目已在其中）。
    func openInMusicApp() {
        if activeSource == .spotify {
            let id = state.track?.id ?? ""
            var target: URL?
            if id.hasPrefix("spotify:") {
                target = URL(string: id)
            } else if id.count >= 8 {
                target = URL(string: "spotify:track:\(id)")
            }
            if target == nil, let web = state.track?.trackURL {
                target = web
            }
            if let target {
                NSWorkspace.shared.open(target)
                return
            }
        }
        openApp(activeSource)
    }

    private func optimistic(_ mutate: @escaping (inout Track) -> Void) {
        DispatchQueue.main.async { [weak self] in
            guard let self, var track = self.state.track else { return }
            mutate(&track)
            self.state.apply(track)
        }
    }

    private func finish(_ result: Result<Void, Error>, source: MusicSource) {
        if case .failure = result, bridges[source]?.isDenied == true {
            DispatchQueue.main.async { [weak self] in
                self?.state.statusMessage = L(
                    "无法控制 \(source.displayName)：请在 系统设置 → 隐私与安全性 → 自动化 中允许 SuperNotch",
                    "Can't control \(source.displayName): allow SuperNotch in System Settings → Privacy & Security → Automation")
            }
        }
        refreshSoon()
    }

    func openSpotify() { openApp(.spotify) }
    func openAppleMusic() { openApp(.appleMusic) }

    private func openApp(_ source: MusicSource) {
        guard let url = NSWorkspace.shared.urlForApplication(
            withBundleIdentifier: source.bundleIdentifier
        ) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: url, configuration: config, completionHandler: nil)
    }

    func retryAutomation() {
        bridges.values.forEach { $0.resetDenied() }
        state.statusMessage = nil
        poll()
    }

    func openAutomationSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation") {
            NSWorkspace.shared.open(url)
        }
    }

    func makeActions() -> PlayerActions {
        PlayerActions(
            togglePlayPause: { [weak self] in self?.togglePlayPause() },
            previous: { [weak self] in self?.previousTrack() },
            next: { [weak self] in self?.nextTrack() },
            seek: { [weak self] in self?.seek(to: $0) },
            setVolume: { [weak self] in self?.setVolume($0) },
            toggleShuffle: { [weak self] in self?.toggleShuffle() },
            toggleRepeat: { [weak self] in self?.toggleRepeat() },
            openInMusicApp: { [weak self] in self?.openInMusicApp() },
            openSpotify: { [weak self] in self?.openSpotify() },
            openAppleMusic: { [weak self] in self?.openAppleMusic() },
            retryAutomation: { [weak self] in self?.retryAutomation() },
            openAutomationSettings: { [weak self] in self?.openAutomationSettings() }
        )
    }
}
