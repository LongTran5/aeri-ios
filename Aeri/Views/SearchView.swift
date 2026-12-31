import SwiftUI

private struct BrowseMoodCard: Identifiable {
    let id = UUID()
    let title: String
    let query: String
    let icon: String
    let colors: [Color]
}

struct SearchView: View {
    @EnvironmentObject private var coordinator: AppCoordinator
    @State private var query: String = ""
    @State private var filter: YouTubeMusicService.SearchFilter = .songs
    @State private var songs: [Track] = []
    @State private var playlists: [PlaylistSummary] = []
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

    var body: some View {
        VStack(spacing: 0) {
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                Picker("Loại", selection: $filter) {
                    ForEach(YouTubeMusicService.SearchFilter.allCases) { f in
                        Text(f.title).tag(f)
                    }
                }
                .pickerStyle(.segmented)
                .padding(.horizontal, 16)
                .padding(.vertical, 8)
                .onChange(of: filter) { _, _ in
                    runSearch(immediate: true)
                }
            }

            ScrollView(showsIndicators: false) {
                if isSearching {
                    ProgressView("Đang tìm trên YouTube Music...")
                        .tint(theme.accent)
                        .padding(.top, 44)
                } else if let errorText {
                    Text(errorText)
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryText)
                        .padding(.top, 44)
                } else if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    // Spotify-style colorful Browse Genres & Moods grid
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
                } else if filter == .songs {
                    if songs.isEmpty {
                        Text("Không tìm thấy bài hát phù hợp.")
                            .foregroundStyle(theme.secondaryText)
                            .padding(.top, 44)
                    } else {
                        LazyVStack(spacing: 2) {
                            ForEach(songs) { track in
                                TrackRowView(
                                    track: track,
                                    isActive: coordinator.activeTrack?.id == track.id
                                ) {
                                    coordinator.playTracks([track], startIndex: 0, fetchRadioIfSingle: true)
                                }
                            }
                        }
                        .padding(.horizontal, 10)
                    }
                } else {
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
                }
            }
            .padding(.bottom, 128)
        }
        .background(theme.background.ignoresSafeArea())
        .navigationTitle("Tìm kiếm")
        .searchable(text: $query, prompt: "Bài hát, nghệ sĩ, album, playlist...")
        .onChange(of: query) { _, _ in
            runSearch(immediate: false)
        }
        .onSubmit(of: .search) {
            runSearch(immediate: true)
        }
    }

    private func runSearch(immediate: Bool) {
        searchTask?.cancel()
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if q.isEmpty {
            songs = []
            playlists = []
            errorText = nil
            isSearching = false
            return
        }
        let currentFilter = filter
        searchTask = Task {
            if !immediate {
                try? await Task.sleep(nanoseconds: 350_000_000)
            }
            guard !Task.isCancelled else { return }
            isSearching = true
            errorText = nil
            do {
                let res = try await YouTubeMusicService.shared.search(query: q, filter: currentFilter)
                guard !Task.isCancelled else { return }
                songs = res.songs
                playlists = res.playlists
            } catch {
                guard !Task.isCancelled else { return }
                errorText = error.localizedDescription
            }
            isSearching = false
        }
    }
}
