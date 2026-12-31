import Foundation

enum ExternalCatalogError: LocalizedError {
    case invalidSpotifyLink
    case emptyResults
    case noPlayableMatch

    var errorDescription: String? {
        switch self {
        case .invalidSpotifyLink: return "Không đọc được dữ liệu từ liên kết Spotify này."
        case .emptyResults: return "Không tìm thấy bài hát phù hợp."
        case .noPlayableMatch: return "Không tìm được bản phát tương ứng cho bài hát này."
        }
    }
}

struct SpotifyLinkResult: Sendable {
    let title: String?
    let coverURL: URL?
    let tracks: [Track]
}

/// Handles:
/// 1. Direct Spotify Track / Album / Playlist URL resolution via Spotify public embed metadata
/// 2. Official Studio Catalog Search (Deezer + Apple Music/iTunes VN) with crisp 1000-1200px covers
/// 3. Clean title+artist+duration cross-matching to full-length YouTube Music / SoundCloud playback
actor ExternalCatalogService {
    static let shared = ExternalCatalogService()

    private let webUA = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/134.0.0.0 Safari/537.36"
    private var resolvedMatchCache: [String: Track] = [:]

    // MARK: - Spotify Link Detection & Embed Importer

    static func detectSpotifyLink(_ raw: String) -> (type: String, id: String)? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }

        let patterns = [
            "https?://open\\.spotify\\.com/(?:intl-[a-zA-Z-]+/)?(track|album|playlist)/([A-Za-z0-9]{22})",
            "spotify:(track|album|playlist):([A-Za-z0-9]{22})",
        ]
        let ns = trimmed as NSString
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let m = regex.firstMatch(in: trimmed, range: NSRange(location: 0, length: ns.length)),
                  m.numberOfRanges >= 3 else { continue }
            let kind = ns.substring(with: m.range(at: 1))
            let spId = ns.substring(with: m.range(at: 2))
            return (kind, spId)
        }
        return nil
    }

    func fetchSpotifyLink(type: String, id: String) async throws -> SpotifyLinkResult {
        guard let url = URL(string: "https://open.spotify.com/embed/\(type)/\(id)") else {
            throw ExternalCatalogError.invalidSpotifyLink
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 12
        req.setValue(webUA, forHTTPHeaderField: "User-Agent")

        let (data, resp) = try await URLSession.shared.data(for: req)
        if let http = resp as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
            throw ExternalCatalogError.invalidSpotifyLink
        }
        guard let html = String(data: data, encoding: .utf8),
              let nextDataPattern = try? NSRegularExpression(pattern: "<script id=\"__NEXT_DATA__\"[^>]*>([\\s\\S]*?)</script>") else {
            throw ExternalCatalogError.invalidSpotifyLink
        }

        let ns = html as NSString
        guard let m = nextDataPattern.firstMatch(in: html, range: NSRange(location: 0, length: ns.length)),
              m.numberOfRanges >= 2 else {
            throw ExternalCatalogError.invalidSpotifyLink
        }
        let jsonStr = ns.substring(with: m.range(at: 1))
        guard let jsonData = jsonStr.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any],
              let entity = ((((root["props"] as? [String: Any])?["pageProps"] as? [String: Any])?["state"] as? [String: Any])?["data"] as? [String: Any])?["entity"] as? [String: Any] else {
            throw ExternalCatalogError.invalidSpotifyLink
        }

        let title = (entity["name"] as? String) ?? (entity["title"] as? String)
        let coverStr = pickLargestSpotifyCover(entity: entity)
        let coverURL = coverStr.flatMap(URL.init(string:))
        var entityThumbs: [Thumb] = []
        if let coverStr {
            entityThumbs.append(Thumb(url: coverStr, width: 640, height: 640))
        }

        if type == "track" {
            let trackName = (entity["name"] as? String) ?? (entity["title"] as? String) ?? "Spotify Track"
            let rawArtists = ((entity["artists"] as? [[String: Any]]) ?? []).compactMap { $0["name"] as? String }
            let artists = rawArtists.map { ArtistLink(name: $0, id: nil) }
            let durMs = (entity["duration"] as? NSNumber)?.int64Value
            let explicit = (entity["isExplicit"] as? Bool) ?? false
            let t = Track(
                id: "sp:\(id)",
                title: trackName,
                artists: artists,
                album: nil,
                duration: durMs.map { Int($0 / 1000) },
                thumbs: entityThumbs,
                explicit: explicit
            )
            return SpotifyLinkResult(title: trackName, coverURL: coverURL, tracks: [t])
        }

        let rawList = (entity["trackList"] as? [[String: Any]]) ?? []
        var tracks: [Track] = []
        var seen = Set<String>()
        for entry in rawList.prefix(100) {
            guard let tTitle = (entry["title"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !tTitle.isEmpty else { continue }
            let uri = (entry["uri"] as? String) ?? ""
            let trackId = uri.split(separator: ":").last.map(String.init) ?? UUID().uuidString.replacingOccurrences(of: "-", with: "")
            let spId = "sp:\(trackId)"
            guard seen.insert(spId).inserted else { continue }

            let rawSub = ((entry["subtitle"] as? String) ?? "")
                .replacingOccurrences(of: "\u{00A0}", with: " ")
            let artists = rawSub
                .components(separatedBy: ",")
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map { ArtistLink(name: $0, id: nil) }
            let durMs = (entry["duration"] as? NSNumber)?.int64Value
            let explicit = (entry["isExplicit"] as? Bool) ?? false
            let itemCover = pickLargestSpotifyCover(entity: entry) ?? coverStr
            var thumbs: [Thumb] = []
            if let itemCover {
                let hdCover = Track.upgradeArtworkURL(itemCover, px: 640)
                thumbs.append(Thumb(url: hdCover, width: 640, height: 640))
                if hdCover != itemCover {
                    thumbs.append(Thumb(url: itemCover, width: 300, height: 300))
                }
            }

            tracks.append(Track(
                id: spId,
                title: tTitle,
                artists: artists,
                album: title.map { AlbumLink(name: $0, id: nil) },
                duration: durMs.map { Int($0 / 1000) },
                thumbs: thumbs,
                explicit: explicit
            ))
        }
        guard !tracks.isEmpty else { throw ExternalCatalogError.invalidSpotifyLink }
        return SpotifyLinkResult(title: title, coverURL: coverURL, tracks: tracks)
    }

    private func pickLargestSpotifyCover(entity: [String: Any]) -> String? {
        if let sources = (entity["coverArt"] as? [String: Any])?["sources"] as? [[String: Any]], !sources.isEmpty {
            let sorted = sources.sorted {
                (($0["width"] as? NSNumber)?.intValue ?? 0) > (($1["width"] as? NSNumber)?.intValue ?? 0)
            }
            if let url = sorted.first?["url"] as? String, !url.isEmpty { return url }
        }
        if let images = (entity["visualIdentity"] as? [String: Any])?["image"] as? [[String: Any]], !images.isEmpty {
            let sorted = images.sorted {
                (($0["maxWidth"] as? NSNumber)?.intValue ?? 0) > (($1["maxWidth"] as? NSNumber)?.intValue ?? 0)
            }
            if let url = sorted.first?["url"] as? String, !url.isEmpty { return url }
        }
        return nil
    }

    // MARK: - Studio Catalog Search (Deezer + Apple Music/iTunes VN)

    func searchStudioCatalog(query: String) async throws -> [Track] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }

        async let itunesTask = searchItunesVN(query: q)
        async let deezerTask = searchDeezer(query: q)
        let (itunes, deezer) = await (itunesTask, deezerTask)

        var combined: [Track] = []
        let maxLen = max(itunes.count, deezer.count)
        for i in 0..<maxLen {
            if i < deezer.count { combined.append(deezer[i]) }
            if i < itunes.count { combined.append(itunes[i]) }
        }

        let queryFold = foldForMatch(q)
        let queryTokens = queryFold.split(separator: " ").map(String.init).filter { $0.count >= 2 }

        var deduped: [Track] = []
        var seenPairs = Set<String>()
        for t in combined {
            let key = "\(foldForMatch(t.title))|\(foldForMatch(t.artists.first?.name ?? t.artistLine))"
            if seenPairs.insert(key).inserted {
                deduped.append(t)
            }
        }

        // Rank exact title/artist studio hits higher
        let ranked = deduped.sorted { a, b in
            catalogRelevanceScore(a, queryFold: queryFold, tokens: queryTokens) > catalogRelevanceScore(b, queryFold: queryFold, tokens: queryTokens)
        }
        return Array(ranked.prefix(30))
    }

    private func catalogRelevanceScore(_ t: Track, queryFold: String, tokens: [String]) -> Int {
        let titleF = foldForMatch(t.title)
        let artistF = foldForMatch(t.artistLine)
        let full = "\(titleF) \(artistF)"
        var score = 0
        if titleF == queryFold || artistF == queryFold { score += 50 }
        if titleF.contains(queryFold) || artistF.contains(queryFold) { score += 25 }
        for tok in tokens {
            if full.contains(tok) { score += 8 }
        }
        return score
    }

    private func searchItunesVN(query: String) async -> [Track] {
        var comps = URLComponents(string: "https://itunes.apple.com/search")
        comps?.queryItems = [
            URLQueryItem(name: "term", value: query),
            URLQueryItem(name: "media", value: "music"),
            URLQueryItem(name: "entity", value: "song"),
            URLQueryItem(name: "limit", value: "20"),
            URLQueryItem(name: "country", value: "VN"),
        ]
        guard let url = comps?.url else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]] else {
            return []
        }

        var out: [Track] = []
        for item in results {
            guard let trackId = (item["trackId"] as? NSNumber)?.int64Value,
                  let title = item["trackName"] as? String, !title.isEmpty else { continue }
            let artistName = (item["artistName"] as? String) ?? ""
            let albumName = item["collectionName"] as? String
            let durMs = (item["trackTimeMillis"] as? NSNumber)?.int64Value
            let explicit = (item["trackExplicitness"] as? String)?.lowercased() == "explicit"

            var thumbs: [Thumb] = []
            if let art100 = item["artworkUrl100"] as? String, !art100.isEmpty {
                let art1200 = Track.upgradeArtworkURL(art100, px: 1200)
                thumbs.append(Thumb(url: art1200, width: 1200, height: 1200))
                if art1200 != art100 {
                    thumbs.append(Thumb(url: art100, width: 100, height: 100))
                }
            }

            out.append(Track(
                id: "sp:it-\(trackId)",
                title: title,
                artists: artistName.isEmpty ? [] : [ArtistLink(name: artistName, id: nil)],
                album: albumName.map { AlbumLink(name: $0, id: nil) },
                duration: durMs.map { Int($0 / 1000) },
                thumbs: thumbs,
                explicit: explicit
            ))
        }
        return out
    }

    private func searchDeezer(query: String) async -> [Track] {
        var comps = URLComponents(string: "https://api.deezer.com/search")
        comps?.queryItems = [
            URLQueryItem(name: "q", value: query),
            URLQueryItem(name: "limit", value: "20"),
        ]
        guard let url = comps?.url else { return [] }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = obj["data"] as? [[String: Any]] else {
            return []
        }

        var out: [Track] = []
        for item in list {
            guard let rawId = (item["id"] as? NSNumber)?.int64Value,
                  let title = item["title"] as? String, !title.isEmpty else { continue }
            let artistName = ((item["artist"] as? [String: Any])?["name"] as? String) ?? ""
            let albumDict = item["album"] as? [String: Any]
            let albumName = albumDict?["title"] as? String
            let durSec = (item["duration"] as? NSNumber)?.intValue
            let explicit = (item["explicit_lyrics"] as? Bool) ?? false

            var thumbs: [Thumb] = []
            if let xl = albumDict?["cover_xl"] as? String, !xl.isEmpty {
                thumbs.append(Thumb(url: xl, width: 1000, height: 1000))
            }
            if let big = albumDict?["cover_big"] as? String, !big.isEmpty {
                thumbs.append(Thumb(url: big, width: 500, height: 500))
            }

            out.append(Track(
                id: "sp:dz-\(rawId)",
                title: title,
                artists: artistName.isEmpty ? [] : [ArtistLink(name: artistName, id: nil)],
                album: albumName.map { AlbumLink(name: $0, id: nil) },
                duration: durSec,
                thumbs: thumbs,
                explicit: explicit
            ))
        }
        return out
    }

    // MARK: - Cross-Match Studio Track -> Full Playable YouTube Music / SoundCloud Stream

    func resolvePlayableMatch(for track: Track) async throws -> Track {
        if let cached = resolvedMatchCache[track.id] {
            return cached
        }
        let searchQuery = "\(track.title) \(track.artistLine)".trimmingCharacters(in: .whitespacesAndNewlines)
        let targetTitle = foldForMatch(track.title)
        let targetArtist = foldForMatch(track.artistLine)
        let targetDur = track.duration ?? 0

        if let res = try? await YouTubeMusicService.shared.search(query: searchQuery, filter: .songs),
           !res.songs.isEmpty {
            let bestYT = res.songs.max { a, b in
                matchScore(a, targetTitle: targetTitle, targetArtist: targetArtist, targetDur: targetDur)
                    < matchScore(b, targetTitle: targetTitle, targetArtist: targetArtist, targetDur: targetDur)
            } ?? res.songs[0]
            let combined = Track(
                id: bestYT.id,
                title: track.title,
                artists: track.artists.isEmpty ? bestYT.artists : track.artists,
                album: track.album ?? bestYT.album,
                duration: track.duration ?? bestYT.duration,
                thumbs: track.thumbs.isEmpty ? bestYT.thumbs : track.thumbs,
                explicit: track.explicit || bestYT.explicit
            )
            resolvedMatchCache[track.id] = combined
            return combined
        }

        if let scMatches = try? await SoundCloudService.shared.searchTracks(query: searchQuery, limit: 5),
           let bestSC = scMatches.first {
            let combined = Track(
                id: bestSC.id,
                title: track.title,
                artists: track.artists.isEmpty ? bestSC.artists : track.artists,
                album: track.album,
                duration: track.duration ?? bestSC.duration,
                thumbs: track.thumbs.isEmpty ? bestSC.thumbs : track.thumbs,
                explicit: track.explicit
            )
            resolvedMatchCache[track.id] = combined
            return combined
        }

        throw ExternalCatalogError.noPlayableMatch
    }

    private func matchScore(_ cand: Track, targetTitle: String, targetArtist: String, targetDur: Int) -> Double {
        let candTitle = foldForMatch(cand.title)
        let candArtist = foldForMatch(cand.artistLine)
        var score = 0.0
        if candTitle == targetTitle { score += 50 }
        else if !targetTitle.isEmpty && (candTitle.contains(targetTitle) || targetTitle.contains(candTitle)) { score += 28 }
        if !targetArtist.isEmpty && (candArtist.contains(targetArtist) || targetArtist.contains(candArtist)) { score += 24 }
        if targetDur > 0, let cd = cand.duration, cd > 0 {
            let diff = abs(cd - targetDur)
            if diff <= 3 { score += 22 }
            else if diff <= 12 { score += 12 }
            else { score -= Double(min(30, diff)) * 0.5 }
        }
        return score
    }

    private func foldForMatch(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "[^a-z0-9 ]", with: " ", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
