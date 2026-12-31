import SwiftUI

/// Flagship Apple Music + Spotify hybrid Now Playing experience.
/// Strictly bounded to the iPhone viewport with clear Back/Dismiss button + swipe-down gesture,
/// responsive artwork scaling, custom slim scrubber, karaoke lyrics, queue, and Spotify Connect pill.
struct NowPlayingView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @Environment(\.dismiss) private var dismiss

    enum Panel {
        case player
        case lyrics
        case queue
    }

    @State private var activePanel: Panel = .player
    @State private var isDraggingSeek: Bool = false
    @State private var dragSeekRatio: Double = 0
    @State private var volumeDraft: Double = 1.0
    @State private var dismissDragY: CGFloat = 0

    private var theme: AeriTheme { coordinator.themeManager.theme }

    private var currentRatio: Double {
        if isDraggingSeek { return dragSeekRatio }
        let dur = Double(coordinator.activeDurationMs)
        guard dur > 0 else { return 0 }
        return min(1.0, max(0.0, Double(coordinator.activePositionMs) / dur))
    }

    private var displayedPosMs: Int64 {
        if isDraggingSeek {
            return Int64(dragSeekRatio * Double(coordinator.activeDurationMs))
        }
        return coordinator.activePositionMs
    }

    private var remainingMs: Int64 {
        max(0, coordinator.activeDurationMs - displayedPosMs)
    }

    private var audioBadgeText: String {
        if coordinator.isControllingPC {
            return "Aeri Link • \(coordinator.activeDeviceDisplayName)"
        }
        if let id = coordinator.activeTrack?.id, coordinator.downloads.isDownloaded(id) {
            return "Offline • M4A"
        }
        return "AAC • iPhone"
    }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            VStack(spacing: 0) {
                // Top Drag Handle (Apple Music style)
                Capsule()
                    .fill(Color.white.opacity(0.32))
                    .frame(width: 38, height: 5)
                    .padding(.top, 8)
                    .padding(.bottom, 6)

                // Top Navigation Bar — Always visible, unmistakable Back/Dismiss button
                topHeaderBar
                    .padding(.horizontal, 18)
                    .padding(.bottom, 6)

                // Main Content Panel (strictly constrained to screen width `w`)
                Group {
                    switch activePanel {
                    case .player:
                        playerPanel(width: w, height: h)
                    case .lyrics:
                        lyricsPanel(width: w)
                    case .queue:
                        queuePanel
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Apple Music Signature Bottom Dock (Lyrics • Device Switcher • Queue)
                bottomDock
                    .padding(.horizontal, 22)
                    .padding(.top, 8)
                    .padding(.bottom, max(12, geo.safeAreaInsets.bottom > 0 ? 6 : 14))
            }
            .frame(width: w, height: h)
            .background {
                AeriAmbientBackdrop(track: coordinator.activeTrack, fallbackTheme: theme)
            }
            .offset(y: max(0, dismissDragY))
            .gesture(
                DragGesture(minimumDistance: 24)
                    .onChanged { val in
                        if activePanel == .player && val.translation.height > 0 && abs(val.translation.height) > abs(val.translation.width) {
                            dismissDragY = val.translation.height * 0.6
                        }
                    }
                    .onEnded { val in
                        if activePanel == .player && val.translation.height > 110 {
                            dismiss()
                        } else {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.8)) {
                                dismissDragY = 0
                            }
                        }
                    }
            )
        }
        .preferredColorScheme(.dark)
        .onAppear {
            volumeDraft = coordinator.activeVolume
            coordinator.ensureLyricsLoaded()
        }
        .onChange(of: coordinator.activeVolume) { _, newVal in
            volumeDraft = newVal
        }
    }

    // MARK: - Top Header Bar

    private var topHeaderBar: some View {
        HStack(spacing: 12) {
            Button {
                dismiss()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.down")
                        .font(.system(size: 16, weight: .bold))
                }
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(Color.white.opacity(0.14))
                .clipShape(Circle())
            }
            .accessibilityLabel("Quay lại")

            Spacer(minLength: 4)

            VStack(spacing: 1) {
                Text(headerSubtitle)
                    .font(.system(size: 10.5, weight: .bold))
                    .tracking(0.8)
                    .foregroundStyle(.white.opacity(0.6))
                    .lineLimit(1)
                Text(headerTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
            }

            Spacer(minLength: 4)

            Menu {
                if !coordinator.isControllingPC {
                    Menu("Tốc độ phát (\(String(format: "%.2gx", coordinator.audio.speed)))") {
                        ForEach([0.75, 0.9, 1.0, 1.15, 1.25, 1.5, 2.0], id: \.self) { s in
                            Button("\(String(format: "%.2gx", s))") {
                                coordinator.audio.setSpeed(s)
                            }
                        }
                    }
                    Menu("Hẹn giờ tắt nhạc") {
                        Button("Tắt hẹn giờ") { coordinator.audio.setSleepTimer(minutes: nil) }
                        ForEach([10, 15, 30, 45, 60], id: \.self) { m in
                            Button("\(m) phút") {
                                coordinator.audio.setSleepTimer(minutes: m)
                                coordinator.showToast("Sẽ tự tắt nhạc sau \(m) phút")
                            }
                        }
                    }
                }
                if let track = coordinator.activeTrack {
                    Button {
                        Task {
                            if coordinator.downloads.isDownloaded(track.id) {
                                coordinator.showToast("Bài hát đã lưu Offline ✓")
                            } else {
                                coordinator.showToast("Đang tải Offline \"\(track.title)\"...")
                                let ok = await coordinator.downloads.download(track)
                                coordinator.showToast(ok ? "Đã lưu Offline ✓" : "Tải thất bại")
                            }
                        }
                    } label: {
                        Label(
                            coordinator.downloads.isDownloaded(track.id) ? "Đã lưu Offline" : "Tải nghe Offline",
                            systemImage: "arrow.down.circle"
                        )
                    }
                }
                Button {
                    coordinator.showDeviceSwitcher = true
                } label: {
                    Label("Chuyển thiết bị phát (PC / iPhone)", systemImage: "hifispeaker.2")
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.14))
                    .clipShape(Circle())
            }
        }
    }

    private var headerSubtitle: String {
        switch activePanel {
        case .player: return "ĐANG PHÁT TỪ"
        case .lyrics: return "LỜI BÀI HÁT"
        case .queue: return "TIẾP THEO"
        }
    }

    private var headerTitle: String {
        if let q = coordinator.audio.queueTitle, !q.isEmpty, !coordinator.isControllingPC {
            return q
        }
        return coordinator.activeDeviceDisplayName
    }

    // MARK: - Compact Track Banner (shown in Lyrics & Queue panels)

    private var compactTrackHeader: some View {
        HStack(spacing: 12) {
            if let track = coordinator.activeTrack {
                ArtworkView(track: track, cornerRadius: 8)
                    .frame(width: 48, height: 48)
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(coordinator.activeTrack?.title ?? "Chưa có bài hát")
                    .font(.system(size: 15.5, weight: .bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(coordinator.activeTrack?.artistLine ?? "—")
                    .font(.system(size: 13.5))
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)

            Button {
                coordinator.togglePlayPause()
            } label: {
                Image(systemName: coordinator.activeIsPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.15))
                    .clipShape(Circle())
            }

            Button {
                coordinator.nextTrack()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 38)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    // MARK: - Player Panel (Apple Music + Spotify Craft)

    private func playerPanel(width: CGFloat, height: CGFloat) -> some View {
        let artSide = min(width - 52, height * 0.39, 340)

        return VStack(spacing: 0) {
            Spacer(minLength: 4)

            // Hero Artwork with Apple Music spring shrink when paused
            Group {
                if let track = coordinator.activeTrack {
                    ArtworkView(track: track, cornerRadius: 18)
                } else {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(Color.white.opacity(0.1))
                        .overlay(
                            Image(systemName: "music.note")
                                .font(.system(size: 56))
                                .foregroundStyle(.white.opacity(0.35))
                        )
                }
            }
            .frame(width: artSide, height: artSide)
            .scaleEffect(coordinator.activeIsPlaying ? 1.0 : 0.87)
            .shadow(color: .black.opacity(0.5), radius: 28, y: 16)
            .animation(.spring(response: 0.42, dampingFraction: 0.76), value: coordinator.activeIsPlaying)

            Spacer(minLength: 14)

            // Title + Artist + Actions
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(coordinator.activeTrack?.title ?? "Chưa có bài hát")
                        .font(.system(size: 21, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)

                    Text(coordinator.activeTrack?.artistLine ?? "Chọn bài hát để bắt đầu")
                        .font(.system(size: 16, weight: .medium))
                        .foregroundStyle(.white.opacity(0.72))
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                if let track = coordinator.activeTrack {
                    let downloaded = coordinator.downloads.isDownloaded(track.id)
                    let downloading = coordinator.downloads.downloadingIds.contains(track.id)
                    Button {
                        Task {
                            if downloaded {
                                coordinator.showToast("Bài hát đã sẵn sàng nghe Offline ✓")
                            } else {
                                coordinator.showToast("Đang tải Offline...")
                                let ok = await coordinator.downloads.download(track)
                                coordinator.showToast(ok ? "Đã lưu Offline ✓" : "Tải thất bại")
                            }
                        }
                    } label: {
                        Group {
                            if downloading {
                                ProgressView().tint(.white).scaleEffect(0.8)
                            } else {
                                Image(systemName: downloaded ? "arrow.down.circle.fill" : "arrow.down.circle")
                                    .font(.system(size: 22))
                                    .foregroundStyle(downloaded ? Color.green : Color.white.opacity(0.82))
                            }
                        }
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.1))
                        .clipShape(Circle())
                    }
                }

                Button {
                    coordinator.toggleLike()
                } label: {
                    Image(systemName: coordinator.activeLiked ? "heart.fill" : "heart")
                        .font(.system(size: 21, weight: .semibold))
                        .foregroundStyle(coordinator.activeLiked ? theme.accent : Color.white.opacity(0.85))
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.1))
                        .clipShape(Circle())
                }
            }
            .padding(.bottom, 16)

            // Custom Apple Music Slim Scrubber
            appleMusicScrubber
                .padding(.bottom, 18)

            // Transport Controls (Shuffle • Prev • Play/Pause • Next • Repeat)
            HStack(spacing: 0) {
                Button {
                    coordinator.toggleShuffle()
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: "shuffle")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(coordinator.activeShuffle ? theme.accent : Color.white.opacity(0.68))
                        Circle()
                            .fill(coordinator.activeShuffle ? theme.accent : Color.clear)
                            .frame(width: 4, height: 4)
                    }
                    .frame(width: 44, height: 44)
                }

                Spacer(minLength: 4)

                Button {
                    coordinator.previousTrack()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                }

                Spacer(minLength: 4)

                Button {
                    coordinator.togglePlayPause()
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 68, height: 68)
                            .shadow(color: .black.opacity(0.35), radius: 14, y: 6)

                        if coordinator.activeIsLoading && !coordinator.activeIsPlaying {
                            ProgressView()
                                .tint(.black)
                                .scaleEffect(1.1)
                        } else {
                            Image(systemName: coordinator.activeIsPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 28, weight: .bold))
                                .foregroundStyle(.black)
                                .offset(x: coordinator.activeIsPlaying ? 0 : 2)
                        }
                    }
                }

                Spacer(minLength: 4)

                Button {
                    coordinator.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                }

                Spacer(minLength: 4)

                Button {
                    coordinator.cycleRepeat()
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: coordinator.activeRepeat == .one ? "repeat.1" : "repeat")
                            .font(.system(size: 19, weight: .semibold))
                            .foregroundStyle(coordinator.activeRepeat == .off ? Color.white.opacity(0.68) : theme.accent)
                        Circle()
                            .fill(coordinator.activeRepeat == .off ? Color.clear : theme.accent)
                            .frame(width: 4, height: 4)
                    }
                    .frame(width: 44, height: 44)
                }
            }
            .padding(.bottom, 16)

            // Clean Volume Slider
            HStack(spacing: 10) {
                Image(systemName: "speaker.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))

                Slider(
                    value: $volumeDraft,
                    in: 0...1,
                    onEditingChanged: { editing in
                        if !editing {
                            coordinator.setVolume(volumeDraft)
                        }
                    }
                )
                .onChange(of: volumeDraft) { _, v in
                    if !coordinator.isControllingPC {
                        coordinator.audio.setVolume(v)
                    }
                }
                .tint(.white.opacity(0.85))

                Image(systemName: "speaker.wave.3.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(.white.opacity(0.55))
            }

            Spacer(minLength: 6)
        }
        .padding(.horizontal, 24)
    }

    private var appleMusicScrubber: some View {
        VStack(spacing: 8) {
            GeometryReader { barGeo in
                let barW = max(1, barGeo.size.width)
                let fillW = barW * currentRatio

                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(Color.white.opacity(0.22))
                        .frame(height: isDraggingSeek ? 8 : 5)

                    Capsule()
                        .fill(coordinator.isControllingPC ? Color.green : Color.white)
                        .frame(width: fillW, height: isDraggingSeek ? 8 : 5)
                }
                .frame(height: 24)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let ratio = min(1.0, max(0.0, value.location.x / barW))
                            dragSeekRatio = ratio
                            isDraggingSeek = true
                        }
                        .onEnded { value in
                            let ratio = min(1.0, max(0.0, value.location.x / barW))
                            let target = Int64(ratio * Double(coordinator.activeDurationMs))
                            coordinator.seek(toMs: target)
                            isDraggingSeek = false
                        }
                )
                .animation(.easeOut(duration: 0.15), value: isDraggingSeek)
            }
            .frame(height: 24)

            HStack {
                Text(TimeFormatter.format(ms: displayedPosMs))
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.68))

                Spacer()

                Text(audioBadgeText)
                    .font(.system(size: 10.5, weight: .bold))
                    .foregroundStyle(coordinator.isControllingPC ? Color.green : Color.white.opacity(0.62))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 2.5)
                    .background(Color.white.opacity(0.1))
                    .clipShape(Capsule())

                Spacer()

                Text("-\(TimeFormatter.format(ms: remainingMs))")
                    .font(.system(size: 11.5, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.68))
            }
        }
    }

    // MARK: - Apple Music Karaoke Lyrics Panel (Zero Horizontal Overflow!)

    private func lyricsPanel(width: CGFloat) -> some View {
        VStack(spacing: 0) {
            compactTrackHeader

            Divider().overlay(Color.white.opacity(0.12))

            if coordinator.isLoadingLyrics {
                VStack(spacing: 12) {
                    Spacer()
                    ProgressView()
                        .tint(.white)
                    Text("Đang tìm lời bài hát...")
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.72))
                    Spacer()
                }
            } else if let payload = coordinator.currentLyrics, !payload.synced.isEmpty {
                let posMs = Int(coordinator.activePositionMs)
                let activeIdx = payload.synced.lastIndex(where: { $0.timeMs <= posMs + 250 }) ?? -1

                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        LazyVStack(alignment: .leading, spacing: 20) {
                            ForEach(Array(payload.synced.enumerated()), id: \.offset) { idx, line in
                                Text(line.text)
                                    .font(.system(size: idx == activeIdx ? 25 : 22, weight: .bold))
                                    .foregroundStyle(
                                        idx == activeIdx
                                            ? Color.white
                                            : (idx < activeIdx ? Color.white.opacity(0.45) : Color.white.opacity(0.30))
                                    )
                                    .multilineTextAlignment(.leading)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .animation(.easeInOut(duration: 0.22), value: activeIdx)
                                    .id(idx)
                                    .onTapGesture {
                                        coordinator.seek(toMs: Int64(line.timeMs))
                                    }
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 28)
                        .frame(width: width, alignment: .leading)
                    }
                    .onChange(of: activeIdx) { _, newIdx in
                        if newIdx >= 0 {
                            withAnimation(.easeInOut(duration: 0.35)) {
                                proxy.scrollTo(newIdx, anchor: .center)
                            }
                        }
                    }
                }
            } else if let plain = coordinator.currentLyrics?.plain, !plain.isEmpty {
                ScrollView(showsIndicators: false) {
                    Text(plain)
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.86))
                        .lineSpacing(8)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 24)
                        .padding(.vertical, 24)
                }
            } else {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 42))
                        .foregroundStyle(.white.opacity(0.35))
                    Text("Chưa có lời bài hát cho bài này")
                        .font(.headline)
                        .foregroundStyle(.white.opacity(0.75))
                    Text("Bạn có thể quay lại màn hình phát bằng nút bên dưới.")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.5))
                    Spacer()
                }
                .padding(.horizontal, 24)
            }
        }
    }

    // MARK: - Apple Music Queue Panel

    private var queuePanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            compactTrackHeader

            Divider().overlay(Color.white.opacity(0.12))

            HStack {
                Text("Tiếp theo (\(coordinator.activeQueueEntries.count) bài)")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(.white)
                Spacer()
                Text(coordinator.activeDeviceDisplayName)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(coordinator.isControllingPC ? Color.green : theme.accent)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)

            if coordinator.activeQueueEntries.isEmpty {
                Spacer()
                Text("Hàng đợi đang trống.")
                    .foregroundStyle(.white.opacity(0.6))
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                List {
                    ForEach(coordinator.activeQueueEntries) { entry in
                        let isCur = entry.index == coordinator.activeQueueIndex
                        HStack(spacing: 12) {
                            ArtworkView(track: entry.track, cornerRadius: 8)
                                .frame(width: 46, height: 46)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.track.title)
                                    .font(.system(size: 15, weight: isCur ? .bold : .semibold))
                                    .foregroundStyle(isCur ? theme.accent : .white)
                                    .lineLimit(1)
                                Text(entry.track.artistLine)
                                    .font(.system(size: 13))
                                    .foregroundStyle(.white.opacity(0.65))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if isCur {
                                NowPlayingBars(isAnimating: coordinator.activeIsPlaying, color: theme.accent)
                            }
                        }
                        .listRowBackground(isCur ? Color.white.opacity(0.08) : Color.clear)
                        .listRowSeparatorTint(Color.white.opacity(0.08))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            coordinator.jumpQueue(entry: entry)
                        }
                        .swipeActions(edge: .trailing) {
                            if !isCur {
                                Button(role: .destructive) {
                                    coordinator.removeQueue(entry: entry)
                                } label: {
                                    Label("Xóa", systemImage: "trash")
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
            }
        }
    }

    // MARK: - Apple Music Bottom Dock (Lyrics • Spotify Connect Device Pill • Queue)

    private var bottomDock: some View {
        HStack(spacing: 12) {
            Button {
                withAnimation(.easeInOut(duration: 0.22)) {
                    activePanel = (activePanel == .lyrics) ? .player : .lyrics
                }
            } label: {
                Image(systemName: activePanel == .lyrics ? "quote.bubble.fill" : "quote.bubble")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(activePanel == .lyrics ? Color.black : Color.white.opacity(0.85))
                    .frame(width: 44, height: 38)
                    .background(activePanel == .lyrics ? Color.white : Color.white.opacity(0.12))
                    .clipShape(Capsule())
            }
            .accessibilityLabel("Lời bài hát")

            Spacer(minLength: 4)

            Button {
                coordinator.showDeviceSwitcher = true
            } label: {
                HStack(spacing: 7) {
                    Circle()
                        .fill(coordinator.isControllingPC ? Color.green : theme.accent)
                        .frame(width: 7, height: 7)
                    Image(systemName: coordinator.isControllingPC ? "desktopcomputer" : "iphone")
                        .font(.system(size: 12.5, weight: .bold))
                    Text(coordinator.isControllingPC
                         ? coordinator.activeDeviceDisplayName
                         : (coordinator.link.isConnected ? "iPhone • Chuyển PC" : "iPhone"))
                        .font(.system(size: 13, weight: .bold))
                        .lineLimit(1)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 9)
                .background(coordinator.isControllingPC ? Color.green.opacity(0.22) : Color.white.opacity(0.14))
                .foregroundStyle(coordinator.isControllingPC ? Color.green : .white)
                .overlay(
                    Capsule().stroke(
                        coordinator.isControllingPC ? Color.green.opacity(0.5) : Color.white.opacity(0.18),
                        lineWidth: 1
                    )
                )
                .clipShape(Capsule())
            }

            Spacer(minLength: 4)

            Button {
                withAnimation(.easeInOut(duration: 0.22)) {
                    activePanel = (activePanel == .queue) ? .player : .queue
                }
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(activePanel == .queue ? Color.black : Color.white.opacity(0.85))
                    .frame(width: 44, height: 38)
                    .background(activePanel == .queue ? Color.white : Color.white.opacity(0.12))
                    .clipShape(Capsule())
            }
            .accessibilityLabel("Hàng đợi")
        }
    }
}
