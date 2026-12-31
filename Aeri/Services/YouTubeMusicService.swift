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
    var cookieHeader: String
    var sapisid: String
    var sapisid1P: String?
    var sapisid3P: String?
    var sessionIndex: Int
    var pageId: String?
    var visitorData: String?
    var accountName: String?
    var avatarURL: String?

    init(
        cookieHeader: String,
        sapisid: String,
        sapisid1P: String? = nil,
        sapisid3P: String? = nil,
        sessionIndex: Int = 0,
        pageId: String? = nil,
        visitorData: String? = nil,
        accountName: String? = nil,
        avatarURL: String? = nil
    ) {
        self.cookieHeader = cookieHeader
        self.sapisid = sapisid
        self.sapisid1P = sapisid1P
        self.sapisid3P = sapisid3P
        self.sessionIndex = sessionIndex
        self.pageId = pageId
        self.visitorData = visitorData
        self.accountName = accountName
        self.avatarURL = avatarURL
    }

    enum CodingKeys: String, CodingKey {
        case cookieHeader, sapisid, sapisid1P, sapisid3P, sessionIndex, pageId, visitorData, accountName, avatarURL
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.cookieHeader = try c.decode(String.self, forKey: .cookieHeader)
        self.sapisid = try c.decode(String.self, forKey: .sapisid)
        self.sapisid1P = try c.decodeIfPresent(String.self, forKey: .sapisid1P)
        self.sapisid3P = try c.decodeIfPresent(String.self, forKey: .sapisid3P)
        self.sessionIndex = try c.decodeIfPresent(Int.self, forKey: .sessionIndex) ?? 0
        self.pageId = try c.decodeIfPresent(String.self, forKey: .pageId)
        self.visitorData = try c.decodeIfPresent(String.self, forKey: .visitorData)
        self.accountName = try c.decodeIfPresent(String.self, forKey: .accountName)
        self.avatarURL = try c.decodeIfPresent(String.self, forKey: .avatarURL)
    }

    func cookieValue(named name: String) -> String? {
        for part in cookieHeader.split(separator: ";") {
            let trimmed = part.trimmingCharacters(in: .whitespaces)
            if let eq = trimmed.firstIndex(of: "=") {
                let k = String(trimmed[..<eq]).trimmingCharacters(in: .whitespaces)
                if k == name {
                    let v = String(trimmed[trimmed.index(after: eq)...]).trimmingCharacters(in: .whitespaces)
                    return v.isEmpty ? nil : v
                }
            }
        }
        return nil
    }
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
    let loudnessDb: Double?
    let isNativeHLS: Bool
}

/// Standalone YouTube Music InnerTube client matching Aeri Desktop (`ytmapi.rs`, `webmusic.rs`, `ytm.rs`).
/// Supports full Google Sign-In (`SAPISIDHASH` + `SAPISID1PHASH` + `SAPISID3PHASH`, Brand Accounts via `X-Goog-PageId`,
/// `X-Origin`, `X-Goog-Visitor-Id`) to sync the exact same playlists & Liked Music as Aeri PC.
actor YouTubeMusicService {
    static let shared = YouTubeMusicService()

    private static let authKey = "aeri_ytm_auth_session_v1"
    private let webUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
    private let visionOSUA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 15_7_3) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"
    private let iosProducerUA = "com.google.ios.youtubeproducer/0.147.945 (iPhone16,2; U; CPU iOS 18_3_2 like Mac OS X;)"
    private let androidMusicUA = "com.google.android.apps.youtube.music/9.50.51 (Linux; U; Android 14) gzip"
    private let origin = "https://music.youtube.com"
    private let webRemixVersion = "1.20261006.10.00"
    private let savedPlaylistsContinuation = "4qmFsgIrEhdGRW11c2ljX2xpa2VkX3BsYXlsaXN0cxoQZ2dNR0tnUUlBQkFCb0FZQg%3D%3D"

    private var authSession: YouTubeAuthSession?
    private var anonymousVisitorData: String?
    private var visitorDataFetchedAt: Date = .distantPast
    private var progressiveRefusedUntil: Date = .distantPast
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

    // MARK: - Full Aeri Desktop Session Hydration (Brand Accounts, Visitor Data, Account Menu)

    /// Mirrors Aeri Desktop's `session_from_cookie` + `account_menu`: upgrades saved cookies
    /// with Brand Channel `X-Goog-PageId`, `SESSION_INDEX`, `VISITOR_DATA`, account name, and avatar.
    @discardableResult
    func hydrateSessionIfNeeded() async -> YouTubeAuthSession? {
        guard var session = authSession else { return nil }

        // Ensure 1P/3P SAPISID slots are extracted from cookieHeader if upgraded from v1.0.x
        if session.sapisid1P == nil { session.sapisid1P = session.cookieValue(named: "__Secure-1PAPISID") }
        if session.sapisid3P == nil { session.sapisid3P = session.cookieValue(named: "__Secure-3PAPISID") }
        if let rawSap = session.cookieValue(named: "SAPISID"), !rawSap.isEmpty {
            session.sapisid = rawSap
        }

        // 1. Inspect youtube.com results page for DATASYNC_ID / SESSION_INDEX / VISITOR_DATA (like ytmapi.rs)
        if session.visitorData == nil || session.pageId == nil {
            if let url = URL(string: "https://www.youtube.com/results?search_query=") {
                var req = URLRequest(url: url)
                req.timeoutInterval = 12
                req.setValue(webUA, forHTTPHeaderField: "User-Agent")
                req.setValue(session.cookieHeader, forHTTPHeaderField: "Cookie")
                if let (data, _) = try? await URLSession.shared.data(for: req),
                   let html = String(data: data, encoding: .utf8) {
                    if let vis = Self.between(html, "\"VISITOR_DATA\":\"", "\""), !vis.isEmpty {
                        session.visitorData = session.visitorData ?? vis
                    }
                    if let idxStr = Self.between(html, "\"SESSION_INDEX\":\"", "\""), let idx = Int(idxStr) {
                        session.sessionIndex = idx
                    }
                    if session.pageId == nil, let ds = Self.between(html, "\"datasyncId\":\"", "\"") {
                        let parts = ds.components(separatedBy: "||")
                        if parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty {
                            session.pageId = parts[0]
                        }
                    }
                }
            }
        }

        authSession = session
        _ = KeychainStore.saveCodable(session, forKey: Self.authKey)

        // 2. Call `account/account_menu` on music.youtube.com to fetch exact name, avatar & response datasyncId
        if let menu = try? await ytmPost(endpoint: "account/account_menu", body: [:], authenticated: true) {
            if let rc = menu["responseContext"] as? [String: Any] {
                if let vis = rc["visitorData"] as? String, !vis.isEmpty, session.visitorData == nil {
                    session.visitorData = vis
                }
                if let ds = rc["datasyncId"] as? String, session.pageId == nil {
                    let parts = ds.components(separatedBy: "||")
                    if parts.count == 2 && !parts[0].isEmpty && !parts[1].isEmpty {
                        session.pageId = parts[0]
                    }
                }
            }
            if let actions = menu["actions"] as? [[String: Any]] {
                for act in actions {
                    let renderer = ((((act["openPopupAction"] as? [String: Any])?["popup"] as? [String: Any])?["multiPageMenuRenderer"] as? [String: Any])?["header"] as? [String: Any])?["activeAccountHeaderRenderer"] as? [String: Any]
                    if let renderer {
                        if let name = runsText(renderer["accountName"]), !name.isEmpty {
                            session.accountName = name
                        }
                        let thumbs = extractRawThumbs((renderer["accountPhoto"] as? [String: Any])?["thumbnails"] as? [[String: Any]])
                        if let best = thumbs.max(by: { $0.width < $1.width })?.url {
                            session.avatarURL = best
                        }
                        break
                    }
                }
            }
            authSession = session
            _ = KeychainStore.saveCodable(session, forKey: Self.authKey)
        }

        return authSession
    }

    private static func between(_ haystack: String, _ prefix: String, _ suffix: String) -> String? {
        guard let startRange = haystack.range(of: prefix) else { return nil }
        let rest = haystack[startRange.upperBound...]
        guard let endRange = rest.range(of: suffix) else { return nil }
        return String(rest[..<endRange.lowerBound])
    }

    // MARK: - Full SAPISIDHASH / SAPISID1PHASH / SAPISID3PHASH Auth Header (`webmusic.rs`)

    private func sha1Hex(_ input: String) -> String {
        let digest = Insecure.SHA1.hash(data: Data(input.utf8))
        return digest.map { String(format: "%02x", $0) }.joined()
    }

    private func authorizationHeader(for session: YouTubeAuthSession) -> String {
        let ts = Int(Date().timeIntervalSince1970)
        var parts: [String] = []

        let sap0 = session.cookieValue(named: "SAPISID") ?? session.sapisid
        if !sap0.isEmpty {
            parts.append("SAPISIDHASH \(ts)_\(sha1Hex("\(ts) \(sap0) \(origin)"))")
        }
        if let sap1 = session.cookieValue(named: "__Secure-1PAPISID") ?? session.sapisid1P, !sap1.isEmpty {
            parts.append("SAPISID1PHASH \(ts)_\(sha1Hex("\(ts) \(sap1) \(origin)"))")
        }
        if let sap3 = session.cookieValue(named: "__Secure-3PAPISID") ?? session.sapisid3P, !sap3.isEmpty {
            parts.append("SAPISID3PHASH \(ts)_\(sha1Hex("\(ts) \(sap3) \(origin)"))")
        }
        return parts.joined(separator: " ")
    }

    // MARK: - InnerTube WEB_REMIX Request (Exact Aeri Desktop `ytmapi.rs` Headers)

    private func ytmPost(endpoint: String, body: [String: Any], authenticated: Bool = true) async throws -> [String: Any] {
        guard let url = URL(string: "\(origin)/youtubei/v1/\(endpoint)?prettyPrint=false") else {
            throw YouTubeMusicError.parseFailed
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 15
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(origin, forHTTPHeaderField: "Origin")
        req.setValue(origin, forHTTPHeaderField: "X-Origin")
        req.setValue("\(origin)/", forHTTPHeaderField: "Referer")
        req.setValue(webUA, forHTTPHeaderField: "User-Agent")
        req.setValue("67", forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue(webRemixVersion, forHTTPHeaderField: "X-YouTube-Client-Version")

        let visitor: String?
        if authenticated, let session = authSession {
            req.setValue(session.cookieHeader, forHTTPHeaderField: "Cookie")
            req.setValue(authorizationHeader(for: session), forHTTPHeaderField: "Authorization")
            req.setValue(String(session.sessionIndex), forHTTPHeaderField: "X-Goog-AuthUser")
            if let pageId = session.pageId, !pageId.isEmpty {
                req.setValue(pageId, forHTTPHeaderField: "X-Goog-PageId")
            }
            visitor = session.visitorData
        } else {
            req.setValue("SOCS=CAISAiAD", forHTTPHeaderField: "Cookie")
            visitor = anonymousVisitorData
        }

        if let visitor, !visitor.isEmpty {
            req.setValue(visitor, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }

        var clientDict: [String: Any] = [
            "clientName": "WEB_REMIX",
            "clientVersion": webRemixVersion,
            "platform": "DESKTOP",
            "originalUrl": origin,
            "hl": "vi",
            "gl": "VN",
        ]
        if let visitor, !visitor.isEmpty {
            clientDict["visitorData"] = visitor
        }

        var fullBody = body
        fullBody["context"] = [
            "client": clientDict,
            "request": ["useSsl": true],
            "user": ["lockedSafetyMode": false],
        ]
        req.httpBody = try JSONSerialization.data(withJSONObject: fullBody)

        let (data, response) = try await URLSession.shared.data(for: req)
        if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw YouTubeMusicError.httpError(http.statusCode)
        }
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw YouTubeMusicError.parseFailed
        }
        if !authenticated, anonymousVisitorData == nil,
           let vis = (obj["responseContext"] as? [String: Any])?["visitorData"] as? String, !vis.isEmpty {
            anonymousVisitorData = vis
        }
        return obj
    }

    // MARK: - Home & Library (Exact Aeri Desktop `saved_playlists` + Full Multi-Path Sync)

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

    /// Syncs the user's exact YouTube Music playlists matching Aeri Desktop (`ytm.rs::saved_playlists`).
    func fetchLibraryPlaylists() async throws -> [PlaylistSummary] {
        guard authSession != nil else { return [] }

        var result: [PlaylistSummary] = [
            PlaylistSummary(
                id: "LM",
                title: "Nhạc đã thích",
                subtitle: "Playlist từ tài khoản Google",
                coverURL: "https://www.gstatic.com/youtube/media/ytm/images/pbg/liked-songs-delhi-576.png",
                isAlbum: false
            )
        ]
        var seen = Set<String>(["LM", "VLLM"])

        func collect(from sections: [[String: Any]]) -> String? {
            var nextToken: String? = nil
            for sec in sections {
                // Direct gridRenderer
                if let grid = sec["gridRenderer"] as? [String: Any] {
                    let items = (grid["items"] as? [[String: Any]]) ?? []
                    for item in items {
                        if let pl = parseTwoRowItem(item), seen.insert(pl.id).inserted {
                            result.append(pl)
                        }
                    }
                    if nextToken == nil { nextToken = extractGridNextToken(grid) }
                }
                // Nested itemSectionRenderer -> contents -> gridRenderer / musicShelfRenderer
                if let itemSec = sec["itemSectionRenderer"] as? [String: Any],
                   let subContents = itemSec["contents"] as? [[String: Any]] {
                    if let subTok = collect(from: subContents), nextToken == nil {
                        nextToken = subTok
                    }
                }
                // Carousel shelf
                if let carousel = sec["musicCarouselShelfRenderer"] as? [String: Any],
                   let items = carousel["contents"] as? [[String: Any]] {
                    for item in items {
                        if let pl = parseTwoRowItem(item), seen.insert(pl.id).inserted {
                            result.append(pl)
                        }
                    }
                }
                // Music shelf list items
                if let shelf = sec["musicShelfRenderer"] as? [String: Any],
                   let items = shelf["contents"] as? [[String: Any]] {
                    for item in items {
                        if let pl = parseResponsivePlaylistItem(item), seen.insert(pl.id).inserted {
                            result.append(pl)
                        }
                    }
                }
            }
            return nextToken
        }

        // 1. Primary path: exact Aeri Desktop `saved_playlists` continuation token
        if let json = try? await ytmPost(endpoint: "browse", body: ["continuation": savedPlaylistsContinuation]) {
            let contSections = (((json["continuationContents"] as? [String: Any])?["sectionListContinuation"] as? [String: Any])?["contents"] as? [[String: Any]]) ?? []
            var nextToken = collect(from: contSections)
            var pages = 0
            while let tok = nextToken, pages < 5 {
                pages += 1
                guard let pageJson = try? await ytmPost(endpoint: "browse", body: ["continuation": tok]) else { break }
                let (items, moreToken) = extractContinuationGridItems(pageJson)
                if items.isEmpty { break }
                for item in items {
                    if let pl = parseTwoRowItem(item), seen.insert(pl.id).inserted {
                        result.append(pl)
                    }
                }
                nextToken = moreToken
            }
        }

        // 2. Fallback / supplement: `FEmusic_liked_playlists` + `FEmusic_library_landing`
        if result.count <= 1 {
            for browseId in ["FEmusic_liked_playlists", "FEmusic_library_landing"] {
                if let json = try? await ytmPost(endpoint: "browse", body: ["browseId": browseId]) {
                    let tabs = (((json["contents"] as? [String: Any])?["singleColumnBrowseResultsRenderer"] as? [String: Any])?["tabs"] as? [[String: Any]]) ?? []
                    let sections = ((((tabs.first?["tabRenderer"] as? [String: Any])?["content"] as? [String: Any])?["sectionListRenderer"] as? [String: Any])?["contents"] as? [[String: Any]]) ?? []
                    _ = collect(from: sections)
                }
                if result.count > 1 { break }
            }
        }

        return result
    }

    private func extractGridNextToken(_ grid: [String: Any]) -> String? {
        if let conts = grid["continuations"] as? [[String: Any]],
           let tok = ((conts.first?["nextContinuationData"] as? [String: Any])?["continuation"] as? String), !tok.isEmpty {
            return tok
        }
        if let items = grid["items"] as? [[String: Any]] {
            return extractTrailingToken(items)
        }
        return nil
    }

    private func extractTrailingToken(_ items: [[String: Any]]) -> String? {
        for item in items {
            guard let ep = (item["continuationItemRenderer"] as? [String: Any])?["continuationEndpoint"] as? [String: Any] else { continue }
            if let tok = (ep["continuationCommand"] as? [String: Any])?["token"] as? String, !tok.isEmpty {
                return tok
            }
            if let cmds = (ep["commandExecutorCommand"] as? [String: Any])?["commands"] as? [[String: Any]] {
                for c in cmds {
                    if let tok = (c["continuationCommand"] as? [String: Any])?["token"] as? String, !tok.isEmpty {
                        return tok
                    }
                }
            }
        }
        return nil
    }

    private func extractContinuationGridItems(_ json: [String: Any]) -> ([[String: Any]], String?) {
        if let actions = json["onResponseReceivedActions"] as? [[String: Any]],
           let items = ((actions.first?["appendContinuationItemsAction"] as? [String: Any])?["continuationItems"] as? [[String: Any]]) {
            return (items, extractTrailingToken(items))
        }
        if let grid = ((json["continuationContents"] as? [String: Any])?["gridContinuation"] as? [String: Any]),
           let items = grid["items"] as? [[String: Any]] {
            return (items, extractGridNextToken(grid))
        }
        return ([], nil)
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

    // MARK: - YouTube Music Timed & Plain Lyrics (`ytm.rs::lyrics` + `innertube.rs::timed_lyrics`)

    func fetchYouTubeLyrics(videoId: String) async -> (synced: [LyricLine], plain: String?)? {
        guard Track.isValidVideoId(videoId) else { return nil }
        guard let watch = try? await ytmPost(endpoint: "next", body: ["videoId": videoId], authenticated: false) else {
            return nil
        }
        let tabs = ((((watch["contents"] as? [String: Any])?["singleColumnMusicWatchNextResultsRenderer"] as? [String: Any])?["tabbedRenderer"] as? [String: Any])?["watchNextTabbedResultsRenderer"] as? [String: Any])?["tabs"] as? [[String: Any]] ?? []
        guard let mplyId = tabs.compactMap({ (($0["tabRenderer"] as? [String: Any])?["endpoint"] as? [String: Any]).flatMap { ($0["browseEndpoint"] as? [String: Any])?["browseId"] as? String } }).first(where: { $0.hasPrefix("MPLY") }) else {
            return nil
        }

        // 1. Try ANDROID_MUSIC timedLyricsData first (returns cueRange millisecond sync when available)
        var synced: [LyricLine] = []
        var plainLines: [String] = []
        if let url = URL(string: "\(origin)/youtubei/v1/browse?prettyPrint=false") {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 8
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.setValue(androidMusicUA, forHTTPHeaderField: "User-Agent")
            req.setValue("21", forHTTPHeaderField: "X-YouTube-Client-Name")
            req.setValue("9.50.51", forHTTPHeaderField: "X-YouTube-Client-Version")
            let body: [String: Any] = [
                "context": ["client": ["clientName": "ANDROID_MUSIC", "clientVersion": "9.50.51", "hl": "en", "gl": "US"]],
                "browseId": mplyId,
            ]
            req.httpBody = try? JSONSerialization.data(withJSONObject: body)
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse, http.statusCode == 200,
               let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
                let timed = (((((((json["contents"] as? [String: Any])?["elementRenderer"] as? [String: Any])?["newElement"] as? [String: Any])?["type"] as? [String: Any])?["componentType"] as? [String: Any])?["model"] as? [String: Any])?["timedLyricsModel"] as? [String: Any])
                    .flatMap { ($0["lyricsData"] as? [String: Any])?["timedLyricsData"] as? [[String: Any]] } ?? []
                for entry in timed {
                    let lineText = ((entry["lyricLine"] as? String) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !lineText.isEmpty else { continue }
                    plainLines.append(lineText)
                    if let cue = entry["cueRange"] as? [String: Any],
                       let startMs = parseInt64(cue["startTimeMilliseconds"]) {
                        let endMs = parseInt64(cue["endTimeMilliseconds"]) ?? 0
                        synced.append(LyricLine(timeMs: Int(startMs), endMs: Int(endMs), text: lineText))
                    }
                }
            }
        }

        if !synced.isEmpty {
            return (synced, plainLines.isEmpty ? nil : plainLines.joined(separator: "\n"))
        }

        // 2. Fallback to WEB_REMIX plain description
        if let webPage = try? await ytmPost(endpoint: "browse", body: ["browseId": mplyId], authenticated: false) {
            let secs = (((webPage["contents"] as? [String: Any])?["sectionListRenderer"] as? [String: Any])?["contents"] as? [[String: Any]]) ?? []
            let joined = secs.compactMap { runsText(($0["musicDescriptionShelfRenderer"] as? [String: Any])?["description"]) }.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
            if !joined.isEmpty {
                return ([], joined)
            }
        }

        if !plainLines.isEmpty {
            return ([], plainLines.joined(separator: "\n"))
        }
        return nil
    }

    // MARK: - Like / Dislike Sync (when signed in)

    func rateSong(videoId: String, liked: Bool) async {
        guard authSession != nil, Track.isValidVideoId(videoId) else { return }
        let endpoint = liked ? "like/like" : "like/removelike"
        _ = try? await ytmPost(endpoint: endpoint, body: ["target": ["videoId": videoId]])
    }

    func dislikeSong(videoId: String, disliked: Bool) async {
        guard authSession != nil, Track.isValidVideoId(videoId) else { return }
        let endpoint = disliked ? "like/dislike" : "like/removelike"
        _ = try? await ytmPost(endpoint: endpoint, body: ["target": ["videoId": videoId]])
    }

    // MARK: - Direct High-Bitrate M4A Audio Stream Resolver (VISIONOS + IOS_PRODUCER + HLS-234)

    private struct PlayerClientProfile {
        let name: String
        let id: String
        let version: String
        let ua: String
        let deviceModel: String
        let osName: String
        let osVersion: String
    }

    /// Marks YouTube's progressive 1 MiB HTTP 403 cutoff experiment active so subsequent streams
    /// immediately play via pure audio-only HLS (`GROUP-ID="234"`) for 30 minutes.
    func markProgressiveRefused() {
        progressiveRefusedUntil = Date().addingTimeInterval(30 * 60)
        streamCache.removeAll()
    }

    private func ensurePlayerVisitorData() async -> String {
        if let cached = anonymousVisitorData, !cached.isEmpty,
           Date().timeIntervalSince(visitorDataFetchedAt) < 12 * 3600 {
            return cached
        }
        if let url = URL(string: "https://www.youtube.com/youtubei/v1/visitor_id?prettyPrint=false") {
            var req = URLRequest(url: url)
            req.httpMethod = "POST"
            req.timeoutInterval = 8
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try? JSONSerialization.data(withJSONObject: [
                "context": ["client": ["clientName": "WEB", "clientVersion": "2.20250101.00.00"]]
            ])
            if let (data, resp) = try? await URLSession.shared.data(for: req),
               let http = resp as? HTTPURLResponse,
               (200...299).contains(http.statusCode),
               let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
               let rc = obj["responseContext"] as? [String: Any],
               let vis = rc["visitorData"] as? String, !vis.isEmpty {
                anonymousVisitorData = vis
                visitorDataFetchedAt = Date()
                return vis
            }
        }
        return anonymousVisitorData ?? authSession?.visitorData ?? ""
    }

    func resolveAudioStream(
        videoId: String,
        forceRefresh: Bool = false,
        preferProgressive: Bool = false
    ) async throws -> ResolvedStream {
        guard Track.isValidVideoId(videoId) else { throw YouTubeMusicError.invalidVideoId }

        let wantAudioHLS = (!preferProgressive && Date() < progressiveRefusedUntil)
        if !forceRefresh,
           let cached = streamCache[videoId],
           cached.expiresAt > Date(),
           (!preferProgressive || !cached.isNativeHLS),
           (!wantAudioHLS || cached.isNativeHLS) {
            return cached
        }

        let visitorData = await ensurePlayerVisitorData()
        let profiles = [
            PlayerClientProfile(
                name: "VISIONOS",
                id: "101",
                version: "1.02",
                ua: visionOSUA,
                deviceModel: "RealityDevice17,1",
                osName: "visionOS",
                osVersion: "26.5.23O471"
            ),
            PlayerClientProfile(
                name: "IOS_PRODUCER",
                id: "92",
                version: "0.147.945",
                ua: iosProducerUA,
                deviceModel: "iPhone16,2",
                osName: "iPhone",
                osVersion: "18.3.2.22D82"
            ),
        ]

        for profile in profiles {
            if let resolved = try? await fetchPlayerStream(
                videoId: videoId,
                client: profile,
                visitorData: visitorData,
                preferAudioHLS: wantAudioHLS
            ) {
                streamCache[videoId] = resolved
                return resolved
            }
        }
        throw YouTubeMusicError.noPlayableStream
    }

    private func fetchPlayerStream(
        videoId: String,
        client: PlayerClientProfile,
        visitorData: String,
        preferAudioHLS: Bool
    ) async throws -> ResolvedStream {
        guard let url = URL(string: "https://www.youtube.com/youtubei/v1/player?prettyPrint=false") else {
            throw YouTubeMusicError.parseFailed
        }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 12
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(client.ua, forHTTPHeaderField: "User-Agent")
        req.setValue(client.id, forHTTPHeaderField: "X-YouTube-Client-Name")
        req.setValue(client.version, forHTTPHeaderField: "X-YouTube-Client-Version")
        req.setValue("https://www.youtube.com", forHTTPHeaderField: "Origin")
        if !visitorData.isEmpty {
            req.setValue(visitorData, forHTTPHeaderField: "X-Goog-Visitor-Id")
        }

        var clientPayload: [String: Any] = [
            "clientName": client.name,
            "clientVersion": client.version,
            "deviceMake": "Apple",
            "deviceModel": client.deviceModel,
            "userAgent": client.ua,
            "osName": client.osName,
            "osVersion": client.osVersion,
            "hl": "en",
            "gl": "US",
        ]
        if !visitorData.isEmpty {
            clientPayload["visitorData"] = visitorData
        }

        let body: [String: Any] = [
            "context": ["client": clientPayload],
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
              (json["playabilityStatus"] as? [String: Any])?["status"] as? String == "OK",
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
                let aRank = audioTrackPriority(a)
                let bRank = audioTrackPriority(b)
                if aRank != bRank { return aRank > bRank }
                let aItag = (a["itag"] as? NSNumber)?.intValue ?? 0
                let bItag = (b["itag"] as? NSNumber)?.intValue ?? 0
                if aItag != bItag {
                    let aPref = (aItag == 140) ? 2 : (aItag == 139 ? 1 : 0)
                    let bPref = (bItag == 140) ? 2 : (bItag == 139 ? 1 : 0)
                    if aPref != bPref { return aPref > bPref }
                }
                let aRate = (a["averageBitrate"] as? NSNumber)?.intValue ?? (a["bitrate"] as? NSNumber)?.intValue ?? 0
                let bRate = (b["averageBitrate"] as? NSNumber)?.intValue ?? (b["bitrate"] as? NSNumber)?.intValue ?? 0
                return aRate > bRate
            }

        let audioConfig = (json["playerConfig"] as? [String: Any])?["audioConfig"] as? [String: Any]
        let trackLoudness = (audioConfig?["trackAbsoluteLoudnessLkfs"] as? NSNumber)?.doubleValue
            ?? (audioConfig?["perceptualLoudnessDb"] as? NSNumber)?.doubleValue
        let targetLoudness = (audioConfig?["loudnessTargetLkfs"] as? NSNumber)?.doubleValue ?? -14.0
        let formatLoudnessOffset: Double? = trackLoudness.map { $0 - targetLoudness }

        let best = mp4Audios.first
        let preferredAudioTrackId = (best?["audioTrack"] as? [String: Any])?["id"] as? String
        let formatLoudness = (best?["loudnessDb"] as? NSNumber)?.doubleValue ?? formatLoudnessOffset
        let hlsMasterURL = (streamingData["hlsManifestUrl"] as? String).flatMap(URL.init(string:))

        if preferAudioHLS, let hlsMasterURL {
            let audioHLS = await extractAudioOnlyHLSURL(
                from: hlsMasterURL,
                preferredTrackId: preferredAudioTrackId,
                userAgent: client.ua
            ) ?? hlsMasterURL
            return ResolvedStream(
                url: audioHLS,
                userAgent: client.ua,
                bitrate: (best?["averageBitrate"] as? NSNumber)?.intValue ?? (best?["bitrate"] as? NSNumber)?.intValue ?? 128_000,
                expiresAt: Date().addingTimeInterval(60 * 60),
                initRange: nil,
                indexRange: nil,
                contentLength: nil,
                durationMs: best.flatMap { parseInt64($0["approxDurationMs"]) },
                loudnessDb: formatLoudness,
                isNativeHLS: true
            )
        }

        if let best, let rawUrl = best["url"] as? String, let streamUrl = URL(string: rawUrl) {
            return ResolvedStream(
                url: streamUrl,
                userAgent: client.ua,
                bitrate: (best["averageBitrate"] as? NSNumber)?.intValue ?? (best["bitrate"] as? NSNumber)?.intValue ?? 128_000,
                expiresAt: Date().addingTimeInterval(90 * 60),
                initRange: parseByteRange(best["initRange"]),
                indexRange: parseByteRange(best["indexRange"]),
                contentLength: parseInt64(best["contentLength"]),
                durationMs: parseInt64(best["approxDurationMs"]),
                loudnessDb: formatLoudness,
                isNativeHLS: false
            )
        }

        if let hlsMasterURL {
            let audioHLS = await extractAudioOnlyHLSURL(
                from: hlsMasterURL,
                preferredTrackId: preferredAudioTrackId,
                userAgent: client.ua
            ) ?? hlsMasterURL
            return ResolvedStream(
                url: audioHLS,
                userAgent: client.ua,
                bitrate: 128_000,
                expiresAt: Date().addingTimeInterval(60 * 60),
                initRange: nil,
                indexRange: nil,
                contentLength: nil,
                durationMs: nil,
                loudnessDb: formatLoudnessOffset,
                isNativeHLS: true
            )
        }
        throw YouTubeMusicError.noPlayableStream
    }

    private func audioTrackPriority(_ f: [String: Any]) -> Int {
        if let xtags = f["xtags"] as? String, isOriginalAudioTrack(xtags) {
            return 2
        }
        if (f["audioTrack"] as? [String: Any])?["audioIsDefault"] as? Bool == true {
            return 1
        }
        return 0
    }

    private func isOriginalAudioTrack(_ xtags: String) -> Bool {
        var b64 = xtags
            .replacingOccurrences(of: "-", with: "+")
            .replacingOccurrences(of: "_", with: "/")
        let rem = b64.count % 4
        if rem > 0 { b64 += String(repeating: "=", count: 4 - rem) }
        guard let decoded = Data(base64Encoded: b64) else { return false }
        let needle = Data([0x05, 0x61, 0x63, 0x6F, 0x6E, 0x74, 0x12, 0x08, 0x6F, 0x72, 0x69, 0x67, 0x69, 0x6E, 0x61, 0x6C])
        return decoded.range(of: needle) != nil
    }

    private func extractAttribute(_ attrName: String, from line: String) -> String? {
        let marker = "\(attrName)=\""
        guard let startRange = line.range(of: marker) else { return nil }
        let after = line[startRange.upperBound...]
        guard let endIdx = after.firstIndex(of: "\"") else { return nil }
        let value = String(after[..<endIdx])
        return value.isEmpty ? nil : value
    }

    private func extractAudioOnlyHLSURL(from masterURL: URL, preferredTrackId: String?, userAgent: String) async -> URL? {
        var req = URLRequest(url: masterURL)
        req.timeoutInterval = 10
        req.setValue(userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse,
              (200...299).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8) else {
            return nil
        }

        let lines = text.components(separatedBy: .newlines)
        for groupId in ["234", "233"] {
            let groupMarker = "GROUP-ID=\"\(groupId)\""
            let matches = lines.filter { line in
                line.hasPrefix("#EXT-X-MEDIA:")
                    && line.contains("TYPE=AUDIO")
                    && line.contains(groupMarker)
                    && line.contains("URI=\"")
            }
            if matches.isEmpty { continue }

            var chosen: String?
            if let preferredTrackId, !preferredTrackId.isEmpty {
                let wanted = "YT-EXT-AUDIO-CONTENT-ID=\"\(preferredTrackId)\""
                chosen = matches.first { $0.contains(wanted) }
            }
            if chosen == nil {
                chosen = matches.first { $0.contains("DEFAULT=YES") } ?? matches.first
            }
            if let line = chosen, let uriStr = extractAttribute("URI", from: line),
               let url = URL(string: uriStr, relativeTo: masterURL)?.absoluteURL {
                return url
            }
        }
        return nil
    }

    func fetchSidxData(for stream: ResolvedStream) async throws -> Data? {
        guard let idx = stream.indexRange, idx.length > 0, idx.length <= 1_048_576 else { return nil }
        let raw = stream.url.absoluteString
        let sep = raw.contains("?") ? "&" : "?"
        let fetchURL = URL(string: "\(raw)\(sep)range=\(idx.start)-\(idx.end)") ?? stream.url
        var req = URLRequest(url: fetchURL)
        req.timeoutInterval = 12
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
            guard let rawUrl = t["url"] as? String, !rawUrl.isEmpty else { return nil }
            let url = Track.normalizeImageURL(rawUrl)
            let w = (t["width"] as? NSNumber)?.intValue ?? 120
            let h = (t["height"] as? NSNumber)?.intValue ?? 120
            return Thumb(url: url, width: w, height: h)
        }
    }

    private func extractThumbs(from node: [String: Any]?) -> [Thumb] {
        guard let node else { return [] }
        let thumbContainer = (node["thumbnail"] as? [String: Any]) ?? (node["thumbnailRenderer"] as? [String: Any])
        let fromMusic = (((thumbContainer?["musicThumbnailRenderer"] as? [String: Any])?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])
        let fromCropped = (((thumbContainer?["croppedSquareThumbnailRenderer"] as? [String: Any])?["thumbnail"] as? [String: Any])?["thumbnails"] as? [[String: Any]])
        let fromDirect = thumbContainer?["thumbnails"] as? [[String: Any]]
        return extractRawThumbs(fromMusic ?? fromCropped ?? fromDirect)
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
        // Skip "New playlist" / "Episodes for later" special action tiles without valid playlist prefix
        if browseId == "FEmusic_new_playlist" { return nil }
        let title = runsText(r["title"]) ?? "Playlist"
        let subtitle = runsText(r["subtitle"]) ?? ""
        let cover = extractThumbs(from: r).max(by: { $0.width < $1.width })?.url
        return PlaylistSummary(
            id: browseId,
            title: title,
            subtitle: subtitle,
            coverURL: cover,
            isAlbum: browseId.hasPrefix("MPRE")
        )
    }
}
