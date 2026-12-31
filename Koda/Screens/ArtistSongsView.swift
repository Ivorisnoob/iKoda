import KodaCore
import SwiftUI

/// All of an artist's songs on the iPhone, most played first, with Play, Shuffle and a search.
/// Typing looks through the list at once, then asks YouTube Music for songs of theirs the list
/// leaves out: it stops at 150. Play and Shuffle play what is found.
struct ArtistSongsView: View {
    let artist: ArtistSummary
    /// The playlist YouTube keeps the list in.
    let playlistId: String
    /// Opened from the artist page's search button: the field is ready to type in.
    var searching = false

    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @State private var state: LoadState<[Song]> = .loading
    @State private var query = ""
    @State private var isSearching = false
    /// The field opened by itself, which it does once, not each time the page is back on screen.
    @State private var hasOpenedSearch = false
    /// Theirs beyond the list, from YouTube Music's search for what is typed.
    @State private var found: [Song] = []
    /// Nothing has the words typed: `found` is what YouTube thinks was meant.
    @State private var isClosest = false
    @State private var isLooking = false
    @State private var searchFailure: String?

    private var typed: String { query.trimmingCharacters(in: .whitespaces) }
    private var playlist: PlaylistSummary { PlaylistSummary(id: playlistId, title: "\(artist.name): Songs", artwork: artist.artwork) }

    var body: some View {
        let songs = state.value ?? []
        let shown = LibrarySearch.songs(songs, matching: query)
        let all = shown + found
        List {
            if !all.isEmpty {
                PlayShuffleButtons(play: { player.play(all) }, shuffle: {
                    player.play(all, startAt: Int.random(in: 0..<all.count), shuffled: true)
                })
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            rows(shown, in: all, from: 0)
            if !typed.isEmpty, !found.isEmpty || isLooking {
                Section {
                    rows(found, in: all, from: shown.count)
                    if isLooking {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .listRowSeparator(.hidden)
                    }
                } header: {
                    Text(isClosest ? "Closest Matches" : shown.isEmpty ? "On YouTube Music" : "More on YouTube Music")
                }
            }
        }
        .listStyle(.plain)
        .overlay { message(songs: songs, isEmpty: all.isEmpty) }
        .navigationTitle("Songs")
        .navigationSubtitle(subtitle(count: songs.count))
        .searchable(text: $query, isPresented: $isSearching, placement: placement, prompt: "Find in \(artist.name)’s Songs")
        #if os(iOS)
        .toolbar {
            if !songs.isEmpty {
                ToolbarItem(placement: .topBarTrailing) { DownloadButton(songs: songs) }
                ToolbarItem(placement: .topBarTrailing) { more(songs) }
            }
        }
        #endif
        .task { if state.value == nil { await load() } }
        .task {
            guard searching, !hasOpenedSearch else { return }
            // Asked for while the page still slides in, the field ignores it.
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            hasOpenedSearch = true
            isSearching = true
        }
        .task(id: typed) { await look() }
    }

    private var placement: SearchFieldPlacement {
        #if os(iOS)
        .navigationBarDrawer(displayMode: .always)
        #else
        .automatic
        #endif
    }

    private func subtitle(count: Int) -> String {
        count == 0 ? artist.name : "\(artist.name) · \(count == 1 ? "1 song" : "\(count) songs")"
    }

    /// `songs`, which start at `offset` in everything Play would play.
    private func rows(_ songs: [Song], in all: [Song], from offset: Int) -> some View {
        ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
            SongRow(song: song) { player.play(all, startAt: offset + index) }
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 12))
                .swipeActions(edge: .leading) {
                    Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([song]) }
                        .tint(.indigo)
                }
                .swipeActions(edge: .trailing) {
                    Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue([song]) }
                        .tint(.orange)
                }
        }
    }

    @ViewBuilder
    private func message(songs: [Song], isEmpty: Bool) -> some View {
        if case .loaded = state {
            if isEmpty, !isLooking {
                if let searchFailure {
                    ContentUnavailableView("Couldn't Search YouTube Music", systemImage: "wifi.exclamationmark", description: Text(searchFailure))
                } else if typed.isEmpty {
                    ContentUnavailableView("No Songs", systemImage: "music.note")
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        } else {
            // The list's own rows while it loads, or what went wrong.
            AsyncContent(state: state, retry: load) { _ in EmptyView() }
                .frame(maxHeight: .infinity, alignment: .top)
        }
    }

    private func more(_ songs: [Song]) -> some View {
        Menu("More", systemImage: "ellipsis") {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(songs) }
            Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue(songs) }
            AddToPlaylistMenu(songs: songs)
            let isSaved = library.isSaved(playlist: playlistId)
            Button(isSaved ? "Remove from Library" : "Add to Library", systemImage: isSaved ? "minus.circle" : "plus.circle") {
                library.toggleSave(playlist)
            }
            PinMenuItem(pin: .playlist(playlist))
            ShareLink(item: URL(string: "https://music.youtube.com/playlist?list=\(playlistId)")!) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
        }
    }

    private func load() async {
        state = .loading
        do {
            state = .loaded(try await app.music.artistSongs(playlistId))
        } catch {
            state = .failed(error.friendlyMessage)
        }
    }

    /// YouTube Music's songs of theirs for what is typed, once typing rests.
    private func look() async {
        found = []
        isClosest = false
        searchFailure = nil
        guard typed.count > 1 else { return isLooking = false }
        isLooking = true
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        do {
            let theirs = try await app.music.songs(by: artist, matching: typed)
            guard !Task.isCancelled else { return }
            let songs = state.value ?? []
            let shown = LibrarySearch.songs(songs, matching: typed)
            // The same song from its single and its album is one song here.
            var titles = Set(shown.map { $0.title.lowercased() })
            let listed = Set(songs.map(\.id))
            let matching = LibrarySearch.songs(theirs, matching: typed)
                .filter { !listed.contains($0.id) && titles.insert($0.title.lowercased()).inserted }
            // YouTube also offers songs that only seem close: worth showing when nothing has the
            // words, as for a misspelt title or a line of the lyrics, those in the list included.
            isClosest = matching.isEmpty && shown.isEmpty
            found = isClosest ? theirs.filter { titles.insert($0.title.lowercased()).inserted } : matching
        } catch {
            guard !Task.isCancelled else { return }
            searchFailure = error.friendlyMessage
        }
        isLooking = false
    }
}
