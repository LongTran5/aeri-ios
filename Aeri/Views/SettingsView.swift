import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var coordinator: AppCoordinator

    private var theme: AeriTheme { coordinator.themeManager.theme }

    var body: some View {
        Form {
            // 1. Account (Google / YouTube Music with Real Avatar & Sync Button)
            Section("Tài khoản YouTube Music") {
                if coordinator.isSignedIn {
                    HStack(spacing: 12) {
                        if let avatar = coordinator.accountAvatarURL {
                            AsyncImage(url: avatar) { phase in
                                if case .success(let img) = phase {
                                    img.resizable().scaledToFill()
                                } else {
                                    Image(systemName: "person.crop.circle.fill")
                                        .font(.title2)
                                        .foregroundStyle(.green)
                                }
                            }
                            .frame(width: 38, height: 38)
                            .clipShape(Circle())
                        } else {
                            Image(systemName: "checkmark.seal.fill")
                                .font(.title2)
                                .foregroundStyle(.green)
                        }

                        VStack(alignment: .leading, spacing: 2) {
                            Text(coordinator.accountName ?? "Đã đăng nhập Google")
                                .font(AeriFont.semibold(15))
                            Text("\(coordinator.libraryPlaylists.count) playlist đã đồng bộ")
                                .font(AeriFont.regular(12))
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                    }

                    Button {
                        Task {
                            coordinator.showToast("Đang đồng bộ lại Playlist từ Google...")
                            _ = await YouTubeMusicService.shared.hydrateSessionIfNeeded()
                            await coordinator.loadHomeAndLibrary()
                            coordinator.showToast("Đã đồng bộ \(coordinator.libraryPlaylists.count) playlist")
                        }
                    } label: {
                        Label("Đồng bộ lại Playlist ngay", systemImage: "arrow.triangle.2.circlepath")
                    }

                    Button("Đăng xuất", role: .destructive) {
                        coordinator.signOutGoogle()
                    }
                } else {
                    Button {
                        coordinator.showGoogleSignIn = true
                    } label: {
                        Label("Đăng nhập Google (đồng bộ Playlist & Đã thích)", systemImage: "person.crop.circle.badge.plus")
                    }
                }
            }

            // 2. Aeri Link (PC Sync)
            Section("Aeri Link (Kết nối máy tính)") {
                HStack {
                    Label(
                        coordinator.link.isConnected
                            ? "Đã kết nối: \(coordinator.link.pairedDesktop?.desktopName ?? "PC")"
                            : (coordinator.link.pairedDesktop != nil ? "Đang chờ PC mở Aeri" : "Chưa ghép đôi"),
                        systemImage: coordinator.link.isConnected ? "desktopcomputer" : "wifi"
                    )
                    .foregroundStyle(coordinator.link.isConnected ? .green : .primary)
                    Spacer()
                }
                Button("Quản lý thiết bị & Ghép đôi mã 6 số") {
                    coordinator.showDeviceSwitcher = true
                }
                if coordinator.link.pairedDesktop != nil {
                    Button("Quên máy tính đã ghép đôi", role: .destructive) {
                        coordinator.link.forgetPairing()
                        coordinator.showToast("Đã hủy ghép đôi Aeri Link")
                    }
                }
            }

            // 3. Hi-Fi Mastering EQ & DJ AutoMix
            Section {
                Picker("Chất âm & EQ", selection: Binding(
                    get: { coordinator.themeManager.soundProfile },
                    set: {
                        coordinator.themeManager.soundProfile = $0
                        coordinator.audio.refreshAudioSettings()
                    }
                )) {
                    ForEach(SoundProfile.allCases) { p in
                        Text(p.displayName).tag(p)
                    }
                }

                Toggle("AutoMix — Trộn chuyển bài", isOn: Binding(
                    get: { coordinator.themeManager.autoMixEnabled },
                    set: { coordinator.themeManager.autoMixEnabled = $0 }
                ))

                if coordinator.themeManager.autoMixEnabled {
                    Picker("Phong cách trộn nhạc", selection: Binding(
                        get: { coordinator.themeManager.autoMixStyle },
                        set: { coordinator.themeManager.autoMixStyle = $0 }
                    )) {
                        ForEach(AutoMixStyle.allCases) { st in
                            Text(st.displayName).tag(st)
                        }
                    }

                    if coordinator.themeManager.autoMixStyle != .quickCut {
                        Picker("Thời gian chuyển tiếp", selection: Binding(
                            get: { coordinator.themeManager.crossfadeSeconds },
                            set: { coordinator.themeManager.crossfadeSeconds = $0 }
                        )) {
                            Text("3 giây").tag(3.0)
                            Text("5 giây (Khuyên dùng)").tag(5.0)
                            Text("8 giây").tag(8.0)
                            Text("10 giây").tag(10.0)
                            Text("12 giây").tag(12.0)
                        }
                    }
                }

                Toggle("Cân bằng âm lượng thông minh", isOn: Binding(
                    get: { coordinator.themeManager.normalizeVolume },
                    set: {
                        coordinator.themeManager.normalizeVolume = $0
                        coordinator.audio.refreshAudioSettings()
                    }
                ))
            } header: {
                Text("Âm thanh Hi-Fi & AutoMix DJ")
            } footer: {
                Text("Bộ xử lý 10-band EQ + Mastering Limiter làm âm thanh đầy đặn, tách bạch hơn. Smart DJ tự cắt khoảng lặng đầu/cuối, đổi dải bass mượt và khớp nhịp giữa 2 bài.")
            }

            // 4. Appearance & Aeri Effects
            Section {
                Picker("Chủ đề", selection: Binding(
                    get: { coordinator.themeManager.theme },
                    set: { coordinator.themeManager.theme = $0 }
                )) {
                    ForEach(AeriTheme.allCases) { t in
                        Text(t.displayName).tag(t)
                    }
                }

                Toggle("Nền chuyển động theo màu ảnh bìa", isOn: Binding(
                    get: { coordinator.themeManager.animatedBackdrop },
                    set: { coordinator.themeManager.animatedBackdrop = $0 }
                ))

                Toggle("Làm mờ câu hát chưa đến lượt", isOn: Binding(
                    get: { coordinator.themeManager.lyricsBlurEnabled },
                    set: { coordinator.themeManager.lyricsBlurEnabled = $0 }
                ))
            } header: {
                Text("Giao diện & Hiệu ứng")
            } footer: {
                Text("• Nền chuyển động: màu nền màn hình phát nhạc sẽ trôi nhẹ theo tông màu ảnh bìa (tắt để dùng nền tĩnh).\n• Làm mờ câu hát: mặc định tắt để toàn bộ lời sắc nét dễ đọc; bật nếu muốn làm mờ nhẹ các dòng trước/sau câu đang hát.")
            }

            // 4. Offline Storage
            Section("Bộ nhớ Offline") {
                HStack {
                    Text("Đã lưu")
                    Spacer()
                    Text("\(coordinator.downloads.downloads.count) bài • \(TimeFormatter.formatBytes(coordinator.downloads.totalBytes))")
                        .foregroundStyle(.secondary)
                }
                if !coordinator.downloads.downloads.isEmpty {
                    Button("Xóa toàn bộ nhạc Offline", role: .destructive) {
                        coordinator.downloads.clearAllDownloads()
                        coordinator.showToast("Đã dọn bộ nhớ Offline")
                    }
                }
            }

            // 5. Updates
            Section {
                HStack {
                    Text("Phiên bản hiện tại")
                    Spacer()
                    Text("v\(coordinator.updater.currentVersion)")
                        .foregroundStyle(.secondary)
                }

                Toggle("Tự động kiểm tra cập nhật", isOn: Binding(
                    get: { coordinator.updater.autoCheckEnabled },
                    set: { coordinator.updater.autoCheckEnabled = $0 }
                ))

                Button {
                    Task { await coordinator.updater.checkForUpdates(silent: false) }
                } label: {
                    HStack {
                        Label("Kiểm tra bản cập nhật", systemImage: "arrow.triangle.2.circlepath")
                        Spacer()
                        if coordinator.updater.isChecking {
                            ProgressView()
                        }
                    }
                }

                if let update = coordinator.updater.availableUpdate {
                    Button {
                        coordinator.updater.installUpdateNow()
                    } label: {
                        Label("Cài bản mới \(update.tagName)", systemImage: "arrow.down.app.fill")
                            .foregroundStyle(.green)
                    }
                }

                if let status = coordinator.updater.lastCheckedText {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Cập nhật")
            }
        }
        .navigationTitle("Cài đặt")
    }
}
