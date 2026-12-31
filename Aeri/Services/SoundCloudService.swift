import Foundation

enum SoundCloudError: LocalizedError {
    case clientUnavailable
    case trackNotFound
    case streamUnavailable

    var errorDescription: String? {
        switch self {
        case .clientUnavailable: return "Không thể kết nối tới SoundCloud lúc này."
        case .trackNotFound: return "Không tìm thấy bài hát trên SoundCloud."
        case .streamUnavailable: return "Bài hát này trên SoundCloud chưa hỗ trợ phát trực tuyến."
        }
    }
}

/// Native anonymous SoundCloud v2 Search, Related Radio & HLS/Progressive stream resolver.
/// Automatically discovers & refreshes public `client_id` tokens from SoundCloud web bundles.
actor SoundCloudService {
    static let shared = SoundCloudService()

    private let webUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
    private var clientId: String?
    private var clientIdFetchedAt: Date = .distantPast

    private struct SCStreamMeta {
        let transcodingURL: URL
        let trackAuthorization: String?
        let durationMs: Int64?
    }
    private var streamMetaCache: [String: SCStreamMeta] = [:]

    // MARK: - Public Client ID Auto-Discovery

    private func ensureClientId(forceRefresh: Bool = false) async throws -> String {
        if !forceRefresh, let cid = clientId, !cid.isEmpty,
           Date().timeIntervalSince(clientIdFetchedAt) < 12 * 3600 {
            return cid
        }
        guard let homeURL = URL(string: "https://soundcloud.com") else {
            throw SoundCloudError.clientUnavailable
        }
        var homeReq = URLRequest(url: homeURL)
        homeReq.timeoutInterval = 10
        homeReq.setValue(webUA, forHTTPHeaderField: "User-Agent")
        guard let (homeData, _) = try? await URLSession.shared.data(for: homeReq),
              let html = String(data: homeData, encoding: .utf8) else {
            throw SoundCloudError.clientUnavailable
        }

        let bundlePattern = "https://a-v2\\.sndcdn\\.com/assets/[^\"'\\s]+\\.js"
        guard let bundleRegex = try? NSRegularExpression(pattern: bundlePattern),
              let cidRegex = try? NSRegularExpression(pattern: "client_id:\"([a-zA-Z0-9]{20,40})\"") else {
            throw SoundCloudError.clientUnavailable
        }

        let htmlNS = html as NSString
        let matches = bundleRegex.matches(in: html, range: NSRange(location: 0, length: htmlNS.length))
        let scriptURLs = matches.map { htmlNS.substring(with: $0.range) }

        for sUrl in scriptURLs.suffix(8).reversed() {
            guard let url = URL(string: sUrl) else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 8
            req.setValue(webUA, forHTTPHeaderField: "User-Agent")
            guard let (jsData, _) = try? await URLSession.shared.data(for: req),
                  let js = String(data: jsData, encoding: .utf8) else { continue }
            let jsNS = js as NSString
            if let m = cidRegex.firstMatch(in: js, range: NSRange(location: 0, length: jsNS.length)),
               m.numberOfRanges >= 2 {
                let found = jsNS.substring(with: m.range(at: 1))
                if !found.isEmpty {
                    clientId = found
                    clientIdFetchedAt = Date()
                    return found
                }
            }
        }
        throw SoundCloudError.clientUnavailable
    }

    // MARK: - Search & Related Radio

    func searchTracks(query: String, limit: Int = 25) async throws -> [Track] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }

        for attempt in 0..<2 {
            let cid = try await ensureClientId(forceRefresh: attempt > 0)
            var comps = URLComponents(string: "https://api-v2.soundcloud.com/search/tracks")
            comps?.queryItems = [
                URLQueryItem(name: "q", value: q),
                URLQueryItem(name: "client_id", value: cid),
                URLQueryItem(name: "limit", value: String(limit)),
            ]
            guard let url = comps?.url else { continue }
            var req = URLRequest(url: url)
            req.timeoutInterval = 10
            req.setValue(webUA, forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse {
                if (http.statusCode == 401 || http.statusCode == 403) && attempt == 0 {
                    continue
                }
                guard (200...299).contains(http.statusCode) else {
                    throw SoundCloudError.clientUnavailable
                }
            }
            return parseCollectionJSON(data)
        }
        throw SoundCloudError.clientUnavailable
    }

    func fetchRelated(trackId: String, limit: Int = 15) async -> [Track] {
        let scId = trackId.hasPrefix("sc:") ? String(trackId.dropFirst(3)) : trackId
        guard !scId.isEmpty, let cid = try? await ensureClientId() else { return [] }
        var comps = URLComponents(string: "https://api-v2.soundcloud.com/tracks/\(scId)/related")
        comps?.queryItems = [
            URLQueryItem(name: "client_id", value: cid),
            URLQueryItem(name: "limit", value: String(limit)),
        ]
        guard let url = comps?.url else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        req.setValue(webUA, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode) else {
            return []
        }
        return parseCollectionJSON(data)
    }

    // MARK: - Stream Resolution

    func resolveAudioStream(trackId: String, forceRefresh: Bool = false) async throws -> ResolvedStream {
        let scId = trackId.hasPrefix("sc:") ? String(trackId.dropFirst(3)) : trackId
        guard !scId.isEmpty else { throw SoundCloudError.trackNotFound }

        var cid = try await ensureClientId(forceRefresh: forceRefresh)
        if forceRefresh || streamMetaCache[scId] == nil {
            for attempt in 0..<2 {
                if attempt > 0 { cid = try await ensureClientId(forceRefresh: true) }
                guard let infoURL = URL(string: "https://api-v2.soundcloud.com/tracks/\(scId)?client_id=\(cid)") else { continue }
                var req = URLRequest(url: infoURL)
                req.timeoutInterval = 10
                req.setValue(webUA, forHTTPHeaderField: "User-Agent")
                let (data, resp) = try await URLSession.shared.data(for: req)
                if let http = resp as? HTTPURLResponse, (http.statusCode == 401 || http.statusCode == 403), attempt == 0 {
                    continue
                }
                if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                    _ = parseTrackObject(obj)
                    break
                }
            }
        }

        guard let meta = streamMetaCache[scId] else {
            throw SoundCloudError.streamUnavailable
        }

        for attempt in 0..<2 {
            if attempt > 0 { cid = try await ensureClientId(forceRefresh: true) }
            var comps = URLComponents(url: meta.transcodingURL, resolvingAgainstBaseURL: false)
            var qItems = comps?.queryItems ?? []
            qItems.append(URLQueryItem(name: "client_id", value: cid))
            if let auth = meta.trackAuthorization, !auth.isEmpty {
                qItems.append(URLQueryItem(name: "track_authorization", value: auth))
            }
            comps?.queryItems = qItems
            guard let resolveURL = comps?.url else { continue }

            var req = URLRequest(url: resolveURL)
            req.timeoutInterval = 10
            req.setValue(webUA, forHTTPHeaderField: "User-Agent")
            let (data, resp) = try await URLSession.shared.data(for: req)
            if let http = resp as? HTTPURLResponse, (http.statusCode == 401 || http.statusCode == 403), attempt == 0 {
                continue
            }
            guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let rawStream = obj["url"] as? String,
                  let streamURL = URL(string: rawStream) else {
                continue
            }
            return ResolvedStream(
                url: streamURL,
                userAgent: webUA,
                bitrate: 160_000,
                expiresAt: Date().addingTimeInterval(25 * 60),
                initRange: nil,
                indexRange: nil,
                contentLength: nil,
                durationMs: meta.durationMs,
                loudnessDb: nil,
                isNativeHLS: true
            )
        }
        throw SoundCloudError.streamUnavailable
    }

    // MARK: - Parsers

    private func parseCollectionJSON(_ data: Data) -> [Track] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let collection = obj["collection"] as? [[String: Any]] else {
            return []
        }
        var tracks: [Track] = []
        var seen = Set<String>()
        for item in collection {
            if let t = parseTrackObject(item), seen.insert(t.id).inserted {
                tracks.append(t)
            }
        }
        return tracks
    }

    private func parseTrackObject(_ item: [String: Any]) -> Track? {
        guard let rawId = (item["id"] as? NSNumber)?.int64Value,
              let title = (item["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !title.isEmpty else {
            return nil
        }

        let scId = String(rawId)
        let transcodings = ((item["media"] as? [String: Any])?["transcodings"] as? [[String: Any]]) ?? []
        guard let bestTranscoding = pickBestTranscoding(transcodings),
              let tcURLStr = bestTranscoding["url"] as? String,
              let tcURL = URL(string: tcURLStr) else {
            return nil
        }

        let durMs = (item["duration"] as? NSNumber)?.int64Value
        let auth = item["track_authorization"] as? String
        streamMetaCache[scId] = SCStreamMeta(
            transcodingURL: tcURL,
            trackAuthorization: auth,
            durationMs: durMs
        )

        let artistName = ((item["user"] as? [String: Any])?["username"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let artists = (artistName?.isEmpty == false) ? [ArtistLink(name: artistName!, id: nil)] : []

        var thumbs: [Thumb] = []
        if let rawArt = (item["artwork_url"] as? String) ?? ((item["user"] as? [String: Any])?["avatar_url"] as? String),
           !rawArt.isEmpty {
            let hd = Track.upgradeArtworkURL(rawArt, px: 500)
            thumbs.append(Thumb(url: hd, width: 500, height: 500))
            if hd != rawArt {
                thumbs.append(Thumb(url: rawArt, width: 100, height: 100))
            }
        }

        return Track(
            id: "sc:\(scId)",
            title: title,
            artists: artists,
            album: nil,
            duration: durMs.map { Int($0 / 1000) },
            thumbs: thumbs,
            explicit: false
        )
    }

    private func pickBestTranscoding(_ list: [[String: Any]]) -> [String: Any]? {
        let nonSnipped = list.filter { ($0["snipped"] as? Bool) != true }
        let pool = nonSnipped.isEmpty ? list : nonSnipped
        guard !pool.isEmpty else { return nil }

        let ranked = pool.sorted { a, b in
            transcodingScore(a) > transcodingScore(b)
        }
        return ranked.first
    }

    private func transcodingScore(_ tc: [String: Any]) -> Int {
        let fmt = tc["format"] as? [String: Any]
        let proto = (fmt?["protocol"] as? String)?.lowercased() ?? ""
        let mime = (fmt?["mime_type"] as? String)?.lowercased() ?? ""
        if proto == "hls" && mime.contains("mp4a") { return 4 }
        if proto == "hls" && mime.contains("mpeg") { return 3 }
        if proto == "progressive" { return 2 }
        if proto == "hls" { return 1 }
        return 0
    }
}
