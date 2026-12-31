import SwiftUI

struct SettingsView: View {
    @EnvironmentObject private var coordinator: AppCoordinator

    var body: some View {
        Form {
            // 1. Account (Google / YouTube Music)
            Section("Tài khoản YouTube Music") {
                if coordinator.isSignedIn {
                    HStack {
                        Label("Đã đăng nhập Google", systemImage: "checkmark.seal.fill")
                            .foregroundStyle(.green)
                        Spacer()
                        Button("Đăng xuất", role: .destructive) {
                            coordinator.signOutGoogle()
                        }
                        .font(.subheadline)
                    }
                } else {
                    Button {
                        coordinator.showGoogleSignIn = true
                    } label: {
                        Label("Đăng nhập Google (đồng bộ Playlist & Liked)", systemImage: "person.crop.circle.badge.plus")
                    }
                }
            }

            // 2. Aeri Link (Spotify Connect with PC)
            Section("Aeri Link (Kết nối với PC)") {
                HStack {
                    Label(
                        coordinator.link.isConnected
                            ? "Đã kết nối: \(coordinator.link.pairedDesktop?.desktopName ?? "PC")"
                            : (coordinator.link.pairedDesktop != nil ? "Đang chờ PC mở Aeri" : "Chưa ghép đôi"),
                        systemImage: coordinator.link.isConnected ? "desktopcomputer" : "wifi.exclamationmark"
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

            // 3. Appearance / Aeri Themes
            Section("Giao diện & Chủ đề Aeri") {
                Picker("Chủ đề", selection: Binding(
                    get: { coordinator.themeManager.theme },
                    set: { coordinator.themeManager.theme = $0 }
                )) {
                    ForEach(AeriTheme.allCases) { t in
                        Text(t.displayName).tag(t)
                    }
                }
            }

            // 4. Offline Storage
            Section("Bộ nhớ Offline trên iPhone") {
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

            // 5. Auto-Updates (GitHub Releases + SideStore/AltStore Feed)
            Section {
                HStack {
                    Text("Phiên bản hiện tại")
                    Spacer()
                    Text("v\(coordinator.updater.currentVersion)")
                        .foregroundStyle(.secondary)
                }

                Toggle("Tự động kiểm tra cập nhật khi mở app", isOn: Binding(
                    get: { coordinator.updater.autoCheckEnabled },
                    set: { coordinator.updater.autoCheckEnabled = $0 }
                ))

                VStack(alignment: .leading, spacing: 6) {
                    Text("GitHub Repo cập nhật (owner/repo)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    TextField("vd: LongTran5/aeri-ios", text: Binding(
                        get: { coordinator.updater.githubRepo },
                        set: { coordinator.updater.githubRepo = $0 }
                    ))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }

                VStack(alignment: .leading, spacing: 6) {
                    Text("GitHub Token (chỉ cần nếu repo Private)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    SecureField("Để trống nếu repo Public", text: Binding(
                        get: { coordinator.updater.githubToken },
                        set: { coordinator.updater.githubToken = $0 }
                    ))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                }

                Button {
                    Task { await coordinator.updater.checkForUpdates(silent: false) }
                } label: {
                    HStack {
                        Label("Kiểm tra bản cập nhật ngay", systemImage: "arrow.triangle.2.circlepath")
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
                        Label("Cài bản mới \(update.tagName) qua SideStore / AltStore", systemImage: "arrow.down.app.fill")
                            .foregroundStyle(.green)
                    }
                }

                if let status = coordinator.updater.lastCheckedText {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text("Cập nhật tự động")
            } footer: {
                Text("Khi đẩy bản mới lên GitHub Releases, Aeri sẽ hiện thông báo cập nhật ngay trong app và mở thẳng nguồn SideStore / AltStore để cập nhật 1 chạm mà không mất dữ liệu nhạc Offline.")
            }
        }
        .navigationTitle("Cài đặt")
    }
}
