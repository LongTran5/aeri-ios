import Foundation
import Network

/// One fMP4 `moof+mdat` subsegment parsed from an ISO/IEC 14496-12 `sidx` box.
struct DashSegment: Sendable, Equatable {
    let offset: Int64
    let length: Int64
    let duration: Double
}

/// Box layout extracted from a local `ftypdash` `.m4a` file saved for offline playback.
struct LocalDashLayout: Sendable {
    let initOffset: Int64
    let initLength: Int64
    let segments: [DashSegment]
    let fileSize: Int64
}

/// ISO/IEC 14496-12 `sidx` binary parser & RFC 8216 Apple HLS v7 fMP4 playlist builder.
enum DashSidxParser {
    private static let posixLocale = Locale(identifier: "en_US_POSIX")

    static func readUInt16BE(_ data: Data, at offset: Int) -> UInt16 {
        let base = data.startIndex + offset
        return (UInt16(data[base]) << 8) | UInt16(data[base + 1])
    }

    static func readUInt32BE(_ data: Data, at offset: Int) -> UInt32 {
        let base = data.startIndex + offset
        return (UInt32(data[base]) << 24)
            | (UInt32(data[base + 1]) << 16)
            | (UInt32(data[base + 2]) << 8)
            | UInt32(data[base + 3])
    }

    static func readUInt64BE(_ data: Data, at offset: Int) -> UInt64 {
        let hi = UInt64(readUInt32BE(data, at: offset))
        let lo = UInt64(readUInt32BE(data, at: offset + 4))
        return (hi << 32) | lo
    }

    /// Parses an ISO BMFF `sidx` box into sequential byte-range segments.
    static func parseSidx(data: Data, sidxEndOffset: Int64) -> [DashSegment] {
        guard data.count >= 32 else { return [] }
        let boxSize32 = readUInt32BE(data, at: 0)
        let typeBytes = data[data.startIndex + 4 ..< data.startIndex + 8]
        guard String(bytes: typeBytes, encoding: .ascii) == "sidx" else { return [] }

        let headerOffset = (boxSize32 == 1) ? 16 : 8
        guard data.count >= headerOffset + 24 else { return [] }

        let version = data[data.startIndex + headerOffset]
        let timescale = readUInt32BE(data, at: headerOffset + 8)
        guard timescale > 0 else { return [] }

        let firstOffset: Int64
        let refCountOffset: Int
        if version == 0 {
            guard data.count >= headerOffset + 24 else { return [] }
            firstOffset = Int64(readUInt32BE(data, at: headerOffset + 16))
            refCountOffset = headerOffset + 22
        } else if version == 1 {
            guard data.count >= headerOffset + 32 else { return [] }
            firstOffset = Int64(bitPattern: readUInt64BE(data, at: headerOffset + 20))
            refCountOffset = headerOffset + 30
        } else {
            return []
        }

        let refCount = Int(readUInt16BE(data, at: refCountOffset))
        var entryPos = refCountOffset + 2
        var cursor = sidxEndOffset + 1 + firstOffset
        var segments: [DashSegment] = []
        segments.reserveCapacity(refCount)

        for _ in 0..<refCount {
            guard entryPos + 12 <= data.count else { break }
            let word0 = readUInt32BE(data, at: entryPos)
            let word1 = readUInt32BE(data, at: entryPos + 4)
            let refType = (word0 >> 31) & 1
            let refSize = Int64(word0 & 0x7FFF_FFFF)
            let durSec = Double(word1) / Double(timescale)
            if refType == 0 && refSize > 0 && durSec > 0 {
                segments.append(DashSegment(offset: cursor, length: refSize, duration: durSec))
            }
            cursor += refSize
            entryPos += 12
        }

        return segments
    }

    /// Inspects top-level ISO BMFF boxes of a local `.m4a` file.
    static func parseLocalFile(at url: URL) -> LocalDashLayout? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let fileSizeNum = attrs[.size] as? NSNumber else {
            return nil
        }
        let fileSize = fileSizeNum.int64Value
        guard fileSize > 64, let fh = try? FileHandle(forReadingFrom: url) else {
            return nil
        }
        defer { try? fh.close() }

        var cursor: Int64 = 0
        var initEnd: Int64 = -1
        var seenMoov = false

        for _ in 0..<32 {
            guard cursor + 8 <= fileSize else { break }
            do {
                try fh.seek(toOffset: UInt64(cursor))
                guard let hdr = try fh.read(upToCount: 8), hdr.count == 8 else { break }
                let size32 = readUInt32BE(hdr, at: 0)
                let boxType = String(bytes: hdr[4..<8], encoding: .ascii) ?? ""

                var boxSize: Int64
                if size32 == 1 {
                    guard let ext = try fh.read(upToCount: 8), ext.count == 8 else { break }
                    boxSize = Int64(bitPattern: readUInt64BE(ext, at: 0))
                } else if size32 == 0 {
                    boxSize = fileSize - cursor
                } else {
                    boxSize = Int64(size32)
                }

                guard boxSize >= 8, cursor + boxSize <= fileSize else { break }

                if boxType == "sidx" {
                    guard seenMoov, initEnd > 0, boxSize <= 1_048_576 else { return nil }
                    try fh.seek(toOffset: UInt64(cursor))
                    guard let sidxData = try fh.read(upToCount: Int(boxSize)), sidxData.count == Int(boxSize) else {
                        return nil
                    }
                    let segments = parseSidx(data: sidxData, sidxEndOffset: cursor + boxSize - 1)
                    guard !segments.isEmpty else { return nil }
                    return LocalDashLayout(
                        initOffset: 0,
                        initLength: initEnd + 1,
                        segments: segments,
                        fileSize: fileSize
                    )
                } else if boxType == "moof" {
                    return nil
                } else {
                    if boxType == "moov" { seenMoov = true }
                    initEnd = cursor + boxSize - 1
                }

                cursor += boxSize
            } catch {
                return nil
            }
        }
        return nil
    }

    /// Generates an RFC 8216 HLS v7 VOD Media Playlist referencing one shared byte-range URI (for local files / direct URLs).
    static func buildHLSPlaylist(
        mediaURI: String,
        initOffset: Int64,
        initLength: Int64,
        segments: [DashSegment]
    ) -> String {
        let cleanURI = mediaURI
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .replacingOccurrences(of: "\"", with: "%22")

        let maxDur = segments.map(\.duration).max() ?? 10.0
        let targetDuration = max(1, Int(ceil(maxDur)))

        var lines: [String] = []
        lines.reserveCapacity(segments.count * 3 + 10)
        lines.append("#EXTM3U")
        lines.append("#EXT-X-VERSION:7")
        lines.append("#EXT-X-TARGETDURATION:\(targetDuration)")
        lines.append("#EXT-X-MEDIA-SEQUENCE:0")
        lines.append("#EXT-X-PLAYLIST-TYPE:VOD")
        lines.append("#EXT-X-INDEPENDENT-SEGMENTS")
        lines.append("#EXT-X-MAP:URI=\"\(cleanURI)\",BYTERANGE=\"\(initLength)@\(initOffset)\"")

        for seg in segments {
            let durStr = String(format: "%.6f", locale: posixLocale, seg.duration)
            lines.append("#EXTINF:\(durStr),")
            lines.append("#EXT-X-BYTERANGE:\(seg.length)@\(seg.offset)")
            lines.append(cleanURI)
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }

    /// Generates an RFC 8216 HLS v7 VOD Media Playlist with dedicated per-segment loopback URLs
    /// backed by unthrottled `&range=` fetching, lookahead RAM prefetching, retries, and URL refresh.
    static func buildProxiedHLSPlaylist(
        port: UInt16,
        token: String,
        segments: [DashSegment]
    ) -> String {
        let maxDur = segments.map(\.duration).max() ?? 10.0
        let targetDuration = max(1, Int(ceil(maxDur)))

        var lines: [String] = []
        lines.reserveCapacity(segments.count * 2 + 10)
        lines.append("#EXTM3U")
        lines.append("#EXT-X-VERSION:7")
        lines.append("#EXT-X-TARGETDURATION:\(targetDuration)")
        lines.append("#EXT-X-MEDIA-SEQUENCE:0")
        lines.append("#EXT-X-PLAYLIST-TYPE:VOD")
        lines.append("#EXT-X-INDEPENDENT-SEGMENTS")
        lines.append("#EXT-X-MAP:URI=\"http://127.0.0.1:\(port)/init/\(token).mp4\"")

        for (idx, seg) in segments.enumerated() {
            let durStr = String(format: "%.6f", locale: posixLocale, seg.duration)
            lines.append("#EXTINF:\(durStr),")
            lines.append("http://127.0.0.1:\(port)/seg/\(token)/\(idx).m4s")
        }
        lines.append("#EXT-X-ENDLIST")
        return lines.joined(separator: "\n") + "\n"
    }
}

enum LocalHLSServerError: LocalizedError {
    case failedToBind(String)
    case invalidURL

    var errorDescription: String? {
        switch self {
        case .failedToBind(let detail): return "Không khởi động được bộ phát nội bộ: \(detail)"
        case .invalidURL: return "URL phát nhạc không hợp lệ."
        }
    }
}

/// Callback that resolves a fresh YouTube `itag 140` URL if Google drops or 403s the active stream mid-song.
typealias StreamURLRefresher = @Sendable () async throws -> (url: URL, userAgent: String)

/// Callback invoked once when YouTube refuses byte-range requests (HTTP 403/410) even after URL refresh.
typealias StreamRefusalHandler = @Sendable () -> Void

/// Per-track unthrottled `&range=` segment fetcher with 2-segment lookahead prefetch,
/// request deduplication, 4x retry backoff, and live URL refresh (modeled after Aeri Desktop `stream.rs`).
private actor OnlineDashProxySession {
    private var mediaURL: URL
    private var userAgent: String
    private let initOffset: Int64
    private let initLength: Int64
    private let segments: [DashSegment]
    private let urlRefresher: StreamURLRefresher?
    private let onStreamRefused: StreamRefusalHandler?

    private var initCache: Data?
    private var segCache: [Int: Data] = [:]
    private var segCacheOrder: [Int] = []
    private var inFlight: [Int: Task<Data, Error>] = [:]
    private var initTask: Task<Data, Error>?
    private var refreshCount: Int = 0
    private var didNotifyRefusal: Bool = false

    private let maxCachedSegments = 6
    private let urlSession: URLSession

    init(
        mediaURL: URL,
        userAgent: String,
        initOffset: Int64,
        initLength: Int64,
        segments: [DashSegment],
        urlRefresher: StreamURLRefresher?,
        onStreamRefused: StreamRefusalHandler? = nil
    ) {
        self.mediaURL = mediaURL
        self.userAgent = userAgent
        self.initOffset = initOffset
        self.initLength = initLength
        self.segments = segments
        self.urlRefresher = urlRefresher
        self.onStreamRefused = onStreamRefused

        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 14
        cfg.timeoutIntervalForResource = 45
        cfg.httpMaximumConnectionsPerHost = 4
        cfg.waitsForConnectivity = true
        self.urlSession = URLSession(configuration: cfg)
    }

    deinit {
        urlSession.finishTasksAndInvalidate()
    }

    func fetchInit() async throws -> Data {
        if let cached = initCache { return cached }
        if let existing = initTask { return try await existing.value }

        let task = Task<Data, Error> {
            let end = self.initOffset + self.initLength - 1
            return try await self.downloadRangeWithRetry(start: self.initOffset, end: end)
        }
        initTask = task
        do {
            let data = try await task.value
            initCache = data
            initTask = nil
            // Proactively warm segments 0 & 1 right as init is loaded!
            triggerPrefetch(after: -1)
            return data
        } catch {
            initTask = nil
            throw error
        }
    }

    func fetchSegment(index: Int) async throws -> Data {
        guard index >= 0, index < segments.count else {
            throw URLError(.fileDoesNotExist)
        }
        // Trigger 2-segment lookahead (~20 seconds ahead) so playback NEVER pauses mid-song!
        triggerPrefetch(after: index)

        if let cached = segCache[index] {
            return cached
        }
        return try await loadSegment(index: index)
    }

    private func triggerPrefetch(after index: Int) {
        for nextIdx in (index + 1)...(index + 2) {
            guard nextIdx >= 0, nextIdx < segments.count else { continue }
            if segCache[nextIdx] == nil && inFlight[nextIdx] == nil {
                Task { [weak self] in
                    _ = try? await self?.loadSegment(index: nextIdx)
                }
            }
        }
    }

    private func loadSegment(index: Int) async throws -> Data {
        if let cached = segCache[index] { return cached }
        if let existing = inFlight[index] { return try await existing.value }

        let seg = segments[index]
        let task = Task<Data, Error> {
            let end = seg.offset + seg.length - 1
            return try await self.downloadRangeWithRetry(start: seg.offset, end: end)
        }
        inFlight[index] = task
        do {
            let data = try await task.value
            inFlight.removeValue(forKey: index)
            storeSegment(index: index, data: data)
            return data
        } catch {
            inFlight.removeValue(forKey: index)
            throw error
        }
    }

    private func storeSegment(index: Int, data: Data) {
        segCache[index] = data
        segCacheOrder.removeAll { $0 == index }
        segCacheOrder.append(index)
        while segCacheOrder.count > maxCachedSegments {
            let evicted = segCacheOrder.removeFirst()
            segCache.removeValue(forKey: evicted)
        }
    }

    /// Uses YouTube's unthrottled `&range=start-end` query param (like Aeri Desktop `stream.rs`)
    /// with automatic retry backoff and live URL refresh on HTTP 403/410.
    private func downloadRangeWithRetry(start: Int64, end: Int64) async throws -> Data {
        var lastError: Error = URLError(.cannotLoadFromNetwork)
        let delaysNs: [UInt64] = [200_000_000, 500_000_000, 1_000_000_000, 1_500_000_000]

        for attempt in 0..<4 {
            let currentURL = mediaURL
            let currentUA = userAgent
            let rangedURL = Self.withRangeQuery(url: currentURL, start: start, end: end)

            var req = URLRequest(url: rangedURL)
            req.setValue(currentUA, forHTTPHeaderField: "User-Agent")
            // If URL is non-googlevideo fallback, also include standard Range header
            if rangedURL == currentURL {
                req.setValue("bytes=\(start)-\(end)", forHTTPHeaderField: "Range")
            }

            do {
                let (data, resp) = try await urlSession.data(for: req)
                if let http = resp as? HTTPURLResponse {
                    if (200...299).contains(http.statusCode) && !data.isEmpty {
                        return data
                    }
                    if http.statusCode == 403 || http.statusCode == 410 {
                        if refreshCount < 1, let refresher = urlRefresher {
                            refreshCount += 1
                            if let fresh = try? await refresher() {
                                mediaURL = fresh.url
                                userAgent = fresh.userAgent
                                continue
                            }
                        }
                        if !didNotifyRefusal {
                            didNotifyRefusal = true
                            onStreamRefused?()
                        }
                        throw URLError(.noPermissionsToReadFile)
                    }
                    lastError = URLError(.badServerResponse)
                } else if !data.isEmpty {
                    return data
                }
            } catch {
                lastError = error
            }

            if attempt < delaysNs.count - 1 {
                try? await Task.sleep(nanoseconds: delaysNs[attempt])
            }
        }
        throw lastError
    }

    private static func withRangeQuery(url: URL, start: Int64, end: Int64) -> URL {
        guard let host = url.host?.lowercased(), host.contains("googlevideo.com") else {
            return url
        }
        let raw = url.absoluteString
        let sep = raw.contains("?") ? "&" : "?"
        return URL(string: "\(raw)\(sep)range=\(start)-\(end)") ?? url
    }
}

/// Bulletproof in-process loopback HTTP/1.1 server (`127.0.0.1` ephemeral port) using Apple `Network.framework`.
/// - Graceful TCP shutdown (never sends abrupt TCP RST before CoreMedia finishes reading!)
/// - Online YouTube streams proxied via unthrottled `&range=` with 2-segment RAM prefetcher & live URL refresh
/// - Offline `.m4a` files served via local `FileHandle` 206 Partial Content (100% Airplane Mode)
final class LocalHLSServer: @unchecked Sendable {
    static let shared = LocalHLSServer()

    private let queue = DispatchQueue(label: "app.aerimusic.localhls", qos: .userInitiated)
    private var listener: NWListener?
    private var listeningPort: UInt16 = 0
    private var isListenerReady: Bool = false
    private var serverEpoch: Int = 0
    private var activeHealthCheck: Task<(epoch: Int, restarted: Bool), Never>?
    private let probeSession: URLSession

    private var playlists: [String: Data] = [:]
    private var localFiles: [String: URL] = [:]
    private var onlineSessions: [String: OnlineDashProxySession] = [:]
    private var tokenOrder: [String] = []
    private let maxCachedTokens = 16

    private init() {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 1.5
        cfg.timeoutIntervalForResource = 2.0
        cfg.waitsForConnectivity = false
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        self.probeSession = URLSession(configuration: cfg)
    }

    /// Current listener generation; increments every time the loopback listener (re)binds a port.
    func currentEpoch() -> Int {
        queue.sync { serverEpoch }
    }

    /// Verifies the loopback listener actually accepts TCP/HTTP traffic via `/ping`.
    /// If iOS reclaimed the listening socket while suspended, recycles the listener transparently.
    func ensureHealthy() async -> (epoch: Int, restarted: Bool) {
        let task: Task<(epoch: Int, restarted: Bool), Never> = queue.sync {
            if let existing = activeHealthCheck {
                return existing
            }
            let newTask = Task<(epoch: Int, restarted: Bool), Never> { [self] in
                defer {
                    self.queue.sync {
                        self.activeHealthCheck = nil
                    }
                }
                return await self.performHealthCheck()
            }
            activeHealthCheck = newTask
            return newTask
        }
        return await task.value
    }

    private func performHealthCheck() async -> (epoch: Int, restarted: Bool) {
        let snap: (port: UInt16, epoch: Int, ready: Bool) = queue.sync {
            (listeningPort, serverEpoch, isListenerReady && listener != nil)
        }

        if snap.ready && snap.port > 0,
           let probeURL = URL(string: "http://127.0.0.1:\(snap.port)/ping") {
            var req = URLRequest(url: probeURL)
            req.timeoutInterval = 1.5
            req.cachePolicy = .reloadIgnoringLocalAndRemoteCacheData
            if let (_, resp) = try? await probeSession.data(for: req),
               let http = resp as? HTTPURLResponse,
               http.statusCode == 200 {
                return (snap.epoch, false)
            }
        }

        let oldListener: NWListener? = queue.sync {
            guard self.serverEpoch == snap.epoch else { return nil }
            let old = self.listener
            self.listener = nil
            self.listeningPort = 0
            self.isListenerReady = false
            return old
        }
        oldListener?.cancel()

        _ = try? await ensureStarted()
        let latestEpoch = queue.sync { self.serverEpoch }
        return (latestEpoch, true)
    }

    private func ensureHealthyPort() async throws -> UInt16 {
        _ = await ensureHealthy()
        return try await ensureStarted()
    }

    /// Proactively ensures the loopback listener is alive (call when app returns to foreground).
    func warmUp() {
        Task { _ = await ensureHealthy() }
    }

    /// Registers an online YouTube `itag 140` stream through the unthrottled `&range=` prefetcher proxy.
    func registerOnlineDashStream(
        mediaURL: URL,
        userAgent: String,
        initOffset: Int64,
        initLength: Int64,
        segments: [DashSegment],
        urlRefresher: StreamURLRefresher? = nil,
        onStreamRefused: StreamRefusalHandler? = nil
    ) async throws -> URL {
        let port = try await ensureHealthyPort()
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let m3u8 = DashSidxParser.buildProxiedHLSPlaylist(port: port, token: token, segments: segments)
        let data = Data(m3u8.utf8)
        let session = OnlineDashProxySession(
            mediaURL: mediaURL,
            userAgent: userAgent,
            initOffset: initOffset,
            initLength: initLength,
            segments: segments,
            urlRefresher: urlRefresher,
            onStreamRefused: onStreamRefused
        )

        queue.sync {
            store(token: token, playlist: data, fileURL: nil, onlineSession: session)
        }

        // Kick off init + seg 0 + seg 1 pre-warming immediately while AVPlayer parses the .m3u8!
        Task { _ = try? await session.fetchInit() }

        guard let url = URL(string: "http://127.0.0.1:\(port)/hls/\(token).m3u8") else {
            throw LocalHLSServerError.invalidURL
        }
        return url
    }

    /// Registers a direct `.m3u8` playlist (used for tests / non-proxied manifests).
    func registerOnlinePlaylist(m3u8: String) async throws -> URL {
        let port = try await ensureHealthyPort()
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let data = Data(m3u8.utf8)

        queue.sync {
            store(token: token, playlist: data, fileURL: nil, onlineSession: nil)
        }

        guard let url = URL(string: "http://127.0.0.1:\(port)/hls/\(token).m3u8") else {
            throw LocalHLSServerError.invalidURL
        }
        return url
    }

    /// Registers an offline `ftypdash` `.m4a` file and returns a local HLS v7 `.m3u8` URL.
    func registerLocalDashFile(fileURL: URL, layout: LocalDashLayout) async throws -> URL {
        let port = try await ensureHealthyPort()
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let mediaURI = "http://127.0.0.1:\(port)/file/\(token).m4a"
        let m3u8 = DashSidxParser.buildHLSPlaylist(
            mediaURI: mediaURI,
            initOffset: layout.initOffset,
            initLength: layout.initLength,
            segments: layout.segments
        )
        let data = Data(m3u8.utf8)

        queue.sync {
            store(token: token, playlist: data, fileURL: fileURL, onlineSession: nil)
        }

        guard let url = URL(string: "http://127.0.0.1:\(port)/hls/\(token).m3u8") else {
            throw LocalHLSServerError.invalidURL
        }
        return url
    }

    func stop() {
        let oldListener: NWListener? = queue.sync {
            let old = listener
            listener = nil
            listeningPort = 0
            isListenerReady = false
            return old
        }
        oldListener?.cancel()
    }

    // MARK: - Cache Management

    private func store(token: String, playlist: Data, fileURL: URL?, onlineSession: OnlineDashProxySession?) {
        playlists[token] = playlist
        if let fileURL { localFiles[token] = fileURL }
        if let onlineSession { onlineSessions[token] = onlineSession }
        tokenOrder.append(token)
        while tokenOrder.count > maxCachedTokens {
            let evicted = tokenOrder.removeFirst()
            playlists.removeValue(forKey: evicted)
            localFiles.removeValue(forKey: evicted)
            onlineSessions.removeValue(forKey: evicted)
        }
    }

    // MARK: - Loopback Listener Lifecycle

    private func ensureStarted() async throws -> UInt16 {
        let existingPort: UInt16? = queue.sync {
            (isListenerReady && listeningPort > 0 && listener != nil) ? listeningPort : nil
        }
        if let existingPort { return existingPort }

        return try await withCheckedThrowingContinuation { continuation in
            queue.async { [weak self] in
                guard let self else {
                    continuation.resume(throwing: LocalHLSServerError.failedToBind("deallocated"))
                    return
                }
                if self.isListenerReady && self.listeningPort > 0 && self.listener != nil {
                    continuation.resume(returning: self.listeningPort)
                    return
                }

                let oldListener = self.listener
                self.listener = nil
                self.listeningPort = 0
                self.isListenerReady = false
                oldListener?.cancel()

                let params = NWParameters.tcp
                params.allowLocalEndpointReuse = true
                params.requiredLocalEndpoint = .hostPort(host: .ipv4(.loopback), port: .any)

                let newListener: NWListener
                do {
                    newListener = try NWListener(using: params)
                } catch {
                    continuation.resume(throwing: LocalHLSServerError.failedToBind(error.localizedDescription))
                    return
                }

                let gate = ContinuationGate(continuation)
                newListener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        if self.listener === newListener, let port = newListener.port?.rawValue, port > 0 {
                            self.serverEpoch += 1
                            self.listeningPort = port
                            self.isListenerReady = true
                            gate.resume(returning: port)
                        } else if self.listener !== newListener {
                            newListener.cancel()
                            gate.resume(throwing: LocalHLSServerError.failedToBind("superseded"))
                        }
                    case .failed(let err):
                        if self.listener === newListener {
                            self.isListenerReady = false
                            self.listeningPort = 0
                            self.listener = nil
                        }
                        newListener.cancel()
                        gate.resume(throwing: LocalHLSServerError.failedToBind(err.localizedDescription))
                    case .waiting(let err):
                        if self.listener === newListener {
                            self.isListenerReady = false
                            self.listeningPort = 0
                            self.listener = nil
                        }
                        newListener.cancel()
                        gate.resume(throwing: LocalHLSServerError.failedToBind("waiting: \(err.localizedDescription)"))
                    case .cancelled:
                        if self.listener === newListener {
                            self.isListenerReady = false
                            self.listeningPort = 0
                            self.listener = nil
                        }
                        gate.resume(throwing: LocalHLSServerError.failedToBind("cancelled"))
                    default:
                        break
                    }
                }

                newListener.newConnectionHandler = { [weak self] conn in
                    self?.handleConnection(conn)
                }

                self.listener = newListener
                newListener.start(queue: self.queue)
            }
        }
    }

    // MARK: - HTTP/1.1 Connection Handling (Graceful Shutdown, Zero RST!)

    private func handleConnection(_ conn: NWConnection) {
        conn.start(queue: queue)
        receiveHTTPHeaders(conn: conn, buffer: Data())
    }

    private func receiveHTTPHeaders(conn: NWConnection, buffer: Data) {
        conn.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [weak self] chunk, _, isComplete, error in
            guard let self else {
                conn.cancel()
                return
            }
            var acc = buffer
            if let chunk, !chunk.isEmpty {
                acc.append(chunk)
            }
            let delimiter = Data([13, 10, 13, 10])
            if let range = acc.range(of: delimiter) {
                let headerData = acc.subdata(in: 0..<range.lowerBound)
                self.dispatchHTTPRequest(headerData: headerData, conn: conn)
                return
            }
            if isComplete || error != nil || acc.count > 16_384 {
                conn.cancel()
                return
            }
            self.receiveHTTPHeaders(conn: conn, buffer: acc)
        }
    }

    private func dispatchHTTPRequest(headerData: Data, conn: NWConnection) {
        guard let headerText = String(data: headerData, encoding: .utf8),
              let requestLine = headerText.components(separatedBy: "\r\n").first else {
            sendSimple(conn: conn, status: "400 Bad Request", contentType: "text/plain", body: Data())
            return
        }
        let lines = headerText.components(separatedBy: "\r\n")
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else {
            sendSimple(conn: conn, status: "400 Bad Request", contentType: "text/plain", body: Data())
            return
        }
        let method = String(parts[0]).uppercased()
        let rawTarget = String(parts[1])
        let path = rawTarget.split(separator: "?").first.map(String.init) ?? rawTarget

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            if let colon = line.firstIndex(of: ":") {
                let k = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
                let v = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                headers[k] = v
            }
        }
        let isHead = (method == "HEAD")

        // Route 0: /ping (Fast health probe to detect iOS background socket reclamation)
        if path == "/ping" {
            sendSimple(conn: conn, status: "200 OK", contentType: "text/plain", body: Data("ok".utf8))
            return
        }

        // Route 1: /hls/<token>.m3u8
        if path.hasPrefix("/hls/") && path.hasSuffix(".m3u8") {
            let token = String(path.dropFirst("/hls/".count).dropLast(".m3u8".count))
            guard let m3u8Data = playlists[token] else {
                sendSimple(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data())
                return
            }
            sendBinaryResponse(
                conn: conn,
                contentType: "application/vnd.apple.mpegurl; charset=utf-8",
                body: m3u8Data,
                rangeHeader: nil,
                isHead: isHead
            )
            return
        }

        // Route 2: /init/<token>.mp4 (Online proxied init segment)
        if path.hasPrefix("/init/") && path.hasSuffix(".mp4") {
            let token = String(path.dropFirst("/init/".count).dropLast(".mp4".count))
            guard let session = onlineSessions[token] else {
                sendSimple(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data())
                return
            }
            let rangeHdr = headers["range"]
            Task { [weak self] in
                do {
                    let data = try await session.fetchInit()
                    self?.queue.async {
                        self?.sendBinaryResponse(conn: conn, contentType: "audio/mp4", body: data, rangeHeader: rangeHdr, isHead: isHead)
                    }
                } catch {
                    self?.queue.async {
                        self?.sendSimple(conn: conn, status: "502 Bad Gateway", contentType: "text/plain", body: Data())
                    }
                }
            }
            return
        }

        // Route 3: /seg/<token>/<idx>.m4s (Online proxied unthrottled + prefetched media segment)
        if path.hasPrefix("/seg/") && path.hasSuffix(".m4s") {
            let stripped = String(path.dropFirst("/seg/".count).dropLast(".m4s".count))
            let comps = stripped.split(separator: "/")
            guard comps.count == 2,
                  let idx = Int(comps[1]),
                  let session = onlineSessions[String(comps[0])] else {
                sendSimple(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data())
                return
            }
            let rangeHdr = headers["range"]
            Task { [weak self] in
                do {
                    let data = try await session.fetchSegment(index: idx)
                    self?.queue.async {
                        self?.sendBinaryResponse(conn: conn, contentType: "audio/mp4", body: data, rangeHeader: rangeHdr, isHead: isHead)
                    }
                } catch {
                    self?.queue.async {
                        self?.sendSimple(conn: conn, status: "502 Bad Gateway", contentType: "text/plain", body: Data())
                    }
                }
            }
            return
        }

        // Route 4: /file/<token>.m4a (Offline local byte-range streaming)
        if path.hasPrefix("/file/") && path.hasSuffix(".m4a") {
            let token = String(path.dropFirst("/file/".count).dropLast(".m4a".count))
            guard let fileURL = localFiles[token] else {
                sendSimple(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data())
                return
            }
            serveLocalFile(fileURL: fileURL, rangeHeader: headers["range"], isHead: isHead, conn: conn)
            return
        }

        sendSimple(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data())
    }

    private func sendBinaryResponse(
        conn: NWConnection,
        contentType: String,
        body: Data,
        rangeHeader: String?,
        isHead: Bool
    ) {
        let total = Int64(body.count)
        if let parsed = parseByteRange(rangeHeader: rangeHeader, totalSize: total) {
            guard parsed.valid else {
                let head = [
                    "HTTP/1.1 416 Range Not Satisfiable",
                    "Content-Range: bytes */\(total)",
                    "Content-Length: 0",
                    "Connection: close",
                    "",
                    ""
                ].joined(separator: "\r\n")
                sendFinalGraceful(conn: conn, data: Data(head.utf8))
                return
            }
            let len = parsed.end - parsed.start + 1
            let head = [
                "HTTP/1.1 206 Partial Content",
                "Content-Type: \(contentType)",
                "Accept-Ranges: bytes",
                "Content-Range: bytes \(parsed.start)-\(parsed.end)/\(total)",
                "Content-Length: \(len)",
                "Connection: close",
                "",
                ""
            ].joined(separator: "\r\n")
            var out = Data(head.utf8)
            if !isHead {
                out.append(body.subdata(in: Int(parsed.start)..<Int(parsed.end + 1)))
            }
            sendFinalGraceful(conn: conn, data: out)
            return
        }

        let head = [
            "HTTP/1.1 200 OK",
            "Content-Type: \(contentType)",
            "Accept-Ranges: bytes",
            "Content-Length: \(total)",
            "Cache-Control: no-cache",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        var out = Data(head.utf8)
        if !isHead { out.append(body) }
        sendFinalGraceful(conn: conn, data: out)
    }

    private func serveLocalFile(fileURL: URL, rangeHeader: String?, isHead: Bool, conn: NWConnection) {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: fileURL.path),
              let sizeNum = attrs[.size] as? NSNumber else {
            sendSimple(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data())
            return
        }
        let fileSize = sizeNum.int64Value
        guard fileSize > 0 else {
            sendSimple(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data())
            return
        }

        var start: Int64 = 0
        var end: Int64 = fileSize - 1
        var isPartial = false

        if let parsed = parseByteRange(rangeHeader: rangeHeader, totalSize: fileSize) {
            if !parsed.valid {
                let head = [
                    "HTTP/1.1 416 Range Not Satisfiable",
                    "Content-Range: bytes */\(fileSize)",
                    "Content-Length: 0",
                    "Connection: close",
                    "",
                    ""
                ].joined(separator: "\r\n")
                sendFinalGraceful(conn: conn, data: Data(head.utf8))
                return
            }
            start = parsed.start
            end = parsed.end
            isPartial = true
        }

        let length = end - start + 1
        var headerLines: [String] = [
            isPartial ? "HTTP/1.1 206 Partial Content" : "HTTP/1.1 200 OK",
            "Content-Type: audio/mp4",
            "Accept-Ranges: bytes",
            "Content-Length: \(length)",
            "Connection: close"
        ]
        if isPartial {
            headerLines.insert("Content-Range: bytes \(start)-\(end)/\(fileSize)", at: 3)
        }
        headerLines.append("")
        headerLines.append("")
        let headData = Data(headerLines.joined(separator: "\r\n").utf8)

        if isHead {
            sendFinalGraceful(conn: conn, data: headData)
            return
        }

        guard let fh = try? FileHandle(forReadingFrom: fileURL) else {
            sendSimple(conn: conn, status: "500 Internal Server Error", contentType: "text/plain", body: Data())
            return
        }

        do {
            try fh.seek(toOffset: UInt64(start))
        } catch {
            try? fh.close()
            sendSimple(conn: conn, status: "500 Internal Server Error", contentType: "text/plain", body: Data())
            return
        }

        conn.send(content: headData, completion: .contentProcessed { [weak self] err in
            guard let self, err == nil else {
                try? fh.close()
                conn.cancel()
                return
            }
            self.streamFileChunk(fh: fh, remaining: length, conn: conn)
        })
    }

    private func streamFileChunk(fh: FileHandle, remaining: Int64, conn: NWConnection) {
        if remaining <= 0 {
            try? fh.close()
            finishGracefully(conn: conn)
            return
        }
        let toRead = Int(min(remaining, 262_144))
        guard let data = try? fh.read(upToCount: toRead), !data.isEmpty else {
            try? fh.close()
            finishGracefully(conn: conn)
            return
        }
        let nextRemaining = remaining - Int64(data.count)
        let isLast = (nextRemaining <= 0)
        conn.send(
            content: data,
            contentContext: isLast ? .finalMessage : .defaultMessage,
            isComplete: isLast,
            completion: .contentProcessed { [weak self] err in
                if err != nil {
                    try? fh.close()
                    conn.cancel()
                    return
                }
                if isLast {
                    try? fh.close()
                    self?.drainAndClose(conn: conn)
                    return
                }
                self?.streamFileChunk(fh: fh, remaining: nextRemaining, conn: conn)
            }
        )
    }

    private func parseByteRange(rangeHeader: String?, totalSize: Int64) -> (valid: Bool, start: Int64, end: Int64)? {
        guard let rangeHeader, rangeHeader.lowercased().hasPrefix("bytes=") else { return nil }
        let spec = String(rangeHeader.dropFirst("bytes=".count)).split(separator: ",").first.map(String.init) ?? ""
        let bounds = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
        guard bounds.count == 2 else { return nil }

        var start: Int64 = 0
        var end: Int64 = totalSize - 1
        if bounds[0].isEmpty, let suffix = Int64(bounds[1]), suffix > 0 {
            start = max(0, totalSize - suffix)
            end = totalSize - 1
        } else if let s = Int64(bounds[0]) {
            start = s
            if bounds[1].isEmpty {
                end = totalSize - 1
            } else if let e = Int64(bounds[1]) {
                end = min(totalSize - 1, e)
            } else {
                end = totalSize - 1
            }
        } else {
            return nil
        }

        let valid = (start >= 0 && start < totalSize && start <= end)
        return (valid, start, end)
    }

    private func sendSimple(conn: NWConnection, status: String, contentType: String, body: Data) {
        let head = [
            "HTTP/1.1 \(status)",
            "Content-Type: \(contentType)",
            "Content-Length: \(body.count)",
            "Connection: close",
            "",
            ""
        ].joined(separator: "\r\n")
        var out = Data(head.utf8)
        out.append(body)
        sendFinalGraceful(conn: conn, data: out)
    }

    /// Sends complete HTTP response with TCP FIN (`finalMessage`) and waits for peer close
    /// instead of calling `conn.cancel()` immediately (which caused TCP RST / `CannotConnectToHost` on iOS!).
    private func sendFinalGraceful(conn: NWConnection, data: Data) {
        conn.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] err in
            if err != nil {
                conn.cancel()
                return
            }
            self?.drainAndClose(conn: conn)
        })
    }

    private func finishGracefully(conn: NWConnection) {
        conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { [weak self] err in
            if err != nil {
                conn.cancel()
                return
            }
            self?.drainAndClose(conn: conn)
        })
    }

    private func drainAndClose(conn: NWConnection) {
        // Wait for peer FIN (or clean 2s fallback timeout) so CoreMedia never receives a premature TCP RST
        let closeWork = DispatchWorkItem {
            conn.cancel()
        }
        queue.asyncAfter(deadline: .now() + 2.0, execute: closeWork)
        conn.receive(minimumIncompleteLength: 1, maximumLength: 1024) { _, _, isComplete, error in
            if isComplete || error != nil {
                closeWork.cancel()
                conn.cancel()
            }
        }
    }
}

private final class ContinuationGate<T>: @unchecked Sendable {
    private var continuation: CheckedContinuation<T, Error>?

    init(_ continuation: CheckedContinuation<T, Error>) {
        self.continuation = continuation
    }

    func resume(returning value: T) {
        guard let c = continuation else { return }
        continuation = nil
        c.resume(returning: value)
    }

    func resume(throwing error: Error) {
        guard let c = continuation else { return }
        continuation = nil
        c.resume(throwing: error)
    }
}
