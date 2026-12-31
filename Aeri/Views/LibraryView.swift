import SwiftUI

struct LibraryView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @State private var segment: Int = 0

    private var theme: AeriTheme { coordinator.themeManager.theme }
    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        VStack(spacing: 0) {
            Picker("Thư viện", selection: $segment) {
                Text("Offline (\(coordinator.downloads.downloads.count))").tag(0)
                Text("Playlist").tag(1)
                Text("Đã thích").tag(2)
                Text("Lịch sử").tag(3)
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)

            ScrollView {
                Group {
                    switch segment {
                    case 0:
                        offlinePanel
                    case 1:
                        playlistsPanel
                    case 2:
                        likedPanel
                    default:
                        historyPanel
                    }
                }
                .padding(.bottom, 140)
            }
        }
        .background(theme.background.ignoresSafeArea())
        .navigationTitle("Thư viện")
    }

    private var offlinePanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            if coordinator.downloads.downloads.isEmpty {
                VStack(spacing: 12) {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 44))
                        .foregroundStyle(theme.secondaryText.opacity(0.6))
                    Text("Chưa có bài hát Offline")
                        .font(.headline)
                        .foregroundStyle(theme.primaryText)
                    Text("Chạm nút **⋯** ở bất kỳ bài hát nào hoặc chọn **Tải Offline** trong Playlist để lưu trực tiếp `.m4a` + lời bài hát vào iPhone — nghe mượt mà ngay cả khi tắt máy tính và bật chế độ Máy bay.")
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryText)
                        .multilineTextAlignment(.center)
                }
                .padding(28)
                .frame(maxWidth: .infinity)
            } else {
                HStack {
                    Text("\(coordinator.downloads.downloads.count) bài • \(TimeFormatter.formatBytes(coordinator.downloads.totalBytes))")
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryText)
                    Spacer()
                    Button {
                        let tracks = coordinator.downloads.downloads.map(\.track)
                        coordinator.playTracks(tracks, startIndex: 0, title: "Nhạc Offline")
                    } label: {
                        Label("Phát tất cả", systemImage: "play.fill")
                            .font(.system(size: 13, weight: .bold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(theme.accent)
                            .foregroundStyle(.white)
                            .clipShape(Capsule())
                    }
                }
                .padding(.horizontal, 16)

                let tracks = coordinator.downloads.downloads.map(\.track)
                LazyVStack(spacing: 2) {
                    ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, track in
                        TrackRowView(
                            track: track,
                            isActive: coordinator.activeTrack?.id == track.id
                        ) {
                            coordinator.playTracks(tracks, startIndex: idx, title: "Nhạc Offline")
                        }
                    }
                }
                .padding(.horizontal, 10)
            }
        }
        .padding(.top, 8)
    }

    private var playlistsPanel: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !coordinator.isSignedIn {
                VStack(spacing: 12) {
                    Image(systemName: "person.crop.circle.badge.plus")
                        .font(.system(size: 42))
                        .foregroundStyle(theme.accent)
                    Text("Đăng nhập Google để đồng bộ Playlist")
                        .font(.headline)
                        .foregroundStyle(theme.primaryText)
                    Text("Toàn bộ Playlist YouTube Music (kể cả Playlist đã chuyển từ Spotify trên Aeri PC) sẽ xuất hiện ngay tại đây.")
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryText)
                        .multilineTextAlignment(.center)
                    Button("Đăng nhập Google") {
                        coordinator.showGoogleSignIn = true
                    }
                    .buttonStyle(.borderedProminent)
                }
                .padding(28)
                .frame(maxWidth: .infinity)
            } else if coordinator.libraryPlaylists.isEmpty {
                ProgressView("Đang tải Playlist...")
                    .frame(maxWidth: .infinity)
                    .padding(.top, 40)
            } else {
                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(coordinator.libraryPlaylists) { pl in
                        NavigationLink {
                            PlaylistDetailView(summary: pl)
                        } label: {
                            PlaylistCardView(playlist: pl)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 16)
            }
        }
        .padding(.top, 8)
    }

    private var likedPanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            if coordinator.downloads.likedTracks.isEmpty {
                Text("Chưa có bài hát đã thích trên iPhone.")
                    .foregroundStyle(theme.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 48)
            } else {
                HStack {
                    Text("\(coordinator.downloads.likedTracks.count) bài hát")
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryText)
                    Spacer()
                    Button("Phát tất cả") {
                        coordinator.playTracks(coordinator.downloads.likedTracks, startIndex: 0, title: "Đã thích")
                    }
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(theme.accent)
                }
                .padding(.horizontal, 16)

                LazyVStack(spacing: 2) {
                    ForEach(Array(coordinator.downloads.likedTracks.enumerated()), id: \.element.id) { idx, track in
                        TrackRowView(
                            track: track,
                            isActive: coordinator.activeTrack?.id == track.id
                        ) {
                            coordinator.playTracks(coordinator.downloads.likedTracks, startIndex: idx, title: "Đã thích")
                        }
                    }
                }
                .padding(.horizontal, 10)
            }
        }
        .padding(.top, 8)
    }

    private var historyPanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            if coordinator.downloads.historyTracks.isEmpty {
                Text("Lịch sử nghe trên iPhone sẽ xuất hiện tại đây.")
                    .foregroundStyle(theme.secondaryText)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 48)
            } else {
                LazyVStack(spacing: 2) {
                    ForEach(Array(coordinator.downloads.historyTracks.enumerated()), id: \.element.id) { idx, track in
                        TrackRowView(
                            track: track,
                            isActive: coordinator.activeTrack?.id == track.id
                        ) {
                            coordinator.playTracks(coordinator.downloads.historyTracks, startIndex: idx, title: "Lịch sử")
                        }
                    }
                }
                .padding(.horizontal, 10)
            }
        }
        .padding(.top, 8)
    }
}
