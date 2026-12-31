import KodaCore
import SwiftUI

/// A mood or genre's page of shelves.
struct MoodView: View {
    let mood: Mood
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @State private var state: LoadState<[Shelf]> = .loading

    var body: some View {
        if Platform.isMac {
            MacPage {
                MacPageTitle(title: mood.title, subtitle: "Browse")
                AsyncContent(state: state, retry: load) { shelves in
                    ForEach(shelves) { MacItemShelf(shelf: $0) }
                }
            }
            .navigationTitle(mood.title)
            .task { if state.value == nil { await load() } }
        } else {
            phoneBody
        }
    }

    private var phoneBody: some View {
        ScrollView {
            AsyncContent(state: state, retry: load) { shelves in
                LazyVStack(alignment: .leading, spacing: 28) {
                    ForEach(shelves) { shelf in
                        ItemShelf(shelf: shelf) { player.startRadio(from: $0) }
                    }
                }
                .padding(.vertical, 12)
            }
        }
        .navigationTitle(mood.title)
        .task { if state.value == nil { await load() } }
    }

    private func load() async {
        state = .loading
        do {
            state = .loaded(try await app.music.mood(mood).shelves)
        } catch {
            state = .failed(error.friendlyMessage)
        }
    }
}

/// Every item of a shelf, in a grid: its own cards at once, then the rest of the list YouTube
/// keeps behind the shelf (an artist's whole discography), a page at a time as the end nears.
struct ShelfGridView: View {
    let shelf: Shelf
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @State private var list: PagedList<MusicItem>?

    private var items: [MusicItem] { list?.items ?? shelf.items }

    /// Music videos and live performances keep their wide frames, and play as the list they are.
    /// Told from the shelf, not from what has loaded, so the grid never changes shape.
    private var showsVideos: Bool {
        !shelf.items.isEmpty && shelf.items.allSatisfy { item in
            if case .song(let song) = item { return song.isVideo }
            return false
        }
    }

    var body: some View {
        content
            .navigationTitle(shelf.title)
            .onAppear {
                // Coming back from an album finds the list as it was left.
                guard list == nil else { return }
                let whole = PagedList(shelf, music: app.music)
                list = whole
                Task { await whole.loadMore() }
            }
    }

    @ViewBuilder
    private var content: some View {
        if Platform.isMac {
            MacPage(spacing: 24) {
                MacPageTitle(title: shelf.title, subtitle: shelf.strapline)
                MacGrid(items: items, minimum: showsVideos ? CGFloat(240).scaled : MacMetrics.card) { item, side in
                    card(item, width: side)
                }
                footer
            }
        } else {
            ScrollView {
                VStack(spacing: 0) {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 16, alignment: .top)], spacing: 20) {
                        ForEach(items) { card($0, width: 160) }
                    }
                    .padding(20)
                    footer
                }
            }
        }
    }

    @ViewBuilder
    private var footer: some View {
        if let list { PagedListFooter(list: list) }
    }

    private func card(_ item: MusicItem, width: CGFloat) -> some View {
        cover(item, width: width)
            .onAppear { if items.suffix(10).contains(where: { $0.id == item.id }) { loadMore() } }
    }

    @ViewBuilder
    private func cover(_ item: MusicItem, width: CGFloat) -> some View {
        if showsVideos, case .song(let video) = item {
            MusicVideoCard(video: video, width: width) { play(video) }
        } else if Platform.isMac {
            MacItemCard(item: item, width: width, subtitle: releaseLine(item))
        } else {
            ItemCard(item: item, width: width, subtitle: releaseLine(item)) { player.startRadio(from: $0) }
        }
    }

    /// On an artist's own list, a release's year: it is what one is looked for by.
    private func releaseLine(_ item: MusicItem) -> String? {
        guard shelf.artist != nil, case .album(let album) = item else { return nil }
        return album.releaseLine
    }

    private func play(_ video: Song) {
        let videos = items.compactMap { item -> Song? in
            if case .song(let song) = item { return song }
            return nil
        }
        player.play(videos, startAt: videos.firstIndex { $0.id == video.id } ?? 0)
    }

    private func loadMore() {
        guard let list else { return }
        // Not the view's own task: opening an album would cancel a page already on its way.
        Task { await list.loadMore() }
    }
}

/// Liked songs or recently played, from the library on this phone.
struct SavedSongsView: View {
    let title: String
    let source: Route.SongSource
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(Downloads.self) private var downloads
    @AppStorage("koda.likedSort") private var sort: SongSort = .recent
    @State private var query = ""
    /// Select (iPhone): the ids chosen while the list is in edit mode.
    @State private var selection = Set<String>()
    #if os(iOS)
    @State private var editMode: EditMode = .inactive
    #endif

    private var songs: [Song] {
        switch source {
        case .recent: return library.recent
        case .downloaded: return downloads.tracks
        // Read when the page draws; downloads finishing redraw it.
        case .offline: return downloads.store.completeSongs
        case .liked: break
        }
        let liked = library.liked
        switch sort {
        case .recent: return liked
        case .title: return liked.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
        case .artist: return liked.sorted { $0.artistLine.localizedStandardCompare($1.artistLine) == .orderedAscending }
        case .mostPlayed:
            // Stable for ties: songs played as often keep the order they were liked in.
            return liked.enumerated().sorted { a, b in
                let pa = library.plays(of: a.element), pb = library.plays(of: b.element)
                return pa != pb ? pa > pb : a.offset < b.offset
            }.map(\.element)
        }
    }

    var body: some View {
        if Platform.isMac { macBody } else { phoneBody }
    }

    private var symbol: (String, Color) {
        switch source {
        case .liked: ("heart.fill", .pink)
        case .recent: ("clock.fill", .orange)
        case .downloaded: ("arrow.down.to.line", .blue)
        case .offline: ("airplane", .green)
        }
    }

    /// The Mac's list: a symbol cover beside the title and count, then the songs in columns.
    private var macBody: some View {
        let songs = songs
        return MacPage(spacing: 28) {
            MacCollectionHeader(
                kind: "Library",
                title: title,
                detail: songs.isEmpty ? nil : songListDetail(songs),
                canPlay: !songs.isEmpty,
                play: { player.play(songs) },
                shuffle: { player.play(songs, startAt: Int.random(in: 0..<max(songs.count, 1)), shuffled: true) }
            ) { side in
                MacSymbolCover(systemImage: symbol.0, tint: symbol.1, size: side)
            } actions: {
                if source == .liked, !songs.isEmpty {
                    DownloadButton(songs: songs).buttonStyle(MacIconButtonStyle())
                }
                if source == .liked, songs.count > 1 {
                    Picker("Sort By", selection: $sort) {
                        ForEach(SongSort.allCases) { Text($0.title).tag($0) }
                    }
                    .fixedSize()
                }
                if source == .recent, !songs.isEmpty {
                    Button("Clear History", role: .destructive) { library.clearHistory() }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                }
            }
            if songs.isEmpty {
                emptyState.frame(maxWidth: .infinity, minHeight: 300)
            } else {
                MacTrackList(songs: songs, play: { player.play(songs, startAt: $0) }, rowMenu: { index in
                    let song = songs[index]
                    switch source {
                    case .liked:
                        return AnyView(Button("Remove from Liked", systemImage: "heart.slash", role: .destructive) { library.toggleLike(song) })
                    case .downloaded:
                        return AnyView(Button("Remove Download", systemImage: "trash", role: .destructive) { downloads.remove([song]) })
                    case .recent, .offline:
                        return AnyView(EmptyView())
                    }
                })
            }
        }
        .navigationTitle(title)
    }

    @ViewBuilder
    private var emptyState: some View {
        switch source {
        case .liked:
            ContentUnavailableView("No Liked Songs", systemImage: "heart", description: Text("Songs you like appear here."))
        case .recent:
            ContentUnavailableView("Nothing Played Yet", systemImage: "clock", description: Text("Songs you play appear here."))
        case .downloaded:
            ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                                   description: Text("Download songs, albums and playlists to play them without a connection."))
        case .offline:
            ContentUnavailableView("Nothing Ready Offline", systemImage: "airplane",
                                   description: Text(SavedSongsView.offlineNote))
        }
    }

    /// What Ready Offline holds, said where the list is.
    static let offlineNote = "Songs you download, and songs you play all the way through while Keep Songs You Play is on, are kept on this device and play without a connection."

    /// What the selection bar's last button takes the selected songs out of.
    #if os(iOS)
    private var removal: SongSelectionBar.Removal? {
        switch source {
        case .liked: .init(title: "Unlike", systemImage: "heart.slash") { songs in
            for song in songs { library.toggleLike(song) }
        }
        case .downloaded: .init(title: "Remove Download", systemImage: "trash") { downloads.remove($0) }
        case .recent, .offline: nil
        }
    }
    #endif

    private var phoneBody: some View {
        #if os(iOS)
        let selecting = editMode.isEditing
        #else
        let selecting = false
        #endif
        let songs = songs
        // Finding plays the matches, as Music does from a filtered list.
        let shown = LibrarySearch.songs(songs, matching: query)
        return List(selection: $selection) {
            if !shown.isEmpty, !selecting {
                PlayShuffleButtons(play: { player.play(shown) }, shuffle: {
                    player.play(shown, startAt: Int.random(in: 0..<shown.count), shuffled: true)
                })
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, song in
                SongRow(song: song) { player.play(shown, startAt: index) }
                    // While selecting, a tap is the list's: it selects the row.
                    .allowsHitTesting(!selecting)
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 12))
                    .swipeActions(edge: .leading) {
                        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([song]) }
                            .tint(.indigo)
                    }
                    .swipeActions(edge: .trailing) {
                        switch source {
                        case .liked:
                            Button("Unlike", systemImage: "heart.slash", role: .destructive) { library.toggleLike(song) }
                        case .downloaded:
                            Button("Remove Download", systemImage: "trash", role: .destructive) { downloads.remove([song]) }
                        case .recent, .offline:
                            Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue([song]) }
                                .tint(.orange)
                        }
                    }
            }
        }
        .listStyle(.plain)
        #if os(iOS)
        .searchable(text: $query, placement: .navigationBarDrawer, prompt: "Find in \(title)")
        #endif
        .overlay {
            if !songs.isEmpty, shown.isEmpty {
                ContentUnavailableView.search(text: query)
            }
            if songs.isEmpty {
                switch source {
                case .liked:
                    ContentUnavailableView("No Liked Songs", systemImage: "heart", description: Text("Songs you like appear here."))
                case .recent:
                    ContentUnavailableView("Nothing Played Yet", systemImage: "clock", description: Text("Songs you play appear here."))
                case .downloaded:
                    ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                                           description: Text("Download songs, albums and playlists to play them without a connection."))
                case .offline:
                    ContentUnavailableView("Nothing Ready Offline", systemImage: "airplane",
                                           description: Text(SavedSongsView.offlineNote))
                }
            }
        }
        #if os(iOS)
        .toolbar {
            if selecting {
                ToolbarItem(placement: .topBarLeading) {
                    let all = Set(shown.map(\.id))
                    Button(selection.isSuperset(of: all) ? "Deselect All" : "Select All") {
                        selection = selection.isSuperset(of: all) ? [] : all
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done") { withAnimation { editMode = .inactive } }.fontWeight(.semibold)
                }
            } else {
                if source == .recent, !songs.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Clear", role: .destructive) { library.clearHistory() }
                    }
                }
                if source == .liked, !songs.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) { DownloadButton(songs: songs) }
                }
                if source == .liked, songs.count > 1 {
                    ToolbarItem(placement: .topBarTrailing) {
                        Menu("Sort", systemImage: "arrow.up.arrow.down") {
                            Picker("Sort By", selection: $sort) {
                                ForEach(SongSort.allCases) { option in
                                    Label(option.title, systemImage: option.systemImage).tag(option)
                                }
                            }
                        }
                    }
                }
                if !shown.isEmpty {
                    ToolbarItem(placement: .topBarTrailing) {
                        Button("Select") { withAnimation { editMode = .active } }
                    }
                }
            }
        }
        .navigationBarBackButtonHidden(selecting)
        .modifier(SongSelectionBar(selection: $selection, editMode: $editMode, songs: shown,
                                   showsDownload: source != .downloaded, removal: removal))
        .navigationTitle(selecting ? (selection.isEmpty ? "Select Songs" : "\(selection.count) Selected") : title)
        #else
        .navigationTitle(title)
        #endif
    }
}

/// How liked songs are ordered.
enum SongSort: String, CaseIterable, Identifiable {
    case recent, title, artist, mostPlayed

    var id: Self { self }

    var title: String {
        switch self {
        case .recent: "Recently Liked"
        case .title: "Title"
        case .artist: "Artist"
        case .mostPlayed: "Most Played"
        }
    }

    var systemImage: String {
        switch self {
        case .recent: "clock"
        case .title: "textformat"
        case .artist: "music.mic"
        case .mostPlayed: "flame"
        }
    }
}

/// A list of songs the app put together, with play and shuffle.
struct SongListView: View {
    let title: String
    let subtitle: String?
    let songs: [Song]
    @Environment(Player.self) private var player
    @Environment(AppModel.self) private var app

    var body: some View {
        if Platform.isMac {
            MacPage(spacing: 28) {
                MacCollectionHeader(
                    kind: "Mix",
                    title: title,
                    detail: [subtitle, songs.isEmpty ? nil : songListDetail(songs)].compactMap { $0 }.joined(separator: " · "),
                    canPlay: !songs.isEmpty,
                    play: { player.play(songs) },
                    shuffle: { player.play(songs, startAt: Int.random(in: 0..<max(songs.count, 1)), shuffled: true) }
                ) { side in
                    PlaylistMosaic(songs: songs, size: side, cornerRadius: 12)
                } actions: {
                    MacMoreMenu {
                        Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue(songs) }
                        AddToPlaylistMenu(songs: songs)
                    }
                }
                MacTrackList(songs: songs) { player.play(songs, startAt: $0) }
            }
            .navigationTitle(title)
        } else {
            phoneBody
        }
    }

    private var phoneBody: some View {
        List {
            VStack(alignment: .leading, spacing: 14) {
                if let subtitle {
                    Text(subtitle).font(.scaled(.subheadline)).foregroundStyle(.secondary)
                }
                PlayShuffleButtons(play: { player.play(songs) }, shuffle: {
                    player.play(songs, startAt: Int.random(in: 0..<max(songs.count, 1)), shuffled: true)
                })
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                SongRow(song: song) { player.play(songs, startAt: index) }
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
        .listStyle(.plain)
        .navigationTitle(title)
        .toolbar {
            Menu("More", systemImage: "ellipsis") {
                Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue(songs) }
                AddToPlaylistMenu(songs: songs)
            }
        }
    }
}

/// "42 songs · 2 hr 31 min", under a list's title on the Mac.
func songListDetail(_ songs: [Song]) -> String {
    var parts = [songs.count == 1 ? "1 song" : "\(songs.count) songs"]
    let minutes = Int(songs.compactMap(\.duration).reduce(0, +) / 60)
    if minutes > 0 { parts.append(minutes >= 60 ? "\(minutes / 60) hr \(minutes % 60) min" : "\(minutes) min") }
    return parts.joined(separator: " · ")
}
