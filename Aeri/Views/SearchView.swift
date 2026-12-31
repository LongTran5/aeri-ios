import SwiftUI

private struct BrowseMoodCard: Identifiable {
    let id = UUID()
    let title: String
    let query: String
    let icon: String
    let colors: [Color]
}

private enum SearchSource: String, CaseIterable, Identifiable {
    case youtube
    case soundcloud
    case spotify

    var id: String { rawValue }

    var title: String {
        switch self {
        case .youtube: return "YouTube"
        case .soundcloud: return "SoundCloud"
        case .spotify: return "Spotify"
        }
    }

    var icon: String {
        switch self {
        case .youtube: return "play.rectangle.fill"
        case .soundcloud: return "waveform"
        case .spotify: return "dot.radiowaves.left.and.right"
        }
    }

    var activeColor: Color {
        switch self {
        case .youtube: return Color(red: 1.0, green: 0.24, blue: 0.34)
        case .soundcloud: return Color(red: 1.0, green: 0.45, blue: 0.12)
        case .spotify: return Color(red: 0.11, green: 0.78, blue: 0.35)
        }
    }
}

struct SearchView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @State private var query: String = ""
    @State private var source: SearchSource = .youtube
    @State private var filter: YouTubeMusicService.SearchFilter = .songs
    @State private var songs: [Track] = []
    @State private var playlists: [PlaylistSummary] = []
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

    private let soundcloudQuickPicks: [(title: String, query: String)] = [
        ("MCK", "MCK"),
        ("Low G", "Low G"),
        ("Wxrdie", "Wxrdie"),
        ("Obito", "Obito"),
        ("Lofi Việt Remix", "lofi viet remix"),
        ("Rap Underground", "rap viet underground"),
    ]

    private let spotifyQuickPicks: [(title: String, query: String)] = [
        ("Wtf Bby I'm Lit", "Wtf Bby I'm Lit MCK"),
        ("Chìm Sâu", "Chìm Sâu RPT MCK"),
        ("Lối Nhỏ - Đen", "Lối Nhỏ Đen"),
        ("Sơn Tùng M-TP", "Sơn Tùng M-TP"),
    ]

    var body: some View {
        VStack(spacing: 0) {
            sourceSelectorBar
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 6)

            if source == .youtube && !query.trimmingCharacters(in: .whitespaces).isEmpty {
                Picker("Loại", selection: $filter) {
                    ForEach(YouTubeMusicService.SearchFilter.allCases) { f in
                        Text(f.title).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.bottom, 8)
                .onChange(of: filter) { _, _ in
                    runSearch(immediate: true)
                }
            }

            ScrollView(showsIndicators: false) {
                if isSearching {
                    ProgressView("Đang tìm trên \(source.title)...")
                        .tint(source.activeColor)
                        .padding(.top, 44)
                } else if let errorText {
                    Text(errorText)
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryText)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 24)
                        .padding(.top, 44)
                } else if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    emptyDiscoveryView
                } else if source == .youtube && filter != .songs {
                    if playlists.isEmpty {
                        Text("Không tìm thấy kết quả phù hợp.")
                            .foregroundStyle(theme.secondaryText)
                            .padding(.top, 44)
                    } else {
                        LazyVGrid(columns: columns, spacing: 14) {
                            ForEach(playlists) { pl in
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
                } else {
                    if songs.isEmpty {
                        Text("Không tìm thấy bài hát phù hợp.")
                            .foregroundStyle(theme.secondaryText)
                            .padding(.top, 44)
                    } else {
                        VStack(spacing: 8) {
                            if let spTitle = importedSpotifyTitle, source == .spotify {
                                spotifyImportedHeader(title: spTitle, cover: importedSpotifyCover)
                                    .padding(.horizontal, 16)
                                    .padding(.top, 4)
                            }

                            LazyVStack(spacing: 2) {
                                ForEach(Array(songs.enumerated()), id: \.element.id) { idx, track in
                                    TrackRowView(
                                        track: track,
                                        isActive: coordinator.activeTrack?.id == track.id
                                    ) {
                                        if importedSpotifyTitle != nil && songs.count > 1 {
                                            coordinator.playTracks(songs, startIndex: idx, title: importedSpotifyTitle)
                                        } else {
                                            coordinator.playTracks([track], startIndex: 0, fetchRadioIfSingle: true)
                                        }
                                    }
                                }
                            }
                            .padding(.horizontal, 10)
                        }
                    }
                }
            }
            .padding(.bottom, 128)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationTitle("Tìm kiếm")
        .searchable(
            text: $query,
            prompt: source == .spotify
                ? "Tìm tên bài hoặc dán link Spotify..."
                : (source == .soundcloud ? "Tìm bài, remix, demo trên SoundCloud..." : "Bài hát, nghệ sĩ, album, playlist...")
        )
        .onChange(of: source) { _, _ in
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                runSearch(immediate: true)
            } else {
                songs = []
                playlists = []
                importedSpotifyTitle = nil
                importedSpotifyCover = nil
                errorText = nil
            }
        }
        .onChange(of: query) { _, _ in
            runSearch(immediate: false)
        }
        .onSubmit(of: .search) {
            runSearch(immediate: true)
        }
    }

    private var sourceSelectorBar: some View {
        HStack(spacing: 8) {
            ForEach(SearchSource.allCases) { src in
                let isSelected = (source == src)
                Button {
                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                    withAnimation(.easeInOut(duration: 0.18)) {
                        source = src
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: src.icon)
                            .font(.system(size: 12, weight: .bold))
                        Text(src.title)
                            .font(AeriFont.semibold(13))
                    }
                    .foregroundStyle(isSelected ? .white : theme.secondaryText)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity)
                    .background(isSelected ? src.activeColor : theme.cardBackground)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            }
        }
    }

    @ViewBuilder
    private var emptyDiscoveryView: some View {
        switch source {
        case .youtube:
            VStack(alignment: .leading, spacing: 14) {
                Text("Khám phá theo thể loại")
                    .font(AeriFont.bold(19))
                    .tracking(-0.35)
                    .foregroundStyle(theme.primaryText)

                LazyVGrid(columns: columns, spacing: 12) {
                    ForEach(browseMoods) { card in
                        Button {
                            filter = .songs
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
                                    .font(.system(size: 42, weight: .bold))
                                    .foregroundStyle(.white.opacity(0.22))
                                    .rotationEffect(.degrees(-14))
                                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomTrailing)
                                    .padding(.trailing, 8)
                                    .padding(.bottom, 6)

                                Text(card.title)
                                    .font(AeriFont.bold(15))
                                    .tracking(-0.2)
                                    .foregroundStyle(.white)
                                    .multilineTextAlignment(.leading)
                                    .padding(14)
                            }
                            .frame(height: 92)
                            .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

        case .soundcloud:
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "waveform.circle.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(Color(red: 1.0, green: 0.45, blue: 0.12))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Tìm & phát trực tiếp SoundCloud")
                            .font(AeriFont.semibold(15))
                            .foregroundStyle(theme.primaryText)
                        Text("Hỗ trợ cả bản remix, demo, underground chỉ có trên SoundCloud.")
                            .font(AeriFont.regular(12.5))
                            .foregroundStyle(theme.secondaryText)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.cardBackground)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                Text("Gợi ý tìm nhanh trên SoundCloud")
                    .font(AeriFont.bold(17))
                    .foregroundStyle(theme.primaryText)

                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(soundcloudQuickPicks, id: \.title) { item in
                        Button {
                            query = item.query
                            runSearch(immediate: true)
                        } label: {
                            HStack {
                                Image(systemName: "waveform")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(Color(red: 1.0, green: 0.45, blue: 0.12))
                                Text(item.title)
                                    .font(AeriFont.semibold(14))
                                    .foregroundStyle(theme.primaryText)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 14)
                            .background(theme.cardBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)

        case .spotify:
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Image(systemName: "link.circle.fill")
                        .font(.system(size: 26))
                        .foregroundStyle(Color(red: 0.11, green: 0.78, blue: 0.35))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Dán link Spotify hoặc tìm kho nhạc Studio")
                            .font(AeriFont.semibold(15))
                            .foregroundStyle(theme.primaryText)
                        Text("Hỗ trợ dán link bài hát, album hoặc playlist Spotify (tự nhập danh sách & ảnh bìa), hoặc gõ tên bài hát để tìm từ kho nhạc Studio chuẩn (Deezer & Apple Music VN) và tự ghép phát trọn bài.")
                            .font(AeriFont.regular(12.5))
                            .foregroundStyle(theme.secondaryText)
                    }
                }
                .padding(14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(theme.cardBackground)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))

                Text("Thử tìm nhanh")
                    .font(AeriFont.bold(17))
                    .foregroundStyle(theme.primaryText)

                LazyVGrid(columns: columns, spacing: 10) {
                    ForEach(spotifyQuickPicks, id: \.title) { item in
                        Button {
                            query = item.query
                            runSearch(immediate: true)
                        } label: {
                            HStack {
                                Image(systemName: "music.note")
                                    .font(.system(size: 13, weight: .bold))
                                    .foregroundStyle(Color(red: 0.11, green: 0.78, blue: 0.35))
                                Text(item.title)
                                    .font(AeriFont.semibold(14))
                                    .foregroundStyle(theme.primaryText)
                                    .lineLimit(1)
                                Spacer()
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 14)
                            .background(theme.cardBackground)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
    }

    private func spotifyImportedHeader(title: String, cover: URL?) -> some View {
        HStack(spacing: 12) {
            ArtworkView(url: cover, cornerRadius: 10)
                .frame(width: 56, height: 56)

            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(AeriFont.bold(16))
                    .foregroundStyle(theme.primaryText)
                    .lineLimit(1)
                Text("Spotify • \(songs.count) bài hát")
                    .font(AeriFont.regular(12.5))
                    .foregroundStyle(theme.secondaryText)
            }

            Spacer()

            Button {
                coordinator.playTracks(songs, startIndex: 0, title: title)
            } label: {
                Label("Phát tất cả", systemImage: "play.fill")
                    .font(AeriFont.semibold(13))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Color(red: 0.11, green: 0.78, blue: 0.35))
                    .clipShape(Capsule())
            }
            .buttonStyle(.plain)
        }
        .padding(12)
        .background(theme.cardBackground)
        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    private func runSearch(immediate: Bool) {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            songs = []
            playlists = []
            importedSpotifyTitle = nil
            importedSpotifyCover = nil
            errorText = nil
            isSearching = false
            return
        }

        if let spLink = ExternalCatalogService.detectSpotifyLink(q) {
            if source != .spotify {
                source = .spotify
            }
            searchTask = Task {
                isSearching = true
                errorText = nil
                importedSpotifyTitle = nil
                importedSpotifyCover = nil
                do {
                    let res = try await ExternalCatalogService.shared.fetchSpotifyLink(type: spLink.type, id: spLink.id)
                    guard !Task.isCancelled else { return }
                    importedSpotifyTitle = res.title
                    importedSpotifyCover = res.coverURL
                    songs = res.tracks
                    playlists = []
                } catch {
                    guard !Task.isCancelled else { return }
                    errorText = error.localizedDescription
                }
                isSearching = false
            }
            return
        }

        let currentSource = source
        let currentFilter = filter
        searchTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            guard !Task.isCancelled else { return }
            isSearching = true
            errorText = nil
            importedSpotifyTitle = nil
            importedSpotifyCover = nil
            do {
                switch currentSource {
                case .youtube:
                    let res = try await YouTubeMusicService.shared.search(query: q, filter: currentFilter)
                    guard !Task.isCancelled else { return }
                    songs = res.songs
                    playlists = res.playlists
                case .soundcloud:
                    let scTracks = try await SoundCloudService.shared.searchTracks(query: q)
                    guard !Task.isCancelled else { return }
                    songs = scTracks
                    playlists = []
                case .spotify:
                    let catalogTracks = try await ExternalCatalogService.shared.searchStudioCatalog(query: q)
                    guard !Task.isCancelled else { return }
                    songs = catalogTracks
                    playlists = []
                }
            } catch {
                guard !Task.isCancelled else { return }
                errorText = error.localizedDescription
            }
            isSearching = false
        }
    }
}
