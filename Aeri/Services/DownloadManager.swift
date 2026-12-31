import Foundation

struct OfflineTrackRecord: Codable, Identifiable, Hashable, Sendable {
    let track: Track
    let audioFilename: String
    let artworkFilename: String?
    let lyrics: LyricsPayload?
    let fileSizeBytes: Int64
    let savedAt: Date

    var id: String { track.id }
}

/// Manages true offline music downloads (.m4a audio + cover art + synced lyrics)
/// plus local Liked Songs & Listening History stored permanently on iPhone.
@MainActor
final class DownloadManager: ObservableObject {
    static let shared = DownloadManager()

    @Published private(set) var downloads: [OfflineTrackRecord] = []
    @Published private(set) var downloadingIds: Set<String> = []
    @Published private(set) var likedTracks: [Track] = []
    @Published private(set) var dislikedIds: Set<String> = []
    @Published private(set) var historyTracks: [Track] = []
    @Published var batchProgressText: String?

    private let baseDir: URL
    private let indexURL: URL
    private let likedURL: URL
    private let dislikedURL: URL
    private let historyURL: URL

    init() {
        let appSupport = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        self.baseDir = appSupport.appendingPathComponent("AeriOffline", isDirectory: true)
        self.indexURL = baseDir.appendingPathComponent("downloads.json")
        self.likedURL = baseDir.appendingPathComponent("liked.json")
        self.dislikedURL = baseDir.appendingPathComponent("disliked.json")
        self.historyURL = baseDir.appendingPathComponent("history.json")

        try? FileManager.default.createDirectory(at: baseDir, withIntermediateDirectories: true)
        var resourceValues = URLResourceValues()
        resourceValues.isExcludedFromBackup = true
        var mutableDir = baseDir
        try? mutableDir.setResourceValues(resourceValues)

        loadPersistedLists()
    }

    var totalBytes: Int64 {
        downloads.reduce(0) { $0 + $1.fileSizeBytes }
    }

    func isDownloaded(_ trackId: String) -> Bool {
        downloads.contains { $0.id == trackId }
    }

    func localAudioURL(for trackId: String) -> URL? {
        guard let rec = downloads.first(where: { $0.id == trackId }) else { return nil }
        let url = baseDir.appendingPathComponent(rec.audioFilename)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func localArtworkURL(for trackId: String) -> URL? {
        guard let rec = downloads.first(where: { $0.id == trackId }),
              let file = rec.artworkFilename else { return nil }
        let url = baseDir.appendingPathComponent(file)
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    func localLyrics(for trackId: String) -> LyricsPayload? {
        downloads.first(where: { $0.id == trackId })?.lyrics
    }

    // MARK: - Download Track & Playlist

    func download(_ track: Track) async -> Bool {
        if track.isSoundCloud { return false }
        if isDownloaded(track.id) { return true }
        if downloadingIds.contains(track.id) { return false }
        downloadingIds.insert(track.id)
        defer { downloadingIds.remove(track.id) }

        do {
            let targetVideoId: String
            if track.isCatalogExternal {
                let matched = try await ExternalCatalogService.shared.resolvePlayableMatch(for: track)
                guard Track.isValidVideoId(matched.id) else { return false }
                targetVideoId = matched.id
            } else {
                targetVideoId = track.id
            }

            let resolved = try await YouTubeMusicService.shared.resolveAudioStream(
                videoId: targetVideoId,
                forceRefresh: false,
                preferProgressive: true
            )
            guard !resolved.isNativeHLS else { return false }

            let downloadURL: URL
            if let contentLen = resolved.contentLength, contentLen > 0,
               let host = resolved.url.host?.lowercased(), host.contains("googlevideo.com") {
                let raw = resolved.url.absoluteString
                let sep = raw.contains("?") ? "&" : "?"
                downloadURL = URL(string: "\(raw)\(sep)range=0-\(contentLen - 1)") ?? resolved.url
            } else {
                downloadURL = resolved.url
            }

            var req = URLRequest(url: downloadURL)
            req.setValue(resolved.userAgent, forHTTPHeaderField: "User-Agent")
            req.timeoutInterval = 120

            let (tempURL, response) = try await URLSession.shared.download(for: req)
            if let http = response as? HTTPURLResponse, !(200...299).contains(http.statusCode) {
                try? FileManager.default.removeItem(at: tempURL)
                return false
            }

            let downloadedSize = (try? FileManager.default.attributesOfItem(atPath: tempURL.path)[.size] as? Int64) ?? 0
            if downloadedSize <= 0 {
                try? FileManager.default.removeItem(at: tempURL)
                return false
            }
            if let expected = resolved.contentLength, expected > 0,
               downloadedSize < Int64(Double(expected) * 0.98) {
                try? FileManager.default.removeItem(at: tempURL)
                return false
            }

            let audioName = "\(track.id).m4a"
            let destAudio = baseDir.appendingPathComponent(audioName)
            try? FileManager.default.removeItem(at: destAudio)
            try FileManager.default.moveItem(at: tempURL, to: destAudio)

            var totalSize: Int64 = (try? FileManager.default.attributesOfItem(atPath: destAudio.path)[.size] as? Int64) ?? downloadedSize

            // Optional artwork cache
            var artName: String? = nil
            if let artURL = track.bestArtworkURL,
               let (artData, _) = try? await URLSession.shared.data(from: artURL),
               !artData.isEmpty {
                let name = "\(track.id).jpg"
                let destArt = baseDir.appendingPathComponent(name)
                try? artData.write(to: destArt)
                artName = name
                totalSize += Int64(artData.count)
            }

            // Optional synced lyrics cache
            let lyrics = await LyricsService.shared.fetchLyrics(for: track)

            let record = OfflineTrackRecord(
                track: track,
                audioFilename: audioName,
                artworkFilename: artName,
                lyrics: lyrics,
                fileSizeBytes: totalSize,
                savedAt: Date()
            )
            downloads.removeAll { $0.id == track.id }
            downloads.insert(record, at: 0)
            saveDownloadsIndex()
            return true
        } catch {
            return false
        }
    }

    func downloadPlaylist(_ tracks: [Track]) async {
        guard !tracks.isEmpty else { return }
        var done = 0
        for t in tracks {
            batchProgressText = "Đang tải Offline \(done + 1)/\(tracks.count): \(t.title)"
            _ = await download(t)
            done += 1
        }
        batchProgressText = "Đã lưu xong \(done) bài vào bộ nhớ Offline!"
        try? await Task.sleep(nanoseconds: 2_500_000_000)
        batchProgressText = nil
    }

    func deleteDownload(trackId: String) {
        guard let rec = downloads.first(where: { $0.id == trackId }) else { return }
        try? FileManager.default.removeItem(at: baseDir.appendingPathComponent(rec.audioFilename))
        if let art = rec.artworkFilename {
            try? FileManager.default.removeItem(at: baseDir.appendingPathComponent(art))
        }
        downloads.removeAll { $0.id == trackId }
        saveDownloadsIndex()
    }

    func clearAllDownloads() {
        for rec in downloads {
            try? FileManager.default.removeItem(at: baseDir.appendingPathComponent(rec.audioFilename))
            if let art = rec.artworkFilename {
                try? FileManager.default.removeItem(at: baseDir.appendingPathComponent(art))
            }
        }
        downloads.removeAll()
        saveDownloadsIndex()
    }

    // MARK: - Local Liked & History (100% Offline-capable)

    func isLiked(_ trackId: String) -> Bool {
        likedTracks.contains { $0.id == trackId }
    }

    func setLiked(_ track: Track, liked: Bool) {
        if liked {
            likedTracks.removeAll { $0.id == track.id }
            likedTracks.insert(track, at: 0)
            if dislikedIds.remove(track.id) != nil {
                saveJSON(Array(dislikedIds), to: dislikedURL)
            }
        } else {
            likedTracks.removeAll { $0.id == track.id }
        }
        saveJSON(likedTracks, to: likedURL)
    }

    func isDisliked(_ trackId: String) -> Bool {
        dislikedIds.contains(trackId)
    }

    func setDisliked(_ track: Track, disliked: Bool) {
        if disliked {
            dislikedIds.insert(track.id)
            likedTracks.removeAll { $0.id == track.id }
            saveJSON(likedTracks, to: likedURL)
        } else {
            dislikedIds.remove(track.id)
        }
        saveJSON(Array(dislikedIds), to: dislikedURL)
    }

    func recordHistory(_ track: Track) {
        historyTracks.removeAll { $0.id == track.id }
        historyTracks.insert(track, at: 0)
        if historyTracks.count > 100 {
            historyTracks = Array(historyTracks.prefix(100))
        }
        saveJSON(historyTracks, to: historyURL)
    }

    // MARK: - Persistence

    private func loadPersistedLists() {
        if let data = try? Data(contentsOf: indexURL),
           let decoded = try? JSONDecoder().decode([OfflineTrackRecord].self, from: data) {
            self.downloads = decoded.filter { FileManager.default.fileExists(atPath: baseDir.appendingPathComponent($0.audioFilename).path) }
        }
        if let data = try? Data(contentsOf: likedURL),
           let decoded = try? JSONDecoder().decode([Track].self, from: data) {
            self.likedTracks = decoded
        }
        if let data = try? Data(contentsOf: dislikedURL),
           let decoded = try? JSONDecoder().decode([String].self, from: data) {
            self.dislikedIds = Set(decoded)
        }
        if let data = try? Data(contentsOf: historyURL),
           let decoded = try? JSONDecoder().decode([Track].self, from: data) {
            self.historyTracks = decoded
        }
    }

    private func saveDownloadsIndex() {
        saveJSON(downloads, to: indexURL)
    }

    private func saveJSON<T: Encodable>(_ value: T, to url: URL) {
        if let data = try? JSONEncoder().encode(value) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
