import SwiftUI

struct NowPlayingView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @Environment(\.dismiss) private var dismiss

    enum Panel: String, CaseIterable {
        case player = "Đang phát"
        case lyrics = "Lời bài hát"
        case queue = "Hàng đợi"
    }

    @State private var activePanel: Panel = .player
    @State private var isDraggingSeek: Bool = false
    @State private var dragSeekRatio: Double = 0
    @State private var volumeDraft: Double = 1.0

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

    var body: some View {
        ZStack {
            AeriAmbientBackdrop(track: coordinator.activeTrack, fallbackTheme: theme)

            VStack(spacing: 0) {
                // Top Bar
                HStack {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "chevron.down")
                            .font(.system(size: 20, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                    }

                    Spacer()

                    Picker("Chế độ", selection: $activePanel) {
                        ForEach(Panel.allCases, id: \.self) { p in
                            Text(p.rawValue).tag(p)
                        }
                    }
                    .pickerStyle(.segmented)
                    .frame(maxWidth: 250)

                    Spacer()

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
                                    coordinator.showToast("Đang tải Offline \"\(track.title)\"...")
                                    let ok = await coordinator.downloads.download(track)
                                    coordinator.showToast(ok ? "Đã lưu Offline ✓" : "Tải thất bại")
                                }
                            } label: {
                                Label(
                                    coordinator.downloads.isDownloaded(track.id) ? "Đã lưu Offline" : "Tải nghe Offline",
                                    systemImage: "arrow.down.circle"
                                )
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.top, 6)

                // Body Panels
                switch activePanel {
                case .player:
                    playerPanel
                case .lyrics:
                    lyricsPanel
                case .queue:
                    queuePanel
                }
            }
        }
        .onAppear {
            volumeDraft = coordinator.activeVolume
            coordinator.ensureLyricsLoaded()
        }
        .onChange(of: coordinator.activeVolume) { _, newVal in
            volumeDraft = newVal
        }
    }

    // MARK: - Player Panel

    private var playerPanel: some View {
        VStack(spacing: 18) {
            Spacer(minLength: 8)

            // Artwork with Apple-Music style spring scale
            Group {
                if let track = coordinator.activeTrack {
                    ArtworkView(track: track, cornerRadius: 22)
                } else {
                    RoundedRectangle(cornerRadius: 22)
                        .fill(Color.white.opacity(0.08))
                        .overlay(Image(systemName: "music.note").font(.system(size: 64)).foregroundStyle(.white.opacity(0.3)))
                }
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 320, maxHeight: 320)
            .scaleEffect(coordinator.activeIsPlaying ? 1.0 : 0.91)
            .shadow(color: .black.opacity(0.55), radius: 26, y: 14)
            .animation(.spring(response: 0.4, dampingFraction: 0.75), value: coordinator.activeIsPlaying)

            Spacer(minLength: 6)

            // Title + Actions
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(coordinator.activeTrack?.title ?? "Chưa có bài hát")
                        .font(.system(size: 22, weight: .bold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(coordinator.activeTrack?.artistLine ?? "—")
                        .font(.system(size: 16))
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                }
                Spacer()

                if let track = coordinator.activeTrack {
                    Button {
                        Task {
                            if coordinator.downloads.isDownloaded(track.id) {
                                coordinator.showToast("Bài hát này đã có sẵn Offline ✓")
                            } else {
                                coordinator.showToast("Đang tải Offline...")
                                let ok = await coordinator.downloads.download(track)
                                coordinator.showToast(ok ? "Đã lưu Offline ✓" : "Tải thất bại")
                            }
                        }
                    } label: {
                        Image(systemName: coordinator.downloads.isDownloaded(track.id) ? "arrow.down.circle.fill" : "arrow.down.circle")
                            .font(.system(size: 23))
                            .foregroundStyle(coordinator.downloads.isDownloaded(track.id) ? .green : .white.opacity(0.8))
                    }
                }

                Button {
                    coordinator.toggleLike()
                } label: {
                    Image(systemName: coordinator.activeLiked ? "heart.fill" : "heart")
                        .font(.system(size: 23))
                        .foregroundStyle(coordinator.activeLiked ? theme.accent : .white.opacity(0.85))
                }
            }

            // Scrubber
            VStack(spacing: 6) {
                Slider(
                    value: Binding(
                        get: { currentRatio },
                        set: { newVal in
                            dragSeekRatio = newVal
                            isDraggingSeek = true
                        }
                    ),
                    in: 0...1,
                    onEditingChanged: { editing in
                        if !editing {
                            let target = Int64(dragSeekRatio * Double(coordinator.activeDurationMs))
                            coordinator.seek(toMs: target)
                            isDraggingSeek = false
                        }
                    }
                )
                .tint(coordinator.isControllingPC ? .green : .white)

                HStack {
                    Text(TimeFormatter.format(ms: displayedPosMs))
                    Spacer()
                    if coordinator.activeIsLoading {
                        ProgressView().scaleEffect(0.7).tint(.white)
                        Spacer()
                    }
                    Text(TimeFormatter.format(ms: coordinator.activeDurationMs))
                }
                .font(.caption.monospacedDigit())
                .foregroundStyle(.white.opacity(0.65))
            }

            // Transport Controls
            HStack {
                Button {
                    coordinator.toggleShuffle()
                } label: {
                    Image(systemName: "shuffle")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(coordinator.activeShuffle ? theme.accent : .white.opacity(0.65))
                }

                Spacer()

                Button {
                    coordinator.previousTrack()
                } label: {
                    Image(systemName: "backward.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.white)
                }

                Spacer()

                Button {
                    coordinator.togglePlayPause()
                } label: {
                    Image(systemName: coordinator.activeIsPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 30, weight: .bold))
                        .foregroundStyle(.black)
                        .frame(width: 70, height: 70)
                        .background(Color.white)
                        .clipShape(Circle())
                        .shadow(color: .black.opacity(0.45), radius: 14, y: 6)
                }

                Spacer()

                Button {
                    coordinator.nextTrack()
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 30))
                        .foregroundStyle(.white)
                }

                Spacer()

                Button {
                    coordinator.cycleRepeat()
                } label: {
                    Image(systemName: coordinator.activeRepeat == .one ? "repeat.1" : "repeat")
                        .font(.system(size: 20, weight: .semibold))
                        .foregroundStyle(coordinator.activeRepeat == .off ? .white.opacity(0.65) : theme.accent)
                }
            }
            .padding(.vertical, 4)

            // Volume Control (controls PC volume in PC mode, AVPlayer volume in Phone mode!)
            HStack(spacing: 10) {
                Image(systemName: "speaker.fill")
                    .font(.caption)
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
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))
            }

            // Spotify Connect Device Switcher Pill
            Button {
                coordinator.showDeviceSwitcher = true
            } label: {
                HStack(spacing: 8) {
                    Circle()
                        .fill(coordinator.isControllingPC ? Color.green : theme.accent)
                        .frame(width: 8, height: 8)
                    Image(systemName: coordinator.isControllingPC ? "desktopcomputer" : "iphone")
                        .font(.system(size: 13, weight: .bold))
                    Text(coordinator.isControllingPC
                         ? "Đang phát trên \(coordinator.activeDeviceDisplayName)"
                         : (coordinator.link.isConnected ? "Đang phát trên iPhone • Nhấn chuyển PC" : "Đang phát trên iPhone"))
                        .font(.system(size: 13, weight: .bold))
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 10)
                .background(coordinator.isControllingPC ? Color.green.opacity(0.2) : Color.white.opacity(0.14))
                .foregroundStyle(coordinator.isControllingPC ? Color.green : .white)
                .overlay(
                    Capsule().stroke(coordinator.isControllingPC ? Color.green.opacity(0.5) : Color.white.opacity(0.18), lineWidth: 1)
                )
                .clipShape(Capsule())
            }
            .padding(.bottom, 12)
        }
        .padding(.horizontal, 24)
    }

    // MARK: - Synced Karaoke Lyrics Panel

    private var lyricsPanel: some View {
        Group {
            if coordinator.isLoadingLyrics {
                VStack {
                    Spacer()
                    ProgressView("Đang tìm lời bài hát...")
                        .tint(.white)
                        .foregroundStyle(.white.opacity(0.75))
                    Spacer()
                }
            } else if let payload = coordinator.currentLyrics, !payload.synced.isEmpty {
                let posMs = Int(coordinator.activePositionMs)
                let activeIdx = payload.synced.lastIndex(where: { $0.timeMs <= posMs + 250 }) ?? -1

                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 18) {
                            ForEach(Array(payload.synced.enumerated()), id: \.offset) { idx, line in
                                Text(line.text)
                                    .font(.system(size: idx == activeIdx ? 24 : 21, weight: .bold))
                                    .foregroundStyle(
                                        idx == activeIdx
                                            ? Color.white
                                            : (idx < activeIdx ? Color.white.opacity(0.52) : Color.white.opacity(0.32))
                                    )
                                    .scaleEffect(idx == activeIdx ? 1.02 : 1.0, anchor: .leading)
                                    .animation(.easeInOut(duration: 0.22), value: activeIdx)
                                    .id(idx)
                                    .onTapGesture {
                                        coordinator.seek(toMs: Int64(line.timeMs))
                                    }
                            }
                        }
                        .padding(.horizontal, 24)
                        .padding(.vertical, 32)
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
                ScrollView {
                    Text(plain)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(.white.opacity(0.85))
                        .lineSpacing(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(24)
                }
            } else {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "quote.bubble")
                        .font(.largeTitle)
                        .foregroundStyle(.white.opacity(0.4))
                    Text("Chưa có lời bài hát cho bài này")
                        .foregroundStyle(.white.opacity(0.65))
                    Spacer()
                }
            }
        }
    }

    // MARK: - Queue Panel

    private var queuePanel: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Hàng đợi (\(coordinator.activeQueueEntries.count))")
                    .font(.headline)
                    .foregroundStyle(.white)
                Spacer()
                Text(coordinator.activeDeviceDisplayName)
                    .font(.caption.bold())
                    .foregroundStyle(coordinator.isControllingPC ? .green : theme.accent)
            }
            .padding(.horizontal, 20)
            .padding(.top, 12)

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
                                .frame(width: 44, height: 44)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.track.title)
                                    .font(.system(size: 14.5, weight: .semibold))
                                    .foregroundStyle(isCur ? theme.accent : .white)
                                    .lineLimit(1)
                                Text(entry.track.artistLine)
                                    .font(.caption)
                                    .foregroundStyle(.white.opacity(0.65))
                                    .lineLimit(1)
                            }
                            Spacer()
                            if isCur {
                                Image(systemName: "waveform")
                                    .foregroundStyle(theme.accent)
                            }
                        }
                        .listRowBackground(Color.clear)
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
}
