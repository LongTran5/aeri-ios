import Foundation

/// Multi-source public synced karaoke lyrics engine (Unison TTML/LRC -> LRCLib -> YouTube Music timed/plain).
/// Strictly respects Aeri author's restriction on `lyrics.aerimusic.app`.
actor LyricsService {
    static let shared = LyricsService()

    private var cache: [String: LyricsPayload] = [:]

    func fetchLyrics(for track: Track, knownDurationSec: Int? = nil) async -> LyricsPayload? {
        let effectiveDurSec = (knownDurationSec ?? 0) > 0 ? knownDurationSec : track.duration
        let cacheKey = "\(track.id)::\(effectiveDurSec ?? 0)"
        if let cached = cache[cacheKey] { return cached }

        let cleanTitle = stripTitleNoise(track.title)
        let primaryArtist = stripArtistNoise(track.artistLine)
        let songMs = (effectiveDurSec ?? 0) > 0 ? (effectiveDurSec! * 1000) : 240_000
        let ytId = Track.isValidVideoId(track.id) ? track.id : ""

        // 1. Unison public community lyrics (true syllable / word-synced TTML)
        if let unison = await fetchUnison(videoId: ytId, title: cleanTitle, artist: primaryArtist, durationSec: effectiveDurSec ?? 0, songMs: songMs),
           !unison.synced.isEmpty {
            cache[cacheKey] = unison
            return unison
        }

        // 2. LRCLib (strict artist + duration proximity matching so covers/live edits never mis-sync)
        var fallbackPlain: LyricsPayload? = nil
        if let lrc = await fetchLRCLib(title: cleanTitle, artist: primaryArtist, durationSec: effectiveDurSec, songMs: songMs) {
            if !lrc.synced.isEmpty {
                cache[cacheKey] = lrc
                return lrc
            }
            fallbackPlain = lrc
        }

        // 3. YouTube Music own timed & plain lyrics (`ANDROID_MUSIC` MPLY + `WEB_REMIX` fallback)
        if !ytId.isEmpty, let ytm = await YouTubeMusicService.shared.fetchYouTubeLyrics(videoId: ytId) {
            if !ytm.synced.isEmpty {
                let normalized = finalizeLines(ytm.synced, songMs: songMs)
                let payload = LyricsPayload(synced: normalized, plain: ytm.plain, source: "YouTube Music", isWordSynced: false)
                cache[cacheKey] = payload
                return payload
            }
            if fallbackPlain == nil, let plain = ytm.plain, !plain.isEmpty {
                fallbackPlain = LyricsPayload(synced: [], plain: plain, source: "YouTube Music", isWordSynced: false)
            }
        }

        if let fallbackPlain {
            cache[cacheKey] = fallbackPlain
        }
        return fallbackPlain
    }

    // MARK: - Tier 1: Unison (Word / Syllable TTML & LRC)

    private func fetchUnison(videoId: String, title: String, artist: String, durationSec: Int, songMs: Int) async -> LyricsPayload? {
        var comps = URLComponents(string: "https://unison.betterlyrics.org/lyrics")
        var qItems: [URLQueryItem] = [
            URLQueryItem(name: "song", value: title),
            URLQueryItem(name: "artist", value: artist),
            URLQueryItem(name: "duration", value: String(durationSec)),
        ]
        if !videoId.isEmpty {
            qItems.insert(URLQueryItem(name: "v", value: videoId), at: 0)
        }
        comps?.queryItems = qItems
        guard let url = comps?.url else { return nil }
        var req = URLRequest(url: url)
        req.setValue("AeriIOS/1.1", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 8

        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let payload = json["data"] as? [String: Any],
              let text = payload["lyrics"] as? String, !text.isEmpty else {
            return nil
        }

        let format = (payload["format"] as? String)?.lowercased() ?? ""
        if format == "ttml" {
            let lines = parseTTML(text, songMs: songMs)
            guard !lines.isEmpty else { return nil }
            let hasWords = lines.contains { !$0.words.isEmpty }
            return LyricsPayload(synced: finalizeLines(lines, songMs: songMs), plain: nil, source: "Unison", isWordSynced: hasWords)
        } else if format == "lrc" {
            let lines = parseLrc(text)
            guard !lines.isEmpty else { return nil }
            let hasWords = lines.contains { !$0.words.isEmpty }
            return LyricsPayload(synced: finalizeLines(lines, songMs: songMs), plain: nil, source: "Unison", isWordSynced: hasWords)
        } else if format == "plain" {
            return LyricsPayload(synced: [], plain: text, source: "Unison", isWordSynced: false)
        }
        return nil
    }

    // MARK: - Tier 2: LRCLib Smart Multi-Query Search (Vietnamese & Global)

    private func fetchLRCLib(title: String, artist: String, durationSec: Int?, songMs: Int) async -> LyricsPayload? {
        guard !title.isEmpty else { return nil }
        let bareTitle = stripAllParentheses(title)

        // A) Direct exact match
        var getComps = URLComponents(string: "https://lrclib.net/api/get")
        var items = [
            URLQueryItem(name: "track_name", value: title),
            URLQueryItem(name: "artist_name", value: artist),
        ]
        if let dur = durationSec, dur > 0 {
            items.append(URLQueryItem(name: "duration", value: String(dur)))
        }
        getComps?.queryItems = items
        if let url = getComps?.url, let exact = await requestLRCLibOne(url: url, songMs: songMs), !exact.synced.isEmpty {
            return exact
        }

        // B) Progressive search waterfall: clean+artist -> bare+artist -> clean only -> bare only
        var queries: [[URLQueryItem]] = []
        if !artist.isEmpty {
            queries.append([URLQueryItem(name: "q", value: "\(title) \(artist)")])
            if bareTitle != title && !bareTitle.isEmpty {
                queries.append([URLQueryItem(name: "q", value: "\(bareTitle) \(artist)")])
            }
        }
        queries.append([URLQueryItem(name: "q", value: title)])
        if bareTitle != title && !bareTitle.isEmpty {
            queries.append([URLQueryItem(name: "q", value: bareTitle)])
        }

        var bestPlain: LyricsPayload? = nil
        var fallbackSynced: LyricsPayload? = nil
        for qItems in queries {
            var comps = URLComponents(string: "https://lrclib.net/api/search")
            comps?.queryItems = qItems
            guard let url = comps?.url else { continue }
            if let result = await requestLRCLibSearch(
                url: url,
                expectedTitle: bareTitle.isEmpty ? title : bareTitle,
                expectedArtist: artist,
                expectedDurationSec: durationSec,
                songMs: songMs
            ) {
                if !result.payload.synced.isEmpty {
                    if result.isCloseDuration { return result.payload }
                    if fallbackSynced == nil { fallbackSynced = result.payload }
                } else if bestPlain == nil {
                    bestPlain = result.payload
                }
            }
        }
        return fallbackSynced ?? bestPlain
    }

    private func requestLRCLibOne(url: URL, songMs: Int) async -> LyricsPayload? {
        var req = URLRequest(url: url)
        req.setValue("AeriIOS/1.2 (https://github.com/grapedjuice/aeri)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 8
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return nil
        }
        return decodeLrcJson(json, songMs: songMs)
    }

    private func foldForCompare(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .replacingOccurrences(of: "đ", with: "d")
            .replacingOccurrences(of: "[^a-z0-9 ]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func requestLRCLibSearch(
        url: URL,
        expectedTitle: String,
        expectedArtist: String,
        expectedDurationSec: Int?,
        songMs: Int
    ) async -> (payload: LyricsPayload, isCloseDuration: Bool)? {
        var req = URLRequest(url: url)
        req.setValue("AeriIOS/1.2 (https://github.com/grapedjuice/aeri)", forHTTPHeaderField: "User-Agent")
        req.timeoutInterval = 8
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, http.statusCode == 200,
              let list = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              !list.isEmpty else {
            return nil
        }

        let wantTitle = foldForCompare(expectedTitle)
        let wantArtist = foldForCompare(expectedArtist)
        let syncedHits = list.filter { ($0["syncedLyrics"] as? String)?.isEmpty == false }

        if !syncedHits.isEmpty {
            let scored: [([String: Any], Double, Double, Bool)] = syncedHits.map { item in
                let durDiff: Double
                if let expected = expectedDurationSec, expected > 0 {
                    let candDur = (item["duration"] as? NSNumber)?.doubleValue ?? 0
                    durDiff = candDur > 0 ? abs(candDur - Double(expected)) : 25.0
                } else {
                    durDiff = 0.0
                }
                let candTitle = foldForCompare((item["trackName"] as? String) ?? "")
                let candArtist = foldForCompare((item["artistName"] as? String) ?? "")
                let titleMatch = !wantTitle.isEmpty && (candTitle.contains(wantTitle) || wantTitle.contains(candTitle))
                let artistMatch = !wantArtist.isEmpty && (candArtist.contains(wantArtist) || wantArtist.contains(candArtist))
                let penalty = (titleMatch ? 0.0 : 25.0) + (artistMatch ? 0.0 : 12.0)
                return (item, durDiff + penalty, durDiff, titleMatch)
            }.sorted { $0.1 < $1.1 }

            if let best = scored.first, let decoded = decodeLrcJson(best.0, songMs: songMs) {
                let isClose = (expectedDurationSec == nil || expectedDurationSec == 0 || best.2 <= 12.0)
                if isClose || best.3 {
                    return (decoded, isClose)
                }
            }
        }

        if let plain = decodeLrcJson(list[0], songMs: songMs) {
            return (plain, false)
        }
        return nil
    }

    private func decodeLrcJson(_ json: [String: Any], songMs: Int) -> LyricsPayload? {
        let syncedRaw = json["syncedLyrics"] as? String
        let plain = json["plainLyrics"] as? String
        let parsed = parseLrc(syncedRaw ?? "")
        guard !parsed.isEmpty || (plain != nil && !(plain!.isEmpty)) else { return nil }
        let finalized = finalizeLines(parsed, songMs: songMs)
        let hasWords = finalized.contains { !$0.words.isEmpty }
        return LyricsPayload(synced: finalized, plain: plain, source: "LRCLib", isWordSynced: hasWords)
    }

    // MARK: - Title & Artist Normalization (Vietnamese + English YouTube Music titles)

    private func stripTitleNoise(_ s: String) -> String {
        var out = s
        // Strip "| OFFICIAL MUSIC VIDEO", "- Official M/V", etc.
        if let pipe = out.range(of: "\\s*[|\\-–—]\\s*(?:official|m/?v|music\\s+video|lyric|audio|visualizer|live|full\\s+hd).*$", options: [.regularExpression, .caseInsensitive]) {
            out.removeSubrange(pipe)
        }
        // Strip Vietnamese "(cùng với ...)", "(với ...)" and English "(feat. ...)", "(M/V)", "(Official ...)"
        out = out.replacingOccurrences(
            of: "\\s*[\\(\\[](?:cùng\\s+với|với|official|audio|video|lyrics?|m/?v|hd|4k|visualizer|prod\\.?|feat\\.?|ft\\.?)[^\\)\\]]*[\\)\\]]",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        // Strip unparenthesized " ft. ..." / " feat. ..."
        out = out.replacingOccurrences(
            of: "\\s+(?:ft\\.?|feat\\.?)\\s+.*$",
            with: "",
            options: [.regularExpression, .caseInsensitive]
        )
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func stripAllParentheses(_ s: String) -> String {
        s.replacingOccurrences(of: "\\s*[\\(\\[][^\\)\\]]*[\\)\\]]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func stripArtistNoise(_ s: String) -> String {
        var out = s
        // Split Vietnamese " và " and standard separators before taking primary artist
        for sep in [" và ", " & ", " x ", " ft. ", " feat. ", ",", "•"] {
            if let r = out.range(of: sep, options: .caseInsensitive) {
                out = String(out[..<r.lowerBound])
            }
        }
        out = out.replacingOccurrences(of: "\\s*-\\s*Topic$", with: "", options: [.regularExpression, .caseInsensitive])
        out = out.replacingOccurrences(of: "\\s*Official$", with: "", options: [.regularExpression, .caseInsensitive])
        return out.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: - LRC & Enhanced Word-Synced LRC Parser

    func parseLrc(_ text: String) -> [LyricLine] {
        guard !text.isEmpty else { return [] }
        let linePattern = "\\[(\\d{1,2}):(\\d{2})(?:[.:](\\d{1,3}))?\\]"
        let wordPattern = "<(\\d{1,2}):(\\d{2})(?:[.:](\\d{1,3}))?>"
        guard let lineRegex = try? NSRegularExpression(pattern: linePattern),
              let wordRegex = try? NSRegularExpression(pattern: wordPattern) else { return [] }

        var result: [LyricLine] = []
        for rawLine in text.components(separatedBy: .newlines) {
            let ns = rawLine as NSString
            let matches = lineRegex.matches(in: rawLine, range: NSRange(location: 0, length: ns.length))
            guard !matches.isEmpty else { continue }
            let body = lineRegex.stringByReplacingMatches(
                in: rawLine,
                range: NSRange(location: 0, length: ns.length),
                withTemplate: ""
            ).trimmingCharacters(in: .whitespaces)
            guard !body.isEmpty else { continue }

            // Check for enhanced word-level timestamps `<mm:ss.xx>word`
            let bodyNS = body as NSString
            let wMatches = wordRegex.matches(in: body, range: NSRange(location: 0, length: bodyNS.length))
            var parsedWords: [LyricWord] = []
            let cleanText: String

            if !wMatches.isEmpty {
                var cleanBuf = ""
                for (i, wm) in wMatches.enumerated() {
                    let startMs = extractTimestampMs(ns: bodyNS, match: wm)
                    let segStart = wm.range.location + wm.range.length
                    let segEnd = (i + 1 < wMatches.count) ? wMatches[i + 1].range.location : bodyNS.length
                    let segText = bodyNS.substring(with: NSRange(location: segStart, length: max(0, segEnd - segStart)))
                    if !segText.isEmpty {
                        cleanBuf += segText
                        parsedWords.append(LyricWord(startMs: startMs, endMs: 0, text: segText))
                    }
                }
                cleanText = cleanBuf.trimmingCharacters(in: .whitespaces)
            } else {
                cleanText = body
            }
            guard !cleanText.isEmpty else { continue }

            for m in matches {
                let ts = extractTimestampMs(ns: ns, match: m)
                result.append(LyricLine(timeMs: ts, endMs: 0, text: cleanText, words: parsedWords))
            }
        }
        return result.sorted { $0.timeMs < $1.timeMs }
    }

    private func extractTimestampMs(ns: NSString, match: NSTextCheckingResult) -> Int {
        let min = Int(ns.substring(with: match.range(at: 1))) ?? 0
        let sec = Int(ns.substring(with: match.range(at: 2))) ?? 0
        var ms = 0
        if match.range(at: 3).location != NSNotFound {
            let frac = ns.substring(with: match.range(at: 3)).padding(toLength: 3, withPad: "0", startingAt: 0)
            ms = Int(frac.prefix(3)) ?? 0
        }
        return min * 60_000 + sec * 1000 + ms
    }

    // MARK: - Unison Apple-Style TTML Parser (Syllable/Word Karaoke)

    private func parseTTML(_ xml: String, songMs: Int) -> [LyricLine] {
        guard let pRegex = try? NSRegularExpression(pattern: "<p\\b([^>]*)>([\\s\\S]*?)</p>", options: [.caseInsensitive]),
              let spanRegex = try? NSRegularExpression(pattern: "<span\\b([^>]*)>([\\s\\S]*?)</span>", options: [.caseInsensitive]) else {
            return []
        }

        let ns = xml as NSString
        let pMatches = pRegex.matches(in: xml, range: NSRange(location: 0, length: ns.length))
        var lines: [LyricLine] = []

        for pm in pMatches {
            let attrs = ns.substring(with: pm.range(at: 1))
            let inner = ns.substring(with: pm.range(at: 2))
            guard let beginStr = extractAttr("begin", from: attrs),
                  let beginMs = parseTTMLTimeMs(beginStr) else { continue }
            let endMs = extractAttr("end", from: attrs).flatMap(parseTTMLTimeMs) ?? 0

            let innerNS = inner as NSString
            let sMatches = spanRegex.matches(in: inner, range: NSRange(location: 0, length: innerNS.length))
            var words: [LyricWord] = []
            var assembled = ""

            if !sMatches.isEmpty {
                var cursor = 0
                for sm in sMatches {
                    let sAttrs = innerNS.substring(with: sm.range(at: 1))
                    let rawWord = decodeXMLEntities(stripXMLTags(innerNS.substring(with: sm.range(at: 2))))
                    guard let wb = extractAttr("begin", from: sAttrs).flatMap(parseTTMLTimeMs) else { continue }
                    let we = extractAttr("end", from: sAttrs).flatMap(parseTTMLTimeMs) ?? (wb + 350)

                    // Preserve whitespace between consecutive <span> tags
                    let between = (sm.range.location > cursor)
                        ? innerNS.substring(with: NSRange(location: cursor, length: sm.range.location - cursor))
                        : ""
                    let prefixSpace = (between.contains(" ") || between.contains("\n")) && !assembled.isEmpty && !assembled.hasSuffix(" ") ? " " : ""
                    let piece = prefixSpace + rawWord
                    if !piece.isEmpty {
                        assembled += piece
                        words.append(LyricWord(startMs: wb, endMs: max(wb + 80, we), text: piece))
                    }
                    cursor = sm.range.location + sm.range.length
                }
            }

            let lineText = (assembled.isEmpty ? decodeXMLEntities(stripXMLTags(inner)) : assembled)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !lineText.isEmpty else { continue }
            lines.append(LyricLine(timeMs: beginMs, endMs: endMs, text: lineText, words: words))
        }
        return lines.sorted { $0.timeMs < $1.timeMs }
    }

    private func extractAttr(_ name: String, from attrs: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: "\\b\(name)\\s*=\\s*\"([^\"]+)\"", options: [.caseInsensitive]) else {
            return nil
        }
        let ns = attrs as NSString
        guard let m = regex.firstMatch(in: attrs, range: NSRange(location: 0, length: ns.length)) else { return nil }
        return ns.substring(with: m.range(at: 1))
    }

    private func parseTTMLTimeMs(_ raw: String) -> Int? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasSuffix("s"), let secs = Double(trimmed.dropLast()) {
            return Int(secs * 1000.0)
        }
        let parts = trimmed.split(separator: ":").map(String.init)
        if parts.count == 3, let h = Double(parts[0]), let m = Double(parts[1]), let s = Double(parts[2]) {
            return Int((h * 3600.0 + m * 60.0 + s) * 1000.0)
        }
        if parts.count == 2, let m = Double(parts[0]), let s = Double(parts[1]) {
            return Int((m * 60.0 + s) * 1000.0)
        }
        if let secs = Double(trimmed) {
            return Int(secs * 1000.0)
        }
        return nil
    }

    private func stripXMLTags(_ s: String) -> String {
        s.replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
    }

    private func decodeXMLEntities(_ s: String) -> String {
        s.replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&#39;", with: "'")
            .replacingOccurrences(of: "&apos;", with: "'")
    }

    // MARK: - Finalize End Timestamps & Insert Instrumental Breaks (`lyrics.rs` 5000ms rule)

    private func finalizeLines(_ raw: [LyricLine], songMs: Int) -> [LyricLine] {
        guard !raw.isEmpty else { return [] }
        let sorted = raw.sorted { $0.timeMs < $1.timeMs }
        var timed: [LyricLine] = []
        timed.reserveCapacity(sorted.count)

        for i in 0..<sorted.count {
            let cur = sorted[i]
            let nextStart = (i + 1 < sorted.count) ? sorted[i + 1].timeMs : max(cur.timeMs + 4000, songMs)
            let resolvedEnd = (cur.endMs > cur.timeMs) ? cur.endMs : max(cur.timeMs + 600, min(nextStart, cur.timeMs + 8500))

            var fixedWords: [LyricWord] = []
            if !cur.words.isEmpty {
                for wi in 0..<cur.words.count {
                    let w = cur.words[wi]
                    let wNext = (wi + 1 < cur.words.count) ? cur.words[wi + 1].startMs : resolvedEnd
                    let wEnd = (w.endMs > w.startMs) ? w.endMs : max(w.startMs + 100, wNext)
                    fixedWords.append(LyricWord(startMs: w.startMs, endMs: wEnd, text: w.text))
                }
            }
            timed.append(LyricLine(timeMs: cur.timeMs, endMs: resolvedEnd, text: cur.text, words: fixedWords, isInstrumental: cur.isInstrumental))
        }

        // Insert subtle Aeri instrumental break rows for gaps > 5.5s
        var out: [LyricLine] = []
        if let first = timed.first, first.timeMs > 5500 {
            out.append(LyricLine(timeMs: 0, endMs: first.timeMs - 200, text: "• • •", isInstrumental: true))
        }
        for i in 0..<timed.count {
            out.append(timed[i])
            if i + 1 < timed.count {
                let gapStart = timed[i].endMs
                let gapEnd = timed[i + 1].timeMs
                if gapEnd - gapStart > 5500 {
                    out.append(LyricLine(timeMs: gapStart + 300, endMs: gapEnd - 200, text: "• • •", isInstrumental: true))
                }
            }
        }
        return out
    }
}
