import Foundation
import AVFoundation
import MediaPlayer
import UIKit

/// Native iOS Dual-Deck audio playback engine (`AVPlayer` primary + standby AutoMix deck):
/// - True Offline `.m4a` + Unthrottled Online HLS v7 fMP4 via `LocalHLSServer`
/// - Spotify-style Smart AutoMix equal-power DJ crossfade (`cos`/`sin` curve)
/// - ITU-R BS.1770 / `-14 LUFS` Loudness Normalization using YouTube `loudnessDb`
/// - 60fps interpolated playback clock for silky Aeri karaoke lyrics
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
    @Published private(set) var isMixingTransition: Bool = false
    @Published var errorMessage: String?

    var queueTitle: String?
    private(set) var unshuffledOrder: [String]?

    var onStateChanged: (() -> Void)?
    var onQueueChanged: (() -> Void)?
    var onDurationResolved: ((Track, Int64) -> Void)?

    private var player = AVPlayer()
    private var mixPlayer = AVPlayer()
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

    // Dual-deck AutoMix & loudness leveling state
    private var activeLoudnessGain: Float = 1.0
    private var preloadedNextIndex: Int?
    private var preloadedNextTrackId: String?
    private var preloadedNextGain: Float = 1.0
    private var preloadedNextDurationMs: Int64 = 0
    private var isPreloadingNext: Bool = false
    private var isCrossfading: Bool = false
    private var crossfadeTask: Task<Void, Never>?
    private var preloadGeneration: Int = 0

    // Background socket recovery, stall watchdog & audio session continuity state
    private var wantsPlayback: Bool = false
    private var playRequestGeneration: Int = 0
    private var lastPausedAt: Date?
    private var activeItemServerEpoch: Int?
    private var activeItemIsOffline: Bool = false
    private var preloadedNextServerEpoch: Int?
    private var preloadedNextIsOffline: Bool = false
    private var stallWatchdogTask: Task<Void, Never>?
    private var lastRecoveryAt: Date = .distantPast
    private var lastForegroundCheckAt: Date = .distantPast
    private var backgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var backgroundTaskTimer: Task<Void, Never>?

    var currentTrack: Track? {
        guard index >= 0, index < queue.count else { return nil }
        return queue[index]
    }

    /// Smooth 60fps/120fps interpolated playback clock for fluid lyrics & seek bar.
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

    private func normalizationGain(for loudnessDb: Double?) -> Float {
        guard ThemeManager.shared.normalizeVolume, let db = loudnessDb else { return 1.0 }
        if db <= 0 { return 1.0 }
        let linear = pow(10.0, -db / 20.0)
        return Float(min(1.0, max(0.38, linear)))
    }

    private var effectivePrimaryVolume: Float {
        Float(volume) * activeLoudnessGain
    }

    init() {
        player.automaticallyWaitsToMinimizeStalling = true
        mixPlayer.automaticallyWaitsToMinimizeStalling = true
        configureAudioSession()
        configureRemoteCommands()
        bindPrimaryObservers()
    }

    // MARK: - Audio Session, Lock Screen & Background Recovery

    private func activateAudioSession() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .default)
        try? session.setActive(true)
    }

    private func holdBackgroundTime(seconds: Double = 25) {
        endBackgroundTaskIfNeeded()
        let taskId = UIApplication.shared.beginBackgroundTask(withName: "AeriAudioRecovery") { [weak self] in
            Task { @MainActor [weak self] in
                self?.endBackgroundTaskIfNeeded()
            }
        }
        backgroundTaskID = taskId
        guard taskId != .invalid else { return }
        backgroundTaskTimer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(max(1.0, seconds) * 1_000_000_000.0))
            guard !Task.isCancelled else { return }
            self?.endBackgroundTaskIfNeeded()
        }
    }

    private func endBackgroundTaskIfNeeded() {
        backgroundTaskTimer?.cancel()
        backgroundTaskTimer = nil
        if backgroundTaskID != .invalid {
            let id = backgroundTaskID
            backgroundTaskID = .invalid
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    private func cancelStallWatchdog() {
        stallWatchdogTask?.cancel()
        stallWatchdogTask = nil
    }

    private func armStallWatchdog() {
        cancelStallWatchdog()
        guard wantsPlayback, !isCrossfading, let trackId = currentTrack?.id else { return }
        let startRawSec = CMTimeGetSeconds(player.currentTime())
        let startSec = (startRawSec.isFinite && startRawSec >= 0) ? startRawSec : -1.0

        stallWatchdogTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            guard !Task.isCancelled, let self else { return }
            guard self.wantsPlayback, !self.isCrossfading, self.currentTrack?.id == trackId else { return }

            let item = self.player.currentItem
            let itemBroken = (item == nil || item?.status == .failed)
            let nowRawSec = CMTimeGetSeconds(self.player.currentTime())
            let nowSec = (nowRawSec.isFinite && nowRawSec >= 0) ? nowRawSec : -1.0
            let playheadFrozen = (startSec >= 0 && nowSec >= 0 && abs(nowSec - startSec) < 0.15)
            let notPlaying = (self.player.timeControlStatus != .playing)

            if itemBroken || notPlaying || playheadFrozen {
                self.recoverPlayback(force: false)
            }
        }
    }

    private func recoverPlayback(force: Bool = false) {
        guard currentTrack != nil, !isCrossfading else { return }
        let now = Date()
        if !force && now.timeIntervalSince(lastRecoveryAt) < 15.0 {
            return
        }
        lastRecoveryAt = now
        let resumeMs = interpolatedPositionMs()
        holdBackgroundTime(seconds: 25)
        loadCurrentTrack(startPosMs: resumeMs, autoplay: true, isRecovery: true)
    }

    private func resumeCurrentItem() {
        activateAudioSession()
        player.isMuted = false
        player.volume = effectivePrimaryVolume
        player.playImmediately(atRate: Float(speed))
        isPlaying = true
        lastPausedAt = nil
        updateNowPlayingInfo()
        onStateChanged?()
        armStallWatchdog()
    }

    private func handleAppReturnedToForeground() {
        let now = Date()
        if now.timeIntervalSince(lastForegroundCheckAt) < 0.8 { return }
        lastForegroundCheckAt = now

        Task { @MainActor [weak self] in
            let health = await LocalHLSServer.shared.ensureHealthy()
            guard let self else { return }
            guard self.wantsPlayback, !self.isCrossfading, !self.isLoading, self.currentTrack != nil else {
                return
            }
            let epochStale = self.activeItemServerEpoch.map { $0 != health.epoch } ?? false
            let itemBroken = (self.player.currentItem == nil || self.player.currentItem?.status == .failed)
            let notPlaying = (self.player.timeControlStatus != .playing)
            if epochStale || health.restarted || itemBroken || notPlaying {
                self.recoverPlayback(force: true)
            }
        }
    }

    private func handleMediaServicesReset() {
        let shouldResume = wantsPlayback || isPlaying
        let resumeMs = interpolatedPositionMs()
        cancelAutoMix()
        cancelStallWatchdog()
        statusObserver = nil
        timeControlObserver = nil
        if let oldObs = observers.timeObserver, let oldPlayer = observers.player {
            oldPlayer.removeTimeObserver(oldObs)
            observers.timeObserver = nil
        }
        player.pause()
        mixPlayer.pause()

        player = AVPlayer()
        mixPlayer = AVPlayer()
        player.automaticallyWaitsToMinimizeStalling = true
        mixPlayer.automaticallyWaitsToMinimizeStalling = true

        activateAudioSession()
        bindPrimaryObservers()

        if currentTrack != nil {
            loadCurrentTrack(startPosMs: resumeMs, autoplay: shouldResume, isRecovery: true)
        }
    }

    private func configureAudioSession() {
        let session = AVAudioSession.sharedInstance()
        activateAudioSession()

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
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppReturnedToForeground()
            }
        }

        observers.activeObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleAppReturnedToForeground()
            }
        }

        observers.endObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemDidPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isCrossfading { return }
                guard note.object as? AVPlayerItem === self.player.currentItem else { return }
                self.handleTrackEnded()
            }
        }

        observers.failedObserver = NotificationCenter.default.addObserver(
            forName: .AVPlayerItemFailedToPlayToEndTime,
            object: nil,
            queue: .main
        ) { [weak self] note in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isCrossfading { return }
                guard note.object as? AVPlayerItem === self.player.currentItem, self.wantsPlayback else { return }
                self.recoverPlayback(force: false)
            }
        }

        observers.mediaResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: session,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleMediaServicesReset()
            }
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

    private func bindPrimaryObservers() {
        if let oldObs = observers.timeObserver, let oldPlayer = observers.player {
            oldPlayer.removeTimeObserver(oldObs)
            observers.timeObserver = nil
        }
        observers.player = player

        let interval = CMTime(seconds: 0.25, preferredTimescale: CMTimeScale(NSEC_PER_SEC))
        observers.timeObserver = player.addPeriodicTimeObserver(forInterval: interval, queue: .main) { [weak self] time in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.isCrossfading { return }
                let sec = CMTimeGetSeconds(time)
                if sec.isFinite && sec >= 0 {
                    self.setAnchor(Int64(sec * 1000))
                }
                if let itemDur = self.player.currentItem?.duration {
                    let d = CMTimeGetSeconds(itemDur)
                    if d.isFinite && d > 0 {
                        let newDurMs = Int64(d * 1000)
                        if abs(newDurMs - self.durationMs) > 1500 {
                            self.durationMs = newDurMs
                            if let t = self.currentTrack {
                                self.onDurationResolved?(t, newDurMs)
                            }
                        } else {
                            self.durationMs = newDurMs
                        }
                    }
                }
                self.evaluateAutoMixTick()
            }
        }

        timeControlObserver = player.observe(\.timeControlStatus, options: [.new]) { [weak self] p, _ in
            Task { @MainActor [weak self] in
                guard let self, !self.isCrossfading, self.player.currentItem != nil else { return }
                switch p.timeControlStatus {
                case .playing:
                    self.isPlaying = true
                    self.isLoading = false
                    self.endBackgroundTaskIfNeeded()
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
        cancelAutoMix()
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
            invalidatePreloadedNext()
        } else {
            queue.append(track)
        }
        queueVersion += 1
        onQueueChanged?()
        onStateChanged?()
    }

    func jump(to targetIndex: Int) {
        guard targetIndex >= 0, targetIndex < queue.count else { return }
        cancelAutoMix()
        index = targetIndex
        loadCurrentTrack(startPosMs: 0, autoplay: true)
    }

    func remove(at targetIndex: Int) {
        guard targetIndex >= 0, targetIndex < queue.count, targetIndex != index else { return }
        queue.remove(at: targetIndex)
        if targetIndex < index { index -= 1 }
        invalidatePreloadedNext()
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
        invalidatePreloadedNext()
        queueVersion += 1
        onQueueChanged?()
        onStateChanged?()
    }

    // MARK: - Media Resolution (Shared by Primary & Standby AutoMix Deck)

    private struct PlayableMedia {
        let url: URL
        let loudnessDb: Double?
        let durationMs: Int64?
        let isOffline: Bool
    }

    private func resolvePlayableMedia(for track: Track, forceRefresh: Bool, isPreload: Bool = false) async throws -> PlayableMedia {
        if let localURL = DownloadManager.shared.localAudioURL(for: track.id) {
            if let layout = DashSidxParser.parseLocalFile(at: localURL) {
                let hlsURL = (try? await LocalHLSServer.shared.registerLocalDashFile(fileURL: localURL, layout: layout)) ?? localURL
                return PlayableMedia(url: hlsURL, loudnessDb: nil, durationMs: track.durationMs > 0 ? track.durationMs : nil, isOffline: true)
            }
            return PlayableMedia(url: localURL, loudnessDb: nil, durationMs: track.durationMs > 0 ? track.durationMs : nil, isOffline: true)
        }

        if track.isSoundCloud {
            let scStream = try await SoundCloudService.shared.resolveAudioStream(
                trackId: track.id,
                forceRefresh: forceRefresh
            )
            return PlayableMedia(
                url: scStream.url,
                loudnessDb: nil,
                durationMs: scStream.durationMs ?? (track.durationMs > 0 ? track.durationMs : nil),
                isOffline: false
            )
        }

        let targetVideoId: String
        let preferredDurationMs: Int64?
        if track.isCatalogExternal {
            let matched = try await ExternalCatalogService.shared.resolvePlayableMatch(for: track)
            if matched.isSoundCloud {
                let scStream = try await SoundCloudService.shared.resolveAudioStream(
                    trackId: matched.id,
                    forceRefresh: forceRefresh
                )
                return PlayableMedia(
                    url: scStream.url,
                    loudnessDb: nil,
                    durationMs: scStream.durationMs ?? (track.durationMs > 0 ? track.durationMs : nil),
                    isOffline: false
                )
            }
            targetVideoId = matched.id
            preferredDurationMs = track.durationMs > 0 ? track.durationMs : nil
        } else {
            targetVideoId = track.id
            preferredDurationMs = nil
        }

        let resolved = try await YouTubeMusicService.shared.resolveAudioStream(
            videoId: targetVideoId,
            forceRefresh: forceRefresh
        )
        let playableURL: URL
        if resolved.isNativeHLS {
            playableURL = resolved.url
        } else if let initRange = resolved.initRange,
                  let indexRange = resolved.indexRange,
                  let sidxData = try? await YouTubeMusicService.shared.fetchSidxData(for: resolved) {
            let segments = DashSidxParser.parseSidx(data: sidxData, sidxEndOffset: indexRange.end)
            if !segments.isEmpty {
                let activeTrackId = track.id
                let ytId = targetVideoId
                playableURL = try await LocalHLSServer.shared.registerOnlineDashStream(
                    mediaURL: resolved.url,
                    userAgent: resolved.userAgent,
                    initOffset: initRange.start,
                    initLength: initRange.length,
                    segments: segments,
                    urlRefresher: {
                        let refreshed = try await YouTubeMusicService.shared.resolveAudioStream(
                            videoId: ytId,
                            forceRefresh: true,
                            preferProgressive: true
                        )
                        return (refreshed.url, refreshed.userAgent)
                    },
                    onStreamRefused: { [weak self] in
                        Task { @MainActor [weak self] in
                            await YouTubeMusicService.shared.markProgressiveRefused()
                            guard let self, !isPreload, self.currentTrack?.id == activeTrackId else { return }
                            if self.wantsPlayback && !self.isCrossfading {
                                self.recoverPlayback(force: true)
                            }
                        }
                    }
                )
            } else {
                playableURL = resolved.url
            }
        } else {
            playableURL = resolved.url
        }
        return PlayableMedia(url: playableURL, loudnessDb: resolved.loudnessDb, durationMs: resolved.durationMs ?? preferredDurationMs, isOffline: false)
    }

    private func loadCurrentTrack(startPosMs: Int64, autoplay: Bool, isRetry: Bool = false, isRecovery: Bool = false) {
        cancelAutoMix()
        cancelStallWatchdog()
        loadGeneration += 1
        let gen = loadGeneration
        guard let track = currentTrack else { return }

        wantsPlayback = autoplay
        if autoplay {
            lastPausedAt = nil
            holdBackgroundTime(seconds: 25)
        }
        activeItemServerEpoch = nil
        activeItemIsOffline = false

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
        if !isRetry && !isRecovery {
            DownloadManager.shared.recordHistory(track)
        }
        loadNowPlayingArtwork(for: track)
        updateNowPlayingInfo()
        onStateChanged?()

        Task { [weak self] in
            guard let self else { return }
            let media: PlayableMedia
            do {
                media = try await self.resolvePlayableMedia(for: track, forceRefresh: isRetry || isRecovery)
            } catch {
                guard gen == self.loadGeneration else { return }
                self.isLoading = false
                self.endBackgroundTaskIfNeeded()
                self.errorMessage = error.localizedDescription
                self.onStateChanged?()
                return
            }

            guard gen == self.loadGeneration else { return }
            self.activeItemServerEpoch = (media.url.host == "127.0.0.1") ? LocalHLSServer.shared.currentEpoch() : nil
            self.activeItemIsOffline = media.isOffline
            self.activeLoudnessGain = self.normalizationGain(for: media.loudnessDb)
            if self.durationMs == 0, let dur = media.durationMs, dur > 0 {
                self.durationMs = dur
                self.onDurationResolved?(track, dur)
            }

            let asset = AVURLAsset(url: media.url)
            let item = AVPlayerItem(asset: asset)

            self.statusObserver = item.observe(\.status, options: [.new]) { [weak self] playerItem, _ in
                Task { @MainActor [weak self] in
                    guard let self, gen == self.loadGeneration else { return }
                    switch playerItem.status {
                    case .readyToPlay:
                        for t in playerItem.tracks where t.assetTrack?.mediaType == .video {
                            t.isEnabled = false
                        }
                        let durSec = CMTimeGetSeconds(playerItem.duration)
                        if durSec.isFinite && durSec > 0 {
                            let newDur = Int64(durSec * 1000)
                            self.durationMs = newDur
                            self.onDurationResolved?(track, newDur)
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
                        if !media.isOffline && !isRetry {
                            self.loadCurrentTrack(startPosMs: self.pendingStartPosMs, autoplay: self.pendingAutoplay, isRetry: true, isRecovery: isRecovery)
                            return
                        }
                        self.isLoading = false
                        self.isPlaying = false
                        self.endBackgroundTaskIfNeeded()
                        self.errorMessage = "Không phát được âm thanh: \(playerItem.error?.localizedDescription ?? "Lỗi không xác định")"
                        self.onStateChanged?()
                    default:
                        break
                    }
                }
            }

            self.activateAudioSession()
            self.player.isMuted = false
            self.player.volume = self.effectivePrimaryVolume
            self.player.replaceCurrentItem(with: item)
        }
    }

    private func finishReadyToPlay(gen: Int) {
        guard gen == loadGeneration else { return }
        didApplyInitialSeek = true
        isLoading = false
        if pendingAutoplay && wantsPlayback {
            activateAudioSession()
            player.isMuted = false
            player.volume = effectivePrimaryVolume
            player.playImmediately(atRate: Float(speed))
            isPlaying = true
            armStallWatchdog()
        } else {
            endBackgroundTaskIfNeeded()
        }
        updateNowPlayingInfo()
        onStateChanged?()
    }

    // MARK: - Spotify-Style Dual-Deck AutoMix Engine

    private func nextQueueIndex() -> Int? {
        guard !queue.isEmpty else { return nil }
        if index + 1 < queue.count { return index + 1 }
        if repeatMode == .all { return 0 }
        return nil
    }

    private func invalidatePreloadedNext() {
        preloadGeneration += 1
        preloadedNextIndex = nil
        preloadedNextTrackId = nil
        preloadedNextServerEpoch = nil
        preloadedNextIsOffline = false
        isPreloadingNext = false
        if !isCrossfading {
            mixPlayer.pause()
            mixPlayer.replaceCurrentItem(with: nil)
        }
    }

    private func cancelAutoMix() {
        crossfadeTask?.cancel()
        crossfadeTask = nil
        isCrossfading = false
        isMixingTransition = false
        invalidatePreloadedNext()
        mixPlayer.pause()
        mixPlayer.replaceCurrentItem(with: nil)
        player.volume = effectivePrimaryVolume
    }

    private func evaluateAutoMixTick() {
        let tm = ThemeManager.shared
        guard tm.autoMixEnabled, tm.crossfadeSeconds >= 2.0,
              isPlaying, !isLoading, !isCrossfading,
              repeatMode != .one,
              durationMs > 25_000,
              let nextIdx = nextQueueIndex() else {
            return
        }

        let remainingSec = Double(max(0, durationMs - positionMs)) / 1000.0
        let mixSec = min(tm.crossfadeSeconds, max(2.5, Double(durationMs) / 1000.0 * 0.12))

        // 1. Preload incoming track ~15s before song ends so transition is 100% instant & zero-buffer!
        if remainingSec <= max(15.0, mixSec + 8.0),
           preloadedNextIndex != nextIdx,
           !isPreloadingNext {
            preloadNextForAutoMix(nextIndex: nextIdx)
        }

        // 2. Start equal-power DJ crossfade right on cue
        if remainingSec <= mixSec && remainingSec > 0.3,
           preloadedNextIndex == nextIdx,
           preloadedNextTrackId == queue[nextIdx].id,
           mixPlayer.currentItem?.status == .readyToPlay {
            beginAutoMixCrossfade(targetIndex: nextIdx, durationSec: min(mixSec, remainingSec))
        }
    }

    private func preloadNextForAutoMix(nextIndex: Int) {
        guard nextIndex >= 0, nextIndex < queue.count else { return }
        let track = queue[nextIndex]
        preloadGeneration += 1
        let gen = preloadGeneration
        isPreloadingNext = true

        Task { [weak self] in
            guard let self else { return }
            defer {
                if gen == self.preloadGeneration {
                    self.isPreloadingNext = false
                }
            }
            guard let media = try? await self.resolvePlayableMedia(for: track, forceRefresh: false, isPreload: true) else { return }
            guard gen == self.preloadGeneration, !self.isCrossfading else { return }
            let mediaEpoch = (media.url.host == "127.0.0.1") ? LocalHLSServer.shared.currentEpoch() : nil

            let asset = AVURLAsset(url: media.url)
            let item = AVPlayerItem(asset: asset)
            self.mixPlayer.pause()
            self.mixPlayer.volume = 0.0
            self.mixPlayer.isMuted = false
            self.mixPlayer.replaceCurrentItem(with: item)

            // Wait up to 8s for incoming deck to buffer to .readyToPlay
            for _ in 0..<80 {
                guard gen == self.preloadGeneration, !self.isCrossfading else { return }
                if item.status == .readyToPlay {
                    for t in item.tracks where t.assetTrack?.mediaType == .video {
                        t.isEnabled = false
                    }
                    let itemDur = CMTimeGetSeconds(item.duration)
                    self.preloadedNextIndex = nextIndex
                    self.preloadedNextTrackId = track.id
                    self.preloadedNextServerEpoch = mediaEpoch
                    self.preloadedNextIsOffline = media.isOffline
                    self.preloadedNextGain = self.normalizationGain(for: media.loudnessDb)
                    self.preloadedNextDurationMs = (itemDur.isFinite && itemDur > 0)
                        ? Int64(itemDur * 1000)
                        : (media.durationMs ?? track.durationMs)
                    return
                }
                if item.status == .failed { return }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
    }

    private func beginAutoMixCrossfade(targetIndex: Int, durationSec: Double) {
        guard targetIndex >= 0, targetIndex < queue.count else { return }
        let incomingTrack = queue[targetIndex]
        let outBaseGain = activeLoudnessGain
        let inBaseGain = preloadedNextGain
        let incomingDurationMs = preloadedNextDurationMs
        let incomingEpoch = preloadedNextServerEpoch
        let incomingIsOffline = preloadedNextIsOffline
        let totalSteps = max(12, Int(durationSec * 30.0))
        let stepNs = UInt64((durationSec / Double(totalSteps)) * 1_000_000_000.0)

        isCrossfading = true
        isMixingTransition = true

        mixPlayer.isMuted = false
        mixPlayer.volume = 0.0
        mixPlayer.playImmediately(atRate: Float(speed))

        crossfadeTask = Task { [weak self] in
            var uiSwapped = false

            for step in 1...totalSteps {
                try? await Task.sleep(nanoseconds: stepNs)
                guard !Task.isCancelled, let self, self.isCrossfading else { return }

                let t = Double(step) / Double(totalSteps)
                let userVol = Float(self.volume)
                // Equal-power DJ crossfade (cos^2 + sin^2 = 1 -> constant perceived acoustic energy!)
                let outVol = Float(cos(t * Double.pi * 0.5)) * outBaseGain * userVol
                let inVol = Float(sin(t * Double.pi * 0.5)) * inBaseGain * userVol

                self.player.volume = outVol
                self.mixPlayer.volume = inVol

                // Halfway through the blend, smoothly crossfade cover art, Kawarp colors & cue lyrics
                if !uiSwapped && t >= 0.45 {
                    uiSwapped = true
                    self.index = targetIndex
                    self.durationMs = incomingDurationMs
                    let inSec = CMTimeGetSeconds(self.mixPlayer.currentTime())
                    self.setAnchor(inSec.isFinite && inSec >= 0 ? Int64(inSec * 1000) : 0)
                    DownloadManager.shared.recordHistory(incomingTrack)
                    self.loadNowPlayingArtwork(for: incomingTrack)
                    self.updateNowPlayingInfo()
                    self.onStateChanged?()
                }
            }

            guard !Task.isCancelled, let self, self.isCrossfading else { return }

            // Promote incoming deck cleanly to primary with zero audio gap!
            self.player.pause()
            self.player.replaceCurrentItem(with: nil)
            swap(&self.player, &self.mixPlayer)

            self.activeLoudnessGain = inBaseGain
            self.activeItemServerEpoch = incomingEpoch
            self.activeItemIsOffline = incomingIsOffline
            self.wantsPlayback = true
            self.player.volume = self.effectivePrimaryVolume
            self.isCrossfading = false
            self.isMixingTransition = false
            self.didApplyInitialSeek = true
            self.isLoading = false
            self.isPlaying = true
            self.preloadedNextIndex = nil
            self.preloadedNextTrackId = nil
            self.preloadedNextServerEpoch = nil
            self.preloadedNextIsOffline = false
            self.crossfadeTask = nil

            if !uiSwapped {
                self.index = targetIndex
                self.durationMs = incomingDurationMs
                DownloadManager.shared.recordHistory(incomingTrack)
                self.loadNowPlayingArtwork(for: incomingTrack)
            }
            let curSec = CMTimeGetSeconds(self.player.currentTime())
            if curSec.isFinite && curSec >= 0 {
                self.setAnchor(Int64(curSec * 1000))
            }
            self.bindPrimaryObservers()
            self.updateNowPlayingInfo()
            self.onStateChanged?()
        }
    }

    // MARK: - Transport Controls

    func play() {
        guard currentTrack != nil else { return }
        wantsPlayback = true
        playRequestGeneration += 1
        let myGen = playRequestGeneration
        holdBackgroundTime(seconds: 25)

        if player.currentItem == nil || player.currentItem?.status == .failed {
            lastPausedAt = nil
            lastRecoveryAt = Date()
            loadCurrentTrack(startPosMs: interpolatedPositionMs(), autoplay: true, isRecovery: true)
            return
        }

        let pausedDuration = lastPausedAt.map { Date().timeIntervalSince($0) } ?? 0
        if !activeItemIsOffline && pausedDuration > 15 * 60 {
            lastPausedAt = nil
            recoverPlayback(force: true)
            return
        }

        if let itemEpoch = activeItemServerEpoch {
            let resumeMs = interpolatedPositionMs()
            let currentTrackId = currentTrack?.id
            Task { [weak self] in
                let health = await LocalHLSServer.shared.ensureHealthy()
                guard let self else { return }
                guard myGen == self.playRequestGeneration,
                      self.wantsPlayback,
                      self.currentTrack?.id == currentTrackId else {
                    return
                }
                if health.restarted || health.epoch != itemEpoch || self.player.currentItem == nil || self.player.currentItem?.status == .failed {
                    self.lastPausedAt = nil
                    self.lastRecoveryAt = Date()
                    self.loadCurrentTrack(startPosMs: resumeMs, autoplay: true, isRecovery: true)
                } else {
                    self.resumeCurrentItem()
                }
            }
            return
        }

        resumeCurrentItem()
    }

    func pause() {
        wantsPlayback = false
        playRequestGeneration += 1
        lastPausedAt = Date()
        cancelStallWatchdog()
        endBackgroundTaskIfNeeded()
        cancelAutoMix()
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
        cancelAutoMix()
        let clamped = max(0, durationMs > 0 ? min(durationMs, ms) : ms)
        setAnchor(clamped)
        if player.currentItem == nil || player.currentItem?.status == .failed {
            if currentTrack != nil {
                loadCurrentTrack(startPosMs: clamped, autoplay: wantsPlayback, isRecovery: true)
            }
            return
        }
        let target = CMTime(seconds: Double(clamped) / 1000.0, preferredTimescale: 600)
        player.seek(to: target, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.setAnchor(clamped)
                self.updateNowPlayingInfo()
                self.onStateChanged?()
                if self.wantsPlayback {
                    self.armStallWatchdog()
                }
            }
        }
    }

    func next() {
        guard !queue.isEmpty else { return }
        cancelAutoMix()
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
        cancelAutoMix()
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
        if !isCrossfading {
            player.volume = effectivePrimaryVolume
        }
        onStateChanged?()
    }

    func refreshLoudnessGain() {
        if !ThemeManager.shared.normalizeVolume {
            activeLoudnessGain = 1.0
        }
        if !isCrossfading {
            player.volume = effectivePrimaryVolume
        }
    }

    func setSpeed(_ s: Double) {
        speed = min(2.0, max(0.5, s))
        if isPlaying {
            player.rate = Float(speed)
            if isCrossfading { mixPlayer.rate = Float(speed) }
        }
        updateNowPlayingInfo()
        onStateChanged?()
    }

    func setRepeat(_ mode: RepeatMode) {
        repeatMode = mode
        invalidatePreloadedNext()
        onStateChanged?()
    }

    func toggleShuffle() {
        guard queue.count > 1 else {
            isShuffle.toggle()
            onStateChanged?()
            return
        }
        invalidatePreloadedNext()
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

private final class PlayerObserverBag {
    weak var player: AVPlayer?
    var timeObserver: Any?
    var endObserver: NSObjectProtocol?
    var interruptionObserver: NSObjectProtocol?
    var routeObserver: NSObjectProtocol?
    var foregroundObserver: NSObjectProtocol?
    var activeObserver: NSObjectProtocol?
    var failedObserver: NSObjectProtocol?
    var mediaResetObserver: NSObjectProtocol?

    deinit {
        if let obs = timeObserver { player?.removeTimeObserver(obs) }
        if let obs = endObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = interruptionObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = routeObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = foregroundObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = activeObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = failedObserver { NotificationCenter.default.removeObserver(obs) }
        if let obs = mediaResetObserver { NotificationCenter.default.removeObserver(obs) }
    }
}
