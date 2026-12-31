import Foundation

/// Wire framing & JSON builders/decoders for Aeri Link v1.
enum AeriLinkWire {
    static let version = 1
    static let plainMax = 4 * 1024
    static let maxMessage = 1024 * 1024
    static let defaultPort: UInt16 = 26541
    static let serviceType = "_aeri._tcp"

    static func frame(_ dict: [String: Any]) throws -> Data {
        let payload = try JSONSerialization.data(withJSONObject: dict, options: [])
        var lenBE = UInt32(payload.count).bigEndian
        var out = withUnsafeBytes(of: &lenBE) { Data($0) }
        out.append(payload)
        return out
    }

    static func parseObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data, options: [])) as? [String: Any]
    }

    // MARK: - Track Encoding / Decoding

    static func encodeTrack(_ track: Track) -> [String: Any]? {
        guard Track.isValidVideoId(track.id) else { return nil }
        let artists: [[String: Any]] = track.artists.map { a in
            var d: [String: Any] = ["name": a.name]
            if let aid = a.id {
                d["id"] = aid
            } else {
                d["id"] = NSNull()
            }
            return d
        }
        let thumbs: [[String: Any]] = track.thumbs
            .filter { $0.url.hasPrefix("https://") }
            .map { ["url": $0.url, "width": $0.width, "height": $0.height] }

        var obj: [String: Any] = [
            "id": track.id,
            "title": track.title,
            "artists": artists,
            "thumbs": thumbs,
            "track_nr": NSNull(),
            "plays": NSNull(),
        ]
        if let album = track.album {
            var albumObj: [String: Any] = ["name": album.name]
            if let aid = album.id {
                albumObj["id"] = aid
            } else {
                albumObj["id"] = NSNull()
            }
            obj["album"] = albumObj
        } else {
            obj["album"] = NSNull()
        }
        if let dur = track.duration {
            obj["duration"] = min(86_400, max(0, dur))
        } else {
            obj["duration"] = NSNull()
        }
        if track.explicit {
            obj["explicit"] = true
        }
        return obj
    }

    static func decodeTrack(_ any: Any?) -> Track? {
        guard let dict = any as? [String: Any],
              let id = dict["id"] as? String,
              Track.isValidVideoId(id) else {
            return nil
        }
        let title = (dict["title"] as? String) ?? "Unknown"
        var artists: [ArtistLink] = []
        if let rawArtists = dict["artists"] as? [[String: Any]] {
            for a in rawArtists {
                if let name = a["name"] as? String, !name.isEmpty {
                    artists.append(ArtistLink(name: name, id: a["id"] as? String))
                }
            }
        }
        var album: AlbumLink? = nil
        if let rawAlbum = dict["album"] as? [String: Any], let name = rawAlbum["name"] as? String {
            album = AlbumLink(name: name, id: rawAlbum["id"] as? String)
        }
        var thumbs: [Thumb] = []
        if let rawThumbs = dict["thumbs"] as? [[String: Any]] {
            for th in rawThumbs {
                if let url = th["url"] as? String {
                    let w = (th["width"] as? NSNumber)?.intValue ?? 120
                    let h = (th["height"] as? NSNumber)?.intValue ?? 120
                    thumbs.append(Thumb(url: url, width: w, height: h))
                }
            }
        }
        let duration = (dict["duration"] as? NSNumber)?.intValue
        let explicit = (dict["explicit"] as? Bool) ?? false
        return Track(id: id, title: title, artists: artists, album: album, duration: duration, thumbs: thumbs, explicit: explicit)
    }

    static func decodeDesktopState(_ dict: [String: Any]) -> DesktopState? {
        guard let playing = dict["playing"] as? Bool else { return nil }
        let track = decodeTrack(dict["track"])
        let index = (dict["index"] as? NSNumber)?.intValue ?? 0
        let count = (dict["count"] as? NSNumber)?.intValue ?? 0
        let loading = (dict["loading"] as? Bool) ?? false
        let posMs = (dict["pos"] as? NSNumber)?.int64Value ?? 0
        let durMs = (dict["dur"] as? NSNumber)?.int64Value ?? 0
        let liked = (dict["liked"] as? Bool) ?? false
        let disliked = (dict["disliked"] as? Bool) ?? false
        let repeatStr = (dict["repeat"] as? String) ?? "off"
        let repeatMode = RepeatMode(rawValue: repeatStr) ?? .off
        let shuffle = (dict["shuffle"] as? Bool) ?? false
        let volume = min(1.0, max(0.0, (dict["volume"] as? NSNumber)?.doubleValue ?? 1.0))
        let jam = dict["jam"] as? String
        let queueVersion = (dict["queue"] as? NSNumber)?.int64Value ?? 0
        let speed = (dict["speed"] as? NSNumber)?.doubleValue ?? 1.0
        let cmd = (dict["cmd"] as? NSNumber)?.int64Value ?? 0
        return DesktopState(
            track: track,
            index: index,
            count: count,
            playing: playing,
            loading: loading,
            posMs: posMs,
            durMs: durMs,
            liked: liked,
            disliked: disliked,
            repeatMode: repeatMode,
            shuffle: shuffle,
            volume: volume,
            jam: jam,
            queueVersion: queueVersion,
            speed: speed,
            cmd: cmd,
            receivedAt: Date()
        )
    }

    static func decodeGive(_ dict: [String: Any]) -> LinkQueueTransfer? {
        guard let rawItems = dict["items"] as? [Any],
              let rawIdx = (dict["index"] as? NSNumber)?.intValue else {
            return nil
        }
        var items: [Track] = []
        var mappedIdx = 0
        for (i, raw) in rawItems.enumerated() {
            if let track = decodeTrack(raw) {
                if i == rawIdx { mappedIdx = items.count }
                items.append(track)
            }
        }
        guard !items.isEmpty else { return nil }
        let posMs = max(0, (dict["pos"] as? NSNumber)?.int64Value ?? 0)
        let playing = (dict["playing"] as? Bool) ?? true
        let repeatMode = RepeatMode(rawValue: (dict["repeat"] as? String) ?? "off") ?? .off
        let order = dict["order"] as? [String]
        let title = dict["title"] as? String
        return LinkQueueTransfer(
            items: items,
            index: min(mappedIdx, items.count - 1),
            posMs: posMs,
            playing: playing,
            repeatMode: repeatMode,
            order: order,
            title: title
        )
    }

    // MARK: - Outgoing Builders

    static func helloMessage(phoneName: String) -> [String: Any] {
        [
            "t": "hello",
            "app": "ios",
            "ver": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0.0",
            "name": String(phoneName.prefix(40)),
            "now": Int64(Date().timeIntervalSince1970 * 1000),
            "caps": ["remote", "play", "come", "speed", "control"],
        ]
    }

    static func giveMessage(
        keyField: String,
        n: Int64,
        transfer: LinkQueueTransfer
    ) -> [String: Any]? {
        var encoded: [[String: Any]] = []
        var mappedIndex = -1
        for (i, t) in transfer.items.enumerated() {
            if let et = encodeTrack(t) {
                if i == transfer.index { mappedIndex = encoded.count }
                encoded.append(et)
            }
            if encoded.count >= 550 { break }
        }
        guard !encoded.isEmpty, mappedIndex >= 0, mappedIndex < encoded.count else { return nil }
        var msg: [String: Any] = [
            "t": "give",
            keyField: n,
            "items": encoded,
            "index": mappedIndex,
            "pos": max(0, transfer.posMs),
            "playing": transfer.playing,
            "repeat": transfer.repeatMode.rawValue,
        ]
        if let order = transfer.order { msg["order"] = order }
        if let title = transfer.title { msg["title"] = String(title.prefix(200)) }
        return msg
    }

    static func phoneStateMessage(
        track: Track?,
        index: Int,
        count: Int,
        playing: Bool,
        loading: Bool,
        posMs: Int64,
        durMs: Int64,
        liked: Bool,
        disliked: Bool,
        repeatMode: RepeatMode,
        shuffle: Bool,
        volume: Double,
        speed: Double,
        queueVersion: Int64,
        lastCmd: Int64
    ) -> [String: Any] {
        let clampedCount = max(0, min(100_000, count))
        let clampedIndex = max(0, min(max(0, clampedCount - 1), index))
        let encodedTrack: Any = (track != nil && clampedCount > 0) ? (encodeTrack(track!) ?? NSNull()) : NSNull()
        var msg: [String: Any] = [
            "t": "state",
            "track": encodedTrack,
            "index": clampedIndex,
            "count": clampedCount,
            "playing": playing,
            "loading": loading,
            "pos": max(0, posMs),
            "dur": max(0, durMs),
            "liked": liked,
            "disliked": disliked,
            "repeat": repeatMode.rawValue,
            "shuffle": shuffle,
            "volume": (min(1.0, max(0.0, volume)) * 100.0).rounded() / 100.0,
            "jam": NSNull(),
            "queue": queueVersion,
            "cmd": lastCmd,
        ]
        if abs(speed - 1.0) > 0.005 {
            msg["speed"] = (min(2.0, max(0.5, speed)) * 100.0).rounded() / 100.0
        }
        return msg
    }
}
