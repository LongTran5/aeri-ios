import SwiftUI

struct PlaylistDetailView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    let summary: PlaylistSummary

    @State private var detail: PlaylistDetail?
    @State private var isLoading: Bool = true
    @State private var errorText: String?

    private var theme: AeriTheme { coordinator.themeManager.theme }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                ArtworkView(url: detail?.coverURL.flatMap(URL.init(string:)) ?? summary.artworkURL, cornerRadius: 18)
                    .frame(width: 200, height: 200)
                    .shadow(color: .black.opacity(0.45), radius: 18, y: 10)
                    .padding(.top, 10)

                VStack(spacing: 4) {
                    Text(detail?.title ?? summary.title)
                        .font(.title2.bold())
                        .foregroundStyle(theme.primaryText)
                        .multilineTextAlignment(.center)
                    if let sub = detail?.subtitle, !sub.isEmpty {
                        Text(sub)
                            .font(.subheadline)
                            .foregroundStyle(theme.secondaryText)
                    } else if let tracks = detail?.tracks {
                        Text("\(tracks.count) bài hát")
                            .font(.subheadline)
                            .foregroundStyle(theme.secondaryText)
                    }
                }
                .padding(.horizontal, 20)

                if let tracks = detail?.tracks, !tracks.isEmpty {
                    HStack(spacing: 10) {
                        Button {
                            coordinator.playTracks(tracks, startIndex: 0, title: detail?.title ?? summary.title)
                        } label: {
                            Label("Phát", systemImage: "play.fill")
                                .font(.system(size: 14, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(theme.accent)
                                .foregroundStyle(.white)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        Button {
                            coordinator.playTracks(tracks.shuffled(), startIndex: 0, title: detail?.title ?? summary.title)
                        } label: {
                            Label("Trộn", systemImage: "shuffle")
                                .font(.system(size: 14, weight: .bold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 11)
                                .background(theme.cardBackground)
                                .foregroundStyle(theme.primaryText)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }

                        Button {
                            Task { await coordinator.downloads.downloadPlaylist(tracks) }
                        } label: {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.system(size: 20))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 10)
                                .background(Color.green.opacity(0.2))
                                .foregroundStyle(.green)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .accessibilityLabel("Tải Offline cả Playlist")
                    }
                    .padding(.horizontal, 16)
                }

                if let progress = coordinator.downloads.batchProgressText {
                    Text(progress)
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                        .padding(.horizontal, 16)
                }

                if isLoading {
                    ProgressView("Đang tải danh sách bài hát...")
                        .padding(.top, 30)
                } else if let errorText {
                    Text(errorText)
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryText)
                        .padding(24)
                } else if let tracks = detail?.tracks {
                    if tracks.isEmpty {
                        Text("Không tìm thấy bài hát nào (hãy đăng nhập Google trong Cài đặt nếu đây là playlist riêng tư).")
                            .font(.subheadline)
                            .foregroundStyle(theme.secondaryText)
                            .multilineTextAlignment(.center)
                            .padding(24)
                    } else {
                        LazyVStack(spacing: 2) {
                            ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, track in
                                TrackRowView(
                                    track: track,
                                    isActive: coordinator.activeTrack?.id == track.id
                                ) {
                                    coordinator.playTracks(tracks, startIndex: idx, title: detail?.title ?? summary.title)
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                    }
                }
            }
            .padding(.bottom, 140)
        }
        .background {
            ZStack(alignment: .top) {
                theme.background
                LinearGradient(
                    colors: [
                        theme.accent.opacity(theme == .lightFrost ? 0.14 : 0.24),
                        Color.clear,
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 280)
            }
            .ignoresSafeArea()
        }
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await load()
        }
    }

    private func load() async {
        isLoading = true
        errorText = nil
        do {
            detail = try await YouTubeMusicService.shared.browsePlaylistOrAlbum(rawId: summary.id)
        } catch {
            errorText = error.localizedDescription
        }
        isLoading = false
    }
}
