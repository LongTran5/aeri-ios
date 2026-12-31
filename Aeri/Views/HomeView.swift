import SwiftUI

/// Authentic Aeri Home Screen (inspired by `HomeHeader.kt` + `hero.webp`):
/// - Clean Aeri wordmark header + minimalist Device icon + Google Profile Avatar (ZERO "Aeri iPhone" clutter!)
/// - Compact 2-column quick access grid (Offline, Liked, top synced playlists)
/// - Crisp horizontal editorial carousels & quick picks list
/// - Subtle cover-tinted ambient wash fading cleanly into deep Aeri surface
struct HomeView: View {
    @EnvironmentObject private var coordinator: AppCoordinator

    private var theme: AeriTheme { coordinator.themeManager.theme }
    private let quickGridCols = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 26) {
                // 1. Custom Aeri Header (matching `HomeHeader.kt` & `hero.webp` — clean, zero text bloat)
                aeriTopHeader

                // 2. Compact 2-Column Quick Access Grid
                quickAccessGrid

                // 3. Subtle Google Sign-In Nudge (only when signed out)
                if !coordinator.isSignedIn {
                    signInMinimalCard
                }

                // 4. Horizontal Carousel: User's Synced Playlists from Google / Aeri PC
                if !coordinator.libraryPlaylists.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader(title: "Playlist của bạn")
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 14) {
                                ForEach(coordinator.libraryPlaylists.prefix(16)) { pl in
                                    NavigationLink {
                                        PlaylistDetailView(summary: pl)
                                    } label: {
                                        PlaylistCardView(playlist: pl)
                                            .frame(width: 148)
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
                        HStack(alignment: .center) {
                            Text("Nghe nhanh")
                                .font(AeriFont.bold(20))
                                .tracking(-0.4)
                                .foregroundStyle(theme.primaryText)
                            Spacer()
                            Button {
                                coordinator.playTracks(
                                    Array(coordinator.homeQuickPicks.prefix(12)),
                                    startIndex: 0,
                                    title: "Nghe nhanh"
                                )
                            } label: {
                                Text("Phát tất cả")
                                    .font(AeriFont.semibold(12.5))
                                    .foregroundStyle(theme.primaryText.opacity(0.85))
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(theme.cardBackground)
                                    .overlay(Capsule().stroke(theme.hairline, lineWidth: 0.7))
                                    .clipShape(Capsule())
                            }
                            .buttonStyle(AeriScaleButtonStyle())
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
                                        title: "Nghe nhanh"
                                    )
                                }
                            }
                        }
                        .padding(.horizontal, -6)
                    }
                }

                // 6. Horizontal Carousel: Discover & Mixes
                if !coordinator.homePlaylists.isEmpty {
                    VStack(alignment: .leading, spacing: 12) {
                        sectionHeader(title: "Khám phá & Mix")
                        ScrollView(.horizontal, showsIndicators: false) {
                            LazyHStack(spacing: 14) {
                                ForEach(coordinator.homePlaylists.prefix(12)) { pl in
                                    NavigationLink {
                                        PlaylistDetailView(summary: pl)
                                    } label: {
                                        PlaylistCardView(playlist: pl)
                                            .frame(width: 148)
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
                        ProgressView()
                            .tint(theme.primaryText)
                            .padding(.vertical, 36)
                        Spacer()
                    }
                } else if let err = coordinator.homeError, coordinator.homeQuickPicks.isEmpty {
                    VStack(spacing: 10) {
                        Image(systemName: "wifi.slash")
                            .font(.system(size: 30))
                            .foregroundStyle(theme.faintText)
                        Text("Chế độ Offline")
                            .font(AeriFont.semibold(16))
                            .foregroundStyle(theme.primaryText)
                        Text(err)
                            .font(AeriFont.regular(12.5))
                            .foregroundStyle(theme.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(24)
                    .background(theme.cardBackground)
                    .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 150)
        }
        .background {
            ZStack(alignment: .top) {
                theme.background
                if theme != .oled {
                    LinearGradient(
                        colors: [
                            coordinator.palette.currentPalette.primary.opacity(theme == .light ? 0.14 : 0.28),
                            Color.clear,
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                    .frame(height: 260)
                    .animation(.easeInOut(duration: 0.9), value: coordinator.palette.currentPalette)
                }
            }
            .ignoresSafeArea()
        }
        .toolbar(.hidden, for: .navigationBar)
        .refreshable {
            await coordinator.loadHomeAndLibrary()
        }
    }

    // MARK: - Clean Aeri Header (`HomeHeader.kt`)

    private var aeriTopHeader: some View {
        HStack(spacing: 10) {
            // Minimal Aeri mark + crisp Inter-ExtraBold wordmark
            ZStack {
                Circle()
                    .fill(theme.accent)
                    .frame(width: 28, height: 28)
                Image(systemName: "waveform")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            }

            Text("Aeri")
                .font(AeriFont.bold(23))
                .tracking(-0.7)
                .foregroundStyle(theme.primaryText)

            Spacer()

            // Minimal circular Device Connect icon (subtle green dot when PC connected — zero text clutter!)
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                coordinator.showDeviceSwitcher = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: coordinator.isControllingPC ? "desktopcomputer" : "hifispeaker.2")
                        .font(.system(size: 15.5, weight: .semibold))
                        .foregroundStyle(coordinator.isControllingPC ? Color.green : theme.primaryText.opacity(0.85))
                        .frame(width: 36, height: 36)
                        .background(theme.cardBackground)
                        .overlay(Circle().stroke(coordinator.isControllingPC ? Color.green.opacity(0.45) : theme.hairline, lineWidth: 0.8))
                        .clipShape(Circle())

                    if coordinator.link.isConnected {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 8, height: 8)
                            .overlay(Circle().stroke(theme.background, lineWidth: 1.5))
                            .offset(x: 1, y: -1)
                    }
                }
            }
            .buttonStyle(AeriScaleButtonStyle())
            .accessibilityLabel("Chuyển thiết bị")

            // Account Avatar (shows real Google profile photo when signed in!)
            Button {
                if !coordinator.isSignedIn {
                    coordinator.showGoogleSignIn = true
                } else {
                    Task {
                        coordinator.showToast("Đang làm mới thư viện...")
                        await coordinator.loadHomeAndLibrary()
                    }
                }
            } label: {
                Group {
                    if let avatar = coordinator.accountAvatarURL {
                        AsyncImage(url: avatar) { phase in
                            if case .success(let img) = phase {
                                img.resizable().scaledToFill()
                            } else {
                                avatarFallback
                            }
                        }
                    } else {
                        avatarFallback
                    }
                }
                .frame(width: 34, height: 34)
                .clipShape(Circle())
                .overlay(Circle().stroke(theme.hairline, lineWidth: 0.8))
            }
            .buttonStyle(AeriScaleButtonStyle())
        }
        .padding(.top, 4)
    }

    private var avatarFallback: some View {
        ZStack {
            theme.cardBackground
            Image(systemName: coordinator.isSignedIn ? "person.fill" : "person.crop.circle")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(theme.secondaryText)
        }
    }

    private func sectionHeader(title: String) -> some View {
        Text(title)
            .font(AeriFont.bold(20))
            .tracking(-0.4)
            .foregroundStyle(theme.primaryText)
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
                            iconGradient: [Color(red: 0.08, green: 0.68, blue: 0.36), Color(red: 0.04, green: 0.42, blue: 0.26)]
                        )
                    }
                    .buttonStyle(.plain)
                }

                if likedCount > 0 {
                    Button {
                        coordinator.playTracks(coordinator.downloads.likedTracks, startIndex: 0, title: "Đã thích")
                    } label: {
                        SpotifyQuickTile(
                            title: "Đã thích (\(likedCount))",
                            systemIcon: "heart.fill",
                            iconGradient: [Color(red: 0.42, green: 0.22, blue: 0.90), Color(red: 0.88, green: 0.28, blue: 0.56)]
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

    private var signInMinimalCard: some View {
        HStack(spacing: 12) {
            Image(systemName: "person.crop.circle.badge.plus")
                .font(.system(size: 22))
                .foregroundStyle(theme.primaryText)
            VStack(alignment: .leading, spacing: 2) {
                Text("Đồng bộ Playlist")
                    .font(AeriFont.semibold(14))
                    .foregroundStyle(theme.primaryText)
                Text("Đăng nhập Google để hiển thị toàn bộ Playlist giống trên máy tính.")
                    .font(AeriFont.regular(12))
                    .foregroundStyle(theme.secondaryText)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            Button("Đăng nhập") {
                coordinator.showGoogleSignIn = true
            }
            .font(AeriFont.semibold(12.5))
            .padding(.horizontal, 13)
            .padding(.vertical, 7)
            .background(theme.primaryText)
            .foregroundStyle(theme.background)
            .clipShape(Capsule())
        }
        .padding(13)
        .background(theme.cardBackground)
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(theme.hairline, lineWidth: 0.7))
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}
