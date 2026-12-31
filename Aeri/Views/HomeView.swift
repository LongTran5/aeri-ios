import SwiftUI

struct HomeView: View {
    @EnvironmentObject private var coordinator: AppCoordinator

    private var theme: AeriTheme { coordinator.themeManager.theme }
    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                // Spotify Connect / Aeri Link Live Banner
                aeriLinkCard

                // Quick Offline Shortcut when user has downloaded songs
                if !coordinator.downloads.downloads.isEmpty {
                    offlineBanner
                }

                // User's Signed-In Playlists (includes Spotify-transferred playlists!)
                if !coordinator.libraryPlaylists.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Text("Playlist của bạn")
                                .font(.title3.bold())
                                .foregroundStyle(theme.primaryText)
                            Spacer()
                        }
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(coordinator.libraryPlaylists.prefix(8)) { pl in
                                NavigationLink {
                                    PlaylistDetailView(summary: pl)
                                } label: {
                                    PlaylistCardView(playlist: pl)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else if !coordinator.isSignedIn {
                    signInPromptCard
                }

                // Quick Picks from YouTube Music
                if !coordinator.homeQuickPicks.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Nghe nhanh hôm nay")
                            .font(.title3.bold())
                            .foregroundStyle(theme.primaryText)
                        VStack(spacing: 2) {
                            ForEach(coordinator.homeQuickPicks.prefix(12)) { track in
                                TrackRowView(
                                    track: track,
                                    isActive: coordinator.activeTrack?.id == track.id
                                ) {
                                    coordinator.playTracks([track], startIndex: 0, fetchRadioIfSingle: true)
                                }
                            }
                        }
                    }
                }

                // Recommended Playlists / Mixes
                if !coordinator.homePlaylists.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        Text("Khám phá & Mix")
                            .font(.title3.bold())
                            .foregroundStyle(theme.primaryText)
                        LazyVGrid(columns: columns, spacing: 12) {
                            ForEach(coordinator.homePlaylists.prefix(6)) { pl in
                                NavigationLink {
                                    PlaylistDetailView(summary: pl)
                                } label: {
                                    PlaylistCardView(playlist: pl)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                }

                if coordinator.isLoadingHome && coordinator.homeQuickPicks.isEmpty {
                    HStack {
                        Spacer()
                        ProgressView("Đang tải nhạc từ YouTube Music...")
                            .padding(.vertical, 30)
                        Spacer()
                    }
                } else if let err = coordinator.homeError, coordinator.homeQuickPicks.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "wifi.slash")
                            .font(.largeTitle)
                            .foregroundStyle(theme.secondaryText)
                        Text("Đang ở chế độ Offline")
                            .font(.headline)
                            .foregroundStyle(theme.primaryText)
                        Text(err)
                            .font(.caption)
                            .foregroundStyle(theme.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(24)
                    .background(theme.cardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 16))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 140)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationTitle("Aeri")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    coordinator.showDeviceSwitcher = true
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(coordinator.isControllingPC ? Color.green : theme.accent)
                            .frame(width: 8, height: 8)
                        Text(coordinator.activeDeviceDisplayName)
                            .font(.system(size: 12.5, weight: .semibold))
                        Image(systemName: "hifispeaker.2")
                            .font(.system(size: 12))
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(coordinator.isControllingPC ? Color.green.opacity(0.18) : theme.cardBackground)
                    .foregroundStyle(coordinator.isControllingPC ? Color.green : theme.primaryText)
                    .clipShape(Capsule())
                }
            }
        }
        .refreshable {
            await coordinator.loadHomeAndLibrary()
        }
    }

    private var aeriLinkCard: some View {
        let connected = coordinator.link.isConnected
        let pcName = coordinator.link.pairedDesktop?.desktopName ?? "PC (Aeri)"
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(connected ? "AERI LINK ĐÃ KẾT NỐI" : "SPOTIFY CONNECT CHO AERI")
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(connected ? Color.green : theme.accent)
                Text(connected
                     ? (coordinator.isControllingPC ? "Đang điều khiển loa \(pcName)" : "Sẵn sàng chuyển nhạc với \(pcName)")
                     : "Kết nối Aeri trên máy tính")
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundStyle(theme.primaryText)
                Text(connected
                     ? "Chuyển bài đang phát giữa loa PC ↔ iPhone chỉ với 1 chạm."
                     : "Tự động tìm PC cùng Wi-Fi để điều khiển & chuyển thiết bị.")
                    .font(.system(size: 12.5))
                    .foregroundStyle(theme.secondaryText)
            }
            Spacer(minLength: 4)
            Button(connected ? "Thiết bị" : "Kết nối") {
                coordinator.showDeviceSwitcher = true
            }
            .font(.system(size: 13, weight: .bold))
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(connected ? Color.green : theme.accent)
            .foregroundStyle(connected ? Color.black : Color.white)
            .clipShape(RoundedRectangle(cornerRadius: 11, style: .continuous))
        }
        .padding(14)
        .background(
            LinearGradient(
                colors: [
                    (connected ? Color.green : theme.accent).opacity(0.16),
                    theme.cardBackground,
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
        )
        .overlay(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .stroke((connected ? Color.green : theme.accent).opacity(0.32), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
    }

    private var offlineBanner: some View {
        let count = coordinator.downloads.downloads.count
        return HStack(spacing: 12) {
            Image(systemName: "arrow.down.circle.fill")
                .font(.title2)
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(count) bài hát sẵn sàng Offline")
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(theme.primaryText)
                Text("Nghe không cần Wi-Fi, 4G hay bật máy tính • \(TimeFormatter.formatBytes(coordinator.downloads.totalBytes))")
                    .font(.caption)
                    .foregroundStyle(theme.secondaryText)
            }
            Spacer()
            Button("Phát") {
                let tracks = coordinator.downloads.downloads.map(\.track)
                coordinator.playTracks(tracks, startIndex: 0, title: "Nhạc Offline")
            }
            .font(.system(size: 13, weight: .bold))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Color.green.opacity(0.2))
            .foregroundStyle(.green)
            .clipShape(Capsule())
        }
        .padding(12)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private var signInPromptCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.title2)
                .foregroundStyle(theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Đồng bộ Playlist của bạn")
                    .font(.system(size: 14.5, weight: .bold))
                    .foregroundStyle(theme.primaryText)
                Text("Đăng nhập Google để lấy toàn bộ Playlist & Nhạc đã thích từ YouTube Music.")
                    .font(.caption)
                    .foregroundStyle(theme.secondaryText)
            }
            Spacer()
            Button("Đăng nhập") {
                coordinator.showGoogleSignIn = true
            }
            .font(.system(size: 12.5, weight: .bold))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(theme.accent)
            .foregroundStyle(.white)
            .clipShape(Capsule())
        }
        .padding(12)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
