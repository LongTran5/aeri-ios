import SwiftUI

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

    var body: some View {
        VStack(spacing: 0) {
            Picker("Loại", selection: $filter) {
                ForEach(YouTubeMusicService.SearchFilter.allCases) { f in
                    Text(f.title).tag(f)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .onChange(of: filter) { _, _ in
                if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                    runSearch(immediate: true)
                }
            }

            ScrollView {
                if isSearching {
                    ProgressView("Đang tìm trên YouTube Music...")
                        .padding(.top, 40)
                } else if let errorText {
                    Text(errorText)
                        .font(.subheadline)
                        .foregroundStyle(theme.secondaryText)
                        .padding(.top, 40)
                } else if query.trimmingCharacters(in: .whitespaces).isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "magnifyingglass")
                            .font(.system(size: 38))
                            .foregroundStyle(theme.secondaryText.opacity(0.6))
                        Text("Tìm bài hát, nghệ sĩ, playlist")
                            .font(.headline)
                            .foregroundStyle(theme.primaryText)
                        Text("Chạm bất kỳ bài nào để phát ngay trên **\(coordinator.activeDeviceDisplayName)** hoặc tải nghe Offline.")
                            .font(.subheadline)
                            .foregroundStyle(theme.secondaryText)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.horizontal, 28)
                    .padding(.top, 60)
                } else if filter == .songs {
                    if songs.isEmpty {
                        Text("Không tìm thấy bài hát phù hợp.")
                            .foregroundStyle(theme.secondaryText)
                            .padding(.top, 40)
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
                        .padding(.horizontal, 12)
                    }
                } else {
                    if playlists.isEmpty {
                        Text("Không tìm thấy kết quả phù hợp.")
                            .foregroundStyle(theme.secondaryText)
                            .padding(.top, 40)
                    } else {
                        LazyVGrid(columns: columns, spacing: 12) {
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
            .padding(.bottom, 120)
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
