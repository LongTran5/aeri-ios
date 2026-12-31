import SwiftUI

/// Spotify Connect-style device switcher + 6-digit Aeri Link pairing sheet.
struct DeviceSwitcherSheet: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @Environment(\.dismiss) private var dismiss

    @State private var showPairPanel: Bool = false
    @State private var selectedDiscovered: DiscoveredDesktop?
    @State private var manualHost: String = ""
    @State private var pairCode: String = ""
    @State private var isPairing: Bool = false
    @State private var pairError: String?

    private var theme: AeriTheme { coordinator.themeManager.theme }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    // 1. iPhone Card
                    deviceCard(
                        icon: "iphone",
                        title: "iPhone này",
                        subtitle: coordinator.isControllingPC
                            ? "Lấy nhạc + đúng giây hiện tại từ PC sang loa iPhone"
                            : (coordinator.audio.currentTrack.map { "Đang phát: \($0.title)" } ?? "Phát độc lập qua loa / AirPods"),
                        isActive: !coordinator.isControllingPC,
                        actionTitle: coordinator.isControllingPC ? "Chuyển sang" : "Đang phát"
                    ) {
                        Task {
                            await coordinator.switchToPhone()
                            dismiss()
                        }
                    }

                    // 2. Paired PC Card
                    if let paired = coordinator.link.pairedDesktop {
                        deviceCard(
                            icon: "desktopcomputer",
                            title: paired.desktopName,
                            subtitle: coordinator.link.isConnected
                                ? (coordinator.isControllingPC
                                   ? (coordinator.link.desktopState?.track.map { "Đang phát: \($0.title)" } ?? "Đang kết nối")
                                   : (coordinator.audio.currentTrack != nil ? "Chuyển nhạc đang nghe từ iPhone ra loa PC" : "Sẵn sàng điều khiển PC"))
                                : (coordinator.link.statusMessage ?? "Đang chờ PC mở Aeri (cùng Wi-Fi hoặc Tailscale)..."),
                            isActive: coordinator.isControllingPC,
                            actionTitle: coordinator.link.isConnected
                                ? (coordinator.isControllingPC ? "Đang phát" : (coordinator.audio.currentTrack != nil ? "Chuyển sang" : "Điều khiển"))
                                : "Thử lại"
                        ) {
                            if coordinator.link.isConnected {
                                Task {
                                    await coordinator.switchToPC(controlOnly: false)
                                    dismiss()
                                }
                            } else {
                                coordinator.link.reconnectNow()
                            }
                        }

                        if coordinator.link.isConnected && !coordinator.isControllingPC && coordinator.audio.currentTrack != nil {
                            Button {
                                Task {
                                    await coordinator.switchToPC(controlOnly: true)
                                    dismiss()
                                }
                            } label: {
                                Text("Chỉ điều khiển bài PC đang phát (không chuyển hàng đợi)")
                                    .font(.subheadline.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 10)
                            }
                            .buttonStyle(.bordered)
                        }
                    }

                    // 3. Discovered PCs on Wi-Fi (Bonjour `_aeri._tcp.`)
                    if !coordinator.link.isConnected {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("Máy tính tìm thấy trên Wi-Fi")
                                    .font(.headline)
                                Spacer()
                                Button {
                                    coordinator.link.startDiscovery()
                                } label: {
                                    Label("Quét lại", systemImage: "arrow.clockwise")
                                        .font(.caption.bold())
                                }
                            }

                            if coordinator.link.discoveredDesktops.isEmpty {
                                Text("Chưa thấy máy tính nào phát tín hiệu Aeri Link. Hãy bật **Settings › Connections › Aeri Link** trên Aeri PC (hoặc nhập IP thủ công bên dưới).")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .padding(12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .background(Color.white.opacity(0.06))
                                    .clipShape(RoundedRectangle(cornerRadius: 12))
                            } else {
                                ForEach(coordinator.link.discoveredDesktops) { pc in
                                    HStack {
                                        Image(systemName: "desktopcomputer")
                                            .font(.title3)
                                            .foregroundStyle(theme.accent)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(pc.name).font(.subheadline.bold())
                                            Text(pc.host.isEmpty ? "Tìm thấy qua mạng nội bộ" : pc.host)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        Button("Ghép đôi") {
                                            selectedDiscovered = pc
                                            manualHost = pc.host
                                            showPairPanel = true
                                        }
                                        .buttonStyle(.borderedProminent)
                                        .controlSize(.small)
                                    }
                                    .padding(12)
                                    .background(Color.white.opacity(0.06))
                                    .clipShape(RoundedRectangle(cornerRadius: 14))
                                }
                            }

                            // 4. 6-Digit Pairing Panel (works with Bonjour OR manual IP / Tailscale IP!)
                            pairingFormCard
                        }
                    }
                }
                .padding()
            }
            .navigationTitle("Thiết bị phát")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Đóng") { dismiss() }
                }
            }
        }
        .onAppear {
            coordinator.link.startDiscovery()
            if manualHost.isEmpty {
                manualHost = coordinator.link.pairedDesktop?.lastHost ?? ""
            }
        }
    }

    private func deviceCard(
        icon: String,
        title: String,
        subtitle: String,
        isActive: Bool,
        actionTitle: String,
        action: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon)
                .font(.title2)
                .foregroundStyle(isActive ? Color.green : theme.accent)
                .frame(width: 40, height: 40)
                .background((isActive ? Color.green : theme.accent).opacity(0.16))
                .clipShape(RoundedRectangle(cornerRadius: 11))

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 15, weight: .bold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            Spacer(minLength: 4)
            Button(actionTitle, action: action)
                .font(.system(size: 13, weight: .bold))
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(isActive ? Color.green : Color.white.opacity(0.14))
                .foregroundStyle(isActive ? Color.black : Color.primary)
                .clipShape(RoundedRectangle(cornerRadius: 10))
        }
        .padding(14)
        .background(isActive ? Color.green.opacity(0.12) : Color.white.opacity(0.06))
        .overlay(
            RoundedRectangle(cornerRadius: 16)
                .stroke(isActive ? Color.green.opacity(0.45) : Color.white.opacity(0.1), lineWidth: 1)
        )
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private var pairingFormCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Ghép đôi Aeri Link bằng mã 6 số")
                .font(.subheadline.bold())
            Text("Trên máy tính: mở **Aeri › Settings › Connections › Aeri Link**, bật công tắc rồi bấm **Pair phone** để lấy mã 6 số (chỉ ghép 1 lần duy nhất).")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let sel = selectedDiscovered {
                HStack {
                    Label("Máy tính đã chọn: \(sel.name)", systemImage: "checkmark.circle.fill")
                        .font(.caption.bold())
                        .foregroundStyle(.green)
                    Spacer()
                    Button("Nhập IP khác") { selectedDiscovered = nil }
                        .font(.caption)
                }
            } else {
                TextField("Địa chỉ IP máy tính (vd: 192.168.1.246)", text: $manualHost)
                    .keyboardType(.numbersAndPunctuation)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .padding(10)
                    .background(Color.black.opacity(0.28))
                    .clipShape(RoundedRectangle(cornerRadius: 10))
            }

            HStack(spacing: 10) {
                TextField("Mã 6 số (vd: 123456)", text: $pairCode)
                    .keyboardType(.numberPad)
                    .font(.title3.monospacedDigit().bold())
                    .multilineTextAlignment(.center)
                    .padding(10)
                    .background(Color.black.opacity(0.28))
                    .clipShape(RoundedRectangle(cornerRadius: 10))

                Button {
                    submitPair()
                } label: {
                    if isPairing {
                        ProgressView().frame(width: 72)
                    } else {
                        Text("Ghép đôi")
                            .fontWeight(.bold)
                            .frame(minWidth: 72)
                    }
                }
                .buttonStyle(.borderedProminent)
                .disabled(isPairing || pairCode.filter(\.isNumber).count != 6)
            }

            if let pairError {
                Text(pairError)
                    .font(.caption)
                    .foregroundStyle(.red)
            }
        }
        .padding(14)
        .background(theme.accent.opacity(0.08))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(theme.accent.opacity(0.3), lineWidth: 1))
        .clipShape(RoundedRectangle(cornerRadius: 16))
    }

    private func submitPair() {
        pairError = nil
        isPairing = true
        let code = pairCode.filter(\.isNumber)
        let host = selectedDiscovered?.host.isEmpty == false ? selectedDiscovered!.host : manualHost
        let epId = selectedDiscovered?.id
        Task {
            do {
                let saved = try await coordinator.link.pair(code: code, host: host, endpointId: epId)
                pairCode = ""
                coordinator.showToast("Ghép đôi thành công với \(saved.desktopName)!")
                dismiss()
            } catch {
                pairError = error.localizedDescription
            }
            isPairing = false
        }
    }
}
