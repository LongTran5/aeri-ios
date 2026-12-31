import SwiftUI
import UIKit

/// Authentic Aeri Now Playing experience:
/// - Liquid Kawarp animated palette backdrop (strictly viewport-bounded)
/// - Swipe-left/right album cover stage with smooth crossfade dissolve (`cover_fade.rs`)
/// - Crisp Inter typography, zero clutter badges ("Aeri iPhone" / bitrate tags removed)
/// - Aeri Heart (Like) + Thumbs-Down (Dislike) micro-animations (`ratings.rs`)
/// - Aeri custom Seek Bar with live floating timestamp bubble (`SeekBar.kt`)
/// - True 60fps Karaoke Lyrics with glowing horizontal sweep & depth-of-field blur (`karaoke.rs`)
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
    @State private var showRemainingTime: Bool = false
    @State private var volumeDraft: Double = 1.0
    @State private var dismissDragY: CGFloat = 0
    @State private var coverDragX: CGFloat = 0
    @State private var showDeviceSheet: Bool = false
    @State private var showAudioSheet: Bool = false
    @State private var showZoomedCover: Bool = false
    @GestureState private var coverZoomScale: CGFloat = 1.0

    private var theme: AeriTheme { coordinator.themeManager.theme }

    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width
            let h = geo.size.height

            VStack(spacing: 0) {
                // Top Drag Pill
                Capsule()
                    .fill(Color.white.opacity(0.28))
                    .frame(width: 36, height: 4.5)
                    .padding(.top, 8)
                    .padding(.bottom, 6)

                // Minimal Top Bar (Back chevron + subtle active-panel label + Menu)
                topHeaderBar
                    .padding(.horizontal, 18)
                    .padding(.bottom, 4)

                // Active Panel
                Group {
                    switch activePanel {
                    case .player:
                        playerPanel(width: w, height: h)
                            .gesture(
                                DragGesture(minimumDistance: 28)
                                    .onChanged { val in
                                        if val.translation.height > 0 && abs(val.translation.height) > abs(val.translation.width) * 1.4 {
                                            dismissDragY = val.translation.height * 0.65
                                        }
                                    }
                                    .onEnded { val in
                                        if val.translation.height > 105 {
                                            dismiss()
                                        } else {
                                            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                                                dismissDragY = 0
                                            }
                                        }
                                    }
                            )
                    case .lyrics:
                        AeriKaraokeLyricsView(
                            width: w,
                            blurEnabled: coordinator.themeManager.lyricsBlurEnabled
                        )
                    case .queue:
                        queuePanel
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)

                // Clean 4-Icon Aeri Bottom Dock (NO noisy pill labels!)
                bottomDock
                    .padding(.horizontal, 28)
                    .padding(.top, 6)
                    .padding(.bottom, max(12, geo.safeAreaInsets.bottom > 0 ? 6 : 14))
            }
            .frame(width: w, height: h)
            .background {
                KawarpBackdropView(
                    track: coordinator.activeTrack,
                    palette: coordinator.palette.currentPalette,
                    animate: coordinator.themeManager.animatedBackdrop && coordinator.activeIsPlaying,
                    isMinimal: theme == .minimal || theme == .oled
                )
            }
            .offset(y: max(0, dismissDragY))
        }
        .preferredColorScheme(.dark)
        .onAppear {
            volumeDraft = coordinator.activeVolume
            coordinator.palette.update(for: coordinator.activeTrack)
            coordinator.ensureLyricsLoaded()
        }
        .onChange(of: coordinator.activeVolume) { _, newVal in
            volumeDraft = newVal
        }
        .sheet(isPresented: $showDeviceSheet) {
            DeviceSwitcherSheet()
                .environmentObject(coordinator)
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .sheet(isPresented: $showAudioSheet) {
            audioSettingsSheet
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
        }
        .fullScreenCover(isPresented: $showZoomedCover) {
            zoomedArtworkOverlay
        }
    }

    // MARK: - Top Header Bar

    private var topHeaderBar: some View {
        HStack {
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                dismiss()
            } label: {
                Image(systemName: "chevron.down")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.10))
                    .clipShape(Circle())
            }
            .buttonStyle(AeriScaleButtonStyle())
            .accessibilityLabel("Quay lại")

            Spacer()

            if activePanel != .player {
                Text(activePanel == .lyrics ? "Lời bài hát" : "Tiếp theo")
                    .font(AeriFont.semibold(14))
                    .foregroundStyle(.white.opacity(0.85))
                    .transition(.opacity)
            } else if coordinator.audio.isMixingTransition {
                HStack(spacing: 5) {
                    Image(systemName: "waveform.path.ecg")
                        .font(.system(size: 11, weight: .bold))
                        .foregroundStyle(Color.green)
                    Text("AutoMix")
                        .font(AeriFont.semibold(12))
                        .foregroundStyle(.white.opacity(0.88))
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.10))
                .clipShape(Capsule())
                .transition(.opacity.combined(with: .scale(scale: 0.92)))
            } else if coordinator.isControllingPC {
                HStack(spacing: 5) {
                    Circle().fill(Color.green).frame(width: 6, height: 6)
                    Text(coordinator.activeDeviceDisplayName)
                        .font(AeriFont.medium(12.5))
                        .foregroundStyle(.white.opacity(0.78))
                        .lineLimit(1)
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Color.white.opacity(0.08))
                .clipShape(Capsule())
            } else if let qTitle = coordinator.audio.queueTitle, !qTitle.isEmpty {
                Text(qTitle)
                    .font(AeriFont.medium(12.5))
                    .foregroundStyle(.white.opacity(0.65))
                    .lineLimit(1)
            }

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
                            if track.isSoundCloud {
                                coordinator.showToast("Nhạc SoundCloud hiện chỉ hỗ trợ nghe trực tuyến")
                            } else if coordinator.downloads.isDownloaded(track.id) {
                                coordinator.showToast("Bài hát đã lưu Offline")
                            } else {
                                coordinator.showToast("Đang tải Offline...")
                                let ok = await coordinator.downloads.download(track)
                                coordinator.showToast(ok ? "Đã lưu Offline" : "Tải thất bại")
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
                    showDeviceSheet = true
                } label: {
                    Label("Chuyển thiết bị phát", systemImage: "hifispeaker.2")
                }
                if !coordinator.isControllingPC {
                    Button {
                        showAudioSheet = true
                    } label: {
                        Label("Âm thanh Hi-Fi & EQ", systemImage: "slider.horizontal.3")
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 16, weight: .bold))
                    .foregroundStyle(.white.opacity(0.92))
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.10))
                    .clipShape(Circle())
            }
            .buttonStyle(AeriScaleButtonStyle())
        }
    }

    // MARK: - Player Panel

    private func playerPanel(width: CGFloat, height: CGFloat) -> some View {
        let artSide = min(width - 48, height * 0.40, 344)

        return VStack(spacing: 0) {
            Spacer(minLength: 6)

            // Swipeable Cover Art with smooth Aeri crossfade (`cover_fade.rs`)
            ZStack {
                if let track = coordinator.activeTrack {
                    ArtworkView(track: track, cornerRadius: 16)
                        .id(track.id)
                        .transition(.opacity.animation(.easeInOut(duration: 0.45)))
                } else {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(Color.white.opacity(0.08))
                        .overlay(
                            Image(systemName: "music.note")
                                .font(.system(size: 54))
                                .foregroundStyle(.white.opacity(0.28))
                        )
                }
            }
            .frame(width: artSide, height: artSide)
            .scaleEffect(coordinator.activeIsPlaying ? 1.0 : 0.89)
            .offset(x: coverDragX)
            .rotationEffect(.degrees(Double(coverDragX) * 0.025))
            .shadow(color: .black.opacity(0.55), radius: 34, y: 18)
            .animation(.spring(response: 0.44, dampingFraction: 0.76), value: coordinator.activeIsPlaying)
            .animation(.easeInOut(duration: 0.45), value: coordinator.activeTrack?.id)
            .onTapGesture {
                if coordinator.activeTrack != nil {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    showZoomedCover = true
                }
            }
            .gesture(
                DragGesture(minimumDistance: 18)
                    .onChanged { val in
                        if abs(val.translation.width) > abs(val.translation.height) {
                            coverDragX = val.translation.width * 0.55
                        }
                    }
                    .onEnded { val in
                        let threshold: CGFloat = 68
                        if val.translation.width < -threshold {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            coordinator.nextTrack()
                        } else if val.translation.width > threshold {
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            coordinator.previousTrack()
                        }
                        withAnimation(.spring(response: 0.36, dampingFraction: 0.76)) {
                            coverDragX = 0
                        }
                    }
            )

            Spacer(minLength: 18)

            // Title + Artist + Aeri Like / Dislike Pair (`hero.webp`)
            HStack(alignment: .center, spacing: 6) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(coordinator.activeTrack?.title ?? "Chưa có bài hát")
                        .font(AeriFont.bold(22))
                        .tracking(-0.4)
                        .foregroundStyle(Color(red: 0.96, green: 0.95, blue: 0.98))
                        .lineLimit(1)
                        .id("title-\(coordinator.activeTrack?.id ?? "")")
                        .transition(.opacity)

                    Text(coordinator.activeTrack?.artistLine ?? "Chọn bài hát để nghe")
                        .font(AeriFont.medium(15.5))
                        .foregroundStyle(Color(red: 0.72, green: 0.70, blue: 0.76))
                        .lineLimit(1)
                }
                .animation(.easeInOut(duration: 0.25), value: coordinator.activeTrack?.id)

                Spacer(minLength: 4)

                AeriLikeButton(
                    isLiked: coordinator.activeLiked,
                    accent: Color(red: 1.0, green: 0.24, blue: 0.34),
                    size: 21
                ) {
                    coordinator.toggleLike()
                }

                AeriDislikeButton(
                    isDisliked: coordinator.activeDisliked,
                    size: 19
                ) {
                    coordinator.toggleDislike()
                }
            }
            .padding(.bottom, 16)

            // Aeri Custom 60fps Seek Bar with live drag bubble (`SeekBar.kt`)
            aeriSeekBar
                .padding(.bottom, 16)

            // Transport Controls (Shuffle • Prev • White Play Circle • Next • Repeat)
            HStack(spacing: 0) {
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    coordinator.toggleShuffle()
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: "shuffle")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(coordinator.activeShuffle ? Color.white : Color.white.opacity(0.48))
                        Circle()
                            .fill(coordinator.activeShuffle ? Color.white : Color.clear)
                            .frame(width: 4, height: 4)
                    }
                    .frame(width: 44, height: 44)
                }
                .buttonStyle(AeriScaleButtonStyle())

                Spacer(minLength: 4)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    coordinator.previousTrack()
                } label: {
                    Image(systemName: "backward.end.fill")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                }
                .buttonStyle(AeriScaleButtonStyle(scale: 0.86))

                Spacer(minLength: 4)

                Button {
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    coordinator.togglePlayPause()
                } label: {
                    ZStack {
                        Circle()
                            .fill(Color.white)
                            .frame(width: 68, height: 68)
                            .shadow(color: .black.opacity(0.32), radius: 16, y: 6)

                        if coordinator.activeIsLoading && !coordinator.activeIsPlaying {
                            ProgressView()
                                .tint(.black)
                                .scaleEffect(1.05)
                        } else {
                            Image(systemName: coordinator.activeIsPlaying ? "pause.fill" : "play.fill")
                                .font(.system(size: 27, weight: .bold))
                                .foregroundStyle(Color(red: 0.06, green: 0.05, blue: 0.08))
                                .offset(x: coordinator.activeIsPlaying ? 0 : 2)
                        }
                    }
                }
                .buttonStyle(AeriScaleButtonStyle(scale: 0.90))

                Spacer(minLength: 4)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    coordinator.nextTrack()
                } label: {
                    Image(systemName: "forward.end.fill")
                        .font(.system(size: 26, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 52, height: 52)
                }
                .buttonStyle(AeriScaleButtonStyle(scale: 0.86))

                Spacer(minLength: 4)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    coordinator.cycleRepeat()
                } label: {
                    VStack(spacing: 4) {
                        Image(systemName: coordinator.activeRepeat == .one ? "repeat.1" : "repeat")
                            .font(.system(size: 18, weight: .semibold))
                            .foregroundStyle(coordinator.activeRepeat == .off ? Color.white.opacity(0.48) : Color.white)
                        Circle()
                            .fill(coordinator.activeRepeat == .off ? Color.clear : Color.white)
                            .frame(width: 4, height: 4)
                    }
                    .frame(width: 44, height: 44)
                }
                .buttonStyle(AeriScaleButtonStyle())
            }
            .padding(.bottom, 16)

            // Clean Minimal Volume Slider
            HStack(spacing: 10) {
                Image(systemName: "speaker.fill")
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.48))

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
                    .font(.system(size: 11.5))
                    .foregroundStyle(.white.opacity(0.48))
            }

            Spacer(minLength: 6)
        }
        .padding(.horizontal, 24)
    }

    // MARK: - Aeri Custom Seek Bar (`SeekBar.kt`)

    private var aeriSeekBar: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20.0, paused: !coordinator.activeIsPlaying && !isDraggingSeek)) { context in
            let livePos = coordinator.livePositionMs(at: context.date)
            let dur = coordinator.activeDurationMs
            let ratio: Double = isDraggingSeek
                ? dragSeekRatio
                : (dur > 0 ? min(1.0, max(0.0, Double(livePos) / Double(dur))) : 0)
            let shownPosMs: Int64 = isDraggingSeek ? Int64(dragSeekRatio * Double(dur)) : livePos
            let remaining = max(0, dur - shownPosMs)

            VStack(spacing: 6) {
                GeometryReader { barGeo in
                    let barW = max(1, barGeo.size.width)
                    let fillW = barW * ratio
                    let knobSize: CGFloat = isDraggingSeek ? 15 : 10

                    ZStack(alignment: .leading) {
                        // Live timestamp bubble above thumb while dragging
                        if isDraggingSeek {
                            Text(TimeFormatter.format(ms: shownPosMs))
                                .font(AeriFont.mono(11.5))
                                .foregroundStyle(.black)
                                .padding(.horizontal, 8)
                                .padding(.vertical, 3)
                                .background(Color.white)
                                .clipShape(Capsule())
                                .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                                .position(x: min(max(24, fillW), barW - 24), y: -12)
                                .transition(.opacity.combined(with: .scale(scale: 0.85)))
                        }

                        Capsule()
                            .fill(Color.white.opacity(0.20))
                            .frame(height: isDraggingSeek ? 6 : 4)

                        Capsule()
                            .fill(coordinator.isControllingPC ? Color.green : Color.white)
                            .frame(width: fillW, height: isDraggingSeek ? 6 : 4)

                        Circle()
                            .fill(Color.white)
                            .frame(width: knobSize, height: knobSize)
                            .shadow(color: .black.opacity(0.4), radius: 4, y: 1)
                            .offset(x: min(max(0, fillW - knobSize / 2), barW - knobSize))
                    }
                    .frame(height: 26)
                    .contentShape(Rectangle())
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let r = min(1.0, max(0.0, value.location.x / barW))
                                dragSeekRatio = r
                                if !isDraggingSeek {
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    isDraggingSeek = true
                                }
                            }
                            .onEnded { value in
                                let r = min(1.0, max(0.0, value.location.x / barW))
                                let target = Int64(r * Double(dur))
                                coordinator.seek(toMs: target)
                                isDraggingSeek = false
                            }
                    )
                    .animation(.easeOut(duration: 0.14), value: isDraggingSeek)
                }
                .frame(height: 26)

                HStack {
                    Text(TimeFormatter.format(ms: shownPosMs))
                        .font(AeriFont.mono(12))
                        .foregroundStyle(.white.opacity(0.62))

                    Spacer()

                    Button {
                        showRemainingTime.toggle()
                    } label: {
                        Text(showRemainingTime ? "-\(TimeFormatter.format(ms: remaining))" : TimeFormatter.format(ms: dur))
                            .font(AeriFont.mono(12))
                            .foregroundStyle(.white.opacity(0.62))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: - Queue Panel

    private var queuePanel: some View {
        VStack(alignment: .leading, spacing: 0) {
            compactMiniTrackRow

            Divider().overlay(Color.white.opacity(0.10))

            if coordinator.activeQueueEntries.isEmpty {
                Spacer()
                Text("Hàng đợi đang trống")
                    .font(AeriFont.medium(15))
                    .foregroundStyle(.white.opacity(0.55))
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                List {
                    ForEach(coordinator.activeQueueEntries) { entry in
                        let isCur = entry.index == coordinator.activeQueueIndex
                        HStack(spacing: 12) {
                            ArtworkView(track: entry.track, cornerRadius: 7)
                                .frame(width: 46, height: 46)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(entry.track.title)
                                    .font(isCur ? AeriFont.semibold(14.5) : AeriFont.medium(14.5))
                                    .foregroundStyle(isCur ? .white : .white.opacity(0.88))
                                    .lineLimit(1)
                                Text(entry.track.artistLine)
                                    .font(AeriFont.regular(12.5))
                                    .foregroundStyle(.white.opacity(0.55))
                                    .lineLimit(1)
                            }
                            Spacer(minLength: 4)
                            if isCur {
                                NowPlayingBars(isAnimating: coordinator.activeIsPlaying, color: .white)
                            }
                        }
                        .listRowBackground(isCur ? Color.white.opacity(0.08) : Color.clear)
                        .listRowSeparatorTint(Color.white.opacity(0.07))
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

    private var compactMiniTrackRow: some View {
        HStack(spacing: 12) {
            if let track = coordinator.activeTrack {
                ArtworkView(track: track, cornerRadius: 8)
                    .frame(width: 46, height: 46)
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(coordinator.activeTrack?.title ?? "Chưa có bài hát")
                    .font(AeriFont.semibold(15))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Text(coordinator.activeTrack?.artistLine ?? "")
                    .font(AeriFont.regular(13))
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
            }
            Spacer(minLength: 6)

            Button {
                coordinator.togglePlayPause()
            } label: {
                Image(systemName: coordinator.activeIsPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 38, height: 38)
                    .background(Color.white.opacity(0.12))
                    .clipShape(Circle())
            }
            .buttonStyle(AeriScaleButtonStyle())
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 10)
    }

    // MARK: - Minimalist 4-Icon Aeri Bottom Dock

    private var bottomDock: some View {
        HStack {
            // 1. Karaoke Lyrics
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.easeInOut(duration: 0.24)) {
                    activePanel = (activePanel == .lyrics) ? .player : .lyrics
                }
            } label: {
                Image(systemName: activePanel == .lyrics ? "quote.bubble.fill" : "quote.bubble")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(activePanel == .lyrics ? Color.black : Color.white.opacity(0.76))
                    .frame(width: 46, height: 38)
                    .background(activePanel == .lyrics ? Color.white : Color.clear)
                    .clipShape(Capsule())
            }
            .buttonStyle(AeriScaleButtonStyle())
            .accessibilityLabel("Lời bài hát")

            Spacer()

            // 2. Device Switcher (PC <-> iPhone) — opens sheet directly above NowPlayingView!
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                showDeviceSheet = true
            } label: {
                ZStack(alignment: .topTrailing) {
                    Image(systemName: coordinator.isControllingPC ? "desktopcomputer" : "hifispeaker.2")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(coordinator.isControllingPC ? Color.green : Color.white.opacity(0.76))
                        .frame(width: 46, height: 38)
                    if coordinator.link.isConnected {
                        Circle()
                            .fill(Color.green)
                            .frame(width: 7, height: 7)
                            .offset(x: -6, y: 6)
                    }
                }
            }
            .buttonStyle(AeriScaleButtonStyle())
            .accessibilityLabel("Thiết bị phát")

            Spacer()

            // 3. Offline Download
            if let track = coordinator.activeTrack {
                let downloaded = coordinator.downloads.isDownloaded(track.id)
                let downloading = coordinator.downloads.downloadingIds.contains(track.id)
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    Task {
                        if track.isSoundCloud {
                            coordinator.showToast("Nhạc SoundCloud hiện chỉ hỗ trợ nghe trực tuyến")
                        } else if downloaded {
                            coordinator.showToast("Đã có sẵn Offline")
                        } else {
                            coordinator.showToast("Đang tải Offline...")
                            let ok = await coordinator.downloads.download(track)
                            coordinator.showToast(ok ? "Đã lưu Offline" : "Tải thất bại")
                        }
                    }
                } label: {
                    Group {
                        if downloading {
                            ProgressView().tint(.white).scaleEffect(0.78)
                        } else {
                            Image(systemName: downloaded ? "arrow.down.circle.fill" : "arrow.down.circle")
                                .font(.system(size: 19, weight: .semibold))
                                .foregroundStyle(downloaded ? Color.green : Color.white.opacity(0.76))
                        }
                    }
                    .frame(width: 46, height: 38)
                }
                .buttonStyle(AeriScaleButtonStyle())
                .accessibilityLabel("Tải Offline")
            }

            Spacer()

            // 4. Up Next Queue
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                withAnimation(.easeInOut(duration: 0.24)) {
                    activePanel = (activePanel == .queue) ? .player : .queue
                }
            } label: {
                Image(systemName: "list.bullet")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(activePanel == .queue ? Color.black : Color.white.opacity(0.76))
                    .frame(width: 46, height: 38)
                    .background(activePanel == .queue ? Color.white : Color.clear)
                    .clipShape(Capsule())
            }
            .buttonStyle(AeriScaleButtonStyle())
            .accessibilityLabel("Hàng đợi")
        }
    }

    @ViewBuilder
    private var zoomedArtworkOverlay: some View {
        GeometryReader { geo in
            let side = min(geo.size.width - 24, geo.size.height * 0.66)
            ZStack {
                Color.black.ignoresSafeArea()
                    .onTapGesture { showZoomedCover = false }

                VStack(spacing: 18) {
                    HStack {
                        Text("Ảnh bìa HD")
                            .font(AeriFont.medium(13))
                            .foregroundStyle(.white.opacity(0.55))
                        Spacer()
                        Button {
                            showZoomedCover = false
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 15, weight: .bold))
                                .foregroundStyle(.white)
                                .frame(width: 36, height: 36)
                                .background(Color.white.opacity(0.14))
                                .clipShape(Circle())
                        }
                    }
                    .padding(.horizontal, 20)

                    Spacer()

                    if let track = coordinator.activeTrack {
                        ArtworkView(track: track, cornerRadius: 18)
                            .frame(width: side, height: side)
                            .scaleEffect(max(1.0, min(3.0, coverZoomScale)))
                            .shadow(color: .black.opacity(0.75), radius: 30, y: 12)
                            .gesture(
                                MagnificationGesture()
                                    .updating($coverZoomScale) { val, state, _ in
                                        state = val
                                    }
                            )

                        VStack(spacing: 4) {
                            Text(track.title)
                                .font(AeriFont.bold(19))
                                .foregroundStyle(.white)
                                .lineLimit(2)
                                .multilineTextAlignment(.center)
                            Text(track.artistLine)
                                .font(AeriFont.medium(14.5))
                                .foregroundStyle(.white.opacity(0.68))
                                .lineLimit(1)
                        }
                        .padding(.horizontal, 24)
                    }

                    Spacer()

                    Text("Chạm ra ngoài để đóng • Chụm 2 ngón để phóng to")
                        .font(AeriFont.regular(12))
                        .foregroundStyle(.white.opacity(0.45))
                        .padding(.bottom, 16)
                }
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private var audioSettingsSheet: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(SoundProfile.allCases) { p in
                        let selected = (coordinator.themeManager.soundProfile == p)
                        Button {
                            UIImpactFeedbackGenerator(style: .light).impactOccurred()
                            coordinator.themeManager.soundProfile = p
                            coordinator.audio.refreshAudioSettings()
                        } label: {
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(p.displayName)
                                        .font(AeriFont.semibold(14.5))
                                        .foregroundStyle(.primary)
                                    Text(p.subtitle)
                                        .font(AeriFont.regular(12))
                                        .foregroundStyle(.secondary)
                                }
                                Spacer()
                                if selected {
                                    Image(systemName: "checkmark.circle.fill")
                                        .foregroundStyle(.green)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Chất âm Hi-Fi & EQ (10 băng tần)")
                }

                Section {
                    Toggle("AutoMix chuyển bài", isOn: Binding(
                        get: { coordinator.themeManager.autoMixEnabled },
                        set: { coordinator.themeManager.autoMixEnabled = $0 }
                    ))
                    if coordinator.themeManager.autoMixEnabled {
                        Picker("Phong cách DJ", selection: Binding(
                            get: { coordinator.themeManager.autoMixStyle },
                            set: { coordinator.themeManager.autoMixStyle = $0 }
                        )) {
                            ForEach(AutoMixStyle.allCases) { st in
                                Text(st.displayName).tag(st)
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
                    Text("Hòa âm AutoMix DJ")
                }
            }
            .navigationTitle("Âm thanh & AutoMix")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Xong") { showAudioSheet = false }
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

// MARK: - True Interactive Apple Music / Spotify Synced Lyrics View

private struct AeriKaraokeLyricsView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    let width: CGFloat
    let blurEnabled: Bool

    @State private var clockMs: Int = 0
    @State private var lastScrolledIndex: Int = -1
    @State private var isUserBrowsing: Bool = false
    @State private var resumeScrollTask: Task<Void, Never>?

    var body: some View {
        VStack(spacing: 0) {
            // Compact mini track header
            HStack(spacing: 12) {
                if let track = coordinator.activeTrack {
                    ArtworkView(track: track, cornerRadius: 8)
                        .frame(width: 46, height: 46)
                        .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(coordinator.activeTrack?.title ?? "Chưa có bài hát")
                        .font(AeriFont.semibold(15))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(coordinator.activeTrack?.artistLine ?? "")
                        .font(AeriFont.regular(13))
                        .foregroundStyle(.white.opacity(0.62))
                        .lineLimit(1)
                }
                Spacer(minLength: 6)

                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    coordinator.togglePlayPause()
                } label: {
                    Image(systemName: coordinator.activeIsPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 16, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 36, height: 36)
                        .background(Color.white.opacity(0.12))
                        .clipShape(Circle())
                }
                .buttonStyle(AeriScaleButtonStyle())
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)

            // Compact timing fine-tuner (for MV intros) + tap-to-seek hint
            if let payload = coordinator.currentLyrics, !payload.synced.isEmpty {
                HStack(spacing: 10) {
                    Text("Chạm câu bất kỳ để tua tới")
                        .font(AeriFont.medium(11.5))
                        .foregroundStyle(.white.opacity(0.5))
                    Spacer()
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        coordinator.lyricsOffsetMs -= 500
                    } label: {
                        Image(systemName: "minus")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 26, height: 24)
                            .background(Color.white.opacity(0.10))
                            .clipShape(Circle())
                    }
                    Button {
                        coordinator.lyricsOffsetMs = 0
                    } label: {
                        let sec = Double(coordinator.lyricsOffsetMs) / 1000.0
                        Text(String(format: "%+.1fs", sec))
                            .font(AeriFont.mono(11.5))
                            .foregroundStyle(coordinator.lyricsOffsetMs == 0 ? .white.opacity(0.55) : .white)
                            .frame(minWidth: 42)
                    }
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        coordinator.lyricsOffsetMs += 500
                    } label: {
                        Image(systemName: "plus")
                            .font(.system(size: 11, weight: .bold))
                            .foregroundStyle(.white.opacity(0.85))
                            .frame(width: 26, height: 24)
                            .background(Color.white.opacity(0.10))
                            .clipShape(Circle())
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 8)
            }

            Divider().overlay(Color.white.opacity(0.10))

            if coordinator.isLoadingLyrics {
                VStack(spacing: 12) {
                    Spacer()
                    ProgressView().tint(.white)
                    Text("Đang tìm lời bài hát đồng bộ...")
                        .font(AeriFont.medium(14))
                        .foregroundStyle(.white.opacity(0.65))
                    Spacer()
                }
            } else if let payload = coordinator.currentLyrics, !payload.synced.isEmpty {
                // Keep ScrollViewReader completely OUTSIDE any TimelineView, and use eager VStack + anchor: .center
                // so scrollTo reliably tracks offscreen lines smoothly as music plays!
                let activeIdx = payload.synced.lastIndex(where: { $0.timeMs <= clockMs }) ?? -1

                ScrollViewReader { proxy in
                    ZStack(alignment: .bottomTrailing) {
                        ScrollView(showsIndicators: false) {
                            VStack(alignment: .leading, spacing: 20) {
                                Spacer().frame(height: 56)

                                ForEach(Array(payload.synced.enumerated()), id: \.offset) { idx, line in
                                    let dist = activeIdx >= 0 ? abs(idx - activeIdx) : idx
                                    let isActive = (idx == activeIdx)
                                    let isPast = (activeIdx >= 0 && idx < activeIdx)

                                    Button {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        resumeScrollTask?.cancel()
                                        isUserBrowsing = false
                                        let targetMs = Int64(max(0, line.timeMs - coordinator.lyricsOffsetMs))
                                        clockMs = line.timeMs + 10
                                        coordinator.seek(toMs: targetMs)
                                        if !coordinator.activeIsPlaying {
                                            coordinator.togglePlayPause()
                                        }
                                        scrollToLine(idx, proxy: proxy, animated: true)
                                    } label: {
                                        AeriLyricRow(
                                            line: line,
                                            clockMs: clockMs,
                                            isActive: isActive,
                                            isPast: isPast,
                                            distance: dist,
                                            blurEnabled: blurEnabled && !isUserBrowsing
                                        )
                                        .padding(.vertical, 4)
                                        .frame(maxWidth: .infinity, alignment: .leading)
                                        .contentShape(Rectangle())
                                    }
                                    .buttonStyle(AeriLyricTapStyle())
                                    .id(idx)
                                }

                                Text("Nguồn: \(payload.source)")
                                    .font(AeriFont.regular(11.5))
                                    .foregroundStyle(.white.opacity(0.32))
                                    .padding(.top, 20)

                                Spacer().frame(height: 240)
                            }
                            .padding(.horizontal, 24)
                            .frame(width: width, alignment: .leading)
                        }
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 12)
                                .onChanged { _ in
                                    pauseAutoScrollForBrowsing()
                                }
                        )

                        if isUserBrowsing && activeIdx >= 0 {
                            Button {
                                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                resumeScrollTask?.cancel()
                                isUserBrowsing = false
                                scrollToLine(activeIdx, proxy: proxy, animated: true)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "arrow.down.to.line")
                                        .font(.system(size: 12, weight: .bold))
                                    Text("Theo nhạc")
                                        .font(AeriFont.semibold(12.5))
                                }
                                .foregroundStyle(.black)
                                .padding(.horizontal, 14)
                                .padding(.vertical, 8)
                                .background(Color.white.opacity(0.92))
                                .clipShape(Capsule())
                                .shadow(color: .black.opacity(0.35), radius: 10, y: 4)
                            }
                            .padding(.trailing, 20)
                            .padding(.bottom, 16)
                            .transition(.opacity.combined(with: .scale(scale: 0.9)))
                        }
                    }
                    .onChange(of: activeIdx) { _, newIdx in
                        guard newIdx >= 0, newIdx != lastScrolledIndex, !isUserBrowsing else { return }
                        scrollToLine(newIdx, proxy: proxy, animated: true)
                    }
                    .onChange(of: isUserBrowsing) { _, browsing in
                        if !browsing && activeIdx >= 0 {
                            scrollToLine(activeIdx, proxy: proxy, animated: true)
                        }
                    }
                    .onAppear {
                        resumeScrollTask?.cancel()
                        isUserBrowsing = false
                        lastScrolledIndex = -1
                        syncClockNow(payload: payload)
                        let initial = payload.synced.lastIndex(where: { $0.timeMs <= clockMs }) ?? -1
                        if initial >= 0 {
                            DispatchQueue.main.async {
                                scrollToLine(initial, proxy: proxy, animated: false)
                            }
                        }
                    }
                    .onChange(of: coordinator.activeTrack?.id) { _, _ in
                        resumeScrollTask?.cancel()
                        isUserBrowsing = false
                        lastScrolledIndex = -1
                        syncClockNow(payload: payload)
                    }
                    .onChange(of: payload.synced.count) { _, _ in
                        lastScrolledIndex = -1
                        syncClockNow(payload: payload)
                        let cur = payload.synced.lastIndex(where: { $0.timeMs <= clockMs }) ?? -1
                        if cur >= 0 {
                            DispatchQueue.main.async {
                                scrollToLine(cur, proxy: proxy, animated: false)
                            }
                        }
                    }
                }
                .onChange(of: coordinator.activePositionMs) { _, _ in
                    syncClockNow(payload: payload)
                }
                .onChange(of: coordinator.lyricsOffsetMs) { _, _ in
                    syncClockNow(payload: payload)
                }
                .task(id: "\(coordinator.activeTrack?.id ?? "")|\(coordinator.activeIsPlaying)|\(coordinator.lyricsOffsetMs)") {
                    syncClockNow(payload: payload)
                    let tickNs: UInt64 = payload.isWordSynced ? 50_000_000 : 100_000_000
                    while !Task.isCancelled {
                        syncClockNow(payload: payload)
                        if !coordinator.activeIsPlaying { break }
                        try? await Task.sleep(nanoseconds: tickNs)
                    }
                }
            } else if let plain = coordinator.currentLyrics?.plain, !plain.isEmpty {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 6) {
                            Image(systemName: "text.alignleft")
                                .font(.system(size: 11.5))
                            Text("Bài này hiện chỉ có lời dạng văn bản (chưa có mốc thời gian chạy)")
                                .font(AeriFont.medium(12))
                        }
                        .foregroundStyle(.white.opacity(0.55))
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(Color.white.opacity(0.08))
                        .clipShape(Capsule())

                        Text(plain)
                            .font(AeriFont.semibold(19))
                            .foregroundStyle(.white.opacity(0.86))
                            .lineSpacing(9)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if let src = coordinator.currentLyrics?.source {
                            Text("Nguồn: \(src)")
                                .font(AeriFont.regular(11.5))
                                .foregroundStyle(.white.opacity(0.35))
                                .padding(.top, 12)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 20)
                    .frame(width: width, alignment: .leading)
                }
            } else {
                VStack(spacing: 12) {
                    Spacer()
                    Image(systemName: "quote.bubble")
                        .font(.system(size: 38))
                        .foregroundStyle(.white.opacity(0.28))
                    Text("Chưa tìm thấy lời bài hát")
                        .font(AeriFont.semibold(16))
                        .foregroundStyle(.white.opacity(0.7))
                    Spacer()
                }
            }
        }
    }

    private func syncClockNow(payload: LyricsPayload) {
        let leadMs = payload.isWordSynced ? 120 : 80
        clockMs = Int(coordinator.livePositionMs()) + leadMs + coordinator.lyricsOffsetMs
    }

    private func scrollToLine(_ idx: Int, proxy: ScrollViewProxy, animated: Bool) {
        guard idx >= 0 else { return }
        lastScrolledIndex = idx
        if animated {
            withAnimation(.spring(response: 0.55, dampingFraction: 0.88)) {
                proxy.scrollTo(idx, anchor: .center)
            }
        } else {
            proxy.scrollTo(idx, anchor: .center)
        }
    }

    private func pauseAutoScrollForBrowsing() {
        if !isUserBrowsing {
            withAnimation(.easeOut(duration: 0.2)) {
                isUserBrowsing = true
            }
        }
        resumeScrollTask?.cancel()
        resumeScrollTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_500_000_000)
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                isUserBrowsing = false
            }
        }
    }
}

/// Subtle tactile press feedback when tapping any synced lyric line to seek.
private struct AeriLyricTapStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .padding(.horizontal, 6)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(configuration.isPressed ? Color.white.opacity(0.12) : Color.clear)
            )
            .padding(.horizontal, -6)
            .animation(.easeOut(duration: 0.14), value: configuration.isPressed)
    }
}

/// Clean Apple Music / Spotify-grade synced lyric row:
/// - Constant `22.5pt` font size across ALL states -> ZERO line re-wrapping or pop-up jitter!
/// - Instant crisp pure-white highlight for line-synced LRC (no dark 8-second sweep delay!)
/// - Smooth word-by-word illumination ONLY when true per-word timestamps exist (Unison TTML)
/// - Crisp calm readability for past & upcoming lines (zero blur by default)
private struct AeriLyricRow: View {
    let line: LyricLine
    let clockMs: Int
    let isActive: Bool
    let isPast: Bool
    let distance: Int
    let blurEnabled: Bool

    private var breakProgress: Double {
        if isPast { return 1.0 }
        guard isActive else { return 0.0 }
        let span = max(400.0, Double(line.endMs - line.timeMs))
        return min(1.0, max(0.0, Double(clockMs - line.timeMs) / span))
    }

    private var restingOpacity: Double {
        if isActive { return 1.0 }
        if isPast { return 0.34 }
        return 0.52
    }

    private var depthBlur: CGFloat {
        guard blurEnabled && !isActive else { return 0 }
        switch distance {
        case 1: return 0.7
        case 2: return 1.5
        default: return 2.2
        }
    }

    var body: some View {
        if line.isInstrumental {
            let p = breakProgress
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { i in
                    let threshold = Double(i) / 3.0
                    let lit = isActive ? min(1.0, max(0.28, (p - threshold) * 3.0 + 0.28)) : 0.22
                    Circle()
                        .fill(Color.white.opacity(lit))
                        .frame(width: 8, height: 8)
                }
            }
            .padding(.vertical, 6)
            .opacity(isActive ? 1.0 : 0.35)
        } else {
            let fontSize: CGFloat = 22.5
            Group {
                if isActive && !line.words.isEmpty {
                    // True per-word timed karaoke (Unison TTML / enhanced LRC)
                    wordSyncedText(fontSize: fontSize)
                } else {
                    // Crisp Apple Music / Spotify line highlight — instant, smooth, zero jitter
                    Text(line.text)
                        .font(AeriFont.bold(fontSize))
                        .foregroundColor(Color.white.opacity(restingOpacity))
                }
            }
            .tracking(-0.3)
            .lineSpacing(4)
            .multilineTextAlignment(.leading)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .blur(radius: depthBlur)
            .animation(.easeInOut(duration: 0.26), value: isActive)
            .animation(.easeInOut(duration: 0.26), value: isPast)
            .animation(.easeOut(duration: 0.25), value: blurEnabled)
        }
    }

    private func wordSyncedText(fontSize: CGFloat) -> Text {
        let font = AeriFont.bold(fontSize)
        return line.words.reduce(Text("")) { acc, w in
            let span = max(120.0, Double(w.endMs - w.startMs))
            let t = min(1.0, max(0.0, Double(clockMs - w.startMs) / span))
            let alpha = 0.44 + 0.56 * t
            return acc + Text(w.text).font(font).foregroundColor(Color.white.opacity(alpha))
        }
    }
}
