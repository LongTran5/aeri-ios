import Foundation

/// Public LRCLib synced karaoke lyrics client (respects Aeri author's restriction on `lyrics.aerimusic.app`).
actor LyricsService {
    static let shared = LyricsService()

    private var cache: [String: LyricsPayload] = [:]

    func fetchLyrics(for track: Track) async -> LyricsPayload? {
        let cleanTitle = stripNoise(track.title)
        let primaryArtist = track.artistLine.components(separatedBy: CharacterSet(charactersIn: ",&•")).first?.trimmingCharacters(in: .whitespaces) ?? ""
        guard !cleanTitle.isEmpty else { return nil }

        let key = "\(cleanTitle.lowercased())::\(primaryArtist.lowercased())"
        if let cached = cache[key] { return cached }

        // 1. Exact lookup
        var comps = URLComponents(string: "https://lrclib.net/api/get")
        var items = [
            URLQueryItem(name: "track_name", value: cleanTitle),
            URLQueryItem(name: "artist_name", value: primaryArtist),
        ]
        if let dur = track.duration, dur > 0 {
            items.append(URLQueryItem(name: "duration", value: String(dur)))
        }
        comps?.queryItems = items

        if let url = comps?.url, let payload = await requestOne(url: url) {
            cache[key] = payload
            return payload
        }

        // 2. Fuzzy search fallback
        var searchComps = URLComponents(string: "https://lrclib.net/api/search")
        searchComps?.queryItems = [URLQueryItem(name: "q", value: "\(cleanTitle) \(primaryArtist)".trimmingCharacters(in: .whitespaces))]
        if let url = searchComps?.url, let payload = await requestSearch(url: url) {
            cache[key] = payload
            return payload
        }

        return nil
    }

    private func requestOne(url: URL) async -> LyricsPayload? {
        var req = URLRequest(url: url)
        req.setValue("AeriIOS/1.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 10
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return decodeLrcJson(json)
    }

    private func requestSearch(url: URL) async -> LyricsPayload? {
        var req = URLRequest(url: url)
        req.setValue("AeriIOS/1.0", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 10
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !list.isEmpty else {
            return nil
        }
        let chosen = list.first(where: { ($0["syncedLyrics"] as? String)?.isEmpty == false }) ?? list[0]
        return decodeLrcJson(chosen)
    }

    private func decodeLrcJson(_ json: [String: Any]) -> LyricsPayload? {
        let syncedRaw = json["syncedLyrics"] as? String
        let plain = json["plainLyrics"] as? String
        let lines = parseLrc(syncedRaw ?? "")
        guard !lines.isEmpty || (plain != nil && !(plain!.isEmpty)) else { return nil }
        return LyricsPayload(synced: lines, plain: plain, source: "LRCLib")
    }

    private func stripNoise(_ s: String) -> String {
        s.replacingOccurrences(
            of: "\\s*[\\(\\[](?:official|audio|video|lyrics|mv|feat\\.?[^\\)\\]]*)[\\)\\]]",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        ).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func parseLrc(_ text: String) -> [LyricLine] {
        guard !text.isEmpty else { return [] }
        let pattern = "\\[(\\d{1,2}):(\\d{2})(?:\\.(\\d{1,3}))?\\]"
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return [] }

        var result: [LyricLine] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let ns = rawLine as NSString
            let matches = regex.matches(in: rawLine, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let clean = regex.stringByReplacingMatches(
                in: rawLine,
                range: NSRange(location: 0, length: ns.length),
                withTemplate: ""
            ).trimmingCharacters(in: .whitespaces)
            guard !clean.isEmpty else { continue }

            for m in matches {
                let min = Int(ns.substring(with: m.range(at: 1))) ?? 0
                let sec = Int(ns.substring(with: m.range(at: 2))) ?? 0
                var ms = 0
                if m.range(at: 3).location != NSNotFound {
                    let frac = ns.substring(with: m.range(at: 3)).padding(toLength: 3, withPad: "0", startingAt: 0)
                    ms = Int(frac.prefix(3)) ?? 0
                }
                result.append(LyricLine(timeMs: min * 60_000 + sec * 1000 + ms, text: clean))
            }
        }
        return result.sorted { $0.timeMs < $1.timeMs }
    }
}
