import Foundation
import SwiftUI

// MARK: - Core Music Models (compatible with Aeri Desktop `src/model.rs`)

struct ArtistLink: Codable, Hashable, Sendable {
    let name: String
    let id: String?
}

struct AlbumLink: Codable, Hashable, Sendable {
    let name: String
    let id: String?
}

struct Thumb: Codable, Hashable, Sendable {
    let url: String
    let width: Int
    let height: Int
}

struct Track: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let artists: [ArtistLink]
    let album: AlbumLink?
    let duration: Int?
    let thumbs: [Thumb]
    let explicit: Bool

    init(
        id: String,
        title: String,
        artists: [ArtistLink] = [],
        album: AlbumLink? = nil,
        duration: Int? = nil,
        thumbs: [Thumb] = [],
        explicit: Bool = false
    ) {
        self.id = id
        self.title = title
        self.artists = artists
        self.album = album
        self.duration = duration
        self.thumbs = thumbs
        self.explicit = explicit
    }

    var artistLine: String {
        let joined = artists.map(\.name).filter { !$0.isEmpty }.joined(separator: ", ")
        return joined.isEmpty ? "Unknown Artist" : joined
    }

    var rawArtworkURL: URL? {
        if let best = thumbs.max(by: { $0.width < $1.width }) {
            if let u = URL(string: Track.normalizeImageURL(best.url)) { return u }
        }
        return URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg")
    }

    var bestArtworkURL: URL? {
        if let best = thumbs.max(by: { $0.width < $1.width }) {
            let upgraded = Track.upgradeGoogleThumb(best.url)
            if let u = URL(string: upgraded) { return u }
        }
        return URL(string: "https://i.ytimg.com/vi/\(id)/hqdefault.jpg")
    }

    var durationMs: Int64 {
        Int64(max(0, duration ?? 0)) * 1000
    }

    static func normalizeImageURL(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix("//") { return "https:\(trimmed)" }
        return trimmed
    }

    /// Only upgrades standard `lh3.googleusercontent.com` square song thumbnails (`=w60-h60-l90-rj`).
    /// NEVER mutates signed playlist collage URLs (`yt3.googleusercontent.com`, `yt3.ggpht.com`, `-c-`, `-k-`, `-p-`, `=s`)
    /// which return HTTP 400/403 if size parameters are altered.
    static func upgradeGoogleThumb(_ raw: String) -> String {
        let normalized = normalizeImageURL(raw)
        guard normalized.contains("lh3.googleusercontent.com"),
              !normalized.contains("-c-"),
              !normalized.contains("-k-"),
              !normalized.contains("-p-"),
              let range = normalized.range(of: "=w\\d+-h\\d+-l\\d+-rj$", options: .regularExpression) else {
            return normalized
        }
        return normalized.replacingCharacters(in: range, with: "=w544-h544-l90-rj")
    }

    static func isValidVideoId(_ id: String) -> Bool {
        guard id.count == 11 else { return false }
        return id.utf8.allSatisfy { b in
            (b >= 65 && b <= 90) || (b >= 97 && b <= 122) || (b >= 48 && b <= 57) || b == 45 || b == 95
        }
    }
}

struct PlaylistSummary: Codable, Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let subtitle: String
    let coverURL: String?
    let isAlbum: Bool

    init(id: String, title: String, subtitle: String = "", coverURL: String? = nil, isAlbum: Bool = false) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.coverURL = coverURL
        self.isAlbum = isAlbum
    }

    var artworkURL: URL? {
        guard let coverURL, !coverURL.isEmpty else { return nil }
        // Keep exact signed playlist collage / custom cover URL intact (only normalize `//` scheme)
        return URL(string: Track.normalizeImageURL(coverURL))
    }
}

struct PlaylistDetail: Sendable {
    let id: String
    let title: String
    let subtitle: String
    let coverURL: String?
    let tracks: [Track]
}

// MARK: - Lyrics (Word-Synced & Line-Synced Karaoke)

struct LyricWord: Codable, Hashable, Sendable {
    let startMs: Int
    let endMs: Int
    let text: String
}

struct LyricLine: Codable, Identifiable, Hashable, Sendable {
    var id: Int { timeMs }
    let timeMs: Int
    let endMs: Int
    let text: String
    let words: [LyricWord]
    let isInstrumental: Bool

    init(
        timeMs: Int,
        endMs: Int = 0,
        text: String,
        words: [LyricWord] = [],
        isInstrumental: Bool = false
    ) {
        self.timeMs = timeMs
        self.endMs = endMs
        self.text = text
        self.words = words
        self.isInstrumental = isInstrumental
    }

    enum CodingKeys: String, CodingKey {
        case timeMs, endMs, text, words, isInstrumental
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.timeMs = try c.decode(Int.self, forKey: .timeMs)
        self.endMs = try c.decodeIfPresent(Int.self, forKey: .endMs) ?? 0
        self.text = try c.decode(String.self, forKey: .text)
        self.words = try c.decodeIfPresent([LyricWord].self, forKey: .words) ?? []
        self.isInstrumental = try c.decodeIfPresent(Bool.self, forKey: .isInstrumental) ?? false
    }
}

struct LyricsPayload: Codable, Hashable, Sendable {
    let synced: [LyricLine]
    let plain: String?
    let source: String
    let isWordSynced: Bool

    init(synced: [LyricLine], plain: String?, source: String, isWordSynced: Bool = false) {
        self.synced = synced
        self.plain = plain
        self.source = source
        self.isWordSynced = isWordSynced
    }

    enum CodingKeys: String, CodingKey {
        case synced, plain, source, isWordSynced
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.synced = try c.decode([LyricLine].self, forKey: .synced)
        self.plain = try c.decodeIfPresent(String.self, forKey: .plain)
        self.source = try c.decode(String.self, forKey: .source)
        self.isWordSynced = try c.decodeIfPresent(Bool.self, forKey: .isWordSynced) ?? false
    }
}

// MARK: - Playback & Device State

enum RepeatMode: String, Codable, CaseIterable, Sendable {
    case off
    case all
    case one

    var next: RepeatMode {
        switch self {
        case .off: return .all
        case .all: return .one
        case .one: return .off
        }
    }
}

enum DeviceMode: Equatable, Sendable {
    case phone
    case pc
}

struct QueueEntry: Identifiable, Hashable, Sendable {
    let index: Int
    let track: Track
    var id: String { "\(index)-\(track.id)" }
}

struct DesktopState: Sendable {
    var track: Track?
    var index: Int = 0
    var count: Int = 0
    var playing: Bool = false
    var loading: Bool = false
    var posMs: Int64 = 0
    var durMs: Int64 = 0
    var liked: Bool = false
    var disliked: Bool = false
    var repeatMode: RepeatMode = .off
    var shuffle: Bool = false
    var volume: Double = 1.0
    var jam: String? = nil
    var queueVersion: Int64 = 0
    var speed: Double = 1.0
    var cmd: Int64 = 0
    var receivedAt: Date = Date()

    func estimatedPositionMs(at now: Date = Date()) -> Int64 {
        var pos = posMs
        if playing && !loading {
            let elapsed = now.timeIntervalSince(receivedAt) * 1000.0 * max(0.1, speed)
            pos += Int64(max(0, elapsed))
        }
        if durMs > 0 {
            pos = min(pos, durMs)
        }
        return max(0, pos)
    }
}

struct LinkQueueTransfer: Sendable {
    let items: [Track]
    let index: Int
    let posMs: Int64
    let playing: Bool
    let repeatMode: RepeatMode
    let order: [String]?
    let title: String?
}

struct PairedDesktop: Codable, Equatable, Sendable {
    let phoneId: String
    let phoneName: String
    let desktopId: String
    var desktopName: String
    let pairKeyBase64: String
    var lastHost: String
    var lastPort: UInt16
}

struct DiscoveredDesktop: Identifiable, Hashable, Sendable {
    let id: String
    let name: String
    let host: String
    let port: UInt16
}

// MARK: - Formatting Helpers

enum TimeFormatter {
    static func format(ms: Int64) -> String {
        let totalSeconds = max(0, Int(ms / 1000))
        let hours = totalSeconds / 3600
        let minutes = (totalSeconds % 3600) / 60
        let seconds = totalSeconds % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%d:%02d", minutes, seconds)
    }

    static func formatBytes(_ bytes: Int64) -> String {
        let mb = Double(bytes) / (1024.0 * 1024.0)
        return String(format: "%.1f MB", mb)
    }
}
