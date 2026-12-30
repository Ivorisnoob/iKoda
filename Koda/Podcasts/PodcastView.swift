import KodaCore
import SwiftUI

/// A podcast's page: what it is, and its episodes, each with how far it has been heard.
struct PodcastView: View {
    let summary: PodcastSummary

    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @State private var state: LoadState<PodcastPage> = .loading
    @State private var episodes: [Song] = []
    @State private var notes: [String: String] = [:]
    @State private var continuation: String?
    @State private var loadingMore = false
    @State private var palette = PaletteModel()

    /// The page's own name and cover over the ones the show was opened with, which an episode
    /// or a card may have had only part of.
    private var podcast: PodcastSummary {
        guard let page = state.value?.podcast else { return summary }
        return PodcastSummary(id: page.id, title: page.title, author: page.author ?? summary.author, artwork: page.artwork ?? summary.artwork)
    }

    /// Which episode the header's button plays.
    private var next: Int { library.podcasts.next(among: episodes) }

    private var playTitle: String {
        guard episodes.indices.contains(next) else { return "Play" }
        return library.podcasts.resumePoint(of: episodes[next]) > 0 ? "Resume" : "Play"
    }

    /// The header's button. An episode already loaded carries on where it is, in its queue.
    private func playNext() {
        guard episodes.indices.contains(next) else { return }
        if player.current?.id == episodes[next].id {
            player.resume()
        } else {
            player.play(episodes, startAt: next)
        }
    }

    var body: some View {
        if Platform.isMac { macBody } else { phoneBody }
    }

    private var macBody: some View {
        MacPage(spacing: 28) {
            MacCollectionHeader(
                kind: "Podcast",
                title: podcast.title,
                byline: podcast.author,
                description: state.value?.description,
                accent: palette.palette.accent,
                playTitle: playTitle,
                canPlay: !episodes.isEmpty,
                play: playNext,
                shuffle: nil
            ) { side in
                ArtworkView(artwork: podcast.artwork, size: side, cornerRadius: 12)
            } actions: {
                FollowPodcastButton(podcast: podcast)
                    .buttonStyle(MacIconButtonStyle())
                MacMoreMenu { shareLink }
            }
            AsyncContent(state: state, retry: load, placeholder: .placeholder(summary)) { page in
                let rows = state.value == nil ? page.episodes : episodes
                VStack(spacing: 12) {
                    MacEpisodeList(episodes: rows, notes: notes, play: { player.play(episodes, startAt: $0) }, onRowAppear: { loadMore(near: $0) })
                    if loadingMore { ProgressView().controlSize(.small) }
                }
            }
        }
        .background { ArtworkGlow(palette: palette.palette) }
        .navigationTitle(podcast.title)
        .task { await palette.load(summary.artwork) }
        .task { if state.value == nil { await load() } }
    }

    private var phoneBody: some View {
        ScrollView {
            VStack(spacing: 24) {
                CollectionHeader(
                    artwork: podcast.artwork,
                    title: podcast.title,
                    byline: podcast.author,
                    description: state.value?.description,
                    accent: palette.palette.accent,
                    playTitle: playTitle,
                    play: playNext,
                    shuffle: nil)

                AsyncContent(state: state, retry: load, placeholder: .placeholder(summary)) { page in
                    let rows = state.value == nil ? page.episodes : episodes
                    LazyVStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { index, episode in
                            EpisodeRow(episode: episode, notes: notes[episode.id]) { player.play(episodes, startAt: index) }
                                .onAppear { loadMore(near: index) }
                            if index < rows.count - 1 { Divider().padding(.leading, 76) }
                        }
                        if loadingMore {
                            ProgressView().padding()
                        }
                    }
                    .padding(.horizontal, 20)
                }
            }
            .padding(.bottom, 32)
        }
        .background { ArtworkGlow(palette: palette.palette) }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .revealsTitle(podcast.title, after: 320)
        #if os(iOS)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) { FollowPodcastButton(podcast: podcast) }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") { shareLink }
            }
        }
        #endif
        .task { await palette.load(summary.artwork) }
        .task { if state.value == nil { await load() } }
    }

    private var shareLink: some View {
        ShareLink(item: summary.link) { Label("Share", systemImage: "square.and.arrow.up") }
    }

    private func load() async {
        state = .loading
        do {
            let page = try await app.music.podcast(summary.id)
            episodes = page.episodes
            notes = page.notes
            continuation = page.continuation
            state = .loaded(page)
            library.podcasts.refresh(page.podcast)
            if summary.artwork == nil { await palette.load(page.podcast.artwork) }
        } catch {
            state = .failed(error.friendlyMessage)
        }
    }

    private func loadMore(near index: Int) {
        guard index >= episodes.count - 10, !loadingMore, let token = continuation else { return }
        loadingMore = true
        Task {
            defer { loadingMore = false }
            guard let page = try? await app.music.podcastMore(podcast, continuation: token) else { return }
            let known = Set(episodes.map(\.id))
            episodes += page.episodes.filter { !known.contains($0.id) }
            notes.merge(page.notes) { first, _ in first }
            continuation = page.continuation
        }
    }
}

/// Podcasts in one place: what is half heard, the shows followed, downloaded episodes, and
/// YouTube Music's own suggestions to find more.
struct PodcastsView: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(Downloads.self) private var downloads
    @State private var state: LoadState<[Shelf]> = .loading

    private static let placeholder = [Shelf(title: "Popular episodes", items: Song.placeholders(6).map(MusicItem.song))]

    private var underway: [EpisodeProgress] { Array(library.podcasts.underway.prefix(12)) }

    private var isEmpty: Bool {
        library.podcasts.shows.isEmpty && library.podcasts.underway.isEmpty && downloads.episodes.isEmpty
    }

    var body: some View {
        if Platform.isMac { macBody } else { phoneBody }
    }

    private var macBody: some View {
        MacPage {
            MacPageTitle(title: "Podcasts")
            if !underway.isEmpty {
                MacShelf(title: "Continue Listening") {
                    ForEach(underway, id: \.episode.id) { EpisodeCard(progress: $0) }
                }
            }
            if !library.podcasts.shows.isEmpty {
                VStack(alignment: .leading, spacing: 14) {
                    MacSectionTitle(title: "Your Podcasts")
                        .padding(.horizontal, MacMetrics.gutter)
                    MacGrid(items: library.podcasts.shows) { show, side in MacItemCard(item: .podcast(show), width: side) }
                }
            }
            if !downloads.episodes.isEmpty {
                let episodes = downloads.episodes
                VStack(alignment: .leading, spacing: 12) {
                    MacSectionTitle(title: "Downloaded Episodes")
                        .padding(.horizontal, MacMetrics.gutter)
                    MacEpisodeList(episodes: episodes, showsShow: true) { player.play(episodes, startAt: $0) }
                }
            }
            AsyncContent(state: state, retry: load, placeholder: Self.placeholder) { shelves in
                ForEach(shelves) { MacItemShelf(shelf: $0) }
            }
        }
        .navigationTitle("Podcasts")
        .task { if state.value == nil { await load() } }
    }

    private var phoneBody: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                if !underway.isEmpty {
                    ShelfView(title: "Continue Listening") {
                        ForEach(underway, id: \.episode.id) { EpisodeCard(progress: $0) }
                    }
                }
                if !library.podcasts.shows.isEmpty {
                    let shows = library.podcasts.shows.map(MusicItem.podcast)
                    ShelfView(title: "Your Podcasts", seeAll: shows.count > 6 ? .shelf(Shelf(title: "Your Podcasts", items: shows)) : nil) {
                        ForEach(shows) { ItemCard(item: $0) { _ in } }
                    }
                }
                if !downloads.episodes.isEmpty {
                    let episodes = downloads.episodes
                    VStack(alignment: .leading, spacing: 4) {
                        SectionHeader(title: "Downloaded Episodes")
                        LazyVStack(spacing: 0) {
                            ForEach(Array(episodes.enumerated()), id: \.element.id) { index, episode in
                                EpisodeRow(episode: episode, showsShow: true) { player.play(episodes, startAt: index) }
                            }
                        }
                    }
                    .padding(.horizontal, 20)
                }
                if isEmpty {
                    Text("Follow a podcast with the + button on its page, and it's kept here with the episodes you've started.")
                        .font(.scaled(.subheadline))
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 20)
                }
                AsyncContent(state: state, retry: load, placeholder: Self.placeholder) { shelves in
                    LazyVStack(alignment: .leading, spacing: 28) {
                        ForEach(shelves) { shelf in
                            ItemShelf(shelf: shelf) { player.play([$0]) }
                        }
                    }
                }
            }
            .padding(.vertical, 12)
        }
        .navigationTitle("Podcasts")
        .task { if state.value == nil { await load() } }
    }

    private func load() async {
        state = .loading
        do {
            state = .loaded(try await app.music.podcastShelves())
        } catch {
            state = .failed(error.friendlyMessage)
        }
    }
}
