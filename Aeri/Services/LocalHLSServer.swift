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
/// Allows iOS 17/18/26 `AVPlayer` (CoreMedia) to natively hardware-decode YouTube `itag 140` (`ftypdash`)
/// both online (direct HTTPS byte-range streaming) and offline (local `FileHandle` byte-range serving).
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
    /// - Parameters:
    ///   - data: Raw bytes of the `sidx` box (starting at box size + `"sidx"`).
    ///   - sidxEndOffset: Inclusive byte offset of the last byte of the `sidx` box in the media file.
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

    /// Inspects the top-level ISO BMFF boxes of a local `.m4a` file.
    /// Returns a `LocalDashLayout` if the file is a fragmented DASH file (`sidx` present),
    /// or `nil` if it is a standard progressive `.m4a` that `AVPlayer` can open directly.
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
                    // Reached media fragments without seeing `sidx`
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

    /// Generates an RFC 8216 HLS v7 VOD Media Playlist wrapping an fMP4 init segment + `sidx` byte ranges.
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

/// Lightweight in-process loopback HTTP/1.1 server (`127.0.0.1` ephemeral port) using Apple `Network.framework`.
/// Serves RFC 8216 HLS v7 `.m3u8` manifests (for online YouTube `itag 140` & offline downloaded `.m4a`)
/// plus standard `206 Partial Content` byte-range reads for offline `.m4a` files in Airplane Mode.
final class LocalHLSServer: @unchecked Sendable {
    static let shared = LocalHLSServer()

    private let queue = DispatchQueue(label: "app.aerimusic.localhls", qos: .userInitiated)
    private var listener: NWListener?
    private var listeningPort: UInt16 = 0
    private var isListenerReady: Bool = false

    private var playlists: [String: Data] = [:]
    private var localFiles: [String: URL] = [:]
    private var tokenOrder: [String] = []
    private let maxCachedTokens = 24

    private init() {}

    /// Registers an online `.m3u8` playlist and returns its local `http://127.0.0.1:<port>/hls/<token>.m3u8` URL.
    func registerOnlinePlaylist(m3u8: String) async throws -> URL {
        let port = try await ensureStarted()
        let token = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let data = Data(m3u8.utf8)

        queue.sync {
            store(token: token, playlist: data, fileURL: nil)
        }

        guard let url = URL(string: "http://127.0.0.1:\(port)/hls/\(token).m3u8") else {
            throw LocalHLSServerError.invalidURL
        }
        return url
    }

    /// Registers an offline `ftypdash` `.m4a` file and returns a local HLS v7 `.m3u8` URL pointing to loopback byte-ranges.
    func registerLocalDashFile(fileURL: URL, layout: LocalDashLayout) async throws -> URL {
        let port = try await ensureStarted()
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
            store(token: token, playlist: data, fileURL: fileURL)
        }

        guard let url = URL(string: "http://127.0.0.1:\(port)/hls/\(token).m3u8") else {
            throw LocalHLSServerError.invalidURL
        }
        return url
    }

    /// Shuts down the loopback listener (primarily for tests/cleanup).
    func stop() {
        queue.sync {
            listener?.cancel()
            listener = nil
            listeningPort = 0
            isListenerReady = false
        }
    }

    // MARK: - Cache Management

    private func store(token: String, playlist: Data, fileURL: URL?) {
        playlists[token] = playlist
        if let fileURL { localFiles[token] = fileURL }
        tokenOrder.append(token)
        while tokenOrder.count > maxCachedTokens {
            let evicted = tokenOrder.removeFirst()
            playlists.removeValue(forKey: evicted)
            localFiles.removeValue(forKey: evicted)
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

                self.listener?.cancel()
                self.listener = nil
                self.listeningPort = 0
                self.isListenerReady = false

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
                        if let port = newListener.port?.rawValue, port > 0 {
                            self.listeningPort = port
                            self.isListenerReady = true
                            gate.resume(returning: port)
                        }
                    case .failed(let err):
                        self.isListenerReady = false
                        self.listeningPort = 0
                        gate.resume(throwing: LocalHLSServerError.failedToBind(err.localizedDescription))
                    case .cancelled:
                        self.isListenerReady = false
                        self.listeningPort = 0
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

    // MARK: - HTTP/1.1 Connection Handling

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
            let delimiter = Data([13, 10, 13, 10]) // \r\n\r\n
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
        guard let headerText = String(data: headerData, encoding: .utf8) else {
            sendSimple(conn: conn, status: "400 Bad Request", contentType: "text/plain", body: Data())
            return
        }
        let lines = headerText.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else {
            sendSimple(conn: conn, status: "400 Bad Request", contentType: "text/plain", body: Data())
            return
        }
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

        // Route 1: /hls/<token>.m3u8
        if path.hasPrefix("/hls/") && path.hasSuffix(".m3u8") {
            let token = String(path.dropFirst("/hls/".count).dropLast(".m3u8".count))
            guard let m3u8Data = playlists[token] else {
                sendSimple(conn: conn, status: "404 Not Found", contentType: "text/plain", body: Data())
                return
            }
            let head = [
                "HTTP/1.1 200 OK",
                "Content-Type: application/vnd.apple.mpegurl; charset=utf-8",
                "Content-Length: \(m3u8Data.count)",
                "Cache-Control: no-cache",
                "Connection: close",
                "",
                ""
            ].joined(separator: "\r\n")
            var out = Data(head.utf8)
            if !isHead { out.append(m3u8Data) }
            sendFinal(conn: conn, data: out)
            return
        }

        // Route 2: /file/<token>.m4a (Offline local byte-range streaming)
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

        if let rangeHeader, rangeHeader.lowercased().hasPrefix("bytes=") {
            let spec = String(rangeHeader.dropFirst("bytes=".count)).split(separator: ",").first.map(String.init) ?? ""
            let bounds = spec.split(separator: "-", omittingEmptySubsequences: false).map(String.init)
            if bounds.count == 2 {
                if bounds[0].isEmpty, let suffix = Int64(bounds[1]), suffix > 0 {
                    start = max(0, fileSize - suffix)
                    end = fileSize - 1
                    isPartial = true
                } else if let s = Int64(bounds[0]) {
                    start = s
                    if bounds[1].isEmpty {
                        end = fileSize - 1
                    } else if let e = Int64(bounds[1]) {
                        end = min(fileSize - 1, e)
                    } else {
                        end = fileSize - 1
                    }
                    isPartial = true
                }
            }
            if isPartial && (start < 0 || start >= fileSize || start > end) {
                let head = [
                    "HTTP/1.1 416 Range Not Satisfiable",
                    "Content-Range: bytes */\(fileSize)",
                    "Content-Length: 0",
                    "Connection: close",
                    "",
                    ""
                ].joined(separator: "\r\n")
                sendFinal(conn: conn, data: Data(head.utf8))
                return
            }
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
            sendFinal(conn: conn, data: headData)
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

        // Send headers first, then stream file body in 256 KB chunks so memory usage stays minimal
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
            conn.send(content: nil, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
                conn.cancel()
            })
            return
        }
        let toRead = Int(min(remaining, 262_144))
        guard let data = try? fh.read(upToCount: toRead), !data.isEmpty else {
            try? fh.close()
            conn.cancel()
            return
        }
        let nextRemaining = remaining - Int64(data.count)
        let isLast = (nextRemaining <= 0)
        conn.send(
            content: data,
            contentContext: isLast ? .finalMessage : .defaultMessage,
            isComplete: isLast,
            completion: .contentProcessed { [weak self] err in
                if err != nil || isLast {
                    try? fh.close()
                    conn.cancel()
                    return
                }
                self?.streamFileChunk(fh: fh, remaining: nextRemaining, conn: conn)
            }
        )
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
        sendFinal(conn: conn, data: out)
    }

    private func sendFinal(conn: NWConnection, data: Data) {
        conn.send(content: data, contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in
            conn.cancel()
        })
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
