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
            .gesture(
                DragGesture(minimumDistance: 24)
                    .onChanged { val in
                        if activePanel == .player && val.translation.height > 0 && abs(val.translation.height) > abs(val.translation.width) * 1.3 {
                            dismissDragY = val.translation.height * 0.65
                        }
                    }
                    .onEnded { val in
                        if activePanel == .player && val.translation.height > 105 {
                            dismiss()
                        } else {
                            withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
                                dismissDragY = 0
                            }
                        }
                    }
            )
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
                            if coordinator.downloads.isDownloaded(track.id) {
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
                    coordinator.showDeviceSwitcher = true
                } label: {
                    Label("Chuyển thiết bị phát", systemImage: "hifispeaker.2")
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

            // 2. Device Switcher (PC <-> iPhone) — clean icon only, subtle green glow when PC active
            Button {
                UIImpactFeedbackGenerator(style: .light).impactOccurred()
                coordinator.showDeviceSwitcher = true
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
                        if downloaded {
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
}

// MARK: - True Aeri 60fps Karaoke Lyrics Renderer (`karaoke.rs` inspired)

private struct AeriKaraokeLyricsView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    let width: CGFloat
    let blurEnabled: Bool

    @State private var isUserBrowsing: Bool = false
    @State private var browseResumeTask: Task<Void, Never>?
    @State private var lastScrolledIndex: Int = -1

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

            Divider().overlay(Color.white.opacity(0.10))

            if coordinator.isLoadingLyrics {
                VStack(spacing: 12) {
                    Spacer()
                    ProgressView().tint(.white)
                    Text("Đang tìm lời bài hát...")
                        .font(AeriFont.medium(14))
                        .foregroundStyle(.white.opacity(0.65))
                    Spacer()
                }
            } else if let payload = coordinator.currentLyrics, !payload.synced.isEmpty {
                TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !coordinator.activeIsPlaying)) { context in
                    let leadMs: Int = payload.isWordSynced ? 150 : 115
                    let clockMs = Int(coordinator.livePositionMs(at: context.date)) + leadMs
                    let activeIdx = payload.synced.lastIndex(where: { $0.timeMs <= clockMs }) ?? -1

                    ScrollViewReader { proxy in
                        ScrollView(showsIndicators: false) {
                            LazyVStack(alignment: .leading, spacing: 22) {
                                Spacer().frame(height: 24)

                                ForEach(Array(payload.synced.enumerated()), id: \.offset) { idx, line in
                                    let dist = activeIdx >= 0 ? abs(idx - activeIdx) : idx
                                    let isActive = (idx == activeIdx)
                                    let isPast = (activeIdx >= 0 && idx < activeIdx)

                                    AeriLyricRow(
                                        line: line,
                                        clockMs: clockMs,
                                        isActive: isActive,
                                        isPast: isPast,
                                        distance: dist,
                                        blurEnabled: blurEnabled && !isUserBrowsing
                                    )
                                    .id(idx)
                                    .onTapGesture {
                                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                        isUserBrowsing = false
                                        coordinator.seek(toMs: Int64(line.timeMs))
                                    }
                                }

                                Text("Nguồn lời bài hát: \(payload.source)")
                                    .font(AeriFont.regular(11.5))
                                    .foregroundStyle(.white.opacity(0.32))
                                    .padding(.top, 20)

                                Spacer().frame(height: 120)
                            }
                            .padding(.horizontal, 24)
                            .frame(width: width, alignment: .leading)
                        }
                        .simultaneousGesture(
                            DragGesture(minimumDistance: 12).onChanged { _ in
                                isUserBrowsing = true
                                browseResumeTask?.cancel()
                                browseResumeTask = Task {
                                    try? await Task.sleep(nanoseconds: 4_500_000_000)
                                    guard !Task.isCancelled else { return }
                                    isUserBrowsing = false
                                }
                            }
                        )
                        .onChange(of: activeIdx) { _, newIdx in
                            guard newIdx >= 0, newIdx != lastScrolledIndex, !isUserBrowsing else { return }
                            lastScrolledIndex = newIdx
                            withAnimation(.timingCurve(0.22, 1.0, 0.36, 1.0, duration: 0.65)) {
                                proxy.scrollTo(newIdx, anchor: UnitPoint(x: 0.5, y: 0.36))
                            }
                        }
                        .onAppear {
                            if activeIdx >= 0 {
                                lastScrolledIndex = activeIdx
                                proxy.scrollTo(activeIdx, anchor: UnitPoint(x: 0.5, y: 0.36))
                            }
                        }
                    }
                }
            } else if let plain = coordinator.currentLyrics?.plain, !plain.isEmpty {
                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text(plain)
                            .font(AeriFont.semibold(19))
                            .foregroundStyle(.white.opacity(0.84))
                            .lineSpacing(9)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)

                        if let src = coordinator.currentLyrics?.source {
                            Text("Nguồn lời bài hát: \(src)")
                                .font(AeriFont.regular(11.5))
                                .foregroundStyle(.white.opacity(0.35))
                                .padding(.top, 12)
                        }
                    }
                    .padding(.horizontal, 24)
                    .padding(.vertical, 24)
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
}

/// One Aeri karaoke line with glowing sweep mask, word-level sync support, and depth-of-field blur.
private struct AeriLyricRow: View {
    let line: LyricLine
    let clockMs: Int
    let isActive: Bool
    let isPast: Bool
    let distance: Int
    let blurEnabled: Bool

    private var lineProgress: Double {
        if isPast { return 1.0 }
        guard isActive else { return 0.0 }
        if !line.words.isEmpty {
            let totalChars = max(1, line.words.reduce(0) { $0 + max(1, $1.text.count) })
            var litChars = 0.0
            for w in line.words {
                let c = Double(max(1, w.text.count))
                if clockMs >= w.endMs {
                    litChars += c
                } else if clockMs > w.startMs {
                    let span = max(1.0, Double(w.endMs - w.startMs))
                    litChars += c * min(1.0, Double(clockMs - w.startMs) / span)
                }
            }
            return min(1.0, max(0.0, litChars / Double(totalChars)))
        }
        let span = max(400.0, Double(line.endMs - line.timeMs))
        return min(1.0, max(0.0, Double(clockMs - line.timeMs) / span))
    }

    private var dimOpacity: Double {
        if isActive { return 1.0 }
        switch distance {
        case 1: return 0.56
        case 2: return 0.36
        default: return 0.22
        }
    }

    private var depthBlur: CGFloat {
        guard blurEnabled && !isActive else { return 0 }
        switch distance {
        case 1: return 0.7
        case 2: return 1.7
        default: return 2.7
        }
    }

    var body: some View {
        if line.isInstrumental {
            // Aeri breathing instrumental dots (`• • •`)
            let p = lineProgress
            HStack(spacing: 8) {
                ForEach(0..<3, id: \.self) { i in
                    let threshold = Double(i) / 3.0
                    let lit = isActive ? min(1.0, max(0.25, (p - threshold) * 3.0 + 0.25)) : 0.22
                    Circle()
                        .fill(Color.white.opacity(lit))
                        .frame(width: isActive ? 9 : 7, height: isActive ? 9 : 7)
                        .shadow(color: isActive ? .white.opacity(0.45 * lit) : .clear, radius: 6)
                }
            }
            .padding(.vertical, 6)
            .opacity(isActive ? 1.0 : 0.35)
        } else {
            let fontSize: CGFloat = isActive ? 25 : 23
            Group {
                if isActive {
                    // True Aeri word-by-word flowing karaoke lighting across 1..N wrapped lines!
                    flowingKaraokeText(fontSize: fontSize)
                        .tracking(-0.35)
                        .lineSpacing(4)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .shadow(color: Color.white.opacity(0.32), radius: 9, x: 0, y: 0)
                } else {
                    Text(line.text)
                        .font(AeriFont.bold(fontSize))
                        .tracking(-0.35)
                        .lineSpacing(4)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .foregroundStyle(Color.white.opacity(dimOpacity))
                }
            }
            .scaleEffect(isActive ? 1.025 : 0.985, anchor: .leading)
            .blur(radius: depthBlur)
            .animation(.easeOut(duration: 0.25), value: isActive)
            .animation(.easeOut(duration: 0.30), value: blurEnabled)
        }
    }

    /// Builds a single native wrapped `Text` whose words light smoothly one-by-one from dim (0.30) to pure white (1.0).
    /// Uses true word timestamps when available (Unison TTML / enhanced LRC), or character-pro-rated timing (`karaoke.rs`).
    private func flowingKaraokeText(fontSize: CGFloat) -> Text {
        let font = AeriFont.bold(fontSize)
        if !line.words.isEmpty {
            return line.words.reduce(Text("")) { acc, w in
                let span = max(120.0, Double(w.endMs - w.startMs))
                let t = min(1.0, max(0.0, Double(clockMs - w.startMs) / span))
                let alpha = 0.30 + 0.70 * t
                return acc + Text(w.text).font(font).foregroundColor(Color.white.opacity(alpha))
            }
        }

        // Character-weighted pro-rating across whitespace-separated tokens (mirrors Aeri `karaoke.rs`)
        let rawWords = line.text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard !rawWords.isEmpty else {
            return Text(line.text).font(font).foregroundColor(.white)
        }
        let totalWeight = Double(max(1, rawWords.reduce(0) { $0 + max(1, $1.count) }))
        let lineSpan = max(450.0, Double(line.endMs - line.timeMs))
        var cursorWeight = 0.0
        var built = Text("")

        for (i, token) in rawWords.enumerated() {
            let weight = Double(max(1, token.count))
            let startFrac = cursorWeight / totalWeight
            let endFrac = (cursorWeight + weight) / totalWeight
            cursorWeight += weight

            let wStart = Double(line.timeMs) + startFrac * lineSpan
            let wEnd = Double(line.timeMs) + endFrac * lineSpan
            let wSpan = max(120.0, (wEnd - wStart) * 1.15)
            let t = min(1.0, max(0.0, (Double(clockMs) - wStart) / wSpan))
            let alpha = 0.30 + 0.70 * t
            let piece = (i + 1 < rawWords.count) ? "\(token) " : token
            built = built + Text(piece).font(font).foregroundColor(Color.white.opacity(alpha))
        }
        return built
    }
}
