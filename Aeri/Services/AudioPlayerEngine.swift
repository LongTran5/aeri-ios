import Foundation
import AVFoundation
import MediaPlayer
import UIKit

/// Native iOS audio playback engine (`AVPlayer` + `AVAudioSession` background audio +
/// Lock Screen / Dynamic Island / AirPods `MPNowPlayingInfoCenter` & `MPRemoteCommandCenter`).
/// Automatically plays local `.m4a` Offline files first, falling back to direct YouTube Music M4A stream.
@MainActor
final class AudioPlayerEngine: ObservableObject {
    @Published private(set) var queue: [Track] = []
    @Published private(set) var index: Int = -1
    @Published private(set) var isPlaying: Bool = false
    @Published private(set) var isLoading: Bool = false
    @Published private(set) var positionMs: Int64 = 0
    @Published private(set) var durationMs: Int64 = 0
    @Published private(set) var repeatMode: RepeatMode = .off
    @Published private(set) var isShuffle: Bool = false
    @Published private(set) var speed: Double = 1.0
    @Published private(set) var volume: Double = 1.0
    @Published private(set) var queueVersion: Int64 = 1
    @Published private(set) var sleepTimerEnd: Date?
    @Published var errorMessage: String?

    var queueTitle: String?
    private(set) var unshuffledOrder: [String]?

    /// Invoked whenever local playback state changes so `AppCoordinator` can relay to Aeri Desktop over Aeri Link.
    var onStateChanged: (() -> Void)?
    var onQueueChanged: (() -> Void)?

    private let player = AVPlayer()
    private let observers = PlayerObserverBag()
    private var statusObserver: NSKeyValueObservation?
    private var timeControlObserver: NSKeyValueObservation?
    private var sleepTimerTask: Task<Void, Never>?
    private var loadGeneration = 0
    private var pendingStartPosMs: Int64 = 0
    private var pendingAutoplay: Bool = false
    private var didApplyInitialSeek: Bool = false
    private var anchorPositionMs: Int64 = 0
    private var anchorDate: Date = Date()
    private var cachedArtworkImage: UIImage?
    private var cachedArtworkTrackId: String?

    var currentTrack: Track? {
        guard index >= 0, index < queue.count else { return nil }
        return queue[index]
    }

    /// Smooth 60fps/120fps interpolated playback clock for fluid Aeri karaoke lyrics & seek bar.
    func interpolatedPositionMs(at now: Date = Date()) -> Int64 {
        var pos = anchorPositionMs
        if isPlaying && !isLoading {
            let dt = now.timeIntervalSince(anchorDate)
            if dt > 0 && dt < 2.0 {
                pos += Int64(dt * 1000.0 * max(0.1, speed))
            }
        }
        if durationMs > 0 {
            pos = min(pos, durationMs)
        }
        return max(0, pos)
    }

    private func setAnchor(_ ms: Int64) {
        let clamped = max(0, ms)
        anchorPositionMs = clamped
        anchorDate = Date()
        positionMs = clamped
    }

    init() {
        observers.player = player
        player.automaticallyWaitsToMinimizeStalling = true
        configureAudioSession()
        configureRemoteCommands()
        observePlayer()
    }

    // MARK: - Audio Session & Lock Screen

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)

        observers.interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            guard let info = note.userInfo,
                  let typeVal = info[AVAudioSessionInterruptionTypeKey] as? UInt,
                  let type = AVAudioSession.InterruptionType(rawValue: typeVal) else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if type == .began {
                    self.pause()
                } else if type == .ended,
                          let optVal = info[AVAudioSessionInterruptionOptionKey] as? UInt,
                          AVAudioSession.InterruptionOptions(rawValue: optVal).contains(.shouldResume) {
                    self.play()
                }
            }
        }

        observers.routeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: session,
            queue: .main
        ) { [weak self] note in
            guard let reasonVal = note.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt,
                  reasonVal == AVAudioSession.RouteChangeReason.oldDeviceUnavailable.rawValue else { return }
            Task { @MainActor [weak self] in
                self?.pause()
            }
        }

        observers.foregroundObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { _ in
            LocalHLSServer.shared.warmUp()
        }
    }

    private func configureRemoteCommands() {
        let cc = MPRemoteCommandCenter.shared()
        cc.playCommand.isEnabled = true
        cc.playCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.play() }
            return .success
        }
        cc.pauseCommand.isEnabled = true
        cc.pauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.pause() }
            return .success
        }
        cc.togglePlayPauseCommand.isEnabled = true
        cc.togglePlayPauseCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.togglePlayPause() }
            return .success
        }
        cc.nextTrackCommand.isEnabled = true
        cc.nextTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.next() }
            return .success
        }
        cc.previousTrackCommand.isEnabled = true
        cc.previousTrackCommand.addTarget { [weak self] _ in
            Task { @MainActor in self?.previous() }
            return .success
        }
        cc.changePlaybackPositionCommand.isEnabled = true
        cc.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let e = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            Task { @MainActor in self?.seek(toMs: Int64(e.positionTime * 1000)) }
            return .success
        }
    }

    private func observePlayer() {
        let interval = CMTime(seconds: 0.25, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        observers.timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                let sec = CMTimeGetSeconds(time)
                if sec.isFinite && sec >= 0 {
                    self.setAnchor(Int64(sec * 1000))
                }
                if let itemDur = self.player.currentItem?.duration {
                    let d = CMTimeGetSeconds(itemDur)
                    if d.isFinite && d > 0 {
                        self.durationMs = Int64(d * 1000)
                    }
                }
            }
        }

        observers.endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self, note.object as? AVPlayerItem === self.player.currentItem else { return }
                self.handleTrackEnded()
            }
        }

        timeControlObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem != nil else { return }
                switch p.timeControlStatus {
                case .playing:
                    self.isPlaying = true
                    self.isLoading = false
                    self.updateNowPlayingInfo()
                case .waitingToPlayAtSpecifiedRate:
                    self.isLoading = true
                case .paused:
                    if self.didApplyInitialSeek {
                        self.isPlaying = false
                        self.updateNowPlayingInfo()
                    }
                @unknown default:
                    break
                }
            }
        }
    }

    private func updateNowPlayingInfo() {
        guard let track = currentTrack else {
            MPNowPlayingInfoCenter.default().nowPlayingInfo = nil
            return
        }
        var info: [String: Any] = [
            MPMediaItemPropertyTitle: track.title,
            MPMediaItemPropertyArtist: track.artistLine,
            MPMediaItemPropertyAlbumTitle: track.album?.name ?? "Aeri",
            MPNowPlayingInfoPropertyElapsedPlaybackTime: Double(positionMs) / 1000.0,
            MPNowPlayingInfoPropertyPlaybackRate: isPlaying ? speed : 0.0,
        ]
        if durationMs > 0 {
            info[MPMediaItemPropertyPlaybackDuration] = Double(durationMs) / 1000.0
        }
        if let img = cachedArtworkImage, cachedArtworkTrackId == track.id {
            info[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
    }

    private func loadNowPlayingArtwork(for track: Track) {
        if cachedArtworkTrackId == track.id, cachedArtworkImage != nil { return }
        cachedArtworkTrackId = track.id
        cachedArtworkImage = nil

        if let localArt = DownloadManager.shared.localArtworkURL(for: track.id),
           let data = try? Data(contentsOf: localArt),
           let img = UIImage(data: data) {
            cachedArtworkImage = img
            updateNowPlayingInfo()
            return
        }
        guard let url = track.bestArtworkURL else { return }
        Task { [weak self] in
            guard let (data, _) = try? await URLSession.shared.data(from: url),
                  let img = UIImage(data: data) else { return }
            guard let self, self.currentTrack?.id == track.id else { return }
            self.cachedArtworkImage = img
            self.updateNowPlayingInfo()
        }
    }

    // MARK: - Queue & Loading

    func loadQueue(
        _ tracks: [Track],
        startIndex: Int = 0,
        startPosMs: Int64 = 0,
        autoplay: Bool = true,
        repeatMode: RepeatMode? = nil,
        title: String? = nil
    ) {
        guard !tracks.isEmpty else { return }
        queue = tracks
        unshuffledOrder = nil
        isShuffle = false
        index = max(0, min(tracks.count - 1, startIndex))
        queueVersion += 1
        if let repeatMode { self.repeatMode = repeatMode }
        queueTitle = title
        onQueueChanged?()
        loadCurrentTrack(startPosMs: startPosMs, autoplay: autoplay)
    }

    func appendTracks(_ tracks: [Track]) {
        guard !tracks.isEmpty else { return }
        queue.append(contentsOf: tracks)
        queueVersion += 1
        onQueueChanged?()
        onStateChanged?()
    }

    func addTrack(_ track: Track, playNext: Bool) {
        if queue.isEmpty {
            loadQueue([track], startIndex: 0, autoplay: true)
            return
        }
        if playNext {
            queue.insert(track, at: min(queue.count, index + 1))
        } else {
            queue.append(track)
        }
        queueVersion += 1
        onQueueChanged?()
        onStateChanged?()
    }

    func jump(to targetIndex: Int) {
        guard targetIndex >= 0, targetIndex < queue.count else { return }
        index = targetIndex
        loadCurrentTrack(startPosMs: 0, autoplay: true)
    }

    func remove(at targetIndex: Int) {
        guard targetIndex >= 0, targetIndex < queue.count, targetIndex != index else { return }
        queue.remove(at: targetIndex)
        if targetIndex < index { index -= 1 }
        queueVersion += 1
        onQueueChanged?()
        onStateChanged?()
    }

    func move(from: Int, to: Int) {
        guard from >= 0, from < queue.count, to >= 0, to < queue.count, from != to else { return }
        let moved = queue.remove(at: from)
        queue.insert(moved, at: to)
        if index == from {
            index = to
        } else if from < index && to >= index {
            index -= 1
        } else if from > index && to <= index {
            index += 1
        }
        queueVersion += 1
        onQueueChanged?()
        onStateChanged?()
    }

    private func loadCurrentTrack(startPosMs: Int64, autoplay: Bool, isRetry: Bool = false) {
        loadGeneration += 1
        let gen = loadGeneration
        guard let track = currentTrack else { return }

        statusObserver = nil
        errorMessage = nil
        isLoading = true
        setAnchor(max(0, startPosMs))
        durationMs = track.durationMs
        pendingStartPosMs = max(0, startPosMs)
        pendingAutoplay = autoplay
        didApplyInitialSeek = false
        player.pause()
        isPlaying = false
        if !isRetry {
            DownloadManager.shared.recordHistory(track)
        }
        loadNowPlayingArtwork(for: track)
        updateNowPlayingInfo()
        onStateChanged?()

        Task { [weak self] in
            guard let self else { return }
            let playableURL: URL
            var isOfflineTrack = false

            if let localURL = DownloadManager.shared.localAudioURL(for: track.id) {
                isOfflineTrack = true
                // Offline YouTube `itag 140` `.m4a` files are `ftypdash` fragmented MP4:
                // wrap them in a local HLS v7 VOD manifest served over 127.0.0.1 byte-ranges
                // so iOS 17/18/26 AVPlayer decodes them natively even in Airplane Mode.
                if let layout = DashSidxParser.parseLocalFile(at: localURL) {
                    do {
                        playableURL = try await LocalHLSServer.shared.registerLocalDashFile(fileURL: localURL, layout: layout)
                    } catch {
                        playableURL = localURL
                    }
                } else {
                    playableURL = localURL
                }
            } else {
                do {
                    let resolved = try await YouTubeMusicService.shared.resolveAudioStream(
                        videoId: track.id,
                        forceRefresh: isRetry
                    )
                    guard gen == self.loadGeneration else { return }
                    if self.durationMs == 0, let dur = resolved.durationMs, dur > 0 {
                        self.durationMs = dur
                    }

                    if resolved.isNativeHLS {
                        playableURL = resolved.url
                    } else if let initRange = resolved.initRange,
                              let indexRange = resolved.indexRange,
                              let sidxData = try? await YouTubeMusicService.shared.fetchSidxData(for: resolved) {
                        let segments = DashSidxParser.parseSidx(data: sidxData, sidxEndOffset: indexRange.end)
                        if !segments.isEmpty {
                            let trackId = track.id
                            playableURL = try await LocalHLSServer.shared.registerOnlineDashStream(
                                mediaURL: resolved.url,
                                userAgent: resolved.userAgent,
                                initOffset: initRange.start,
                                initLength: initRange.length,
                                segments: segments,
                                urlRefresher: {
                                    let refreshed = try await YouTubeMusicService.shared.resolveAudioStream(
                                        videoId: trackId,
                                        forceRefresh: true
                                    )
                                    return (refreshed.url, refreshed.userAgent)
                                }
                            )
                        } else {
                            playableURL = resolved.url
                        }
                    } else {
                        playableURL = resolved.url
                    }
                } catch {
                    guard gen == self.loadGeneration else { return }
                    self.isLoading = false
                    self.errorMessage = error.localizedDescription
                    self.onStateChanged?()
                    return
                }
            }

            guard gen == self.loadGeneration else { return }
            let asset = AVURLAsset(url: playableURL)
            let item = AVPlayerItem(asset: asset)

            self.statusObserver = item.observe(\.status, options: [.new]) { [weak self] playerItem, _ in
                Task { @MainActor [weak self] in
                    guard let self, gen == self.loadGeneration else { return }
                    switch playerItem.status {
                    case .readyToPlay:
                        let durSec = CMTimeGetSeconds(playerItem.duration)
                        if durSec.isFinite && durSec > 0 {
                            self.durationMs = Int64(durSec * 1000)
                        }

                        if !self.didApplyInitialSeek && self.pendingStartPosMs > 500 {
                            self.didApplyInitialSeek = true
                            let target = CMTime(seconds: Double(self.pendingStartPosMs) / 1000.0, preferredTimescale: 600)
                            self.player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                                Task { @MainActor [weak self] in
                                    self?.finishReadyToPlay(gen: gen)
                                }
                            }
                        } else {
                            self.finishReadyToPlay(gen: gen)
                        }
                    case .failed:
                        if !isOfflineTrack && !isRetry {
                            // Stream URL may have expired — silently refresh once before failing
                            self.loadCurrentTrack(startPosMs: self.pendingStartPosMs, autoplay: self.pendingAutoplay, isRetry: true)
                            return
                        }
                        self.isLoading = false
                        self.isPlaying = false
                        self.errorMessage = "Không phát được âm thanh: \(playerItem.error?.localizedDescription ?? "Lỗi không xác định")"
                        self.onStateChanged?()
                    default:
                        break
                    }
                }
            }

            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .default)
            try? session.setActive(true)
            self.player.isMuted = false
            self.player.volume = Float(self.volume)
            self.player.replaceCurrentItem(with: item)
        }
    }

    private func finishReadyToPlay(gen: Int) {
        guard gen == loadGeneration else { return }
        didApplyInitialSeek = true
        isLoading = false
        if pendingAutoplay {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .default)
            try? session.setActive(true)
            player.isMuted = false
            player.volume = Float(volume)
            player.playImmediately(atRate: Float(speed))
            isPlaying = true
        }
        updateNowPlayingInfo()
        onStateChanged?()
    }

    // MARK: - Transport Controls

    func play() {
        guard currentTrack != nil else { return }
        if player.currentItem == nil {
            loadCurrentTrack(startPosMs: positionMs, autoplay: true)
            return
        }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
        player.isMuted = false
        player.volume = Float(volume)
        player.playImmediately(atRate: Float(speed))
        isPlaying = true
        updateNowPlayingInfo()
        onStateChanged?()
    }

    func pause() {
        setAnchor(interpolatedPositionMs())
        player.pause()
        isPlaying = false
        updateNowPlayingInfo()
        onStateChanged?()
    }

    func togglePlayPause() {
        if isPlaying { pause() } else { play() }
    }

    func seek(toMs ms: Int64) {
        let clamped = max(0, durationMs > 0 ? min(durationMs, ms) : ms)
        setAnchor(clamped)
        let target = CMTime(seconds: Double(clamped) / 1000.0, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.setAnchor(clamped)
                self?.updateNowPlayingInfo()
                self?.onStateChanged?()
            }
        }
    }

    func next() {
        guard !queue.isEmpty else { return }
        if index + 1 < queue.count {
            index += 1
            loadCurrentTrack(startPosMs: 0, autoplay: true)
        } else if repeatMode == .all {
            index = 0
            loadCurrentTrack(startPosMs: 0, autoplay: true)
        } else {
            pause()
        }
    }

    func previous() {
        guard !queue.isEmpty else { return }
        if positionMs > 3500 {
            seek(toMs: 0)
            return
        }
        if index > 0 {
            index -= 1
            loadCurrentTrack(startPosMs: 0, autoplay: true)
        } else if repeatMode == .all {
            index = queue.count - 1
            loadCurrentTrack(startPosMs: 0, autoplay: true)
        } else {
            seek(toMs: 0)
        }
    }

    private func handleTrackEnded() {
        if repeatMode == .one {
            seek(toMs: 0)
            play()
        } else {
            next()
        }
    }

    func setVolume(_ v: Double) {
        volume = min(1.0, max(0.0, v))
        player.volume = Float(volume)
        onStateChanged?()
    }

    func setSpeed(_ s: Double) {
        speed = min(2.0, max(0.5, s))
        if isPlaying {
            player.rate = Float(speed)
        }
        updateNowPlayingInfo()
        onStateChanged?()
    }

    func setRepeat(_ mode: RepeatMode) {
        repeatMode = mode
        onStateChanged?()
    }

    func toggleShuffle() {
        guard queue.count > 1 else {
            isShuffle.toggle()
            onStateChanged?()
            return
        }
        let current = currentTrack
        if !isShuffle {
            unshuffledOrder = queue.map(\.id)
            var rest = queue
            if index >= 0 && index < rest.count { rest.remove(at: index) }
            rest.shuffle()
            if let current {
                queue = [current] + rest
                index = 0
            } else {
                queue = rest
            }
            isShuffle = true
        } else {
            if let order = unshuffledOrder {
                var buckets: [String: [Track]] = [:]
                for t in queue { buckets[t.id, default: []].append(t) }
                var restored: [Track] = []
                for id in order {
                    if var arr = buckets[id], !arr.isEmpty {
                        restored.append(arr.removeFirst())
                        buckets[id] = arr
                    }
                }
                for (_, arr) in buckets { restored.append(contentsOf: arr) }
                queue = restored
                if let current, let found = queue.firstIndex(where: { $0.id == current.id }) {
                    index = found
                }
            }
            unshuffledOrder = nil
            isShuffle = false
        }
        queueVersion += 1
        onQueueChanged?()
        onStateChanged?()
    }

    // MARK: - Sleep Timer

    func setSleepTimer(minutes: Int?) {
        sleepTimerTask?.cancel()
        sleepTimerTask = nil
        guard let minutes, minutes > 0 else {
            sleepTimerEnd = nil
            return
        }
        let end = Date().addingTimeInterval(TimeInterval(minutes * 60))
        sleepTimerEnd = end
        sleepTimerTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(minutes) * 60 * 1_000_000_000)
            guard !Task.isCancelled else { return }
            self?.pause()
            self?.sleepTimerEnd = nil
        }
    }
}

/// Non-MainActor helper owning AVPlayer/NotificationCenter tokens so cleanup in `deinit` is Swift 6 concurrency-safe.
private final class PlayerObserverBag {
    weak var player: AVPlayer?
    var timeObserver: Any?
    var endObserver: NSObjectProtocol?
    var interruptionObserver: NSObjectProtocol?
    var routeObserver: NSObjectProtocol?
    var foregroundObserver: NSObjectProtocol?

    deinit {
        if let obs = timeObserver { player?.removeTimeObserver(obs) }
        if let obs = endObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = interruptionObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = routeObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = foregroundObserver { NotificationCenter.default.removeObserver(obs) }
    }
}
