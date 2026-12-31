import SwiftUI

private struct BrowseMoodCard: Identifiable {
    let id = UUID()
    let title: String
    let query: String
    let icon: String
    let colors: [Color]
}

private enum SearchScope: String, CaseIterable, Identifiable {
    case all
    case youtube
    case soundcloud
    case spotify

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "Tất cả"
        case .youtube: return "YouTube"
        case .soundcloud: return "SoundCloud"
        case .spotify: return "Spotify"
        }
    }

    var icon: String {
        switch self {
        case .all: return "sparkles"
        case .youtube: return "play.rectangle.fill"
        case .soundcloud: return "waveform"
        case .spotify: return "dot.radiowaves.left.and.right"
        }
    }

    var activeColor: Color {
        switch self {
        case .all: return Color(red: 0.96, green: 0.24, blue: 0.36)
        case .youtube: return Color(red: 1.0, green: 0.24, blue: 0.34)
        case .soundcloud: return Color(red: 1.0, green: 0.45, blue: 0.12)
        case .spotify: return Color(red: 0.11, green: 0.78, blue: 0.35)
        }
    }
}

struct SearchView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @State private var query: String = ""
    @State private var scope: SearchScope = .all
    @State private var ytFilter: YouTubeMusicService.SearchFilter = .songs

    @State private var ytSongs: [Track] = []
    @State private var ytPlaylists: [PlaylistSummary] = []
    @State private var scTracks: [Track] = []
    @State private var spTracks: [Track] = []
    @State private var importedSpotifyTitle: String?
    @State private var importedSpotifyCover: URL?

    @State private var isSearching: Bool = false
    @State private var errorText: String?
    @State private var searchTask: Task<Void, Never>?

    private var theme: AeriTheme { coordinator.themeManager.theme }
    private let columns = [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)]

    private let browseMoods: [BrowseMoodCard] = [
        BrowseMoodCard(title: "V-Pop Thịnh Hành", query: "V-Pop hot hits", icon: "flame.fill", colors: [Color(red: 0.92, green: 0.22, blue: 0.34), Color(red: 0.65, green: 0.10, blue: 0.24)]),
        BrowseMoodCard(title: "Rap Việt", query: "Rap Viet hot", icon: "mic.fill", colors: [Color(red: 0.95, green: 0.45, blue: 0.12), Color(red: 0.64, green: 0.22, blue: 0.06)]),
        BrowseMoodCard(title: "Chill & Lo-Fi", query: "lofi chill vietnamese", icon: "moon.stars.fill", colors: [Color(red: 0.24, green: 0.32, blue: 0.88), Color(red: 0.12, green: 0.16, blue: 0.52)]),
        BrowseMoodCard(title: "US-UK Hits", query: "Top US UK pop hits", icon: "globe.americas.fill", colors: [Color(red: 0.10, green: 0.64, blue: 0.46), Color(red: 0.05, green: 0.38, blue: 0.32)]),
        BrowseMoodCard(title: "K-Pop", query: "K-Pop top hits", icon: "sparkles", colors: [Color(red: 0.78, green: 0.20, blue: 0.72), Color(red: 0.44, green: 0.10, blue: 0.48)]),
        BrowseMoodCard(title: "Ballad Buồn", query: "nhac ballad buon viet nam", icon: "cloud.rain.fill", colors: [Color(red: 0.18, green: 0.46, blue: 0.68), Color(red: 0.10, green: 0.24, blue: 0.42)]),
        BrowseMoodCard(title: "Remix & EDM", query: "EDM remix hot", icon: "bolt.fill", colors: [Color(red: 0.62, green: 0.16, blue: 0.86), Color(red: 0.32, green: 0.08, blue: 0.54)]),
        BrowseMoodCard(title: "Acoustic", query: "nhac acoustic nhe nhang", icon: "guitars.fill", colors: [Color(red: 0.74, green: 0.48, blue: 0.16), Color(red: 0.45, green: 0.26, blue: 0.08)]),
    ]

    private let quickDiscoveryTags: [(title: String, query: String, color: Color)] = [
        ("MCK", "MCK", Color(red: 1.0, green: 0.24, blue: 0.34)),
        ("Low G", "Low G", Color(red: 1.0, green: 0.45, blue: 0.12)),
        ("Đen Vâu", "Đen Vâu", Color(red: 0.11, green: 0.78, blue: 0.35)),
        ("Sơn Tùng M-TP", "Sơn Tùng M-TP", Color(red: 0.36, green: 0.48, blue: 0.96)),
        ("Wxrdie", "Wxrdie", Color(red: 0.82, green: 0.26, blue: 0.78)),
        ("Lofi Việt Remix", "lofi viet remix", Color(red: 0.14, green: 0.68, blue: 0.72)),
    ]

    var body: some View {
        VStack(spacing: 0) {
            scopeSelectorBar
                .padding(.top, 4)
                .padding(.bottom, 8)

            if scope == .youtube && !query.trimmingCharacters(in: .whitespaces).isEmpty {
                Picker("Loại", selection: $ytFilter) {
                    ForEach(YouTubeMusicService.SearchFilter.allCases) { f in
                        Text(f.title).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .onChange(of: ytFilter) { _, _ in
                    runSearch(immediate: true)
                }
            }

            ScrollView(showsIndicators: false) {
                if isSearching {
                    ProgressView("Đang tìm trên YouTube, SoundCloud & Spotify...")
                        .font(AeriFont.medium(13.5))
                        .tint(scope.activeColor)
                        .padding(.top, 48)
                } else if let errorText {
                    Text(errorText)
                        .font(AeriFont.regular(14))
                        .foregroundStyle(theme.secondaryText)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.top, 48)
                } else if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    emptyDiscoveryView
                } else {
                    resultsView
                }
            }
            .padding(.bottom, 128)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationTitle("Tìm kiếm")
        .searchable(
            text: $query,
            prompt: "Tìm mọi nơi hoặc dán link Spotify..."
        )
        .onChange(of: scope) { _, newScope in
            guard !query.trimmingCharacters(in: .whitespaces).isEmpty else { return }
            if newScope == .youtube && ytFilter != .songs && ytPlaylists.isEmpty {
                runSearch(immediate: true)
            } else if newScope == .soundcloud && scTracks.isEmpty && importedSpotifyTitle == nil {
                runSearch(immediate: true)
            } else if newScope == .spotify && spTracks.isEmpty {
                runSearch(immediate: true)
            }
        }
        .onChange(of: query) { _, _ in
            runSearch(immediate: false)
        }
        .onSubmit(of: .search) {
            runSearch(immediate: true)
        }
    }

    // MARK: - Single-Line Sleek Pill Bar (Zero Character Wrapping)

    private var scopeSelectorBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(SearchScope.allCases) { item in
                    let isSelected = (scope == item)
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        withAnimation(.spring(response: 0.25, dampingFraction: 0.82)) {
                            scope = item
                        }
                    } label: {
                        HStack(spacing: 6) {
                            Image(systemName: item.icon)
                                .font(.system(size: 11.5, weight: .bold))
                            Text(item.title)
                                .font(AeriFont.semibold(12.5))
                                .tracking(-0.15)
                                .lineLimit(1)
                                .fixedSize(horizontal: true, vertical: false)
                        }
                        .foregroundStyle(isSelected ? .white : theme.secondaryText)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(isSelected ? item.activeColor : theme.cardBackground)
                        .overlay(
                            Capsule()
                                .stroke(isSelected ? Color.clear : theme.hairline, lineWidth: 0.8)
                        )
                        .clipShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 16)
        }
    }

    // MARK: - Unified Results & Per-Source Views

    @ViewBuilder
    private var resultsView: some View {
        switch scope {
        case .all:
            if let spTitle = importedSpotifyTitle {
                VStack(spacing: 10) {
                    spotifyImportedHeader(title: spTitle, cover: importedSpotifyCover)
                        .padding(.horizontal, 16)
                    trackSectionList(tracks: spTracks, queueTitle: spTitle)
                }
                .padding(.top, 4)
            } else if ytSongs.isEmpty && ytPlaylists.isEmpty && scTracks.isEmpty && spTracks.isEmpty {
                emptyResultsNotice
            } else {
                LazyVStack(alignment: .leading, spacing: 22) {
                    if !ytSongs.isEmpty {
                        unifiedSectionHeader(
                            title: "YouTube Music",
                            count: ytSongs.count,
                            color: SearchScope.youtube.activeColor
                        ) {
                            ytFilter = .songs
                            scope = .youtube
                        }
                        trackSectionList(tracks: Array(ytSongs.prefix(5)), queueTitle: nil)
                    }

                    if !ytPlaylists.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 12) {
                                ForEach(ytPlaylists.prefix(8)) { pl in
                                    NavigationLink {
                                        PlaylistDetailView(summary: pl)
                                    } label: {
                                        PlaylistCardView(playlist: pl)
                                            .frame(width: 132)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.horizontal, 16)
                        }
                    }

                    if !scTracks.isEmpty {
                        unifiedSectionHeader(
                            title: "SoundCloud",
                            count: scTracks.count,
                            color: SearchScope.soundcloud.activeColor
                        ) {
                            scope = .soundcloud
                        }
                        trackSectionList(tracks: Array(scTracks.prefix(5)), queueTitle: nil)
                    }

                    if !spTracks.isEmpty {
                        unifiedSectionHeader(
                            title: "Spotify • Kho nhạc Studio",
                            count: spTracks.count,
                            color: SearchScope.spotify.activeColor
                        ) {
                            scope = .spotify
                        }
                        trackSectionList(tracks: Array(spTracks.prefix(5)), queueTitle: nil)
                    }
                }
                .padding(.top, 4)
            }

        case .youtube:
            if ytFilter == .songs {
                if ytSongs.isEmpty {
                    emptyResultsNotice
                } else {
                    trackSectionList(tracks: ytSongs, queueTitle: nil)
                }
            } else {
                if ytPlaylists.isEmpty {
                    emptyResultsNotice
                } else {
                    LazyVGrid(columns: columns, spacing: 14) {
                        ForEach(ytPlaylists) { pl in
                            NavigationLink {
                                PlaylistDetailView(summary: pl)
                            } label: {
                                PlaylistCardView(playlist: pl)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 16)
                }
            }

        case .soundcloud:
            if scTracks.isEmpty {
                emptyResultsNotice
            } else {
                trackSectionList(tracks: scTracks, queueTitle: nil)
            }

        case .spotify:
            if spTracks.isEmpty {
                emptyResultsNotice
            } else {
                VStack(spacing: 10) {
                    if let spTitle = importedSpotifyTitle {
                        spotifyImportedHeader(title: spTitle, cover: importedSpotifyCover)
                            .padding(.horizontal, 16)
                            .padding(.top, 4)
                    }
                    trackSectionList(tracks: spTracks, queueTitle: importedSpotifyTitle)
                }
            }
        }
    }

    private func unifiedSectionHeader(
        title: String,
        count: Int,
        color: Color,
        onSeeAll: @escaping () -> Void
    ) -> some View {
        HStack(spacing: 8) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(title)
                .font(AeriFont.bold(16))
                .tracking(-0.3)
                .foregroundStyle(theme.primaryText)
            Text("(\(count))")
                .font(AeriFont.medium(12.5))
                .foregroundStyle(theme.faintText)

            Spacer()

            Button(action: onSeeAll) {
                HStack(spacing: 3) {
                    Text("Xem tất cả")
                        .font(AeriFont.semibold(12.5))
                    Image(systemName: "chevron.right")
                        .font(.system(size: 10, weight: .bold))
                }
                .foregroundStyle(color)
            }
            .buttonStyle(.plain)
        }
        .padding(.horizontal, 16)
    }

    private func trackSectionList(tracks: [Track], queueTitle: String?) -> some View {
        LazyVStack(spacing: 2) {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { idx, track in
                TrackRowView(
                    track: track,
                    isActive: coordinator.activeTrack?.id == track.id
                ) {
                    if let queueTitle, tracks.count > 1 {
                        coordinator.playTracks(tracks, startIndex: idx, title: queueTitle)
                    } else {
                        coordinator.playTracks([track], startIndex: 0, fetchRadioIfSingle: true)
                    }
                }
            }
        }
        .padding(.horizontal, 10)
    }

    private var emptyResultsNotice: some View {
        Text("Không tìm thấy bài hát phù hợp.")
            .font(AeriFont.medium(14))
            .foregroundStyle(theme.secondaryText)
            .padding(.top, 48)
    }

    // MARK: - Discovery Empty State

    private var emptyDiscoveryView: some View {
        VStack(alignment: .leading, spacing: 20) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Tìm nhanh trên cả 3 nền tảng")
                    .font(AeriFont.bold(18))
                    .tracking(-0.35)
                    .foregroundStyle(theme.primaryText)

                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(quickDiscoveryTags, id: \.title) { item in
                            Button {
                                query = item.query
                                runSearch(immediate: true)
                            } label: {
                                HStack(spacing: 6) {
                                    Circle()
                                        .fill(item.color)
                                        .frame(width: 6, height: 6)
                                    Text(item.title)
                                        .font(AeriFont.semibold(13))
                                        .lineLimit(1)
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                                .foregroundStyle(theme.primaryText)
                                .padding(.horizontal, 13)
                                .padding(.vertical, 8)
                                .background(theme.cardBackground)
                                .overlay(
                                    Capsule().stroke(theme.hairline, lineWidth: 0.7)
                                )
                                .clipShape(Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }

            HStack(spacing: 11) {
                Image(systemName: "link.circle.fill")
                    .font(.system(size: 24))
                    .foregroundStyle(SearchScope.spotify.activeColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Tìm một lần ra cả YouTube, SoundCloud & Spotify")
                        .font(AeriFont.semibold(14))
                        .foregroundStyle(theme.primaryText)
                    Text("Gõ tên bài hát bất kỳ hoặc dán trực tiếp link Spotify (bài hát / album / playlist) vào ô tìm kiếm.")
                        .font(AeriFont.regular(12))
                        .foregroundStyle(theme.secondaryText)
                }
            }
            .padding(13)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(theme.cardBackground)
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .stroke(theme.hairline, lineWidth: 0.7)
            )
            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

            VStack(alignment: .leading, spacing: 12) {
                Text("Khám phá theo thể loại")
                    .font(AeriFont.bold(18))
                    .tracking(-0.35)
                    .foregroundStyle(theme.primaryText)

                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(browseMoods) { card in
                        Button {
                            scope = .all
                            ytFilter = .songs
                            query = card.query
                            runSearch(immediate: true)
                        } label: {
                            ZStack(alignment: .topLeading) {
                                LinearGradient(
                                    colors: card.colors,
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )

                                Image(systemName: card.icon)
                                    .font(.system(size: 40, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.22))
                                    .rotationEffect(.degrees(-14))
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                                    .padding(.trailing, 8)
                                    .padding(.bottom, 6)

                                Text(card.title)
                                    .font(AeriFont.bold(14.5))
                                    .tracking(-0.2)
                                    .foregroundStyle(.white)
                                    .multilineTextAlignment(.leading)
                                    .padding(14)
                            }
                            .frame(height: 90)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 4)
    }

    private func spotifyImportedHeader(title: String, cover: URL?) -> some View {
        HStack(spacing: 12) {
            ArtworkView(url: cover, cornerRadius: 10)
                .frame(width: 56, height: 56)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(AeriFont.bold(16))
                    .tracking(-0.25)
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(1)
                Text("Spotify • \(spTracks.count) bài hát")
                    .font(AeriFont.regular(12.5))
                    .foregroundStyle(theme.secondaryText)
            }

            Spacer()

            Button {
                coordinator.playTracks(spTracks, startIndex: 0, title: title)
            } label: {
                Label("Phát tất cả", systemImage: "play.fill")
                    .font(AeriFont.semibold(13))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(SearchScope.spotify.activeColor)
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    // MARK: - Search Orchestration

    private func runSearch(immediate: Bool) {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            ytSongs = []
            ytPlaylists = []
            scTracks = []
            spTracks = []
            importedSpotifyTitle = nil
            importedSpotifyCover = nil
            errorText = nil
            isSearching = false
            return
        }

        if let spLink = ExternalCatalogService.detectSpotifyLink(q) {
            if scope != .spotify {
                scope = .spotify
            }
            searchTask = Task {
                isSearching = true
                errorText = nil
                importedSpotifyTitle = nil
                importedSpotifyCover = nil
                ytSongs = []
                ytPlaylists = []
                scTracks = []
                spTracks = []
                do {
                    let res = try await ExternalCatalogService.shared.fetchSpotifyLink(type: spLink.type, id: spLink.id)
                    guard !Task.isCancelled else { return }
                    importedSpotifyTitle = res.title
                    importedSpotifyCover = res.coverURL
                    spTracks = res.tracks
                } catch {
                    guard !Task.isCancelled else { return }
                    errorText = error.localizedDescription
                }
                isSearching = false
            }
            return
        }

        let currentScope = scope
        let currentYTFilter = ytFilter
        searchTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            guard !Task.isCancelled else { return }
            isSearching = true
            errorText = nil
            importedSpotifyTitle = nil
            importedSpotifyCover = nil

            switch currentScope {
            case .all:
                async let ytSongRes = try? YouTubeMusicService.shared.search(query: q, filter: .songs)
                async let ytPlRes = try? YouTubeMusicService.shared.search(query: q, filter: .playlists)
                async let scRes = try? SoundCloudService.shared.searchTracks(query: q, limit: 15)
                async let spRes = try? ExternalCatalogService.shared.searchStudioCatalog(query: q)
                let (ytS, ytP, sc, sp) = await (ytSongRes, ytPlRes, scRes, spRes)
                guard !Task.isCancelled else { return }
                ytSongs = ytS?.songs ?? []
                ytPlaylists = ytP?.playlists ?? []
                scTracks = sc ?? []
                spTracks = sp ?? []
                if ytSongs.isEmpty && ytPlaylists.isEmpty && scTracks.isEmpty && spTracks.isEmpty {
                    errorText = "Không tìm thấy bài hát phù hợp trên cả 3 nguồn."
                }
            case .youtube:
                do {
                    let res = try await YouTubeMusicService.shared.search(query: q, filter: currentYTFilter)
                    guard !Task.isCancelled else { return }
                    if currentYTFilter == .songs {
                        ytSongs = res.songs
                    } else {
                        ytPlaylists = res.playlists
                    }
                } catch {
                    guard !Task.isCancelled else { return }
                    errorText = error.localizedDescription
                }
            case .soundcloud:
                do {
                    let tracks = try await SoundCloudService.shared.searchTracks(query: q, limit: 25)
                    guard !Task.isCancelled else { return }
                    scTracks = tracks
                } catch {
                    guard !Task.isCancelled else { return }
                    errorText = error.localizedDescription
                }
            case .spotify:
                do {
                    let tracks = try await ExternalCatalogService.shared.searchStudioCatalog(query: q)
                    guard !Task.isCancelled else { return }
                    spTracks = tracks
                } catch {
                    guard !Task.isCancelled else { return }
                    errorText = error.localizedDescription
                }
            }
            isSearching = false
        }
    }
}
