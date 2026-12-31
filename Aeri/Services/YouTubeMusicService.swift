import Foundation
import CryptoKit

enum YouTubeMusicError: LocalizedError {
    case invalidVideoId
    case httpError(Int)
    case noPlayableStream
    case parseFailed

    var errorDescription: String? {
        switch self {
        case .invalidVideoId: return "Mã bài hát không hợp lệ."
        case .httpError(let code): return "Lỗi YouTube Music (HTTP \(code))."
        case .noPlayableStream: return "Không lấy được luồng âm thanh cho bài hát này (có thể cần đăng nhập Google)."
        case .parseFailed: return "Không đọc được dữ liệu từ YouTube Music."
        }
    }
}

struct YouTubeAuthSession: Codable, Sendable {
    let cookieHeader: String
    let sapisid: String
    let accountName: String?
}

struct ByteRange: Sendable, Equatable {
    let start: Int64
    let end: Int64
    var length: Int64 { max(0, end - start + 1) }
}

struct ResolvedStream: Sendable {
    let url: URL
    let userAgent: String
    let bitrate: Int
    let expiresAt: Date
    let initRange: ByteRange?
    let indexRange: ByteRange?
    let contentLength: Int64?
    let durationMs: Int64?
    let isNativeHLS: Bool
}

/// Standalone YouTube Music InnerTube client running directly on iPhone (no PC required).
/// Supports optional Google Sign-In (`SAPISIDHASH`) to access private playlists & Liked Music.
actor YouTubeMusicService {
    static let shared = YouTubeMusicService()

    private static let authKey = "aeri_ytm_auth_session_v1"
    private let webUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/133.0.0.0 Safari/537.36"
    private let iosUA = "com.google.ios.youtube/20.10.4 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X)"
    private let origin = "https://music.youtube.com"

    private var authSession: YouTubeAuthSession?
    private var streamCache: [String: ResolvedStream] = [:]

    init() {
        self.authSession = KeychainStore.loadCodable(YouTubeAuthSession.self, forKey: Self.authKey)
    }

    func currentSession() -> YouTubeAuthSession? {
        authSession
    }

    func isSignedIn() -> Bool {
        authSession != nil
    }

    func saveSession(_ session: YouTubeAuthSession) {
        authSession = session
        streamCache.removeAll()
        _ = KeychainStore.saveCodable(session, forKey: Self.authKey)
    }

    func signOut() {
        authSession = nil
        streamCache.removeAll()
        KeychainStore.delete(forKey: Self.authKey)
    }

    // MARK: - SAPISIDHASH Auth Header

    private func sapisidAuthHeader(sapisid: String) -> String {
        let ts = Int(Date().timeIntervalSince1970)
        let raw = "\(ts) \(sapisid) \(origin)"
        let digest = Insecure.SHA1.hash(data: Data(raw.utf8))
        let hex = digest.map { String(format: "%02x", $0) }.joined()
        return "SAPISIDHASH \(ts)_\(hex)"
    }

    // MARK: - InnerTube WEB_REMIX Request

    private func ytmPost(endpoint: String, body: [String: Any], authenticated: Bool = true) async throws -> [String: Any] {
        guard let url = URL(string: "https://music.youtube.com/youtubei/v1/\(endpoint)?prettyPrint=false") else {
            throw YouTubeMusicError.parseFailed
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(origin, forHTTPHeaderField: "Origin")
        req.setValue("\(origin)/", forHTTPHeaderField: "Referer")
        req.setValue(webUA, forHTTPHeaderField: "User-Agent")
        req.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue("1.20251201.03.00", forHTTPHeaderField: "X-YouTube-Client-Version")

        if authenticated, let session = authSession {
            req.setValue(session.cookieHeader, forHTTPHeaderField: "Cookie")
            req.setValue(sapisidAuthHeader(sapisid: session.sapisid), forHTTPHeaderField: "Authorization")
            req.setValue("0", forHTTPHeaderField: "X-Goog-AuthUser")
        }

        var fullBody = body
        fullBody["context"] = [
            "client": [
                "clientName": "WEB_REMIX",
                "clientVersion": "1.20251201.03.00",
                "hl": "vi",
                "gl": "VN",
            ]
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: fullBody)

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw YouTubeMusicError.httpError(http.statusCode)
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw YouTubeMusicError.parseFailed
        }
        return obj
    }

    // MARK: - Home & Library

    func fetchHome() async throws -> (quickPicks: [Track], playlists: [PlaylistSummary]) {
        let json = try await ytmPost(endpoint: "browse", body: ["browseId": "FEmusic_home"])
        var tracks: [Track] = []
        var playlists: [PlaylistSummary] = []
        var seenTracks = Set<String>()
        var seenPlaylists = Set<String>()

        let tabs = (((json["contents"] as? [String: Any])?["singleColumnBrowseResultsRenderer"] as? [String: Any])?["tabs"] as? [[String: Any]]) ?? []
        let sections = ((((tabs.first?["tabRenderer"] as? [String: Any])?["content"] as? [String: Any])?["sectionListRenderer"] as? [String: Any])?["contents"] as? [[String: Any]]) ?? []

        for sec in sections {
            if let shelf = sec["musicCarouselShelfRenderer"] as? [String: Any],
               let contents = shelf["contents"] as? [[String: Any]] {
                for item in contents {
                    if let parsed = parseResponsiveItem(item), seenTracks.insert(parsed.id).inserted {
                        tracks.append(parsed)
                    } else if let card = parseTwoRowItem(item), seenPlaylists.insert(card.id).inserted {
                        playlists.append(card)
                    }
                }
            }
            if let shelf = sec["musicShelfRenderer"] as? [String: Any],
               let contents = shelf["contents"] as? [[String: Any]] {
                for item in contents {
                    if let parsed = parseResponsiveItem(item), seenTracks.insert(parsed.id).inserted {
                        tracks.append(parsed)
                    }
                }
            }
        }
        return (Array(tracks.prefix(24)), Array(playlists.prefix(16)))
    }

    func fetchLibraryPlaylists() async throws -> [PlaylistSummary] {
        guard authSession != nil else { return [] }
        let json = try await ytmPost(endpoint: "browse", body: ["browseId": "FEmusic_liked_playlists"])
        var result: [PlaylistSummary] = [
            PlaylistSummary(
                id: "LM",
                title: "Nhạc đã thích",
                subtitle: "Playlist tự động từ tài khoản Google",
                coverURL: "https://www.gstatic.com/youtube/media/ytm/images/pbg/liked-songs-delhi-576.png",
                isAlbum: false
            )
        ]
        var seen = Set<String>(["LM"])

        let tabs = (((json["contents"] as? [String: Any])?["singleColumnBrowseResultsRenderer"] as? [String: Any])?["tabs"] as? [[String: Any]]) ?? []
        let sections = ((((tabs.first?["tabRenderer"] as? [String: Any])?["content"] as? [String: Any])?["sectionListRenderer"] as? [String: Any])?["contents"] as? [[String: Any]]) ?? []

        for sec in sections {
            if let grid = sec["gridRenderer"] as? [String: Any],
               let items = grid["items"] as? [[String: Any]] {
                for item in items {
                    if let pl = parseTwoRowItem(item), seen.insert(pl.id).inserted {
                        result.append(pl)
                    }
                }
            }
        }
        return result
    }

    // MARK: - Search

    enum SearchFilter: String, CaseIterable, Identifiable {
        case songs = "songs"
        case playlists = "playlists"
        case albums = "albums"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .songs: return "Bài hát"
            case .playlists: return "Playlist"
            case .albums: return "Album"
            }
        }

        var params: String {
            switch self {
            case .songs: return "EgWKAQIIAWoMEAMQBBAJEAoQBRAV"
            case .playlists: return "EgeKAQQoAEABagoQAxAEEAkQChAFEBU="
            case .albums: return "EgWKAQIYAWoMEAMQBBAJEAoQBRAV"
            }
        }
    }

    func search(query: String, filter: SearchFilter) async throws -> (songs: [Track], playlists: [PlaylistSummary]) {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return ([], []) }
        let json = try await ytmPost(endpoint: "search", body: ["query": q, "params": filter.params])

        let tabs = (((json["contents"] as? [String: Any])?["tabbedSearchResultsRenderer"] as? [String: Any])?["tabs"] as? [[String: Any]]) ?? []
        let sections = ((((tabs.first?["tabRenderer"] as? [String: Any])?["content"] as? [String: Any])?["sectionListRenderer"] as? [String: Any])?["contents"] as? [[String: Any]]) ?? []

        var songs: [Track] = []
        var playlists: [PlaylistSummary] = []
        var seenSongs = Set<String>()
        var seenPl = Set<String>()

        for sec in sections {
            guard let shelf = sec["musicShelfRenderer"] as? [String: Any],
                  let contents = shelf["contents"] as? [[String: Any]] else { continue }
            for item in contents {
                if filter == .songs {
                    if let t = parseResponsiveItem(item), seenSongs.insert(t.id).inserted {
                        songs.append(t)
                    }
                } else {
                    if let p = parseResponsivePlaylistItem(item), seenPl.insert(p.id).inserted {
                        playlists.append(p)
                    }
                }
            }
        }
        return (songs, playlists)
    }

    // MARK: - Browse Playlist / Album

    func browsePlaylistOrAlbum(rawId: String) async throws -> PlaylistDetail {
        var browseId = rawId.trimmingCharacters(in: .whitespacesAndNewlines)
        if browseId.hasPrefix("PL") || browseId.hasPrefix("OLAK") || browseId.hasPrefix("RDCLAK") || browseId == "LM" {
            browseId = "VL\(browseId)"
        }
        let json = try await ytmPost(endpoint: "browse", body: ["browseId": browseId])

        let twoCol = (json["contents"] as? [String: Any])?["twoColumnBrowseResultsRenderer"] as? [String: Any]
        let primaryTabs = (twoCol?["tabs"] as? [[String: Any]]) ?? []
        let primarySec = ((((primaryTabs.first?["tabRenderer"] as? [String: Any])?["content"] as? [String: Any])?["sectionListRenderer"] as? [String: Any])?["contents"] as? [[String: Any]]) ?? []
        let headerNode = (primarySec.first?["musicResponsiveHeaderRenderer"] as? [String: Any])
            ?? ((json["header"] as? [String: Any])?["musicDetailHeaderRenderer"] as? [String: Any])
            ?? (((json["header"] as? [String: Any])?["musicEditablePlaylistDetailHeaderRenderer"] as? [String: Any])?["header"] as? [String: Any])?["musicDetailHeaderRenderer"] as? [String: Any]

        let title = runsText(headerNode?["title"]) ?? "Playlist"
        let subtitle = runsText(headerNode?["subtitle"]) ?? runsText(headerNode?["secondSubtitle"]) ?? ""
        let headerThumbs = extractThumbs(from: headerNode)

        let secondarySections = (((twoCol?["secondaryContents"] as? [String: Any])?["sectionListRenderer"] as? [String: Any])?["contents"] as? [[String: Any]])
            ?? (((((json["contents"] as? [String: Any])?["singleColumnBrowseResultsRenderer"] as? [String: Any])?["tabs"] as? [[String: Any]])?.first?["tabRenderer"] as? [String: Any])?["content"] as? [String: Any]).flatMap { ($0["sectionListRenderer"] as? [String: Any])?["contents"] as? [[String: Any]] }
            ?? []

        var tracks: [Track] = []
        var seen = Set<String>()

        for sec in secondarySections {
            let shelf = (sec["musicPlaylistShelfRenderer"] as? [String: Any]) ?? (sec["musicShelfRenderer"] as? [String: Any])
            guard let contents = shelf?["contents"] as? [[String: Any]] else { continue }
            for item in contents {
                if let t = parseResponsiveItem(item, fallbackThumbs: headerThumbs), seen.insert(t.id).inserted {
                    tracks.append(t)
                }
            }
        }

        let coverURL = headerThumbs.max(by: { $0.width < $1.width })?.url ?? tracks.first?.bestArtworkURL?.absoluteString
        return PlaylistDetail(id: rawId, title: title, subtitle: subtitle, coverURL: coverURL, tracks: tracks)
    }

    // MARK: - Radio / Up Next

    func fetchRadio(videoId: String) async throws -> [Track] {
        guard Track.isValidVideoId(videoId) else { return [] }
        let json = try await ytmPost(endpoint: "next", body: [
            "videoId": videoId,
            "playlistId": "RDAMVM\(videoId)",
            "isAudioOnly": true,
        ])
        let tabs = ((((json["contents"] as? [String: Any])?["singleColumnMusicWatchNextResultsRenderer"] as? [String: Any])?["tabbedRenderer"] as? [String: Any])?["watchNextTabbedResultsRenderer"] as? [String: Any])?["tabs"] as? [[String: Any]] ?? []
        let panel = (((tabs.first?["tabRenderer"] as? [String: Any])?["content"] as? [String: Any])?["musicQueueRenderer"] as? [String: Any])?["content"] as? [String: Any]
        let items = ((panel?["playlistPanelRenderer"] as? [String: Any])?["contents"] as? [[String: Any]]) ?? []

        var tracks: [Track] = []
        var seen = Set<String>()
        for entry in items {
            let r = (entry["playlistPanelVideoRenderer"] as? [String: Any]) ?? (entry["automixPreviewVideoRenderer"] as? [String: Any])
            guard let r, let vid = r["videoId"] as? String, Track.isValidVideoId(vid), seen.insert(vid).inserted else { continue }
            let title = runsText(r["title"]) ?? "Unknown"
            let bylineRuns = ((r["longBylineText"] as? [String: Any])?["runs"] as? [[String: Any]])
                ?? ((r["shortBylineText"] as? [String: Any])?["runs"] as? [[String: Any]]) ?? []
            var artists: [ArtistLink] = []
            for run in bylineRuns {
                let txt = ((run["text"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
                if txt.isEmpty || txt == "•" || txt == "," || txt == "&" { continue }
                let browse = (run["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
                let pageType = ((browse?["browseEndpointContextSupportedConfigs"] as? [String: Any])?["browseEndpointContextMusicConfig"] as? [String: Any])?["pageType"] as? String
                if pageType == "MUSIC_PAGE_TYPE_ARTIST" {
                    artists.append(ArtistLink(name: txt, id: browse?["browseId"] as? String))
                }
            }
            if artists.isEmpty, let first = (bylineRuns.first?["text"] as? String)?.trimmingCharacters(in: .whitespaces), !first.isEmpty {
                artists.append(ArtistLink(name: first, id: nil))
            }
            let thumbs = extractRawThumbs((r["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])
            let duration = parseDurationText(runsText(r["lengthText"]))
            tracks.append(Track(id: vid, title: title, artists: artists, album: nil, duration: duration, thumbs: thumbs, explicit: false))
        }
        return tracks
    }

    // MARK: - Like / Unlike Sync (when signed in)

    func rateSong(videoId: String, liked: Bool) async {
        guard authSession != nil, Track.isValidVideoId(videoId) else { return }
        let endpoint = liked ? "like/like" : "like/removelike"
        _ = try? await ytmPost(endpoint: endpoint, body: ["target": ["videoId": videoId]])
    }

    // MARK: - Direct High-Bitrate M4A Audio Stream Resolver (iOS AVPlayer native)

    func resolveAudioStream(videoId: String, forceRefresh: Bool = false) async throws -> ResolvedStream {
        guard Track.isValidVideoId(videoId) else { throw YouTubeMusicError.invalidVideoId }

        if !forceRefresh, let cached = streamCache[videoId], cached.expiresAt > Date() {
            return cached
        }

        // Try IOS client first (returns direct M4A/AAC adaptive formats without JS cipher), then IOS_MUSIC fallback
        let clients: [(name: String, ver: String, ua: String)] = [
            ("IOS", "20.10.4", iosUA),
            ("IOS_MUSIC", "7.31", "com.google.ios.youtubemusic/7.31 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X)"),
        ]

        for c in clients {
            if let resolved = try? await fetchPlayerStream(videoId: videoId, clientName: c.name, clientVersion: c.ver, userAgent: c.ua) {
                streamCache[videoId] = resolved
                return resolved
            }
        }
        throw YouTubeMusicError.noPlayableStream
    }

    private func fetchPlayerStream(videoId: String, clientName: String, clientVersion: String, userAgent: String) async throws -> ResolvedStream {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            throw YouTubeMusicError.parseFailed
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")

        let body: [String: Any] = [
            "context": [
                "client": [
                    "clientName": clientName,
                    "clientVersion": clientVersion,
                    "deviceMake": "Apple",
                    "deviceModel": "iPhone16,2",
                    "osName": "iPhone",
                    "osVersion": "18.3.2.22D82",
                    "hl": "en",
                    "gl": "US",
                ]
            ],
            "videoId": videoId,
            "contentCheckOk": true,
            "racyCheckOk": true,
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw YouTubeMusicError.httpError(http.statusCode)
        }
        guard let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let streamingData = json["streamingData"] as? [String: Any] else {
            throw YouTubeMusicError.noPlayableStream
        }

        let adaptive = (streamingData["adaptiveFormats"] as? [[String: Any]]) ?? []
        let mp4Audios = adaptive
            .filter { f in
                guard let mime = f["mimeType"] as? String, f["url"] is String else { return false }
                return mime.hasPrefix("audio/mp4")
            }
            .sorted { a, b in
                let aItag = (a["itag"] as? NSNumber)?.intValue ?? 0
                let bItag = (b["itag"] as? NSNumber)?.intValue ?? 0
                // Prefer itag 140 (128kbps AAC-LC, universal iOS hardware decode)
                if (aItag == 140) != (bItag == 140) { return aItag == 140 }
                return ((a["bitrate"] as? NSNumber)?.intValue ?? 0) > ((b["bitrate"] as? NSNumber)?.intValue ?? 0)
            }

        if let best = mp4Audios.first, let rawUrl = best["url"] as? String, let streamUrl = URL(string: rawUrl) {
            return ResolvedStream(
                url: streamUrl,
                userAgent: userAgent,
                bitrate: (best["bitrate"] as? NSNumber)?.intValue ?? 128_000,
                expiresAt: Date().addingTimeInterval(90 * 60),
                initRange: parseByteRange(best["initRange"]),
                indexRange: parseByteRange(best["indexRange"]),
                contentLength: parseInt64(best["contentLength"]),
                durationMs: parseInt64(best["approxDurationMs"]),
                isNativeHLS: false
            )
        }

        if let hlsStr = streamingData["hlsManifestUrl"] as? String, let hlsUrl = URL(string: hlsStr) {
            return ResolvedStream(
                url: hlsUrl,
                userAgent: userAgent,
                bitrate: 128_000,
                expiresAt: Date().addingTimeInterval(60 * 60),
                initRange: nil,
                indexRange: nil,
                contentLength: nil,
                durationMs: nil,
                isNativeHLS: true
            )
        }
        throw YouTubeMusicError.noPlayableStream
    }

    /// Downloads the tiny (~300–500 byte) `sidx` index box for a fragmented `ftypdash` stream.
    func fetchSidxData(for stream: ResolvedStream) async throws -> Data? {
        guard let idx = stream.indexRange, idx.length > 0, idx.length <= 1_048_576 else { return nil }
        var req = URLRequest(url: stream.url)
        req.timeoutInterval = 12
        req.setValue("bytes=\(idx.start)-\(idx.end)", forHTTPHeaderField: "Range")
        req.setValue(stream.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            return nil
        }
        return data
    }

    private func parseInt64(_ raw: Any?) -> Int64? {
        if let n = raw as? NSNumber { return n.int64Value }
        if let s = raw as? String { return Int64(s) }
        return nil
    }

    private func parseByteRange(_ raw: Any?) -> ByteRange? {
        guard let dict = raw as? [String: Any],
              let start = parseInt64(dict["start"]),
              let end = parseInt64(dict["end"]),
              end >= start else {
            return nil
        }
        return ByteRange(start: start, end: end)
    }

    // MARK: - InnerTube JSON Parsers

    private func runsText(_ node: Any?) -> String? {
        guard let dict = node as? [String: Any] else { return nil }
        if let simple = dict["simpleText"] as? String { return simple }
        if let runs = dict["runs"] as? [[String: Any]] {
            let joined = runs.compactMap { $0["text"] as? String }.joined()
            return joined.isEmpty ? nil : joined
        }
        return nil
    }

    private func parseDurationText(_ text: String?) -> Int? {
        guard let trimmed = text?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else { return nil }
        let parts = trimmed.split(separator: ":").compactMap { Int($0) }
        if parts.count == 2 { return parts[0] * 60 + parts[1] }
        if parts.count == 3 { return parts[0] * 3600 + parts[1] * 60 + parts[2] }
        return nil
    }

    private func extractRawThumbs(_ list: [[String: Any]]?) -> [Thumb] {
        (list ?? []).compactMap { t in
            guard let url = t["url"] as? String else { return nil }
            let w = (t["width"] as? NSNumber)?.intValue ?? 120
            let h = (t["height"] as? NSNumber)?.intValue ?? 120
            return Thumb(url: url, width: w, height: h)
        }
    }

    private func extractThumbs(from node: [String: Any]?) -> [Thumb] {
        guard let node else { return [] }
        let thumbContainer = node["thumbnail"] as? [String: Any]
        let nested = (((thumbContainer?["musicThumbnailRenderer"] as? [String: Any])?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])
            ?? (thumbContainer?["thumbnails"] as? [[String: Any]])
        return extractRawThumbs(nested)
    }

    private func parseResponsiveItem(_ item: [String: Any], fallbackThumbs: [Thumb] = []) -> Track? {
        guard let r = item["musicResponsiveListItemRenderer"] as? [String: Any] else { return nil }

        let flexCols = (r["flexColumns"] as? [[String: Any]]) ?? []
        let titleRuns = ((flexCols.first?["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"] as? [String: Any])?["runs"] as? [[String: Any]] ?? []
        let subRuns = (flexCols.count > 1 ? ((flexCols[1]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"] as? [String: Any])?["runs"] as? [[String: Any]] : nil) ?? []
        let fixedCols = (r["fixedColumns"] as? [[String: Any]]) ?? []
        let fixedText = runsText((fixedCols.first?["musicResponsiveListItemFixedColumnRenderer"] as? [String: Any])?["text"])

        let videoId = (r["playlistItemData"] as? [String: Any])?["videoId"] as? String
            ?? ((((r["overlay"] as? [String: Any])?["musicItemThumbnailOverlayRenderer"] as? [String: Any])?["content"] as? [String: Any])?["musicPlayButtonRenderer"] as? [String: Any]).flatMap { (($0["playNavigationEndpoint"] as? [String: Any])?["watchEndpoint"] as? [String: Any])?["videoId"] as? String }
            ?? ((titleRuns.first?["navigationEndpoint"] as? [String: Any])?["watchEndpoint"] as? [String: Any])?["videoId"] as? String

        guard let videoId, Track.isValidVideoId(videoId) else { return nil }

        let title = titleRuns.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        var artists: [ArtistLink] = []
        var album: AlbumLink? = nil
        var duration = parseDurationText(fixedText)

        for run in subRuns {
            let txt = ((run["text"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
            if txt.isEmpty || txt == "•" || txt == "," || txt == "&" || txt == "và" { continue }
            if let d = parseDurationText(txt) {
                duration = d
                continue
            }
            let browse = (run["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any]
            let pageType = ((browse?["browseEndpointContextSupportedConfigs"] as? [String: Any])?["browseEndpointContextMusicConfig"] as? [String: Any])?["pageType"] as? String
            if pageType == "MUSIC_PAGE_TYPE_ARTIST" || pageType == "MUSIC_PAGE_TYPE_USER_CHANNEL" {
                artists.append(ArtistLink(name: txt, id: browse?["browseId"] as? String))
            } else if pageType == "MUSIC_PAGE_TYPE_ALBUM" {
                album = AlbumLink(name: txt, id: browse?["browseId"] as? String)
            }
        }

        if artists.isEmpty {
            let parts = subRuns.compactMap { $0["text"] as? String }.joined().split(separator: "•").map { $0.trimmingCharacters(in: .whitespaces) }
            if let candidate = parts.first(where: { p in
                !p.isEmpty && parseDurationText(p) == nil && !["Bài hát", "Song", "Video", "Album", "Đĩa đơn", "Single"].contains(p)
            }) {
                artists.append(ArtistLink(name: candidate, id: nil))
            }
        }

        var thumbs = extractThumbs(from: r)
        if thumbs.isEmpty { thumbs = fallbackThumbs }

        let explicit = ((r["badges"] as? [[String: Any]]) ?? []).contains { b in
            (((b["musicInlineBadgeRenderer"] as? [String: Any])?["icon"] as? [String: Any])?["iconType"] as? String) == "MUSIC_EXPLICIT_BADGE"
        }

        return Track(
            id: videoId,
            title: title.isEmpty ? "Unknown" : title,
            artists: artists,
            album: album,
            duration: duration,
            thumbs: thumbs,
            explicit: explicit
        )
    }

    private func parseResponsivePlaylistItem(_ item: [String: Any]) -> PlaylistSummary? {
        guard let r = item["musicResponsiveListItemRenderer"] as? [String: Any] else { return nil }
        let flexCols = (r["flexColumns"] as? [[String: Any]]) ?? []
        let titleRuns = ((flexCols.first?["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"] as? [String: Any])?["runs"] as? [[String: Any]] ?? []
        let browseId = ((r["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["browseId"] as? String
            ?? ((titleRuns.first?["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["browseId"] as? String
        guard let browseId, !browseId.isEmpty else { return nil }
        let title = titleRuns.compactMap { $0["text"] as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
        let sub = flexCols.count > 1 ? (runsText((flexCols[1]["musicResponsiveListItemFlexColumnRenderer"] as? [String: Any])?["text"]) ?? "") : ""
        let cover = extractThumbs(from: r).max(by: { $0.width < $1.width })?.url
        return PlaylistSummary(
            id: browseId,
            title: title.isEmpty ? "Playlist" : title,
            subtitle: sub,
            coverURL: cover,
            isAlbum: browseId.hasPrefix("MPRE")
        )
    }

    private func parseTwoRowItem(_ item: [String: Any]) -> PlaylistSummary? {
        guard let r = item["musicTwoRowItemRenderer"] as? [String: Any] else { return nil }
        let browseId = ((r["navigationEndpoint"] as? [String: Any])?["browseEndpoint"] as? [String: Any])?["browseId"] as? String
        guard let browseId, !browseId.isEmpty else { return nil }
        let title = runsText(r["title"]) ?? "Playlist"
        let subtitle = runsText(r["subtitle"]) ?? ""
        let cover = extractThumbs(from: ["thumbnail": r["thumbnailRenderer"] as Any]).max(by: { $0.width < $1.width })?.url
            ?? extractRawThumbs((((r["thumbnailRenderer"] as? [String: Any])?["musicThumbnailRenderer"] as? [String: Any])?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]]).max(by: { $0.width < $1.width })?.url
        return PlaylistSummary(
            id: browseId,
            title: title,
            subtitle: subtitle,
            coverURL: cover,
            isAlbum: browseId.hasPrefix("MPRE")
        )
    }
}
