import SwiftUI
import UIKit

struct MainTabView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @State private var selectedTab: Int = 0
    @State private var showUpdateSheet: Bool = false

    private var theme: AeriTheme { coordinator.themeManager.theme }

    var body: some View {
        ZStack(alignment: .bottom) {
            TabView(selection: $selectedTab) {
                NavigationStack {
                    HomeView()
                }
                .tabItem {
                    Label("Trang chủ", systemImage: "house.fill")
                }
                .tag(0)

                NavigationStack {
                    SearchView()
                }
                .tabItem {
                    Label("Tìm kiếm", systemImage: "magnifyingglass")
                }
                .tag(1)

                NavigationStack {
                    LibraryView()
                }
                .tabItem {
                    Label("Thư viện", systemImage: "music.note.list")
                }
                .tag(2)

                NavigationStack {
                    SettingsView()
                }
                .tabItem {
                    Label("Cài đặt", systemImage: "gearshape.fill")
                }
                .tag(3)
            }
            .tint(theme.primaryText)

            // Floating Aeri Mini Player (60pt sleek capsule, swipe sideways to skip, ZERO "Aeri iPhone" badge!)
            if coordinator.activeTrack != nil || coordinator.link.isConnected {
                AeriMiniPlayerBar()
                    .padding(.horizontal, 10)
                    .padding(.bottom, 56)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Top In-App Update Banner
            if let update = coordinator.updater.availableUpdate {
                VStack {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.down.app.fill")
                            .font(.title3)
                            .foregroundStyle(.white)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Aeri \(update.tagName) đã sẵn sàng")
                                .font(AeriFont.semibold(13.5))
                                .foregroundStyle(.white)
                            Text("Nhấn để xem chi tiết & cập nhật")
                                .font(AeriFont.regular(11.5))
                                .foregroundStyle(.white.opacity(0.72))
                        }
                        Spacer()
                        Button("Cập nhật") {
                            showUpdateSheet = true
                        }
                        .font(AeriFont.semibold(12))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(Color.white)
                        .foregroundStyle(.black)
                        .clipShape(Capsule())

                        Button {
                            coordinator.updater.dismissBanner()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.bold())
                                .foregroundStyle(.white.opacity(0.6))
                        }
                    }
                    .padding(12)
                    .background(Color(red: 0.14, green: 0.13, blue: 0.16).opacity(0.96))
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(Color.white.opacity(0.12), lineWidth: 0.8))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            // Clean Toast Notification
            if let toast = coordinator.toastMessage {
                Text(toast)
                    .font(AeriFont.medium(13))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color(red: 0.12, green: 0.11, blue: 0.14).opacity(0.96))
                    .overlay(Capsule().stroke(Color.white.opacity(0.14), lineWidth: 0.8))
                    .clipShape(Capsule())
                    .shadow(color: .black.opacity(0.5), radius: 14, y: 6)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 134)
                    .transition(.opacity.combined(with: .scale(scale: 0.94)))
                    .allowsHitTesting(false)
            }
        }
        .animation(.spring(response: 0.32, dampingFraction: 0.85), value: coordinator.toastMessage != nil)
        .fullScreenCover(isPresented: $coordinator.showNowPlaying) {
            NowPlayingView()
                .environmentObject(coordinator)
        }
        .sheet(isPresented: $coordinator.showDeviceSwitcher) {
            DeviceSwitcherSheet()
                .environmentObject(coordinator)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $coordinator.showGoogleSignIn) {
            GoogleSignInSheet { session in
                coordinator.handleGoogleSignedIn(session)
            }
        }
        .sheet(isPresented: $showUpdateSheet) {
            if let update = coordinator.updater.availableUpdate {
                UpdatePromptSheet(update: update)
                    .environmentObject(coordinator)
                    .presentationDetents([.medium])
            }
        }
    }
}

/// Authentic Aeri Mobile floating mini player (`MiniPlayer.kt` + `hero.webp`):
/// - 60pt frosted dark capsule with 20pt corner radius & subtle hairline border
/// - Swipe left/right to skip track with spring animation & haptic tick
/// - Clean cover + title + artist (NO "Aeri iPhone" label!), Heart + Play/Pause controls
/// - 2pt razor-thin progress bar inset along the bottom edge
private struct AeriMiniPlayerBar: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @State private var swipeX: CGFloat = 0

    private var theme: AeriTheme { coordinator.themeManager.theme }
    private var progress: Double {
        let dur = Double(coordinator.activeDurationMs)
        guard dur > 0 else { return 0 }
        return min(1.0, max(0.0, Double(coordinator.activePositionMs) / dur))
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 11) {
                if let track = coordinator.activeTrack {
                    ArtworkView(track: track, cornerRadius: 8)
                        .frame(width: 44, height: 44)
                        .shadow(color: .black.opacity(0.32), radius: 6, y: 2)
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .frame(width: 44, height: 44)
                        .overlay(Image(systemName: "music.note").foregroundStyle(.white.opacity(0.45)))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(coordinator.activeTrack?.title ?? "Chưa có bài hát")
                        .font(AeriFont.semibold(14))
                        .foregroundStyle(theme.primaryText)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        if coordinator.isControllingPC {
                            Image(systemName: "desktopcomputer")
                                .font(.system(size: 10, weight: .bold))
                                .foregroundStyle(Color.green)
                        }
                        Text(coordinator.activeTrack?.artistLine ?? "Chọn bài hát để phát")
                            .font(AeriFont.regular(12.5))
                            .foregroundStyle(theme.secondaryText)
                            .lineLimit(1)
                    }
                }
                .offset(x: swipeX * 0.45)

                Spacer(minLength: 4)

                if coordinator.activeTrack != nil {
                    AeriLikeButton(
                        isLiked: coordinator.activeLiked,
                        accent: Color(red: 1.0, green: 0.24, blue: 0.34),
                        size: 17
                    ) {
                        coordinator.toggleLike()
                    }
                }

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    coordinator.togglePlayPause()
                } label: {
                    Group {
                        if coordinator.activeIsLoading && !coordinator.activeIsPlaying {
                            ProgressView()
                                .scaleEffect(0.75)
                                .tint(theme.primaryText)
                        } else {
                            Image(systemName: coordinator.activeIsPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 19, weight: .bold))
                                .foregroundStyle(theme.primaryText)
                        }
                    }
                    .frame(width: 36, height: 36)
                }
                .buttonStyle(AeriScaleButtonStyle())
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            // 2pt razor-thin progress line inset cleanly (`MiniPlayer.kt`)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Capsule().fill(theme.primaryText.opacity(0.08))
                    Capsule()
                        .fill(coordinator.isControllingPC ? Color.green : theme.primaryText.opacity(0.85))
                        .frame(width: geo.size.width * progress)
                }
            }
            .frame(height: 2)
            .padding(.horizontal, 14)
            .padding(.bottom, 3)
        }
        .background {
            ZStack {
                if theme == .light {
                    Color.white.opacity(0.92)
                } else {
                    Color(red: 0.11, green: 0.10, blue: 0.13).opacity(0.92)
                    coordinator.palette.currentPalette.primary.opacity(0.16)
                }
            }
        }
        .overlay(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .stroke(coordinator.isControllingPC ? Color.green.opacity(0.4) : theme.hairline, lineWidth: 0.8)
        )
        .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(theme == .light ? 0.14 : 0.48), radius: 18, y: 8)
        .contentShape(Rectangle())
        .onTapGesture {
            coordinator.showNowPlaying = true
        }
        .gesture(
            DragGesture(minimumDistance: 16)
                .onChanged { val in
                    if abs(val.translation.width) > abs(val.translation.height) {
                        swipeX = max(-90, min(90, val.translation.width * 0.65))
                    }
                }
                .onEnded { val in
                    if val.translation.width < -50 {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        coordinator.nextTrack()
                    } else if val.translation.width > 50 {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        coordinator.previousTrack()
                    }
                    withAnimation(.spring(response: 0.34, dampingFraction: 0.72)) {
                        swipeX = 0
                    }
                }
        )
    }
}

private struct UpdatePromptSheet: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @Environment(\.dismiss) private var dismiss
    let update: AppUpdateInfo

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(spacing: 12) {
                        Image(systemName: "sparkles")
                            .font(.largeTitle)
                            .foregroundStyle(coordinator.themeManager.theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Bản cập nhật \(update.tagName)")
                                .font(AeriFont.bold(18))
                            Text("Phiên bản hiện tại: v\(coordinator.updater.currentVersion)")
                                .font(AeriFont.regular(12.5))
                                .foregroundStyle(.secondary)
                        }
                    }

                    Divider()

                    Text("Nội dung cập nhật")
                        .font(AeriFont.semibold(15))
                    Text(update.releaseNotes)
                        .font(AeriFont.regular(14))
                        .foregroundStyle(.secondary)

                    Button {
                        coordinator.updater.installUpdateNow()
                        dismiss()
                    } label: {
                        Label("Cập nhật (SideStore / AltStore / Tải IPA)", systemImage: "arrow.down.circle.fill")
                            .font(AeriFont.semibold(15))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 13)
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.top, 8)
                }
                .padding()
            }
            .navigationTitle("Cập nhật Aeri")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Để sau") { dismiss() }
                }
            }
        }
    }
}
