import Foundation
import Combine
import SwiftUI

/// Central app state coordinator uniting:
/// - Standalone iPhone playback (`AudioPlayerEngine` + `YouTubeMusicService` + `DownloadManager`)
/// - Bidirectional PC Spotify Connect (`AeriLinkClient`)
/// - Live Synced Karaoke Lyrics (`LyricsService`)
/// - In-App Auto-Updater (`UpdateManager`)
@MainActor
final class AppCoordinator: ObservableObject {
    let audio = AudioPlayerEngine()
    let link = AeriLinkClient()
    let downloads = DownloadManager.shared
    let updater = UpdateManager.shared
    let themeManager = ThemeManager.shared
    let palette = CoverColorExtractor.shared

    @Published var deviceMode: DeviceMode = .phone
    @Published var isSignedIn: Bool = false
    @Published var accountName: String?
    @Published var accountAvatarURL: URL?
    @Published var homeQuickPicks: [Track] = []
    @Published var homePlaylists: [PlaylistSummary] = []
    @Published var libraryPlaylists: [PlaylistSummary] = []
    @Published var isLoadingHome: Bool = false
    @Published var homeError: String?

    // Modals & notifications
    @Published var showNowPlaying: Bool = false
    @Published var showDeviceSwitcher: Bool = false
    @Published var showGoogleSignIn: Bool = false
    @Published var toastMessage: String?

    // Live lyrics & smooth PC progress ticker
    @Published private(set) var currentLyrics: LyricsPayload?
    @Published private(set) var isLoadingLyrics: Bool = false
    @Published private(set) var pcDisplayPosMs: Int64 = 0
    @Published var lyricsOffsetMs: Int = 0

    private var lyricsTrackId: String?
    private var lyricsKnownDurationSec: Int = 0
    private var manualModeChosen = false
    private var cancellables = Set<AnyCancellable>()
    private var tickerTask: Task<Void, Never>?
    private var toastTask: Task<Void, Never>?
    private var lastPhoneTickSent = Date.distantPast

    init() {
        wireChildChanges()
        wireAeriLinkCallbacks()
        startSmoothTicker()
    }

    func onAppLaunch() {
        LocalHLSServer.shared.warmUp()
        link.start()
        updater.checkOnLaunchIfEnabled()
        Task {
            isSignedIn = await YouTubeMusicService.shared.isSignedIn()
            if isSignedIn {
                if let hydrated = await YouTubeMusicService.shared.hydrateSessionIfNeeded() {
                    accountName = hydrated.accountName
                    accountAvatarURL = hydrated.avatarURL.flatMap(URL.init(string:))
                }
            }
            await loadHomeAndLibrary()
        }
    }

    // MARK: - Child Publishers Wiring

    private func wireChildChanges() {
        audio.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        link.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        downloads.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        updater.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        themeManager.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)
        palette.objectWillChange
            .sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &cancellables)

        link.$isConnected
            .sink { [weak self] connected in
                guard let self else { return }
                if !connected && self.deviceMode == .pc {
                    self.deviceMode = .phone
                }
            }
            .store(in: &cancellables)

        link.$desktopState
            .sink { [weak self] state in
                guard let self, let state else { return }
                self.pcDisplayPosMs = state.estimatedPositionMs()
                if !self.manualModeChosen && state.track != nil && (state.playing || self.audio.currentTrack == nil) {
                    self.deviceMode = .pc
                }
                self.palette.update(for: self.activeTrack)
                self.ensureLyricsLoaded()
            }
            .store(in: &cancellables)

        audio.onStateChanged = { [weak self] in
            guard let self else { return }
            self.palette.update(for: self.activeTrack)
            self.ensureLyricsLoaded()
            self.reportPhoneStateToDesktop()
        }
        audio.onDurationResolved = { [weak self] track, durMs in
            guard let self, self.activeTrack?.id == track.id else { return }
            let sec = Int(durMs / 1000)
            if sec > 0 && self.lyricsTrackId == track.id && self.lyricsKnownDurationSec == 0 {
                self.ensureLyricsLoaded(forceReloadWithDurationSec: sec)
            }
        }
        audio.onQueueChanged = { [weak self] in
            guard let self else { return }
            if self.deviceMode == .phone && self.link.isConnected {
                self.link.sendPhoneQueue(version: self.audio.queueVersion, tracks: self.audio.queue)
            }
        }

        audio.$errorMessage
            .compactMap { $0 }
            .sink { [weak self] msg in
                self?.showToast(msg)
            }
            .store(in: &cancellables)
    }

    private func wireAeriLinkCallbacks() {
        link.onDesktopCome = { [weak self] in
            Task { @MainActor [weak self] in
                await self?.switchToPhone()
            }
        }
        link.onDesktopGiveToPhone = { [weak self] _, transfer in
            guard let self else { return }
            self.deviceMode = .phone
            self.manualModeChosen = true
            self.audio.loadQueue(
                transfer.items,
                startIndex: transfer.index,
                startPosMs: transfer.posMs,
                autoplay: transfer.playing,
                repeatMode: transfer.repeatMode,
                title: transfer.title
            )
            self.reportPhoneStateToDesktop()
            self.showToast("Đã nhận phát nhạc từ máy tính")
        }
        link.onDesktopTakeFromPhone = { [weak self] re in
            guard let self else { return }
            guard !self.audio.queue.isEmpty else {
                self.link.sendNo(re, code: "empty")
                return
            }
            let transfer = LinkQueueTransfer(
                items: self.audio.queue,
                index: max(0, self.audio.index),
                posMs: self.audio.positionMs,
                playing: self.audio.isPlaying,
                repeatMode: self.audio.repeatMode,
                order: self.audio.unshuffledOrder,
                title: self.audio.queueTitle
            )
            self.link.answerDesktopTake(re: re, transfer: transfer)
            self.audio.pause()
            self.deviceMode = .pc
            self.showToast("Nhạc đã chuyển về loa máy tính")
        }
        link.onAskPhoneQueue = { [weak self] in
            guard let self else { return }
            self.link.sendPhoneQueue(version: self.audio.queueVersion, tracks: self.audio.queue)
        }
        link.onDesktopCommandToPhone = { [weak self] cmd in
            guard let self, let k = cmd["k"] as? String else { return }
            switch k {
            case "play": self.audio.play()
            case "pause": self.audio.pause()
            case "next": self.audio.next()
            case "prev": self.audio.previous()
            case "shuffle": self.audio.toggleShuffle()
            case "seek":
                if let pos = (cmd["pos"] as? NSNumber)?.int64Value {
                    self.audio.seek(toMs: pos)
                }
            case "volume":
                if let v = (cmd["value"] as? NSNumber)?.doubleValue {
                    self.audio.setVolume(v)
                }
            case "repeat":
                if let r = cmd["value"] as? String, let mode = RepeatMode(rawValue: r) {
                    self.audio.setRepeat(mode)
                }
            case "like":
                if let on = cmd["value"] as? Bool, let track = self.audio.currentTrack {
                    self.downloads.setLiked(track, liked: on)
                }
            case "dislike":
                if let on = cmd["value"] as? Bool, let track = self.audio.currentTrack {
                    self.downloads.setDisliked(track, disliked: on)
                }
            case "jump":
                if let idx = (cmd["index"] as? NSNumber)?.intValue {
                    self.audio.jump(to: idx)
                }
            case "remove":
                if let idx = (cmd["index"] as? NSNumber)?.intValue {
                    self.audio.remove(at: idx)
                }
            case "move":
                if let from = (cmd["from"] as? NSNumber)?.intValue,
                   let to = (cmd["to"] as? NSNumber)?.intValue {
                    self.audio.move(from: from, to: to)
                }
            case "add":
                if let track = AeriLinkWire.decodeTrack(cmd["track"]) {
                    self.audio.addTrack(track, playNext: (cmd["next"] as? Bool) ?? false)
                }
            default:
                break
            }
            self.reportPhoneStateToDesktop()
        }
    }

    private func startSmoothTicker() {
        tickerTask?.cancel()
        tickerTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self else { return }
                if self.deviceMode == .pc, let s = self.link.desktopState {
                    self.pcDisplayPosMs = s.estimatedPositionMs()
                }
                if self.deviceMode == .phone && self.audio.isPlaying && self.link.isConnected && self.link.desktopWatching {
                    if Date().timeIntervalSince(self.lastPhoneTickSent) >= 4.0 {
                        self.link.sendPhoneTick(self.audio.positionMs)
                        self.lastPhoneTickSent = Date()
                    }
                }
            }
        }
    }

    private func reportPhoneStateToDesktop() {
        guard link.isConnected && deviceMode == .phone else { return }
        let track = audio.currentTrack
        link.sendPhoneState(
            track: track,
            index: max(0, audio.index),
            count: audio.queue.count,
            playing: audio.isPlaying,
            loading: audio.isLoading,
            posMs: audio.positionMs,
            durMs: audio.durationMs,
            liked: track.map { downloads.isLiked($0.id) } ?? false,
            disliked: track.map { downloads.isDisliked($0.id) } ?? false,
            repeatMode: audio.repeatMode,
            shuffle: audio.isShuffle,
            volume: audio.volume,
            speed: audio.speed,
            queueVersion: audio.queueVersion
        )
    }

    // MARK: - Unified Active Playback Getters

    var isControllingPC: Bool {
        deviceMode == .pc && link.isConnected
    }

    var activeDeviceDisplayName: String {
        isControllingPC ? (link.pairedDesktop?.desktopName ?? "PC (Aeri)") : "iPhone"
    }

    var activeTrack: Track? {
        isControllingPC ? link.desktopState?.track : audio.currentTrack
    }

    var activeIsPlaying: Bool {
        isControllingPC ? (link.desktopState?.playing ?? false) : audio.isPlaying
    }

    var activeIsLoading: Bool {
        isControllingPC ? (link.desktopState?.loading ?? false) : audio.isLoading
    }

    var activePositionMs: Int64 {
        isControllingPC ? pcDisplayPosMs : audio.positionMs
    }

    /// 60fps/120fps interpolated live playback position for silky Aeri karaoke lyrics & seek bar.
    func livePositionMs(at now: Date = Date()) -> Int64 {
        if isControllingPC {
            return link.desktopState?.estimatedPositionMs(at: now) ?? pcDisplayPosMs
        }
        return audio.interpolatedPositionMs(at: now)
    }

    var activeDurationMs: Int64 {
        if isControllingPC {
            let d = link.desktopState?.durMs ?? 0
            return d > 0 ? d : (link.desktopState?.track?.durationMs ?? 0)
        }
        return audio.durationMs
    }

    var activeLiked: Bool {
        if isControllingPC { return link.desktopState?.liked ?? false }
        guard let id = audio.currentTrack?.id else { return false }
        return downloads.isLiked(id)
    }

    var activeDisliked: Bool {
        if isControllingPC { return link.desktopState?.disliked ?? false }
        guard let id = audio.currentTrack?.id else { return false }
        return downloads.isDisliked(id)
    }

    var activeShuffle: Bool {
        isControllingPC ? (link.desktopState?.shuffle ?? false) : audio.isShuffle
    }

    var activeRepeat: RepeatMode {
        isControllingPC ? (link.desktopState?.repeatMode ?? .off) : audio.repeatMode
    }

    var activeVolume: Double {
        isControllingPC ? (link.desktopState?.volume ?? 1.0) : audio.volume
    }

    var activeQueueEntries: [QueueEntry] {
        if isControllingPC { return link.desktopQueue }
        return audio.queue.enumerated().map { QueueEntry(index: $0.offset, track: $0.element) }
    }

    var activeQueueIndex: Int {
        isControllingPC ? (link.desktopState?.index ?? -1) : audio.index
    }

    // MARK: - Unified Playback Actions

    func playTracks(_ tracks: [Track], startIndex: Int = 0, title: String? = nil, fetchRadioIfSingle: Bool = false) {
        guard !tracks.isEmpty, startIndex >= 0, startIndex < tracks.count else { return }
        let selected = tracks[startIndex]

        if isControllingPC {
            if selected.isSoundCloud {
                showToast("Nhạc SoundCloud hiện phát trực tiếp trên iPhone")
                deviceMode = .phone
                manualModeChosen = true
                audio.loadQueue(tracks, startIndex: startIndex, startPosMs: 0, autoplay: true, title: title)
                ensureLyricsLoaded()
                return
            }
            Task {
                var resolvedList = tracks
                if selected.isCatalogExternal {
                    if let matched = try? await ExternalCatalogService.shared.resolvePlayableMatch(for: selected),
                       Track.isValidVideoId(matched.id) {
                        resolvedList[startIndex] = matched
                    } else {
                        showToast("Không chuyển được bài này sang máy tính")
                        return
                    }
                }
                var fullList = resolvedList
                let activeId = resolvedList[startIndex].id
                if fetchRadioIfSingle && tracks.count == 1, Track.isValidVideoId(activeId),
                   let radio = try? await YouTubeMusicService.shared.fetchRadio(videoId: activeId),
                   radio.count > 1 {
                    fullList = [resolvedList[startIndex]] + radio.filter { $0.id != activeId }
                }
                let transfer = LinkQueueTransfer(
                    items: fullList,
                    index: fetchRadioIfSingle ? 0 : startIndex,
                    posMs: 0,
                    playing: true,
                    repeatMode: link.desktopState?.repeatMode ?? .off,
                    order: nil,
                    title: title
                )
                do {
                    try await link.giveToDesktop(transfer)
                    showToast("Đang phát \"\(selected.title)\" trên \(activeDeviceDisplayName)")
                } catch {
                    showToast(error.localizedDescription)
                }
            }
            return
        }

        deviceMode = .phone
        manualModeChosen = true
        audio.loadQueue(tracks, startIndex: startIndex, startPosMs: 0, autoplay: true, title: title)
        ensureLyricsLoaded()

        if fetchRadioIfSingle && tracks.count == 1 {
            Task {
                let currentId = selected.id
                if selected.isSoundCloud {
                    let related = await SoundCloudService.shared.fetchRelated(trackId: currentId)
                    if audio.currentTrack?.id == currentId && !related.isEmpty {
                        audio.appendTracks(related.filter { $0.id != currentId })
                    }
                } else if selected.isCatalogExternal {
                    if let matched = try? await ExternalCatalogService.shared.resolvePlayableMatch(for: selected),
                       Track.isValidVideoId(matched.id),
                       let radio = try? await YouTubeMusicService.shared.fetchRadio(videoId: matched.id),
                       audio.currentTrack?.id == currentId {
                        audio.appendTracks(radio.filter { $0.id != matched.id && $0.id != currentId })
                    }
                } else if let radio = try? await YouTubeMusicService.shared.fetchRadio(videoId: currentId),
                          audio.currentTrack?.id == currentId {
                    let extras = radio.filter { $0.id != currentId }
                    audio.appendTracks(extras)
                }
            }
        }
    }

    func togglePlayPause() {
        if isControllingPC {
            let cmd = activeIsPlaying ? "pause" : "play"
            Task { try? await link.sendCommand(cmd) }
        } else {
            audio.togglePlayPause()
        }
    }

    func nextTrack() {
        if isControllingPC {
            Task { try? await link.sendCommand("next") }
        } else {
            audio.next()
        }
    }

    func previousTrack() {
        if isControllingPC {
            Task { try? await link.sendCommand("prev") }
        } else {
            audio.previous()
        }
    }

    func seek(toMs ms: Int64) {
        if isControllingPC {
            pcDisplayPosMs = ms
            Task { try? await link.sendCommand("seek", params: ["pos": max(0, ms)]) }
        } else {
            audio.seek(toMs: ms)
        }
    }

    func setVolume(_ value: Double) {
        let clamped = min(1.0, max(0.0, value))
        if isControllingPC {
            Task { try? await link.sendCommand("volume", params: ["value": (clamped * 100).rounded() / 100.0]) }
        } else {
            audio.setVolume(clamped)
        }
    }

    func toggleLike() {
        guard let track = activeTrack else { return }
        let nextVal = !activeLiked
        if isControllingPC {
            Task { try? await link.sendCommand("like", params: ["value": nextVal]) }
        } else {
            downloads.setLiked(track, liked: nextVal)
            if Track.isValidVideoId(track.id) {
                Task { await YouTubeMusicService.shared.rateSong(videoId: track.id, liked: nextVal) }
            }
            reportPhoneStateToDesktop()
        }
    }

    func toggleDislike() {
        guard let track = activeTrack else { return }
        let nextVal = !activeDisliked
        if isControllingPC {
            Task { try? await link.sendCommand("dislike", params: ["value": nextVal]) }
        } else {
            downloads.setDisliked(track, disliked: nextVal)
            if Track.isValidVideoId(track.id) {
                Task { await YouTubeMusicService.shared.dislikeSong(videoId: track.id, disliked: nextVal) }
            }
            reportPhoneStateToDesktop()
        }
    }

    func toggleShuffle() {
        if isControllingPC {
            Task { try? await link.sendCommand("shuffle") }
        } else {
            audio.toggleShuffle()
        }
    }

    func cycleRepeat() {
        let nextMode = activeRepeat.next
        if isControllingPC {
            Task { try? await link.sendCommand("repeat", params: ["value": nextMode.rawValue]) }
        } else {
            audio.setRepeat(nextMode)
        }
    }

    func addTrack(_ track: Track, playNext: Bool, forcePC: Bool = false) {
        if (forcePC || isControllingPC) && link.isConnected {
            Task {
                do {
                    try await link.sendAddTrack(track, playNext: playNext)
                    showToast(playNext ? "Đã thêm phát tiếp trên PC" : "Đã thêm vào hàng đợi PC")
                } catch {
                    showToast(error.localizedDescription)
                }
            }
        } else {
            audio.addTrack(track, playNext: playNext)
            showToast(playNext ? "Đã thêm phát tiếp trên iPhone" : "Đã thêm vào hàng đợi iPhone")
        }
    }

    func jumpQueue(entry: QueueEntry) {
        if isControllingPC {
            Task { try? await link.sendCommand("jump", params: ["index": entry.index, "id": entry.track.id]) }
        } else {
            audio.jump(to: entry.index)
        }
    }

    func removeQueue(entry: QueueEntry) {
        if isControllingPC {
            Task { try? await link.sendCommand("remove", params: ["index": entry.index, "id": entry.track.id]) }
        } else {
            audio.remove(at: entry.index)
        }
    }

    // MARK: - Spotify Connect Handoff (PC <-> iPhone)

    func switchToPhone() async {
        manualModeChosen = true
        if isControllingPC, link.desktopState?.track != nil {
            do {
                let transfer = try await link.takeFromDesktop()
                deviceMode = .phone
                audio.loadQueue(
                    transfer.items,
                    startIndex: transfer.index,
                    startPosMs: transfer.posMs,
                    autoplay: transfer.playing,
                    repeatMode: transfer.repeatMode,
                    title: transfer.title
                )
                link.notifyMovedToPhone()
                reportPhoneStateToDesktop()
                showDeviceSwitcher = false
                showToast("Đã chuyển nhạc sang loa iPhone")
            } catch {
                showToast(error.localizedDescription)
            }
            return
        }
        deviceMode = .phone
        showDeviceSwitcher = false
        showToast("Đang phát trên iPhone")
    }

    func switchToPC(controlOnly: Bool = false) async {
        guard link.isConnected else {
            showToast("Chưa kết nối với Aeri trên máy tính")
            return
        }
        manualModeChosen = true
        if !controlOnly && deviceMode == .phone,
           let cur = audio.currentTrack,
           (cur.isSoundCloud || cur.isCatalogExternal) {
            showToast("Nhạc SoundCloud/Spotify hiện phát trực tiếp trên iPhone (Aeri PC chỉ nhận bài YouTube Music)")
            return
        }
        if !controlOnly && deviceMode == .phone && !audio.queue.isEmpty && audio.currentTrack != nil {
            let transfer = LinkQueueTransfer(
                items: audio.queue,
                index: max(0, audio.index),
                posMs: audio.positionMs,
                playing: true,
                repeatMode: audio.repeatMode,
                order: audio.unshuffledOrder,
                title: audio.queueTitle
            )
            do {
                try await link.giveToDesktop(transfer)
                audio.pause()
                deviceMode = .pc
                showDeviceSwitcher = false
                showToast("Đã chuyển nhạc sang loa \(link.pairedDesktop?.desktopName ?? "PC")")
            } catch {
                showToast(error.localizedDescription)
            }
            return
        }
        audio.pause()
        deviceMode = .pc
        showDeviceSwitcher = false
        showToast("Đang điều khiển \(link.pairedDesktop?.desktopName ?? "PC")")
    }

    // MARK: - Home, Library, Account, Lyrics

    func loadHomeAndLibrary() async {
        isLoadingHome = true
        homeError = nil
        defer { isLoadingHome = false }

        do {
            async let homeReq = YouTubeMusicService.shared.fetchHome()
            async let libReq = YouTubeMusicService.shared.fetchLibraryPlaylists()
            let (home, lib) = try await (homeReq, libReq)
            self.homeQuickPicks = home.quickPicks
            self.homePlaylists = home.playlists
            self.libraryPlaylists = lib
        } catch {
            self.homeError = error.localizedDescription
        }
    }

    func handleGoogleSignedIn(_ session: YouTubeAuthSession) {
        Task {
            await YouTubeMusicService.shared.saveSession(session)
            isSignedIn = true
            showToast("Đang đồng bộ tài khoản & Playlist...")
            if let hydrated = await YouTubeMusicService.shared.hydrateSessionIfNeeded() {
                accountName = hydrated.accountName
                accountAvatarURL = hydrated.avatarURL.flatMap(URL.init(string:))
            }
            await loadHomeAndLibrary()
            if !libraryPlaylists.isEmpty {
                showToast("Đã đồng bộ \(libraryPlaylists.count) playlist từ Google")
            }
        }
    }

    func signOutGoogle() {
        Task {
            await YouTubeMusicService.shared.signOut()
            isSignedIn = false
            accountName = nil
            accountAvatarURL = nil
            libraryPlaylists = []
            showToast("Đã đăng xuất tài khoản Google")
            await loadHomeAndLibrary()
        }
    }

    func ensureLyricsLoaded(forceReloadWithDurationSec: Int? = nil) {
        guard let track = activeTrack else {
            lyricsTrackId = nil
            lyricsKnownDurationSec = 0
            currentLyrics = nil
            return
        }
        let knownSec = forceReloadWithDurationSec
            ?? (activeDurationMs > 0 ? Int(activeDurationMs / 1000) : (track.duration ?? 0))

        if forceReloadWithDurationSec == nil && track.id == lyricsTrackId {
            return
        }
        if track.id != lyricsTrackId {
            lyricsOffsetMs = 0
            currentLyrics = nil
        }
        lyricsTrackId = track.id
        lyricsKnownDurationSec = knownSec

        if let offlineLyrics = downloads.localLyrics(for: track.id) {
            currentLyrics = offlineLyrics
            if !offlineLyrics.synced.isEmpty {
                return
            }
        }

        isLoadingLyrics = (currentLyrics == nil)
        Task { [weak self] in
            let payload = await LyricsService.shared.fetchLyrics(
                for: track,
                knownDurationSec: knownSec > 0 ? knownSec : nil
            )
            guard let self, self.lyricsTrackId == track.id else { return }
            if let payload, (!payload.synced.isEmpty || self.currentLyrics == nil) {
                self.currentLyrics = payload
            }
            self.isLoadingLyrics = false
        }
    }

    func showToast(_ message: String) {
        toastMessage = message
        toastTask?.cancel()
        toastTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            self?.toastMessage = nil
        }
    }
}
