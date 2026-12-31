import SwiftUI

/// Spotify + Apple Music flagship Home Screen:
/// - Time-of-day greeting & subtle Spotify top ambient glow
/// - Spotify 2-column quick-access grid (Offline, Liked, recent Playlists)
/// - Compact single-row Aeri Link (Spotify Connect) status pill
/// - Apple Music horizontal editorial artwork carousels
/// - Quick Picks track list with 1-tap Play All
struct HomeView: View {
    @EnvironmentObject private var coordinator: AppCoordinator

    private var theme: AeriTheme { coordinator.themeManager.theme }
    private let quickGridCols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    private var greetingTitle: String {
        let hour = Calendar.current.component(.hour, from: Date())
        switch hour {
        case 5..<12: return "Chào buổi sáng"
        case 12..<18: return "Chào buổi chiều"
        default: return "Chào buổi tối"
        }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 24) {
                // 1. Compact Aeri Link Status Pill (Spotify Connect)
                aeriLinkCompactPill

                // 2. Spotify-Style 2-Column Quick-Access Grid
                quickAccessGrid

                // 3. Google Sign-In Nudge (compact, only when signed out)
                if !coordinator.isSignedIn {
                    signInCompactCard
                }

                // 4. Apple Music Horizontal Carousel: User's Playlists
                if !coordinator.libraryPlaylists.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader(title: "Playlist của bạn", subtitle: "Đồng bộ từ YouTube Music")
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 14) {
                                ForEach(coordinator.libraryPlaylists.prefix(12)) { pl in
                                    NavigationLink {
                                        PlaylistDetailView(summary: pl)
                                    } label: {
                                        PlaylistCardView(playlist: pl)
                                            .frame(width: 152)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                        .padding(.horizontal, -16)
                    }
                }

                // 5. Quick Picks Track List
                if !coordinator.homeQuickPicks.isEmpty {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Nghe nhanh hôm nay")
                                .font(.system(size: 21, weight: .bold))
                                .foregroundStyle(theme.primaryText)
                            Spacer()
                            Button {
                                coordinator.playTracks(
                                    Array(coordinator.homeQuickPicks.prefix(12)),
                                    startIndex: 0,
                                    title: "Nghe nhanh hôm nay"
                                )
                            } label: {
                                Text("Phát tất cả")
                                    .font(.system(size: 12.5, weight: .bold))
                                    .foregroundStyle(theme.accent)
                                    .padding(.horizontal, 11)
                                    .padding(.vertical, 5)
                                    .background(theme.accent.opacity(0.14))
                                    .clipShape(Capsule())
                            }
                        }

                        VStack(spacing: 2) {
                            ForEach(Array(coordinator.homeQuickPicks.prefix(10).enumerated()), id: \.element.id) { idx, track in
                                TrackRowView(
                                    track: track,
                                    isActive: coordinator.activeTrack?.id == track.id
                                ) {
                                    coordinator.playTracks(
                                        Array(coordinator.homeQuickPicks.prefix(10)),
                                        startIndex: idx,
                                        title: "Nghe nhanh hôm nay"
                                    )
                                }
                            }
                        }
                        .padding(.horizontal, -6)
                    }
                }

                // 6. Apple Music Horizontal Carousel: Discover & Mixes
                if !coordinator.homePlaylists.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader(title: "Khám phá & Mix", subtitle: "Gợi ý dành riêng cho bạn")
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 14) {
                                ForEach(coordinator.homePlaylists.prefix(12)) { pl in
                                    NavigationLink {
                                        PlaylistDetailView(summary: pl)
                                    } label: {
                                        PlaylistCardView(playlist: pl)
                                            .frame(width: 152)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                        .padding(.horizontal, -16)
                    }
                }

                // Loading / Offline Fallback
                if coordinator.isLoadingHome && coordinator.homeQuickPicks.isEmpty {
                    HStack {
                        Spacer()
                        ProgressView("Đang tải nhạc từ YouTube Music...")
                            .tint(theme.accent)
                            .padding(.vertical, 32)
                        Spacer()
                    }
                } else if let err = coordinator.homeError, coordinator.homeQuickPicks.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "wifi.slash")
                            .font(.system(size: 34))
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
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 145)
        }
        .background {
            ZStack(alignment: .top) {
                theme.background
                LinearGradient(
                    colors: [
                        (coordinator.isControllingPC ? Color.green : theme.accent).opacity(theme == .lightFrost ? 0.12 : 0.20),
                        Color.clear,
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 240)
            }
            .ignoresSafeArea()
        }
        .navigationTitle(greetingTitle)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    coordinator.showDeviceSwitcher = true
                } label: {
                    HStack(spacing: 6) {
                        Circle()
                            .fill(coordinator.isControllingPC ? Color.green : theme.accent)
                            .frame(width: 7, height: 7)
                        Text(coordinator.activeDeviceDisplayName)
                            .font(.system(size: 12.5, weight: .bold))
                            .lineLimit(1)
                        Image(systemName: "hifispeaker.2")
                            .font(.system(size: 11.5, weight: .semibold))
                    }
                    .padding(.horizontal, 11)
                    .padding(.vertical, 6)
                    .background(coordinator.isControllingPC ? Color.green.opacity(0.2) : theme.cardBackground)
                    .foregroundStyle(coordinator.isControllingPC ? Color.green : theme.primaryText)
                    .overlay(
                        Capsule().stroke(
                            coordinator.isControllingPC ? Color.green.opacity(0.45) : Color.white.opacity(0.1),
                            lineWidth: 0.75
                        )
                    )
                    .clipShape(Capsule())
                }
            }
        }
        .refreshable {
            await coordinator.loadHomeAndLibrary()
        }
    }

    // MARK: - Subsections

    private func sectionHeader(title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.system(size: 21, weight: .bold))
                .foregroundStyle(theme.primaryText)
            Text(subtitle)
                .font(.system(size: 12.5))
                .foregroundStyle(theme.secondaryText)
        }
    }

    private var aeriLinkCompactPill: some View {
        let connected = coordinator.link.isConnected
        let pcName = coordinator.link.pairedDesktop?.desktopName ?? "Aeri PC"

        return Button {
            coordinator.showDeviceSwitcher = true
        } label: {
            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .fill((connected ? Color.green : theme.accent).opacity(0.2))
                        .frame(width: 34, height: 34)
                    Image(systemName: connected ? "hifispeaker.2.fill" : "desktopcomputer")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(connected ? Color.green : theme.accent)
                }

                VStack(alignment: .leading, spacing: 1) {
                    Text(connected
                         ? (coordinator.isControllingPC ? "Đang phát trên \(pcName)" : "Aeri Link sẵn sàng • \(pcName)")
                         : "Kết nối Aeri trên máy tính")
                        .font(.system(size: 13.5, weight: .bold))
                        .foregroundStyle(theme.primaryText)
                        .lineLimit(1)
                    Text(connected
                         ? "Nhấn để chuyển nhanh loa PC ↔ iPhone"
                         : "Điều khiển & chuyển thiết bị như Spotify Connect")
                        .font(.system(size: 11.5))
                        .foregroundStyle(theme.secondaryText)
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(theme.secondaryText)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background(theme.cardBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .stroke(connected ? Color.green.opacity(0.4) : Color.white.opacity(0.08), lineWidth: 1)
            )
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var quickAccessGrid: some View {
        let offlineCount = coordinator.downloads.downloads.count
        let likedCount = coordinator.downloads.likedTracks.count
        let quickPlaylists: [PlaylistSummary] = !coordinator.libraryPlaylists.isEmpty
            ? Array(coordinator.libraryPlaylists.prefix(4))
            : Array(coordinator.homePlaylists.prefix(4))

        if offlineCount > 0 || likedCount > 0 || !quickPlaylists.isEmpty {
            LazyVGrid(columns: quickGridCols, spacing: 8) {
                if offlineCount > 0 {
                    Button {
                        let tracks = coordinator.downloads.downloads.map(\.track)
                        coordinator.playTracks(tracks, startIndex: 0, title: "Nhạc Offline")
                    } label: {
                        SpotifyQuickTile(
                            title: "Offline (\(offlineCount))",
                            systemIcon: "arrow.down.circle.fill",
                            iconGradient: [Color(red: 0.08, green: 0.72, blue: 0.36), Color(red: 0.04, green: 0.45, blue: 0.28)]
                        )
                    }
                    .buttonStyle(.plain)
                }

                if likedCount > 0 {
                    Button {
                        coordinator.playTracks(coordinator.downloads.likedTracks, startIndex: 0, title: "Nhạc đã thích")
                    } label: {
                        SpotifyQuickTile(
                            title: "Đã thích (\(likedCount))",
                            systemIcon: "heart.fill",
                            iconGradient: [Color(red: 0.36, green: 0.24, blue: 0.92), Color(red: 0.85, green: 0.34, blue: 0.62)]
                        )
                    }
                    .buttonStyle(.plain)
                }

                ForEach(quickPlaylists.prefix(offlineCount > 0 && likedCount > 0 ? 4 : 6)) { pl in
                    NavigationLink {
                        PlaylistDetailView(summary: pl)
                    } label: {
                        SpotifyQuickTile(title: pl.title, artworkURL: pl.artworkURL)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private var signInCompactCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 24))
                .foregroundStyle(theme.accent)
            VStack(alignment: .leading, spacing: 2) {
                Text("Đồng bộ Playlist của bạn")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(theme.primaryText)
                Text("Đăng nhập Google để lấy toàn bộ Playlist & Nhạc đã thích.")
                    .font(.system(size: 12))
                    .foregroundStyle(theme.secondaryText)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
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
