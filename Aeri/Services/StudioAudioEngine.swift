import Foundation
import AVFoundation

enum StudioAudioError: LocalizedError {
    case unreadableFile
    case engineStartFailed

    var errorDescription: String? {
        switch self {
        case .unreadableFile: return "Không thể giải mã tập tin âm thanh."
        case .engineStartFailed: return "Không thể khởi chạy bộ xử lý âm thanh Hi-Fi."
        }
    }
}

/// Dual-Deck Mastering Audio Engine (`AVAudioEngine`):
/// Deck A / Deck B -> `AVAudioUnitTimePitch` (Speed & ±6% BPM sync) -> 3-Band DJ Mix EQ (Bass Swap & High-Pass Sweep)
/// -> MainMixer -> 10-Band Master EQ (`SoundProfile`) -> Apple DynamicsProcessor Soft-Limiter -> Output
@MainActor
final class StudioAudioEngine {
    private final class Deck {
        let player = AVAudioPlayerNode()
        let timePitch = AVAudioUnitTimePitch()
        let mixEQ = AVAudioUnitEQ(numberOfBands: 3)
        var file: AVAudioFile?
        var cue: TrackCueAnalysis?
        var scheduleStartFrame: AVAudioFramePosition = 0
        var scheduleGen: Int = 0
        var isScheduled: Bool = false

        func resetNeutral(speed: Double) {
            timePitch.rate = Float(speed)
            mixEQ.bands[0].frequency = 24
            mixEQ.bands[0].bypass = true
            mixEQ.bands[1].gain = 0
            mixEQ.bands[2].gain = 0
        }
    }

    private let engine = AVAudioEngine()
    private var primaryDeck = Deck()
    private var standbyDeck = Deck()
    private let masterEQ = AVAudioUnitEQ(numberOfBands: 10)
    private let masterLimiter = StudioMasteringBuilder.makeDynamicsProcessor()

    private var configObserver: NSObjectProtocol?
    private var lastKnownPositionMs: Int64 = 0
    private var desiredPlaying: Bool = false
    private var activeSpeed: Double = 1.0

    var onTrackEnded: (() -> Void)?

    var primaryCue: TrackCueAnalysis? { primaryDeck.cue }
    var standbyCue: TrackCueAnalysis? { standbyDeck.cue }
    var hasActiveFile: Bool { primaryDeck.file != nil }
    var isActuallyPlaying: Bool { primaryDeck.player.isPlaying }

    init() {
        setupAudioGraph()
        applySoundProfile(ThemeManager.shared.soundProfile)
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange,
            object: engine,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.handleEngineConfigChange()
            }
        }
    }

    deinit {
        if let obs = configObserver {
            NotificationCenter.default.removeObserver(obs)
        }
        engine.stop()
    }

    private func setupAudioGraph() {
        let decks = [primaryDeck, standbyDeck]
        for deck in decks {
            StudioMasteringBuilder.configureDeckFilterEQ(deck.mixEQ)
            engine.attach(deck.player)
            engine.attach(deck.timePitch)
            engine.attach(deck.mixEQ)
        }
        engine.attach(masterEQ)
        engine.attach(masterLimiter)

        for deck in decks {
            engine.connect(deck.player, to: deck.timePitch, format: nil)
            engine.connect(deck.timePitch, to: deck.mixEQ, format: nil)
            engine.connect(deck.mixEQ, to: engine.mainMixerNode, format: nil)
        }
        engine.connect(engine.mainMixerNode, to: masterEQ, format: nil)
        engine.connect(masterEQ, to: masterLimiter, format: nil)
        engine.connect(masterLimiter, to: engine.outputNode, format: nil)
        engine.prepare()
    }

    private func ensureEngineRunning() throws {
        if !engine.isRunning {
            engine.prepare()
            do {
                try engine.start()
            } catch {
                throw StudioAudioError.engineStartFailed
            }
        }
    }

    private func handleEngineConfigChange() {
        guard desiredPlaying, primaryDeck.file != nil else { return }
        let resumeMs = currentPositionMs()
        lastKnownPositionMs = resumeMs
        try? ensureEngineRunning()
        scheduleDeck(primaryDeck, fromMs: resumeMs, autoplay: true, speed: activeSpeed, notifyEnd: true)
    }

    // MARK: - Mastering Profile

    func applySoundProfile(_ profile: SoundProfile) {
        StudioMasteringBuilder.configureMasterEQ(
            masterEQ,
            gains: profile.bandGains,
            bypass: profile.isFlat
        )
        StudioMasteringBuilder.updateDynamicsProcessor(
            masterLimiter,
            thresholdDb: profile.limiterThresholdDb,
            overallGainDb: profile.makeupGainDb,
            bypass: profile.isFlat
        )
    }

    // MARK: - Primary & Standby Loading

    func loadPrimary(
        fileURL: URL,
        cue: TrackCueAnalysis?,
        startPosMs: Int64,
        volume: Float,
        speed: Double,
        autoplay: Bool
    ) throws {
        guard let af = try? AVAudioFile(forReading: fileURL), af.length > 0 else {
            throw StudioAudioError.unreadableFile
        }
        primaryDeck.scheduleGen += 1
        primaryDeck.player.stop()
        primaryDeck.isScheduled = false
        primaryDeck.file = af
        primaryDeck.cue = cue
        primaryDeck.resetNeutral(speed: speed)
        primaryDeck.player.volume = volume

        activeSpeed = speed
        desiredPlaying = autoplay
        lastKnownPositionMs = max(0, startPosMs)

        try ensureEngineRunning()
        scheduleDeck(primaryDeck, fromMs: startPosMs, autoplay: autoplay, speed: speed, notifyEnd: true)
    }

    func preloadStandby(fileURL: URL, cue: TrackCueAnalysis?) throws {
        guard let af = try? AVAudioFile(forReading: fileURL), af.length > 0 else {
            throw StudioAudioError.unreadableFile
        }
        standbyDeck.scheduleGen += 1
        standbyDeck.player.stop()
        standbyDeck.isScheduled = false
        standbyDeck.file = af
        standbyDeck.cue = cue
        standbyDeck.resetNeutral(speed: activeSpeed)
        standbyDeck.player.volume = 0
    }

    func clearStandby() {
        standbyDeck.scheduleGen += 1
        standbyDeck.player.stop()
        standbyDeck.isScheduled = false
        standbyDeck.file = nil
        standbyDeck.cue = nil
        standbyDeck.resetNeutral(speed: activeSpeed)
        standbyDeck.player.volume = 0
    }

    // MARK: - Transport Controls

    func play(volume: Float, speed: Double) throws {
        guard primaryDeck.file != nil else { return }
        activeSpeed = speed
        desiredPlaying = true
        primaryDeck.player.volume = volume
        primaryDeck.timePitch.rate = Float(speed)
        try ensureEngineRunning()
        if !primaryDeck.isScheduled {
            scheduleDeck(primaryDeck, fromMs: lastKnownPositionMs, autoplay: true, speed: speed, notifyEnd: true)
        } else if !primaryDeck.player.isPlaying {
            primaryDeck.player.play()
        }
    }

    func pause() {
        if primaryDeck.file != nil {
            lastKnownPositionMs = currentPositionMs()
        }
        desiredPlaying = false
        primaryDeck.player.pause()
        standbyDeck.player.pause()
    }

    func stopAll() {
        desiredPlaying = false
        lastKnownPositionMs = 0
        primaryDeck.scheduleGen += 1
        primaryDeck.player.stop()
        primaryDeck.isScheduled = false
        primaryDeck.file = nil
        primaryDeck.cue = nil
        primaryDeck.resetNeutral(speed: activeSpeed)

        clearStandby()
    }

    func seek(toMs ms: Int64, autoplay: Bool, speed: Double) {
        guard let af = primaryDeck.file else { return }
        let totalMs = Int64((Double(af.length) / af.processingFormat.sampleRate) * 1000.0)
        let clamped = max(0, min(max(0, totalMs - 100), ms))
        activeSpeed = speed
        desiredPlaying = autoplay
        lastKnownPositionMs = clamped
        if autoplay { try? ensureEngineRunning() }
        scheduleDeck(primaryDeck, fromMs: clamped, autoplay: autoplay, speed: speed, notifyEnd: true)
    }

    func setPrimaryVolume(_ v: Float) {
        primaryDeck.player.volume = v
    }

    func setSpeed(_ s: Double) {
        activeSpeed = s
        primaryDeck.timePitch.rate = Float(s)
    }

    func currentPositionMs() -> Int64 {
        guard let af = primaryDeck.file else { return 0 }
        let sr = af.processingFormat.sampleRate
        guard sr > 0 else { return 0 }
        if primaryDeck.player.isPlaying,
           primaryDeck.isScheduled,
           let nodeTime = primaryDeck.player.lastRenderTime,
           nodeTime.isSampleTimeValid,
           let playerTime = primaryDeck.player.playerTime(forNodeTime: nodeTime) {
            let cur = primaryDeck.scheduleStartFrame + playerTime.sampleTime
            let clamped = max(0, min(af.length, cur))
            let ms = Int64((Double(clamped) / sr) * 1000.0)
            lastKnownPositionMs = ms
            return ms
        }
        return lastKnownPositionMs
    }

    func durationMs() -> Int64 {
        guard let af = primaryDeck.file, af.processingFormat.sampleRate > 0 else { return 0 }
        return Int64((Double(af.length) / af.processingFormat.sampleRate) * 1000.0)
    }

    // MARK: - DJ Dual-Deck Mixing API

    func startStandbyForMix(startSec: Double, initialVolume: Float, initialRate: Float, cutBassDb: Float) {
        guard standbyDeck.file != nil else { return }
        try? ensureEngineRunning()
        standbyDeck.player.volume = initialVolume
        standbyDeck.timePitch.rate = initialRate
        standbyDeck.mixEQ.bands[0].bypass = true
        standbyDeck.mixEQ.bands[1].gain = cutBassDb
        standbyDeck.mixEQ.bands[2].gain = 0
        scheduleDeck(standbyDeck, fromMs: Int64(max(0, startSec) * 1000.0), autoplay: true, speed: Double(initialRate), notifyEnd: false)
    }

    func updateMixParameters(
        outVol: Float,
        inVol: Float,
        outLowShelfDb: Float,
        outHighPassHz: Float,
        inLowShelfDb: Float,
        inRate: Float
    ) {
        primaryDeck.player.volume = outVol
        primaryDeck.mixEQ.bands[1].gain = outLowShelfDb
        if outHighPassHz > 30 {
            primaryDeck.mixEQ.bands[0].bypass = false
            primaryDeck.mixEQ.bands[0].frequency = outHighPassHz
        } else {
            primaryDeck.mixEQ.bands[0].bypass = true
        }

        standbyDeck.player.volume = inVol
        standbyDeck.mixEQ.bands[1].gain = inLowShelfDb
        standbyDeck.timePitch.rate = inRate
    }

    func promoteStandbyToPrimary(finalVolume: Float, finalSpeed: Double) {
        primaryDeck.scheduleGen += 1
        primaryDeck.player.stop()
        primaryDeck.isScheduled = false
        primaryDeck.file = nil
        primaryDeck.cue = nil
        primaryDeck.resetNeutral(speed: finalSpeed)
        primaryDeck.player.volume = 0

        swap(&primaryDeck, &standbyDeck)
        activeSpeed = finalSpeed
        desiredPlaying = true
        primaryDeck.resetNeutral(speed: finalSpeed)
        primaryDeck.player.volume = finalVolume
        lastKnownPositionMs = currentPositionMs()

        // Re-arm end-of-track watcher accurately from remaining frames seamlessly OR monitor via remaining frames:
        // Wait: rather than interrupting live playback on the newly promoted deck, let its completion watcher trigger end!
        attachCompletionPollingForPromotedDeck()
    }

    // MARK: - Internal Scheduling

    private func scheduleDeck(
        _ deck: Deck,
        fromMs ms: Int64,
        autoplay: Bool,
        speed: Double,
        notifyEnd: Bool
    ) {
        guard let af = deck.file else { return }
        let sr = af.processingFormat.sampleRate
        guard sr > 0 else { return }

        let targetFrame = min(max(0, AVAudioFramePosition((Double(ms) / 1000.0) * sr)), max(0, af.length - 1))
        let remaining = AVAudioFrameCount(max(1, af.length - targetFrame))

        deck.scheduleGen += 1
        let gen = deck.scheduleGen
        deck.player.stop()
        deck.scheduleStartFrame = targetFrame
        deck.timePitch.rate = Float(speed)
        deck.isScheduled = true

        deck.player.scheduleSegment(
            af,
            startingFrame: targetFrame,
            frameCount: remaining,
            at: nil,
            completionCallbackType: .dataPlayedBack
        ) { [weak self, weak deck] _ in
            Task { @MainActor [weak self, weak deck] in
                guard let self, let deck,
                      self.primaryDeck === deck,
                      deck.scheduleGen == gen else { return }
                deck.isScheduled = false
                if notifyEnd && self.desiredPlaying {
                    self.desiredPlaying = false
                    self.onTrackEnded?()
                }
            }
        }

        if autoplay {
            deck.player.play()
        }
    }

    /// Because `standbyDeck` was scheduled with `notifyEnd: false` so mix cancellation couldn't spuriously skip,
    /// monitor when the newly promoted deck reaches within 250ms of EOF to fire `onTrackEnded`.
    private func attachCompletionPollingForPromotedDeck() {
        let gen = primaryDeck.scheduleGen
        let deck = primaryDeck
        Task { [weak self, weak deck] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard let self, let deck,
                      self.primaryDeck === deck,
                      deck.scheduleGen == gen else { return }
                guard let af = deck.file else { return }
                let durMs = Int64((Double(af.length) / max(1.0, af.processingFormat.sampleRate)) * 1000.0)
                if durMs > 0 && self.desiredPlaying && self.currentPositionMs() >= durMs - 250 {
                    // Wait slightly if AutoMix is not running so final chord finishes cleanly
                    try? await Task.sleep(nanoseconds: 300_000_000)
                    guard self.primaryDeck === deck, deck.scheduleGen == gen, self.desiredPlaying else { return }
                    self.desiredPlaying = false
                    self.onTrackEnded?()
                    return
                }
            }
        }
    }
}
