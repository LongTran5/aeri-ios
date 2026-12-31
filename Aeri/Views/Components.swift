import SwiftUI
import UIKit

/// Offline-first artwork loader: reads local cached image if downloaded, else streams via AsyncImage.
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
        Group {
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
                        image.resizable().scaledToFill()
                    default:
                        placeholder
                    }
                }
            } else {
                placeholder
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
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
                .foregroundStyle(.white.opacity(0.45))
        }
    }
}

/// Reusable Aeri track row with offline checkmark, active highlight, and context menu.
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
            ArtworkView(track: track, cornerRadius: 9)
                .frame(width: 50, height: 50)

            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if isDownloaded {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 12))
                            .foregroundStyle(.green)
                    } else if isDownloading {
                        ProgressView()
                            .scaleEffect(0.65)
                    }
                    Text(track.title)
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(isActive ? theme.accent : theme.primaryText)
                        .lineLimit(1)
                }
                Text(track.artistLine)
                    .font(.system(size: 13))
                    .foregroundStyle(theme.secondaryText)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            if let dur = track.duration, dur > 0 {
                Text(TimeFormatter.format(ms: Int64(dur) * 1000))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(theme.secondaryText)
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
        .background(isActive ? theme.accent.opacity(0.14) : Color.clear)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        .contentShape(Rectangle())
        .onTapGesture(perform: onTap)
    }
}

/// Grid card for Playlists & Albums.
struct PlaylistCardView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    let playlist: PlaylistSummary

    private var theme: AeriTheme { coordinator.themeManager.theme }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ArtworkView(url: playlist.artworkURL, cornerRadius: 12)
                .aspectRatio(1, contentMode: .fit)
                .shadow(color: .black.opacity(0.3), radius: 8, y: 4)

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
        .padding(10)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
}

/// Blurred album-art ambient glow (Kawarp-inspired Aeri Desktop atmosphere).
struct AeriAmbientBackdrop: View {
    let track: Track?
    let fallbackTheme: AeriTheme

    var body: some View {
        ZStack {
            fallbackTheme.background.ignoresSafeArea()
            if let track {
                ArtworkView(track: track, cornerRadius: 0)
                    .blur(radius: 65)
                    .scaleEffect(1.35)
                    .opacity(fallbackTheme == .lightFrost ? 0.25 : 0.48)
                    .ignoresSafeArea()
            }
            LinearGradient(
                colors: [
                    Color.black.opacity(fallbackTheme == .lightFrost ? 0.05 : 0.35),
                    fallbackTheme.background.opacity(0.88),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()
        }
    }
}
