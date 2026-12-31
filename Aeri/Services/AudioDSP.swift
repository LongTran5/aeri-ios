import Foundation
import AVFoundation
import AudioToolbox

/// Converts fragmented ISO BMFF (`ftypdash` / YouTube `itag=140`) AAC-LC audio into native ADTS `.aac`
/// so Apple's `AVAudioFile` + `AVAudioEngine` can decode, EQ, limit, and DJ-mix every track natively.
/// Pure `Foundation + AVFoundation + AudioToolbox` (standalone macOS/iOS CI compatible).
enum DashToADTSConverter {
    private static let dspCacheLock = NSLock()

    static func convertToADTSData(mp4Data: Data) -> Data? {
        guard mp4Data.count >= 64 else { return nil }
        guard let cfg = parseAACAudioSpecificConfig(mp4Data: mp4Data) else { return nil }
        guard cfg.audioObjectType == 2, cfg.freqIndex < 13, cfg.channelConfig >= 1, cfg.channelConfig <= 7 else {
            // Only wrap standard AAC-LC directly; HE-AAC / other codecs cleanly fall back to AVPlayer
            return nil
        }

        let total = mp4Data.count
        var cursor = 0
        var lastMoofStart = 0
        var lastSampleSizes: [Int] = []
        var lastDataOffset: Int? = nil
        var adtsOut = Data()
        adtsOut.reserveCapacity(mp4Data.count)

        while cursor + 8 <= total {
            guard let (boxSize, hdrLen, boxType) = readBoxHeader(mp4Data, at: cursor, limit: total) else {
                break
            }
            if boxType == "moof" {
                lastMoofStart = cursor
                let moofEnd = cursor + boxSize
                if let parsed = parseMoofSamples(in: mp4Data, start: cursor + hdrLen, end: moofEnd) {
                    lastSampleSizes = parsed.sizes
                    lastDataOffset = parsed.dataOffset
                } else {
                    lastSampleSizes = []
                    lastDataOffset = nil
                }
            } else if boxType == "mdat", !lastSampleSizes.isEmpty {
                let mdatPayloadStart = cursor + hdrLen
                let mdatEnd = cursor + boxSize
                var sampleCursor: Int
                if let rel = lastDataOffset {
                    let absOff = lastMoofStart + rel
                    sampleCursor = (absOff >= mdatPayloadStart && absOff < mdatEnd) ? absOff : mdatPayloadStart
                } else {
                    sampleCursor = mdatPayloadStart
                }

                for sz in lastSampleSizes {
                    guard sz > 0, sampleCursor + sz <= mdatEnd, sz + 7 <= 8191 else {
                        if sampleCursor + sz > mdatEnd { break }
                        sampleCursor += sz
                        continue
                    }
                    let header = makeADTSHeader(
                        audioObjectType: cfg.audioObjectType,
                        freqIndex: cfg.freqIndex,
                        channelConfig: cfg.channelConfig,
                        frameLength: sz
                    )
                    adtsOut.append(header)
                    adtsOut.append(mp4Data[sampleCursor..<(sampleCursor + sz)])
                    sampleCursor += sz
                }
                lastSampleSizes = []
                lastDataOffset = nil
            }
            cursor += boxSize
        }

        return adtsOut.isEmpty ? nil : adtsOut
    }

    static func preparePlayableAudioFile(from sourceURL: URL, cacheKey: String) -> URL? {
        let dir = cacheDirectory()
        let safe = safeFilename(cacheKey)
        let cachedAAC = dir.appendingPathComponent("\(safe).aac")
        if isReadableAudioFile(cachedAAC) {
            return cachedAAC
        }

        guard let data = try? Data(contentsOf: sourceURL, options: [.mappedIfSafe]) else {
            return nil
        }

        // Only return raw file directly when it is NOT fragmented (`ftypdash` / `moof`) and AVAudioFile opens it
        if !looksFragmentedMP4(data), isReadableAudioFile(sourceURL) {
            return sourceURL
        }

        return preparePlayableAudioFile(from: data, cacheKey: cacheKey)
    }

    static func preparePlayableAudioFile(from mp4Data: Data, cacheKey: String) -> URL? {
        let dir = cacheDirectory()
        let safe = safeFilename(cacheKey)
        let outURL = dir.appendingPathComponent("\(safe).aac")
        if isReadableAudioFile(outURL) {
            return outURL
        }
        guard let adts = convertToADTSData(mp4Data: mp4Data), !adts.isEmpty else {
            return nil
        }
        dspCacheLock.lock()
        defer { dspCacheLock.unlock() }
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            try adts.write(to: outURL, options: .atomic)
            trimCacheDirectory(dir, keepMax: 8)
            return isReadableAudioFile(outURL) ? outURL : nil
        } catch {
            try? FileManager.default.removeItem(at: outURL)
            return nil
        }
    }

    // MARK: - Private ISO BMFF Helpers

    private struct AudioSpecificConfig {
        let audioObjectType: Int
        let freqIndex: Int
        let channelConfig: Int
    }

    private static func safeFilename(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let cleaned = raw.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        let str = String(cleaned)
        return str.isEmpty ? "track" : String(str.prefix(64))
    }

    private static func cacheDirectory() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("AeriDSP", isDirectory: true)
    }

    private static func trimCacheDirectory(_ dir: URL, keepMax: Int) {
        guard let files = try? FileManager.default.contentsOfDirectory(
            at: dir,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: .skipsHiddenFiles
        ), files.count > keepMax else { return }

        let sorted = files.sorted { a, b in
            let da = (try? a.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let db = (try? b.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return da > db
        }
        for victim in sorted.dropFirst(keepMax) {
            try? FileManager.default.removeItem(at: victim)
        }
    }

    private static func isReadableAudioFile(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path),
              let af = try? AVAudioFile(forReading: url) else {
            return false
        }
        return af.length > 0 && af.processingFormat.sampleRate > 0 && af.processingFormat.channelCount > 0
    }

    private static func looksFragmentedMP4(_ data: Data) -> Bool {
        var cursor = 0
        let limit = min(data.count, 512 * 1024)
        for _ in 0..<24 {
            guard cursor + 8 <= limit,
                  let (sz, _, typ) = readBoxHeader(data, at: cursor, limit: data.count) else { break }
            if typ == "moof" || typ == "sidx" { return true }
            cursor += sz
        }
        return false
    }

    private static func readU16(_ d: Data, at off: Int) -> Int {
        let base = d.startIndex + off
        return (Int(d[base]) << 8) | Int(d[base + 1])
    }

    private static func readU32(_ d: Data, at off: Int) -> UInt32 {
        let base = d.startIndex + off
        return (UInt32(d[base]) << 24)
            | (UInt32(d[base + 1]) << 16)
            | (UInt32(d[base + 2]) << 8)
            | UInt32(d[base + 3])
    }

    private static func readI32(_ d: Data, at off: Int) -> Int32 {
        Int32(bitPattern: readU32(d, at: off))
    }

    private static func readU64(_ d: Data, at off: Int) -> UInt64 {
        (UInt64(readU32(d, at: off)) << 32) | UInt64(readU32(d, at: off + 4))
    }

    private static func readBoxHeader(_ d: Data, at offset: Int, limit: Int) -> (size: Int, headerLen: Int, type: String)? {
        guard offset + 8 <= limit else { return nil }
        let s32 = readU32(d, at: offset)
        let base = d.startIndex + offset
        let typeStr = String(bytes: d[(base + 4)..<(base + 8)], encoding: .ascii) ?? ""
        if s32 == 1 {
            guard offset + 16 <= limit else { return nil }
            let ext = readU64(d, at: offset + 8)
            guard ext >= 16, ext <= UInt64(limit - offset) else { return nil }
            return (Int(ext), 16, typeStr)
        } else if s32 == 0 {
            let rem = limit - offset
            return rem >= 8 ? (rem, 8, typeStr) : nil
        } else {
            let sz = Int(s32)
            guard sz >= 8, offset + sz <= limit else { return nil }
            return (sz, 8, typeStr)
        }
    }

    private static func parseAACAudioSpecificConfig(mp4Data: Data) -> AudioSpecificConfig? {
        var cursor = 0
        let total = mp4Data.count
        while cursor + 8 <= total {
            guard let (sz, hdr, typ) = readBoxHeader(mp4Data, at: cursor, limit: total) else { break }
            if typ == "moov" {
                if let asc = findEsdsConfig(in: mp4Data, start: cursor + hdr, end: cursor + sz) {
                    return asc
                }
            }
            if typ == "moof" { break }
            cursor += sz
        }
        return nil
    }

    private static func findEsdsConfig(in data: Data, start: Int, end: Int) -> AudioSpecificConfig? {
        var pos = start
        let containers = Set(["moov", "trak", "mdia", "minf", "stbl", "stsd", "mp4a"])
        while pos + 8 <= end {
            guard let (sz, hdr, typ) = readBoxHeader(data, at: pos, limit: end) else { break }
            let payloadStart = pos + hdr
            let boxEnd = pos + sz
            if typ == "esds" {
                return parseEsdsBoxPayload(data, start: payloadStart, end: boxEnd)
            } else if containers.contains(typ) {
                var childStart = payloadStart
                if typ == "stsd" { childStart += 8 }
                else if typ == "mp4a" { childStart += 28 }
                if childStart < boxEnd, let found = findEsdsConfig(in: data, start: childStart, end: boxEnd) {
                    return found
                }
            }
            pos += sz
        }
        return nil
    }

    private static func parseEsdsBoxPayload(_ data: Data, start: Int, end: Int) -> AudioSpecificConfig? {
        var pos = start + 4 // skip version(1) + flags(3)
        while pos < end {
            let tag = data[data.startIndex + pos]
            pos += 1
            var len = 0
            for _ in 0..<4 {
                guard pos < end else { return nil }
                let b = Int(data[data.startIndex + pos])
                pos += 1
                len = (len << 7) | (b & 0x7F)
                if (b & 0x80) == 0 { break }
            }
            if tag == 0x05 {
                guard pos + 2 <= end, len >= 2 else { return nil }
                let b0 = Int(data[data.startIndex + pos])
                let b1 = Int(data[data.startIndex + pos + 1])
                let aot = (b0 >> 3) & 0x1F
                let freq = ((b0 & 0x07) << 1) | ((b1 >> 7) & 0x01)
                let chan = (b1 >> 3) & 0x0F
                return AudioSpecificConfig(audioObjectType: aot, freqIndex: freq, channelConfig: chan)
            } else if tag == 0x03 {
                guard pos + 3 <= end else { return nil }
                let flags = data[data.startIndex + pos + 2]
                pos += 3
                if (flags & 0x80) != 0 { pos += 2 }
                if (flags & 0x40) != 0 {
                    guard pos < end else { return nil }
                    let urlLen = Int(data[data.startIndex + pos])
                    pos += 1 + urlLen
                }
                if (flags & 0x20) != 0 { pos += 2 }
            } else if tag == 0x04 {
                pos += 13
            } else {
                pos += len
            }
        }
        return nil
    }

    private static func parseMoofSamples(in data: Data, start: Int, end: Int) -> (sizes: [Int], dataOffset: Int?)? {
        var pos = start
        var defaultSampleSize = 0
        var allSizes: [Int] = []
        var firstDataOffset: Int? = nil

        while pos + 8 <= end {
            guard let (sz, hdr, typ) = readBoxHeader(data, at: pos, limit: end) else { break }
            let payloadStart = pos + hdr
            let boxEnd = pos + sz
            if typ == "traf" {
                var tPos = payloadStart
                while tPos + 8 <= boxEnd {
                    guard let (tSz, tHdr, tTyp) = readBoxHeader(data, at: tPos, limit: boxEnd) else { break }
                    let tPay = tPos + tHdr
                    let tEnd = tPos + tSz
                    if tTyp == "tfhd", tPay + 8 <= tEnd {
                        let flags = readU32(data, at: tPay) & 0x00FF_FFFF
                        var p = tPay + 8
                        if (flags & 0x01) != 0 { p += 8 }
                        if (flags & 0x02) != 0 { p += 4 }
                        if (flags & 0x08) != 0 { p += 4 }
                        if (flags & 0x10) != 0, p + 4 <= tEnd {
                            defaultSampleSize = Int(readU32(data, at: p))
                        }
                    } else if tTyp == "trun", tPay + 8 <= tEnd {
                        let flags = readU32(data, at: tPay) & 0x00FF_FFFF
                        let count = Int(readU32(data, at: tPay + 4))
                        var p = tPay + 8
                        if (flags & 0x01) != 0, p + 4 <= tEnd {
                            let dOff = Int(readI32(data, at: p))
                            if firstDataOffset == nil { firstDataOffset = dOff }
                            p += 4
                        }
                        if (flags & 0x04) != 0 { p += 4 }
                        for _ in 0..<count {
                            if (flags & 0x100) != 0 { p += 4 }
                            let sampleSize: Int
                            if (flags & 0x200) != 0 {
                                guard p + 4 <= tEnd else { break }
                                sampleSize = Int(readU32(data, at: p))
                                p += 4
                            } else {
                                sampleSize = defaultSampleSize
                            }
                            if (flags & 0x400) != 0 { p += 4 }
                            if (flags & 0x800) != 0 { p += 4 }
                            allSizes.append(sampleSize)
                        }
                    }
                    tPos += tSz
                }
            }
            pos += sz
        }
        return allSizes.isEmpty ? nil : (allSizes, firstDataOffset)
    }

    private static func makeADTSHeader(audioObjectType: Int, freqIndex: Int, channelConfig: Int, frameLength: Int) -> Data {
        let packetLen = frameLength + 7
        let profile = (audioObjectType - 1) & 0x03
        var b = [UInt8](repeating: 0, count: 7)
        b[0] = 0xFF
        b[1] = 0xF1
        b[2] = UInt8((profile << 6) | ((freqIndex & 0x0F) << 2) | ((channelConfig >> 2) & 0x01))
        b[3] = UInt8(((channelConfig & 0x03) << 6) | ((packetLen >> 11) & 0x03))
        b[4] = UInt8((packetLen >> 3) & 0xFF)
        b[5] = UInt8(((packetLen & 0x07) << 5) | 0x1F)
        b[6] = 0xFC
        return Data(b)
    }
}

/// Real PCM acoustic analysis: finds intro silence boundary, outro fadeout boundary & tempo BPM.
struct TrackCueAnalysis: Sendable {
    let durationSec: Double
    let introCueSec: Double
    let outroCueSec: Double
    let estimatedBPM: Double?
}

enum TrackAudioAnalyzer {
    static func analyze(fileURL: URL) -> TrackCueAnalysis? {
        guard let af = try? AVAudioFile(forReading: fileURL) else { return nil }
        let sr = af.processingFormat.sampleRate
        let totalFrames = af.length
        guard sr > 0, totalFrames > 0 else { return nil }

        let durationSec = Double(totalFrames) / sr
        let introCue = measureIntroCue(file: af, sr: sr, durationSec: durationSec)
        let outroCue = measureOutroCue(file: af, sr: sr, totalFrames: totalFrames, durationSec: durationSec)
        let bpm = (durationSec >= 24.0) ? estimateBPM(file: af, sr: sr, totalFrames: totalFrames) : nil
        return TrackCueAnalysis(
            durationSec: durationSec,
            introCueSec: introCue,
            outroCueSec: outroCue,
            estimatedBPM: bpm
        )
    }

    private static func rmsOfWindow(buffer: AVAudioPCMBuffer, start: Int, count: Int, channels: Int) -> Float {
        guard let chData = buffer.floatChannelData, count > 0, channels > 0 else { return 0 }
        var sumSq: Double = 0
        var n = 0
        for ch in 0..<channels {
            let ptr = chData[ch]
            for i in stride(from: start, to: start + count, by: 2) {
                let s = Double(ptr[i])
                sumSq += s * s
                n += 1
            }
        }
        guard n > 0 else { return 0 }
        return Float(sqrt(sumSq / Double(n)))
    }

    private static func measureIntroCue(file: AVAudioFile, sr: Double, durationSec: Double) -> Double {
        let maxFrames = AVAudioFrameCount(min(Double(file.length), sr * 14.0))
        guard maxFrames > 1024,
              let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: maxFrames) else {
            return 0
        }
        file.framePosition = 0
        guard (try? file.read(into: buf, frameCount: maxFrames)) != nil, buf.frameLength > 0 else {
            return 0
        }

        let step = max(256, Int(sr * 0.05))
        let total = Int(buf.frameLength)
        let channels = Int(buf.format.channelCount)
        let threshold: Float = 0.0158 // -36 dBFS

        var pos = 0
        while pos + step <= total {
            if rmsOfWindow(buffer: buf, start: pos, count: step, channels: channels) >= threshold {
                let hitSec = Double(pos) / sr
                let trimmed = max(0, hitSec - 0.12)
                return min(trimmed, min(8.0, durationSec * 0.15))
            }
            pos += step
        }
        return 0
    }

    private static func measureOutroCue(file: AVAudioFile, sr: Double, totalFrames: AVAudioFramePosition, durationSec: Double) -> Double {
        let fallback = max(0, durationSec - 6.0)
        guard durationSec > 18.0 else { return fallback }

        let lookbackSec = min(20.0, durationSec * 0.4)
        let readCount = AVAudioFrameCount(lookbackSec * sr)
        let startFrame = max(0, totalFrames - AVAudioFramePosition(readCount))
        guard readCount > 2048,
              let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: readCount) else {
            return fallback
        }
        file.framePosition = startFrame
        guard (try? file.read(into: buf, frameCount: readCount)) != nil, buf.frameLength > 0 else {
            return fallback
        }

        let total = Int(buf.frameLength)
        let step = max(512, Int(sr * 0.10))
        let channels = Int(buf.format.channelCount)
        let threshold: Float = 0.032 // ~ -30 dBFS musical energy floor

        var lastEnergeticSample = 0
        var pos = 0
        while pos + step <= total {
            if rmsOfWindow(buffer: buf, start: pos, count: step, channels: channels) >= threshold {
                lastEnergeticSample = pos + step
            }
            pos += step
        }

        let lastActiveSec = (Double(startFrame) + Double(lastEnergeticSample)) / sr
        let rawOutro = lastActiveSec - 3.0
        let minOutro = max(0, durationSec - 13.0)
        let maxOutro = max(0, durationSec - 3.2)
        return min(maxOutro, max(minOutro, rawOutro))
    }

    private static func estimateBPM(file: AVAudioFile, sr: Double, totalFrames: AVAudioFramePosition) -> Double? {
        let windowSec = 12.0
        let readCount = AVAudioFrameCount(min(Double(totalFrames) * 0.4, sr * windowSec))
        let startFrame = AVAudioFramePosition(Double(totalFrames) * 0.30)
        guard startFrame + AVAudioFramePosition(readCount) <= totalFrames,
              readCount > 8192,
              let buf = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: readCount) else {
            return nil
        }
        file.framePosition = startFrame
        guard (try? file.read(into: buf, frameCount: readCount)) != nil, buf.frameLength > 4096 else {
            return nil
        }

        let hopSec = 0.025
        let hop = max(256, Int(sr * hopSec))
        let channels = Int(buf.format.channelCount)
        let total = Int(buf.frameLength)
        var envelope: [Double] = []
        envelope.reserveCapacity(total / hop)

        var pos = 0
        while pos + hop <= total {
            envelope.append(Double(rmsOfWindow(buffer: buf, start: pos, count: hop, channels: channels)))
            pos += hop
        }
        guard envelope.count >= 120 else { return nil }

        // Onset novelty flux (half-wave rectified energy derivative)
        var flux = [Double](repeating: 0, count: envelope.count - 1)
        for i in 0..<flux.count {
            flux[i] = max(0, envelope[i + 1] - envelope[i])
        }

        let minLag = max(8, Int((60.0 / 175.0) / hopSec))
        let maxLag = min(flux.count / 2, Int((60.0 / 70.0) / hopSec))
        guard minLag < maxLag else { return nil }

        var scores: [(lag: Int, score: Double)] = []
        var sumScore = 0.0
        for lag in minLag...maxLag {
            var corr = 0.0
            for i in 0..<(flux.count - lag) {
                corr += flux[i] * flux[i + lag]
            }
            scores.append((lag, corr))
            sumScore += corr
        }
        guard let best = scores.max(by: { $0.score < $1.score }), !scores.isEmpty else { return nil }
        let mean = sumScore / Double(scores.count)
        guard mean > 0, best.score > mean * 1.35 else { return nil }
        return 60.0 / (Double(best.lag) * hopSec)
    }
}

/// Pure Apple `AVAudioUnitEQ` + `kAudioUnitSubType_DynamicsProcessor` mastering chain builder.
enum StudioMasteringBuilder {
    static let eqFrequencies: [Float] = [32, 64, 125, 250, 500, 1000, 2000, 4000, 8000, 16000]

    static func configureMasterEQ(_ eq: AVAudioUnitEQ, gains: [Float], bypass: Bool) {
        eq.bypass = bypass
        for idx in 0..<min(eq.bands.count, eqFrequencies.count) {
            let band = eq.bands[idx]
            band.frequency = eqFrequencies[idx]
            band.gain = idx < gains.count ? gains[idx] : 0
            band.bandwidth = 1.1
            band.bypass = false
            if idx == 0 {
                band.filterType = .lowShelf
            } else if idx == eqFrequencies.count - 1 {
                band.filterType = .highShelf
            } else {
                band.filterType = .parametric
            }
        }
    }

    static func configureDeckFilterEQ(_ eq: AVAudioUnitEQ) {
        guard eq.bands.count >= 3 else { return }
        eq.bypass = false

        // Band 0: High-pass sweep filter for smooth DJ mix-out
        eq.bands[0].filterType = .highPass
        eq.bands[0].frequency = 24
        eq.bands[0].gain = 0
        eq.bands[0].bypass = true

        // Band 1: Low-shelf Bass-Swap filter
        eq.bands[1].filterType = .lowShelf
        eq.bands[1].frequency = 160
        eq.bands[1].gain = 0
        eq.bands[1].bypass = false

        // Band 2: High-shelf gentle air attenuation
        eq.bands[2].filterType = .highShelf
        eq.bands[2].frequency = 6500
        eq.bands[2].gain = 0
        eq.bands[2].bypass = false
    }

    static func makeDynamicsProcessor(
        thresholdDb: Float = -2.5,
        headRoomDb: Float = 3.0,
        overallGainDb: Float = 1.5
    ) -> AVAudioUnitEffect {
        let desc = AudioComponentDescription(
            componentType: kAudioUnitType_Effect,
            componentSubType: kAudioUnitSubType_DynamicsProcessor,
            componentManufacturer: kAudioUnitManufacturer_Apple,
            componentFlags: 0,
            componentFlagsMask: 0
        )
        let unit = AVAudioUnitEffect(audioComponentDescription: desc)
        updateDynamicsProcessor(unit, thresholdDb: thresholdDb, overallGainDb: overallGainDb, bypass: false, headRoomDb: headRoomDb)
        return unit
    }

    static func updateDynamicsProcessor(
        _ unit: AVAudioUnitEffect,
        thresholdDb: Float,
        overallGainDb: Float,
        bypass: Bool,
        headRoomDb: Float = 3.0
    ) {
        unit.bypass = bypass
        let au = unit.audioUnit
        AudioUnitSetParameter(au, kDynamicsProcessorParam_Threshold, kAudioUnitScope_Global, 0, thresholdDb, 0)
        AudioUnitSetParameter(au, kDynamicsProcessorParam_HeadRoom, kAudioUnitScope_Global, 0, headRoomDb, 0)
        AudioUnitSetParameter(au, kDynamicsProcessorParam_ExpansionRatio, kAudioUnitScope_Global, 0, 1.0, 0)
        AudioUnitSetParameter(au, kDynamicsProcessorParam_AttackTime, kAudioUnitScope_Global, 0, 0.005, 0)
        AudioUnitSetParameter(au, kDynamicsProcessorParam_ReleaseTime, kAudioUnitScope_Global, 0, 0.120, 0)
        AudioUnitSetParameter(au, kDynamicsProcessorParam_OverallGain, kAudioUnitScope_Global, 0, overallGainDb, 0)
    }
}
