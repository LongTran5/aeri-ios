import SwiftUI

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

            // Floating Apple Music iOS 18 Mini Player perched cleanly above the iOS Tab Bar
            if coordinator.activeTrack != nil || coordinator.link.isConnected {
                MiniPlayerBar()
                    .padding(.horizontal, 10)
                    .padding(.bottom, 55)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }

            // Top In-App Auto-Update Banner (like Aeri Desktop "Restart to update")
            if let update = coordinator.updater.availableUpdate {
                VStack {
                    HStack(spacing: 12) {
                        Image(systemName: "arrow.down.app.fill")
                            .font(.title3)
                            .foregroundStyle(theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Bản vá Aeri \(update.tagName) đã sẵn sàng")
                                .font(.system(size: 13.5, weight: .bold))
                                .foregroundStyle(.white)
                            Text("Nhấn để cập nhật đè — giữ nguyên nhạc & dữ liệu")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.75))
                        }
                        Spacer()
                        Button("Cập nhật") {
                            showUpdateSheet = true
                        }
                        .font(.system(size: 12.5, weight: .bold))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background(theme.accent)
                        .foregroundStyle(.white)
                        .clipShape(Capsule())

                        Button {
                            coordinator.updater.dismissBanner()
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.bold())
                                .foregroundStyle(.white.opacity(0.65))
                        }
                    }
                    .padding(12)
                    .background(.ultraThinMaterial)
                    .overlay(RoundedRectangle(cornerRadius: 16).stroke(theme.accent.opacity(0.45), lineWidth: 1))
                    .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
                    .padding(.horizontal, 12)
                    .padding(.top, 8)
                    Spacer()
                }
                .transition(.move(edge: .top).combined(with: .opacity))
            }

            // Toast Notification
            if let toast = coordinator.toastMessage {
                Text(toast)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .background(Color.black.opacity(0.9))
                    .overlay(Capsule().stroke(Color.white.opacity(0.18), lineWidth: 1))
                    .clipShape(Capsule())
                    .shadow(color: .black.opacity(0.5), radius: 12, y: 6)
                    .padding(.horizontal, 24)
                    .padding(.bottom, 132)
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

private struct MiniPlayerBar: View {
    @EnvironmentObject private var coordinator: AppCoordinator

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
                        .shadow(color: .black.opacity(0.3), radius: 5, y: 2)
                } else {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.white.opacity(0.1))
                        .frame(width: 44, height: 44)
                        .overlay(Image(systemName: "music.note").foregroundStyle(.white.opacity(0.5)))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(coordinator.activeTrack?.title ?? "Aeri sẵn sàng phát")
                        .font(.system(size: 14.5, weight: .bold))
                        .foregroundStyle(theme.primaryText)
                        .lineLimit(1)

                    HStack(spacing: 5) {
                        HStack(spacing: 3) {
                            Image(systemName: coordinator.isControllingPC ? "desktopcomputer" : "iphone")
                                .font(.system(size: 9, weight: .bold))
                            Text(coordinator.activeDeviceDisplayName)
                                .font(.system(size: 10.5, weight: .bold))
                        }
                        .foregroundStyle(coordinator.isControllingPC ? Color.green : theme.accent)

                        Text("•")
                            .font(.system(size: 10))
                            .foregroundStyle(theme.secondaryText.opacity(0.7))

                        Text(coordinator.activeTrack?.artistLine ?? "Chọn bài hát")
                            .font(.system(size: 12))
                            .foregroundStyle(theme.secondaryText)
                            .lineLimit(1)
                    }
                }

                Spacer(minLength: 4)

                Button {
                    coordinator.showDeviceSwitcher = true
                } label: {
                    Image(systemName: "hifispeaker.2.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(coordinator.isControllingPC ? Color.green : theme.secondaryText)
                        .frame(width: 32, height: 34)
                }

                Button {
                    coordinator.togglePlayPause()
                } label: {
                    Group {
                        if coordinator.activeIsLoading && !coordinator.activeIsPlaying {
                            ProgressView()
                                .scaleEffect(0.8)
                                .tint(theme.primaryText)
                        } else {
                            Image(systemName: coordinator.activeIsPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 20, weight: .bold))
                                .foregroundStyle(theme.primaryText)
                        }
                    }
                    .frame(width: 36, height: 36)
                }

                Button {
                    coordinator.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(theme.primaryText)
                        .frame(width: 30, height: 34)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 8)

            // Hairline progress bar tucked neatly along the bottom edge (Spotify/Apple Music style)
            GeometryReader { geo in
                ZStack(alignment: .leading) {
                    Rectangle().fill(Color.white.opacity(0.08))
                    Rectangle()
                        .fill(coordinator.isControllingPC ? Color.green : theme.accent)
                        .frame(width: geo.size.width * progress)
                }
            }
            .frame(height: 2.5)
        }
        .background(.ultraThinMaterial)
        .overlay(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .stroke(coordinator.isControllingPC ? Color.green.opacity(0.45) : Color.white.opacity(0.14), lineWidth: 0.75)
        )
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .shadow(color: .black.opacity(0.42), radius: 16, y: 6)
        .contentShape(Rectangle())
        .onTapGesture {
            coordinator.showNowPlaying = true
        }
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
                            Text("Bản vá mới \(update.tagName)")
                                .font(.title3.bold())
                            Text("Phiên bản hiện tại: v\(coordinator.updater.currentVersion)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }

                    Divider()

                    Text("Nội dung cập nhật")
                        .font(.headline)
                    Text(update.releaseNotes)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)

                    Button {
                        coordinator.updater.installUpdateNow()
                        dismiss()
                    } label: {
                        Label("Cập nhật bản vá ngay (SideStore / AltStore)", systemImage: "arrow.down.circle.fill")
                            .font(.headline)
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
