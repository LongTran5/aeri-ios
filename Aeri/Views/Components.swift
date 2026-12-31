import SwiftUI
import UIKit

/// Tactile Aeri button press animation (used across play/skip/action controls).
struct AeriScaleButtonStyle: ButtonStyle {
    let scale: CGFloat
    init(scale: CGFloat = 0.90) { self.scale = scale }

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1.0)
            .opacity(configuration.isPressed ? 0.85 : 1.0)
            .animation(.spring(response: 0.22, dampingFraction: 0.68), value: configuration.isPressed)
    }
}

/// Shared in-memory + 150MB disk artwork cache with in-flight request deduplication & background prefetching
/// so skipping songs shows 1200x1200 HD covers in 0ms without re-downloading.
final class ArtworkImageCache: @unchecked Sendable {
    static let shared = ArtworkImageCache()
    private let cache = NSCache<NSString, UIImage>()
    private let lock = NSLock()
    private var inFlight: [String: Task<UIImage?, Never>] = [:]
    private let session: URLSession

    private init() {
        cache.countLimit = 140
        cache.totalCostLimit = 128 * 1024 * 1024
        let cfg = URLSessionConfiguration.default
        cfg.urlCache = URLCache(
            memoryCapacity: 32 * 1024 * 1024,
            diskCapacity: 150 * 1024 * 1024,
            diskPath: "aeri_artwork_cache"
        )
        cfg.requestCachePolicy = .returnCacheDataElseLoad
        cfg.timeoutIntervalForRequest = 12
        cfg.httpMaximumConnectionsPerHost = 6
        self.session = URLSession(configuration: cfg)
    }

    private func withLock<T>(_ body: () -> T) -> T {
        lock.lock()
        defer { lock.unlock() }
        return body()
    }

    func image(for key: String) -> UIImage? {
        cache.object(forKey: key as NSString)
    }

    func store(_ img: UIImage, for key: String) {
        let cost = Int(img.size.width * img.size.height * 4)
        cache.setObject(img, forKey: key as NSString, cost: cost)
    }

    func load(primary: URL?, fallback: URL?) async -> UIImage? {
        await load(urls: [primary, fallback].compactMap { $0 })
    }

    func load(urls: [URL]) async -> UIImage? {
        guard let primaryKey = urls.first?.absoluteString else { return nil }
        if let hit = image(for: primaryKey) { return hit }

        let task: Task<UIImage?, Never> = withLock {
            if let existing = inFlight[primaryKey] {
                return existing
            }
            let created = Task<UIImage?, Never> { [self] in
                defer {
                    self.withLock {
                        _ = self.inFlight.removeValue(forKey: primaryKey)
                    }
                }
                var seen = Set<String>()
                for url in urls {
                    let key = url.absoluteString
                    if !seen.insert(key).inserted { continue }
                    if let hit = self.image(for: key) {
                        self.store(hit, for: primaryKey)
                        return hit
                    }

                    var req = URLRequest(url: url)
                    req.timeoutInterval = 12
                    req.cachePolicy = .returnCacheDataElseLoad
                    req.setValue("Mozilla/5.0 (iPhone; CPU iPhone OS 18_3 like Mac OS X) AppleWebKit/605.1.15", forHTTPHeaderField: "User-Agent")
                    if let (data, resp) = try? await self.session.data(for: req),
                       let http = resp as? HTTPURLResponse, (200...299).contains(http.statusCode),
                       let img = UIImage(data: data) {
                        // Skip YouTube's tiny 120x90 grey stub for missing maxresdefault.jpg
                        if url.lastPathComponent == "maxresdefault.jpg" && img.size.width <= 120 {
                            continue
                        }
                        self.store(img, for: key)
                        self.store(img, for: primaryKey)
                        return img
                    }
                }
                return nil
            }
            inFlight[primaryKey] = created
            return created
        }
        return await task.value
    }

    /// Pre-warms HD artwork for upcoming/previous tracks in background so skips display covers instantaneously.
    func prefetch(tracks: [Track]) {
        for track in tracks.prefix(5) {
            let candidates = track.artworkCandidates
            guard let firstKey = candidates.first?.absoluteString,
                  image(for: firstKey) == nil else { continue }
            Task(priority: .utility) { [self] in
                _ = await self.load(urls: candidates)
            }
        }
    }
}

/// Offline-first artwork loader strictly bounded to its proposed container frame.
/// Supports local offline artwork, fast 1200px HD cache, and ordered fallback URLs.
struct ArtworkView: View {
    let trackId: String?
    let urls: [URL]
    let cornerRadius: CGFloat

    @State private var loadedImage: UIImage?
    @State private var loadedKey: String = ""

    init(track: Track, cornerRadius: CGFloat = 10) {
        self.trackId = track.id
        self.urls = track.artworkCandidates
        self.cornerRadius = cornerRadius
    }

    init(urls: [URL], cornerRadius: CGFloat = 12) {
        self.trackId = nil
        self.urls = urls
        self.cornerRadius = cornerRadius
    }

    init(url: URL?, cornerRadius: CGFloat = 12) {
        self.trackId = nil
        self.urls = url.map { [$0] } ?? []
        self.cornerRadius = cornerRadius
    }

    private var requestKey: String {
        "\(trackId ?? "")|\(urls.map(\.absoluteString).joined(separator: "|"))"
    }

    private var primaryCachedImage: UIImage? {
        if let firstKey = urls.first?.absoluteString,
           let cached = ArtworkImageCache.shared.image(for: firstKey) {
            return cached
        }
        if let trackId,
           let localURL = DownloadManager.shared.localArtworkURL(for: trackId),
           let img = UIImage(contentsOfFile: localURL.path),
           img.size.width >= 400 {
            return img
        }
        return loadedKey == requestKey ? loadedImage : nil
    }

    private var previewImage: UIImage? {
        for url in urls.dropFirst() {
            if let cached = ArtworkImageCache.shared.image(for: url.absoluteString) {
                return cached
            }
        }
        if let trackId,
           let localURL = DownloadManager.shared.localArtworkURL(for: trackId),
           let img = UIImage(contentsOfFile: localURL.path) {
            return img
        }
        return nil
    }

    var body: some View {
        let displayImg = primaryCachedImage ?? previewImage
        Color.clear
            .overlay {
                if let img = displayImg {
                    Image(uiImage: img)
                        .resizable()
                        .interpolation(.high)
                        .antialiased(true)
                        .scaledToFill()
                } else {
                    placeholder
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .animation(.easeOut(duration: 0.16), value: loadedKey)
            .task(id: requestKey) {
                guard primaryCachedImage == nil, !urls.isEmpty else { return }
                let img = await ArtworkImageCache.shared.load(urls: urls)
                if let img {
                    loadedKey = requestKey
                    loadedImage = img
                }
            }
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [Color.white.opacity(0.14), Color.white.opacity(0.05)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white.opacity(0.4))
        }
    }
}

/// Animated 3-bar equalizer badge for active playing tracks.
struct NowPlayingBars: View {
    let isAnimating: Bool
    let color: Color
    @State private var pulse = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 2.5) {
            Capsule()
                .fill(color)
                .frame(width: 2.8, height: isAnimating ? (pulse ? 13 : 5) : 5)
            Capsule()
                .fill(color)
                .frame(width: 2.8, height: isAnimating ? (pulse ? 6 : 14) : 10)
            Capsule()
                .fill(color)
                .frame(width: 2.8, height: isAnimating ? (pulse ? 11 : 4) : 7)
        }
        .frame(height: 15, alignment: .bottom)
        .onAppear {
            guard isAnimating else { return }
            withAnimation(.easeInOut(duration: 0.45).repeatForever(autoreverses: true)) {
                pulse = true
            }
        }
        .onChange(of: isAnimating) { _, active in
            if active {
                withAnimation(.easeInOut(duration: 0.45).repeatForever(autoreverses: true)) {
                    pulse = true
                }
            } else {
                withAnimation(.easeOut(duration: 0.2)) {
                    pulse = false
                }
            }
        }
    }
}

/// Aeri signature Like (Heart) button with spring bounce, ring burst, and light haptic tap.
struct AeriLikeButton: View {
    let isLiked: Bool
    let accent: Color
    let size: CGFloat
    let action: () -> Void

    @State private var burstScale: CGFloat = 0.5
    @State private var burstOpacity: Double = 0
    @State private var popScale: CGFloat = 1.0

    init(isLiked: Bool, accent: Color = Color(red: 1.0, green: 0.23, blue: 0.33), size: CGFloat = 21, action: @escaping () -> Void) {
        self.isLiked = isLiked
        self.accent = accent
        self.size = size
        self.action = action
    }

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            let willLike = !isLiked
            action()
            if willLike {
                burstScale = 0.55
                burstOpacity = 0.75
                popScale = 1.32
                withAnimation(.easeOut(duration: 0.42)) {
                    burstScale = 1.85
                    burstOpacity = 0
                }
                withAnimation(.spring(response: 0.34, dampingFraction: 0.48)) {
                    popScale = 1.0
                }
            } else {
                popScale = 0.82
                withAnimation(.spring(response: 0.26, dampingFraction: 0.7)) {
                    popScale = 1.0
                }
            }
        } label: {
            ZStack {
                Circle()
                    .stroke(accent, lineWidth: 2)
                    .frame(width: size * 1.2, height: size * 1.2)
                    .scaleEffect(burstScale)
                    .opacity(burstOpacity)

                Image(systemName: isLiked ? "heart.fill" : "heart")
                    .font(.system(size: size, weight: .semibold))
                    .foregroundStyle(isLiked ? accent : Color.white.opacity(0.75))
                    .scaleEffect(popScale)
            }
            .frame(width: max(36, size + 16), height: max(36, size + 16))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Aeri signature Dislike (Thumbs Down) button with tilt bounce and haptic tap.
struct AeriDislikeButton: View {
    let isDisliked: Bool
    let size: CGFloat
    let action: () -> Void

    @State private var tilt: Double = 0

    init(isDisliked: Bool, size: CGFloat = 19, action: @escaping () -> Void) {
        self.isDisliked = isDisliked
        self.size = size
        self.action = action
    }

    var body: some View {
        Button {
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            action()
            tilt = -20
            withAnimation(.spring(response: 0.32, dampingFraction: 0.5)) {
                tilt = 0
            }
        } label: {
            Image(systemName: isDisliked ? "hand.thumbsdown.fill" : "hand.thumbsdown")
                .font(.system(size: size, weight: .semibold))
                .foregroundStyle(isDisliked ? Color.white : Color.white.opacity(0.62))
                .rotationEffect(.degrees(tilt))
                .frame(width: max(36, size + 16), height: max(36, size + 16))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// Clean Aeri track row (matching Aeri Desktop & Mobile proportions & typography).
struct TrackRowView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    let track: Track
    let isActive: Bool
    let onTap: () -> Void

    private var theme: AeriTheme { coordinator.themeManager.theme }
    private var isDownloaded: Bool { coordinator.downloads.isDownloaded(track.id) }
    private var isDownloading: Bool { coordinator.downloads.downloadingIds.contains(track.id) }
    private var isDisliked: Bool { coordinator.downloads.isDisliked(track.id) }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                ArtworkView(track: track, cornerRadius: 7)
                    .frame(width: 50, height: 50)

                if isActive {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.black.opacity(0.48))
                        .frame(width: 50, height: 50)
                    NowPlayingBars(isAnimating: coordinator.activeIsPlaying, color: .white)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(isActive ? AeriFont.semibold(15) : AeriFont.medium(15))
                    .foregroundStyle(isActive ? theme.accent : theme.primaryText)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    if isDownloaded {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 11))
                            .foregroundStyle(.green)
                    } else if isDownloading {
                        ProgressView()
                            .scaleEffect(0.55)
                    }
                    if track.explicit {
                        Text("E")
                            .font(AeriFont.bold(8.5))
                            .foregroundStyle(theme.background)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(theme.faintText)
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    }
                    if let source = track.sourceLabel {
                        Text(source == "SoundCloud" ? "SC" : "SP")
                            .font(AeriFont.bold(8.5))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4.5)
                            .padding(.vertical, 1)
                            .background(source == "SoundCloud" ? Color.orange.opacity(0.88) : Color.green.opacity(0.82))
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    }
                    Text(track.artistLine)
                        .font(AeriFont.regular(13))
                        .foregroundStyle(theme.secondaryText)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if let dur = track.duration, dur > 0 {
                Text(TimeFormatter.format(ms: Int64(dur) * 1000))
                    .font(AeriFont.mono(12))
                    .foregroundStyle(theme.faintText)
            }

            Menu {
                Button {
                    onTap()
                } label: {
                    Label("Phát ngay", systemImage: "play.fill")
                }
                Button {
                    coordinator.addTrack(track, playNext: true)
                } label: {
                    Label("Phát tiếp theo", systemImage: "text.insert")
                }
                Button {
                    coordinator.addTrack(track, playNext: false)
                } label: {
                    Label("Thêm vào cuối hàng đợi", systemImage: "text.append")
                }
                if coordinator.link.isConnected && !coordinator.isControllingPC {
                    Button {
                        coordinator.addTrack(track, playNext: true, forcePC: true)
                    } label: {
                        Label("Phát tiếp trên máy tính", systemImage: "desktopcomputer")
                    }
                }
                Divider()
                if isDownloaded {
                    Button(role: .destructive) {
                        coordinator.downloads.deleteDownload(trackId: track.id)
                        coordinator.showToast("Đã xóa khỏi Offline")
                    } label: {
                        Label("Xóa bản Offline", systemImage: "trash")
                    }
                } else {
                    Button {
                        Task {
                            coordinator.showToast("Đang tải Offline \"\(track.title)\"...")
                            let ok = await coordinator.downloads.download(track)
                            coordinator.showToast(ok ? "Đã lưu Offline" : "Tải thất bại")
                        }
                    } label: {
                        Label("Tải nghe Offline", systemImage: "arrow.down.circle")
                    }
                }
                Button {
                    let next = !coordinator.downloads.isLiked(track.id)
                    coordinator.downloads.setLiked(track, liked: next)
                    if Track.isValidVideoId(track.id) {
                        Task { await YouTubeMusicService.shared.rateSong(videoId: track.id, liked: next) }
                    }
                    coordinator.showToast(next ? "Đã thích" : "Đã bỏ thích")
                } label: {
                    Label(
                        coordinator.downloads.isLiked(track.id) ? "Bỏ thích" : "Yêu thích",
                        systemImage: coordinator.downloads.isLiked(track.id) ? "heart.slash" : "heart"
                    )
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.faintText)
                    .frame(width: 32, height: 34)
                    .contentShape(Rectangle())
            }
        }
        .opacity(isDisliked ? 0.45 : 1.0)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(isActive ? theme.cardBackground.opacity(0.85) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}

/// Compact 2-column quick access tile at the top of Home.
struct SpotifyQuickTile: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    let title: String
    let artworkURL: URL?
    let systemIcon: String?
    let iconGradient: [Color]

    private var theme: AeriTheme { coordinator.themeManager.theme }

    init(
        title: String,
        artworkURL: URL? = nil,
        systemIcon: String? = nil,
        iconGradient: [Color] = [Color.pink, Color.purple]
    ) {
        self.title = title
        self.artworkURL = artworkURL
        self.systemIcon = systemIcon
        self.iconGradient = iconGradient
    }

    var body: some View {
        HStack(spacing: 10) {
            if let artworkURL {
                ArtworkView(url: artworkURL, cornerRadius: 0)
                    .frame(width: 52, height: 52)
            } else {
                ZStack {
                    LinearGradient(colors: iconGradient, startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: systemIcon ?? "music.note")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 52, height: 52)
            }

            Text(title)
                .font(AeriFont.semibold(13))
                .foregroundStyle(theme.primaryText)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            Spacer(minLength: 4)
        }
        .frame(height: 52)
        .background(theme.cardBackground)
        .overlay(
            RoundedRectangle(cornerRadius: 9, style: .continuous)
                .stroke(theme.hairline, lineWidth: 0.6)
        )
        .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
    }
}

/// Clean borderless Aeri artwork card for horizontal carousels & grids (`aeri.json`: `card_radius: 8`).
struct PlaylistCardView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    let playlist: PlaylistSummary

    private var theme: AeriTheme { coordinator.themeManager.theme }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ArtworkView(urls: playlist.artworkCandidates, cornerRadius: 10)
                .aspectRatio(1, contentMode: .fit)
                .shadow(color: .black.opacity(theme == .light ? 0.12 : 0.36), radius: 10, y: 5)

            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.title)
                    .font(AeriFont.semibold(13.5))
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(1)

                if !playlist.subtitle.isEmpty {
                    Text(playlist.subtitle)
                        .font(AeriFont.regular(12))
                        .foregroundStyle(theme.secondaryText)
                        .lineLimit(1)
                }
            }
        }
    }
}

/// Animated Liquid Kawarp Backdrop inspired by Aeri Desktop (`aeri.json` + `CoverBackdrop.kt`).
/// Extracts real palette colors from album art and drifts organically at 60fps while music plays.
/// Strictly bounded inside `GeometryReader` + `.clipped()` so it NEVER stretches foreground layouts.
struct KawarpBackdropView: View {
    let track: Track?
    let palette: CoverPalette
    let animate: Bool
    let isMinimal: Bool

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            TimelineView(.animation(minimumInterval: 1.0 / 30.0, paused: !animate || isMinimal)) { context in
                let t = animate && !isMinimal ? context.date.timeIntervalSinceReferenceDate * 0.24 : 0.0

                ZStack {
                    Color(red: 0.047, green: 0.039, blue: 0.055)

                    if !isMinimal {
                        // Drifting liquid color orbs from the album cover's palette
                        Circle()
                            .fill(palette.primary.opacity(0.75))
                            .frame(width: w * 1.15, height: w * 1.15)
                            .blur(radius: 90)
                            .offset(
                                x: CGFloat(sin(t)) * w * 0.22 - w * 0.12,
                                y: CGFloat(cos(t * 0.8)) * h * 0.14 - h * 0.22
                            )

                        Circle()
                            .fill(palette.secondary.opacity(0.72))
                            .frame(width: w * 1.05, height: w * 1.05)
                            .blur(radius: 95)
                            .offset(
                                x: CGFloat(cos(t * 0.72)) * w * 0.26 + w * 0.18,
                                y: CGFloat(sin(t * 0.63)) * h * 0.18 + h * 0.10
                            )

                        Circle()
                            .fill(palette.deep.opacity(0.85))
                            .frame(width: w * 1.1, height: w * 1.1)
                            .blur(radius: 85)
                            .offset(
                                x: CGFloat(sin(t * 0.55 + 1.5)) * w * 0.18,
                                y: h * 0.34
                            )
                    } else {
                        // Minimal mode: calm subtle top tint fading straight into deep obsidian
                        LinearGradient(
                            colors: [palette.primary.opacity(0.32), Color(red: 0.055, green: 0.055, blue: 0.065)],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }

                    // Smooth dark scrim so white typography & karaoke lyrics remain razor-legible
                    LinearGradient(
                        stops: [
                            .init(color: Color.black.opacity(0.22), location: 0.0),
                            .init(color: Color.black.opacity(0.38), location: 0.55),
                            .init(color: Color.black.opacity(0.72), location: 1.0),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                }
                .animation(.easeInOut(duration: 1.0), value: palette)
                .frame(width: w, height: h)
                .clipped()
            }
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}
