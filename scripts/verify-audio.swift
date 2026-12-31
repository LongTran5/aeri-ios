import Foundation
import AVFoundation

func check(_ cond: Bool, _ msg: String) {
    if !cond {
        fputs("FAIL: \(msg)\n", stderr)
        exit(1)
    }
}

// 1. Test ISO/IEC 14496-12 sidx v0 parser (matches YouTube itag 140 layout)
var sidxV0 = Data()
func appendU32(_ d: inout Data, _ v: UInt32) {
    var be = v.bigEndian
    withUnsafeBytes(of: &be) { d.append(contentsOf: $0) }
}
func appendU16(_ d: inout Data, _ v: UInt16) {
    var be = v.bigEndian
    withUnsafeBytes(of: &be) { d.append(contentsOf: $0) }
}

appendU32(&sidxV0, 56) // total box size: 32 header + 2 * 12 entries
sidxV0.append(contentsOf: "sidx".utf8)
appendU32(&sidxV0, 0) // version 0, flags 0
appendU32(&sidxV0, 1) // reference_ID
appendU32(&sidxV0, 44100) // timescale
appendU32(&sidxV0, 0) // earliest_presentation_time
appendU32(&sidxV0, 0) // first_offset
appendU16(&sidxV0, 0) // reserved
appendU16(&sidxV0, 2) // reference_count
// Segment 0: size 161977, dur 438707 (~9.948s)
appendU32(&sidxV0, 161977)
appendU32(&sidxV0, 438707)
appendU32(&sidxV0, 0x80000000)
// Segment 1: size 158000, dur 441000 (10.0s)
appendU32(&sidxV0, 158000)
appendU32(&sidxV0, 441000)
appendU32(&sidxV0, 0x80000000)

let segsV0 = DashSidxParser.parseSidx(data: sidxV0, sidxEndOffset: 1174)
check(segsV0.count == 2, "v0 sidx count == 2")
check(segsV0[0].offset == 1175 && segsV0[0].length == 161977, "v0 seg[0] byte range")
check(abs(segsV0[0].duration - (438707.0 / 44100.0)) < 0.0001, "v0 seg[0] duration")
check(segsV0[1].offset == 1175 + 161977 && segsV0[1].length == 158000, "v0 seg[1] byte range")
check(abs(segsV0[1].duration - 10.0) < 0.0001, "v0 seg[1] duration")

let m3u8 = DashSidxParser.buildHLSPlaylist(
    mediaURI: "https://example.com/audio?itag=140",
    initOffset: 0,
    initLength: 759,
    segments: segsV0
)
check(m3u8.contains("#EXT-X-VERSION:7"), "m3u8 has HLS v7")
check(m3u8.contains("#EXT-X-MAP:URI=\"https://example.com/audio?itag=140\",BYTERANGE=\"759@0\""), "m3u8 has EXT-X-MAP")
check(m3u8.contains("#EXT-X-BYTERANGE:161977@1175"), "m3u8 has seg0 BYTERANGE")
check(m3u8.contains("#EXTINF:10.000000,"), "m3u8 uses POSIX dot decimal")
check(m3u8.contains("#EXT-X-ENDLIST"), "m3u8 has ENDLIST")

// 2. Real 0.5-second 440Hz AAC-LC fMP4 (`ftypdash` + `moov` + `sidx` v1 + `moof` + `mdat`)
let sampleB64 = """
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
""".replacingOccurrences(of: "\n", with: "")

guard var sampleData = Data(base64Encoded: sampleB64) else {
    check(false, "base64 decode failed")
    exit(1)
}
// Patch major brand to `dash` so it mirrors YouTube itag 140 (`ftypdash`)
sampleData.replaceSubrange(8..<12, with: Data("dash".utf8))

let tmpURL = FileManager.default.temporaryDirectory.appendingPathComponent("aeri_dash_test.m4a")
try! sampleData.write(to: tmpURL)
defer { try? FileManager.default.removeItem(at: tmpURL) }

guard let layout = DashSidxParser.parseLocalFile(at: tmpURL) else {
    check(false, "parseLocalFile returned nil on ftypdash sample")
    exit(1)
}
check(layout.initLength == 729, "local initLength == 729 (got \(layout.initLength))")
check(layout.segments.count == 1, "local segments count == 1 (got \(layout.segments.count))")
check(layout.segments[0].offset == 781, "local seg[0] offset == 781 (got \(layout.segments[0].offset))")
check(layout.segments[0].duration > 0.45 && layout.segments[0].duration < 0.65, "local seg[0] duration ~ 0.5s (got \(layout.segments[0].duration))")

// 3. Start LocalHLSServer, test HTTP 200 (.m3u8) + HTTP 206 (byte-range .m4a), AND prove real Apple AVPlayerItem reaches .readyToPlay!
final class TestState: @unchecked Sendable {
    var done = false
    var failure: String? = nil
}
let state = TestState()

Task {
    do {
        let hlsURL = try await LocalHLSServer.shared.registerLocalDashFile(fileURL: tmpURL, layout: layout)

        // Verify .m3u8 over real loopback TCP
        let (plData, plResp) = try await URLSession.shared.data(from: hlsURL)
        let httpPl = plResp as? HTTPURLResponse
        if httpPl?.statusCode != 200 {
            throw NSError(domain: "Verify", code: 1, userInfo: [NSLocalizedDescriptionKey: "m3u8 status != 200"])
        }
        let plText = String(data: plData, encoding: .utf8) ?? ""
        if !plText.contains("#EXT-X-VERSION:7") || !plText.contains("/file/") {
            throw NSError(domain: "Verify", code: 2, userInfo: [NSLocalizedDescriptionKey: "bad m3u8 body: \(plText)"])
        }

        // Extract media file URL from playlist and verify 206 Partial Content
        guard let mediaLine = plText.split(separator: "\n").last(where: { $0.hasPrefix("http://127.0.0.1:") }),
              let mediaURL = URL(string: String(mediaLine)) else {
            throw NSError(domain: "Verify", code: 3, userInfo: [NSLocalizedDescriptionKey: "no media line in m3u8"])
        }
        var rangeReq = URLRequest(url: mediaURL)
        rangeReq.setValue("bytes=0-15", forHTTPHeaderField: "Range")
        let (chunkData, chunkResp) = try await URLSession.shared.data(for: rangeReq)
        let httpChunk = chunkResp as? HTTPURLResponse
        if httpChunk?.statusCode != 206 || chunkData.count != 16 {
            throw NSError(domain: "Verify", code: 4, userInfo: [NSLocalizedDescriptionKey: "206 failed: status=\(httpChunk?.statusCode ?? -1) len=\(chunkData.count)"])
        }
        if String(bytes: chunkData[8..<12], encoding: .ascii) != "dash" {
            throw NSError(domain: "Verify", code: 5, userInfo: [NSLocalizedDescriptionKey: "brand mismatch in 206 chunk"])
        }

        // 4. REAL Apple AVFoundation CoreMedia test: load our HLS v7 fMP4 via AVURLAsset & AVPlayerItem!
        // Note: For HLS (.m3u8), AVURLAsset.tracks is intentionally empty per Apple docs;
        // tracks are populated on AVPlayerItem.tracks once item.status == .readyToPlay.
        let asset = AVURLAsset(url: hlsURL)
        let isPlayable = try await asset.load(.isPlayable)
        let duration = try await asset.load(.duration)
        let durSec = CMTimeGetSeconds(duration)

        if !isPlayable {
            throw NSError(domain: "Verify", code: 6, userInfo: [NSLocalizedDescriptionKey: "AVURLAsset.isPlayable == false!"])
        }
        if !durSec.isFinite || durSec < 0.4 {
            throw NSError(domain: "Verify", code: 7, userInfo: [NSLocalizedDescriptionKey: "AVURLAsset duration invalid: \(durSec)"])
        }

        // Verify AVPlayerItem reaches .readyToPlay, exposes audio track, and decodes without error!
        let item = AVPlayerItem(asset: asset)
        let player = AVPlayer(playerItem: item)
        player.isMuted = true
        var ready = false
        for _ in 0..<80 {
            if item.status == .readyToPlay {
                ready = true
                break
            }
            if item.status == .failed {
                throw NSError(domain: "Verify", code: 9, userInfo: [NSLocalizedDescriptionKey: "AVPlayerItem failed: \(item.error?.localizedDescription ?? "unknown")"])
            }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        if !ready {
            throw NSError(domain: "Verify", code: 10, userInfo: [NSLocalizedDescriptionKey: "AVPlayerItem timed out waiting for readyToPlay"])
        }
        let itemAudioTracks = item.tracks.filter { $0.assetTrack?.mediaType == .audio }
        if itemAudioTracks.isEmpty {
            throw NSError(domain: "Verify", code: 8, userInfo: [NSLocalizedDescriptionKey: "AVPlayerItem has 0 audio tracks after readyToPlay!"])
        }
        player.play()
        try await Task.sleep(nanoseconds: 250_000_000)
        if item.status == .failed {
            throw NSError(domain: "Verify", code: 11, userInfo: [NSLocalizedDescriptionKey: "AVPlayerItem failed during playback: \(item.error?.localizedDescription ?? "unknown")"])
        }
        if let errEvents = item.errorLog()?.events, !errEvents.isEmpty {
            let desc = errEvents.map { "\($0.errorStatusCode): \($0.errorComment ?? "")" }.joined(separator: "; ")
            throw NSError(domain: "Verify", code: 12, userInfo: [NSLocalizedDescriptionKey: "AVPlayerItem errorLog non-empty: \(desc)"])
        }
        player.pause()
        print("REAL APPLE AVFOUNDATION PASSED: isPlayable=\(isPlayable), duration=\(String(format: "%.3fs", durSec)), itemAudioTracks=\(itemAudioTracks.count), status=readyToPlay, errorLog=0!")

        // 5. Self-healing LocalHLSServer test: verify /ping + recovery after listener stop
        let healthy = await LocalHLSServer.shared.ensureHealthy()
        if healthy.restarted || healthy.epoch < 1 {
            throw NSError(domain: "Verify", code: 13, userInfo: [NSLocalizedDescriptionKey: "ensureHealthy expected healthy server (restarted=false, epoch>=1), got \(healthy)"])
        }
        LocalHLSServer.shared.stop()
        let recovered = await LocalHLSServer.shared.ensureHealthy()
        if !recovered.restarted || recovered.epoch <= healthy.epoch {
            throw NSError(domain: "Verify", code: 14, userInfo: [NSLocalizedDescriptionKey: "ensureHealthy failed to restart stopped server: \(recovered) vs \(healthy)"])
        }
        let recoveredURL = try await LocalHLSServer.shared.registerLocalDashFile(fileURL: tmpURL, layout: layout)
        let (recData, recResp) = try await URLSession.shared.data(from: recoveredURL)
        let recHttp = recResp as? HTTPURLResponse
        let recText = String(data: recData, encoding: .utf8) ?? ""
        if recHttp?.statusCode != 200 || !recText.contains("#EXT-X-VERSION:7") {
            throw NSError(domain: "Verify", code: 15, userInfo: [NSLocalizedDescriptionKey: "recovered server failed to serve HLS m3u8: status=\(recHttp?.statusCode ?? -1)"])
        }
        print("SELF-HEALING LOCAL HLS SERVER PASSED: epoch \(healthy.epoch) -> \(recovered.epoch), recovered HLS HTTP 200!")

        // 6. Verify registerOnlineDashStream + onStreamRefused callback parameter registers valid proxied HLS playlist
        let proxiedURL = try await LocalHLSServer.shared.registerOnlineDashStream(
            mediaURL: URL(string: "https://example.invalid/videoplayback?itag=140")!,
            userAgent: "AeriTest/1.0",
            initOffset: 0,
            initLength: layout.initLength,
            segments: layout.segments,
            urlRefresher: {
                (URL(string: "https://example.invalid/refreshed")!, "AeriTest/1.0")
            },
            onStreamRefused: {}
        )
        let (pxData, pxResp) = try await URLSession.shared.data(from: proxiedURL)
        let pxHttp = pxResp as? HTTPURLResponse
        let pxText = String(data: pxData, encoding: .utf8) ?? ""
        if pxHttp?.statusCode != 200 || !pxText.contains("/seg/") || !pxText.contains(".m4s") {
            throw NSError(domain: "Verify", code: 16, userInfo: [NSLocalizedDescriptionKey: "registerOnlineDashStream m3u8 check failed: status=\(pxHttp?.statusCode ?? -1)"])
        }
        print("PROXIED ONLINE DASH + REFUSAL HOOK REGISTERED PASSED: HTTP 200!")

        // 7. Studio AudioDSP test: Dash fMP4 -> ADTS .aac conversion, TrackAudioAnalyzer & real Apple AVAudioEngine offline render!
        guard let aacURL = DashToADTSConverter.preparePlayableAudioFile(from: tmpURL, cacheKey: "ci_test") else {
            throw NSError(domain: "Verify", code: 17, userInfo: [NSLocalizedDescriptionKey: "DashToADTSConverter failed on ftypdash AAC-LC sample"])
        }
        let af = try AVAudioFile(forReading: aacURL)
        if af.processingFormat.sampleRate != 44100 || af.length < 18000 {
            throw NSError(domain: "Verify", code: 18, userInfo: [NSLocalizedDescriptionKey: "Unexpected ADTS AVAudioFile format: sr=\(af.processingFormat.sampleRate), len=\(af.length)"])
        }
        guard let cue = TrackAudioAnalyzer.analyze(fileURL: aacURL), cue.durationSec > 0.4 else {
            throw NSError(domain: "Verify", code: 19, userInfo: [NSLocalizedDescriptionKey: "TrackAudioAnalyzer returned invalid cue"])
        }

        let engine = AVAudioEngine()
        let playerNode = AVAudioPlayerNode()
        let timePitch = AVAudioUnitTimePitch()
        let deckEQ = AVAudioUnitEQ(numberOfBands: 3)
        let masterEQ = AVAudioUnitEQ(numberOfBands: 10)
        StudioMasteringBuilder.configureDeckFilterEQ(deckEQ)
        StudioMasteringBuilder.configureMasterEQ(masterEQ, gains: [2.2, 1.8, 0.8, -0.8, -0.3, 0.4, 1.2, 1.8, 2.2, 2.5], bypass: false)
        let limiter = StudioMasteringBuilder.makeDynamicsProcessor()

        engine.attach(playerNode)
        engine.attach(timePitch)
        engine.attach(deckEQ)
        engine.attach(masterEQ)
        engine.attach(limiter)
        engine.connect(playerNode, to: timePitch, format: nil)
        engine.connect(timePitch, to: deckEQ, format: nil)
        engine.connect(deckEQ, to: engine.mainMixerNode, format: nil)
        engine.connect(engine.mainMixerNode, to: masterEQ, format: nil)
        engine.connect(masterEQ, to: limiter, format: nil)
        engine.connect(limiter, to: engine.outputNode, format: nil)

        try engine.enableManualRenderingMode(.offline, format: af.processingFormat, maximumFrameCount: 4096)
        try engine.start()
        playerNode.scheduleFile(af, at: nil, completionHandler: nil)
        playerNode.play()

        guard let outBuf = AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4096) else {
            throw NSError(domain: "Verify", code: 20, userInfo: [NSLocalizedDescriptionKey: "Failed to allocate manual render buffer"])
        }
        var maxRms: Double = 0
        for _ in 0..<2 {
            let status = try engine.renderOffline(4096, to: outBuf)
            if status != .success || outBuf.frameLength == 0 {
                throw NSError(domain: "Verify", code: 21, userInfo: [NSLocalizedDescriptionKey: "AVAudioEngine offline render failed: status=\(status.rawValue)"])
            }
            var sumSq: Double = 0
            if let ch = outBuf.floatChannelData?[0] {
                for i in 0..<Int(outBuf.frameLength) {
                    let s = Double(ch[i])
                    sumSq += s * s
                }
            }
            let rms = sqrt(sumSq / Double(max(1, outBuf.frameLength)))
            if rms > maxRms { maxRms = rms }
        }
        let rms = maxRms
        engine.stop()
        if rms <= 0.001 {
            throw NSError(domain: "Verify", code: 22, userInfo: [NSLocalizedDescriptionKey: "AVAudioEngine Studio EQ output was silent! rms=\(rms)"])
        }
        print("STUDIO AVAUDIOENGINE + 10-BAND EQ + DYNAMICS LIMITER + ADTS PASSED: dur=\(String(format: "%.3fs", cue.durationSec)), rms=\(String(format: "%.4f", rms))!")
    } catch {
        state.failure = error.localizedDescription
    }
    LocalHLSServer.shared.stop()
    state.done = true
}

let deadline = Date().addingTimeInterval(25)
while !state.done && Date() < deadline {
    RunLoop.main.run(until: Date().addingTimeInterval(0.05))
}
if !state.done {
    fputs("FAIL: Audio verification timed out!\n", stderr)
    exit(1)
}
if let err = state.failure {
    fputs("FAIL: \(err)\n", stderr)
    exit(1)
}
print("ALL SWIFT AUDIO + HLS v7 fMP4 + AVPLAYER TESTS PASSED 100%!")
