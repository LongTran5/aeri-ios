import SwiftUI
import UIKit

/// Offline-first artwork loader safely bounded to its proposed container frame.
/// Using `Color.clear.overlay(...)` guarantees that landscape or high-res thumbnails
/// can NEVER expand or distort parent `ZStack`/`HStack` layouts on iPhone screens.
struct ArtworkView: View {
    let trackId: String?
    let remoteURL: URL?
    let cornerRadius: CGFloat

    init(track: Track, cornerRadius: CGFloat = 10) {
        self.trackId = track.id
        self.remoteURL = track.bestArtworkURL
        self.cornerRadius = cornerRadius
    }

    init(url: URL?, cornerRadius: CGFloat = 12) {
        self.trackId = nil
        self.remoteURL = url
        self.cornerRadius = cornerRadius
    }

    var body: some View {
        Color.clear
            .overlay {
                if let trackId,
                   let localURL = DownloadManager.shared.localArtworkURL(for: trackId),
                   let img = UIImage(contentsOfFile: localURL.path) {
                    Image(uiImage: img)
                        .resizable()
                        .scaledToFill()
                } else if let remoteURL {
                    AsyncImage(url: remoteURL) { phase in
                        switch phase {
                        case .success(let image):
                            image
                                .resizable()
                                .scaledToFill()
                        default:
                            placeholder
                        }
                    }
                } else {
                    placeholder
                }
            }
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(
                colors: [Color.white.opacity(0.16), Color.white.opacity(0.05)],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            Image(systemName: "music.note")
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(.white.opacity(0.45))
        }
    }
}

/// Spotify/Apple Music-style 3-bar active track indicator.
struct NowPlayingBars: View {
    let isAnimating: Bool
    let color: Color
    @State private var pulse = false

    var body: some View {
        HStack(alignment: .bottom, spacing: 2.5) {
            Capsule()
                .fill(color)
                .frame(width: 3, height: isAnimating ? (pulse ? 13 : 5) : 5)
            Capsule()
                .fill(color)
                .frame(width: 3, height: isAnimating ? (pulse ? 6 : 14) : 10)
            Capsule()
                .fill(color)
                .frame(width: 3, height: isAnimating ? (pulse ? 11 : 4) : 7)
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

/// Reusable Spotify/Apple Music-grade track row with offline checkmark, active glow, and context menu.
struct TrackRowView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    let track: Track
    let isActive: Bool
    let onTap: () -> Void

    private var theme: AeriTheme { coordinator.themeManager.theme }
    private var isDownloaded: Bool { coordinator.downloads.isDownloaded(track.id) }
    private var isDownloading: Bool { coordinator.downloads.downloadingIds.contains(track.id) }

    var body: some View {
        HStack(spacing: 12) {
            ZStack {
                ArtworkView(track: track, cornerRadius: 8)
                    .frame(width: 52, height: 52)

                if isActive {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.black.opacity(0.45))
                        .frame(width: 52, height: 52)
                    NowPlayingBars(isAnimating: coordinator.activeIsPlaying, color: theme.accent)
                }
            }

            VStack(alignment: .leading, spacing: 3) {
                Text(track.title)
                    .font(.system(size: 15.5, weight: isActive ? .bold : .semibold))
                    .foregroundStyle(isActive ? theme.accent : theme.primaryText)
                    .lineLimit(1)

                HStack(spacing: 5) {
                    if isDownloaded {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 11.5))
                            .foregroundStyle(.green)
                    } else if isDownloading {
                        ProgressView()
                            .scaleEffect(0.6)
                    }
                    if track.explicit {
                        Text("E")
                            .font(.system(size: 9, weight: .black))
                            .foregroundStyle(theme.background)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(theme.secondaryText.opacity(0.8))
                            .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                    }
                    Text(track.artistLine)
                        .font(.system(size: 13))
                        .foregroundStyle(theme.secondaryText)
                        .lineLimit(1)
                }
            }

            Spacer(minLength: 4)

            if let dur = track.duration, dur > 0 {
                Text(TimeFormatter.format(ms: Int64(dur) * 1000))
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(theme.secondaryText.opacity(0.8))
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
                        Label("Phát tiếp trên loa PC", systemImage: "desktopcomputer")
                    }
                }
                Divider()
                if isDownloaded {
                    Button(role: .destructive) {
                        coordinator.downloads.deleteDownload(trackId: track.id)
                        coordinator.showToast("Đã xóa \"\(track.title)\" khỏi Offline")
                    } label: {
                        Label("Xóa bản Offline", systemImage: "trash")
                    }
                } else {
                    Button {
                        Task {
                            coordinator.showToast("Đang tải Offline \"\(track.title)\"...")
                            let ok = await coordinator.downloads.download(track)
                            coordinator.showToast(ok ? "Đã lưu Offline \"\(track.title)\"" : "Tải thất bại")
                        }
                    } label: {
                        Label("Tải nghe Offline", systemImage: "arrow.down.circle")
                    }
                }
                Button {
                    let next = !coordinator.downloads.isLiked(track.id)
                    coordinator.downloads.setLiked(track, liked: next)
                    Task { await YouTubeMusicService.shared.rateSong(videoId: track.id, liked: next) }
                    coordinator.showToast(next ? "Đã thích" : "Đã bỏ thích")
                } label: {
                    Label(
                        coordinator.downloads.isLiked(track.id) ? "Bỏ thích" : "Thêm vào Đã thích",
                        systemImage: coordinator.downloads.isLiked(track.id) ? "heart.slash" : "heart"
                    )
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(theme.secondaryText)
                    .frame(width: 34, height: 34)
                    .contentShape(Rectangle())
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(isActive ? theme.accent.opacity(0.12) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}

/// Spotify-style compact 2-column quick access tile at the top of Home.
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
                    .frame(width: 54, height: 54)
            } else {
                ZStack {
                    LinearGradient(colors: iconGradient, startPoint: .topLeading, endPoint: .bottomTrailing)
                    Image(systemName: systemIcon ?? "music.note")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                }
                .frame(width: 54, height: 54)
            }

            Text(title)
                .font(.system(size: 13, weight: .bold))
                .foregroundStyle(theme.primaryText)
                .lineLimit(2)
                .multilineTextAlignment(.leading)

            Spacer(minLength: 4)
        }
        .frame(height: 54)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
    }
}

/// Clean Apple Music / Spotify editorial artwork card for Grids & Horizontal Carousels.
struct PlaylistCardView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    let playlist: PlaylistSummary

    private var theme: AeriTheme { coordinator.themeManager.theme }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            ArtworkView(url: playlist.artworkURL, cornerRadius: 12)
                .aspectRatio(1, contentMode: .fit)
                .shadow(color: .black.opacity(0.32), radius: 10, y: 5)

            VStack(alignment: .leading, spacing: 2) {
                Text(playlist.title)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(1)

                if !playlist.subtitle.isEmpty {
                    Text(playlist.subtitle)
                        .font(.system(size: 12))
                        .foregroundStyle(theme.secondaryText)
                        .lineLimit(1)
                }
            }
        }
    }
}

/// Safe full-bleed blurred album-art ambient glow (Apple Music Now Playing style).
/// Strictly bounded inside `GeometryReader` + `.clipped()` and used in `.background(...)`
/// so it can NEVER stretch or clip foreground views on any iPhone screen size.
struct AeriAmbientBackdrop: View {
    let track: Track?
    let fallbackTheme: AeriTheme

    var body: some View {
        GeometryReader { geo in
            ZStack {
                fallbackTheme.background

                if let track {
                    ArtworkView(track: track, cornerRadius: 0)
                        .frame(width: geo.size.width * 1.45, height: geo.size.height * 1.45)
                        .blur(radius: 75)
                        .saturation(1.35)
                        .opacity(fallbackTheme == .lightFrost ? 0.28 : 0.62)
                        .position(x: geo.size.width * 0.5, y: geo.size.height * 0.34)
                }

                LinearGradient(
                    stops: [
                        .init(color: Color.black.opacity(fallbackTheme == .lightFrost ? 0.08 : 0.24), location: 0.0),
                        .init(color: Color.black.opacity(fallbackTheme == .lightFrost ? 0.20 : 0.54), location: 0.58),
                        .init(color: Color.black.opacity(fallbackTheme == .lightFrost ? 0.38 : 0.88), location: 1.0),
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .ignoresSafeArea()
        .allowsHitTesting(false)
    }
}
