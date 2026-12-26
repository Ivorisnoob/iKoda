import KodaCore
import SwiftUI

struct PlaylistView: View {
    let summary: PlaylistSummary

    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @State private var state: LoadState<PlaylistPage> = .loading
    @State private var songs: [Song] = []
    /// Each row's own id in the playlist, beside `songs`, for editing the account's own.
    @State private var setVideoIds: [String?] = []
    @State private var continuation: String?
    @State private var loadingMore = false
    @State private var palette = PaletteModel()
    @State private var editing = false
    @State private var confirmsDelete = false
    @Environment(\.dismiss) private var dismiss

    /// One of the signed-in account's own playlists, which it can rename, reorder and delete.
    /// The page says so (signed out it never does); the cached page may be another profile's,
    /// so the active one has to be signed in too.
    private var canEdit: Bool {
        state.value?.isEditable == true && app.roster.active.isSignedIn
    }

    var body: some View {
        if Platform.isMac { macBody } else { phoneBody }
    }

    /// The Mac's playlist: the cover beside its details, then songs with their artist and
    /// album columns, loading the next page as the end comes into view.
    private var macBody: some View {
        let title = state.value?.playlist.title ?? summary.title
        return MacPage(spacing: 28) {
            MacCollectionHeader(
                kind: "Playlist",
                title: title,
                byline: state.value?.author ?? summary.subtitle,
                detail: state.value?.detailLine,
                description: state.value?.description,
                accent: palette.palette.accent,
                canPlay: !songs.isEmpty,
                play: { play(shuffled: false) },
                shuffle: { play(shuffled: true) }
            ) { side in
                ArtworkView(artwork: state.value?.playlist.artwork ?? summary.artwork, size: side, cornerRadius: 12)
            } actions: {
                macActions
            }
            AsyncContent(state: state, retry: load, placeholder: .placeholder(summary)) { page in
                let rows = state.value == nil ? page.songs : songs
                VStack(spacing: 12) {
                    MacTrackList(songs: rows, play: { player.play(songs, startAt: $0) },
                                 onRowAppear: { index in if index >= songs.count - 10 { Task { await loadMore() } } },
                                 rowMenu: ownerRowMenu)
                    if loadingMore { ProgressView().controlSize(.small) }
                }
            }
        }
        .background { ArtworkGlow(palette: palette.palette) }
        .navigationTitle(title)
        .task { await palette.load(summary.artwork) }
        .task { if state.value == nil { await load() } }
        .modifier(ownerEditing(title: title))
    }

    @ViewBuilder
    private var macActions: some View {
        // The account's own playlist is in the library because it's theirs, not saved there.
        if !canEdit {
            LibraryToggleButton(isSaved: library.isSaved(playlist: summary.id)) {
                library.toggleSave(state.value?.playlist ?? summary)
            }
            .buttonStyle(MacIconButtonStyle())
        }
        if !songs.isEmpty {
            DownloadButton(songs: songs, allSongs: allSongs)
                .buttonStyle(MacIconButtonStyle())
        }
        MacMoreMenu {
            if !songs.isEmpty {
                Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(songs) }
                Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue(songs) }
                AddToPlaylistMenu(songs: songs)
            }
            keepOffline
            PinMenuItem(pin: .playlist(summary))
            ShareLink(item: URL(string: "https://music.youtube.com/playlist?list=\(summary.id)")!) {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            SendToFriendButton(item: CloudSendItem(playlist: state.value?.playlist ?? summary))
            SendToDeviceMenu(item: CloudSendItem(playlist: state.value?.playlist ?? summary))
            ownerItems
        }
    }

    /// Edit and Delete, for the account's own playlist.
    @ViewBuilder
    private var ownerItems: some View {
        if canEdit {
            Divider()
            Button("Edit Playlist…", systemImage: "pencil") {
                // The editor works on every row, so the pages not scrolled to yet come first.
                Task {
                    _ = await allSongs()
                    editing = true
                }
            }
            Button("Delete Playlist…", systemImage: "trash", role: .destructive) { confirmsDelete = true }
        }
    }

    /// Each row's menu on the Mac, for the account's own playlist.
    private var ownerRowMenu: ((Int) -> AnyView)? {
        guard canEdit else { return nil }
        return { AnyView(removeButton(at: $0)) }
    }

    /// Remove from Playlist for one row, by its own id so only that occurrence goes.
    private func removeButton(at index: Int) -> some View {
        Button("Remove from Playlist", systemImage: "minus.circle") {
            guard index < songs.count, index < setVideoIds.count, let setVideoId = setVideoIds[index] else { return }
            let row = PlaylistRow(videoId: songs[index].id, setVideoId: setVideoId)
            let rows = zip(songs, setVideoIds).compactMap { song, id in id.map { PlaylistRow(videoId: song.id, setVideoId: $0) } }
            Task {
                if await app.editAccountPlaylist(summary.id, title: nil, description: nil, from: rows, to: rows.filter { $0 != row }) {
                    await load()
                }
            }
        }
        .disabled(index >= setVideoIds.count || setVideoIds[index] == nil)
    }

    /// The editor sheet and the delete confirmation, on both platforms' pages.
    private func ownerEditing(title: String) -> some ViewModifier {
        OwnerEditing(editing: $editing, confirmsDelete: $confirmsDelete, title: title) {
            AccountPlaylistEditor(playlistId: summary.id, title: title, description: state.value?.description ?? "",
                                  songs: songs, setVideoIds: setVideoIds) {
                Task { await load() }
            }
            .appEnvironment(app)
        } delete: {
            Task {
                if await app.deleteAccountPlaylist(summary.id) { dismiss() }
            }
        }
    }

    /// Keep Offline (Everywhere): kept, the playlist is saved first. The keeper reads all of it.
    private var keepOffline: some View {
        KeepOfflineToggle(key: OfflineKeeper.key(playlist: summary.id), songs: continuation == nil ? songs : []) {
            if !library.isSaved(playlist: summary.id) { library.toggleSave(state.value?.playlist ?? summary) }
        }
    }

    private var phoneBody: some View {
        ScrollView {
            VStack(spacing: 24) {
                CollectionHeader(
                    artwork: state.value?.playlist.artwork ?? summary.artwork,
                    title: state.value?.playlist.title ?? summary.title,
                    byline: state.value?.author ?? summary.subtitle,
                    detail: state.value?.detailLine,
                    description: state.value?.description,
                    accent: palette.palette.accent,
                    play: { play(shuffled: false) },
                    shuffle: { play(shuffled: true) })

                AsyncContent(state: state, retry: load, placeholder: .placeholder(summary)) { page in
                    // `songs` grows past the first page as the list scrolls; while loading it is empty.
                    let rows = state.value == nil ? page.songs : songs
                    LazyVStack(spacing: 0) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { index, song in
                            SongRow(song: song) { player.play(songs, startAt: index) }
                                .onAppear { if index >= songs.count - 10 { Task { await loadMore() } } }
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
        .revealsTitle(state.value?.playlist.title ?? summary.title, after: 320)
        #if os(iOS)
        .toolbar {
            if !canEdit {
                ToolbarItem(placement: .topBarTrailing) {
                    LibraryToggleButton(isSaved: library.isSaved(playlist: summary.id)) {
                        library.toggleSave(state.value?.playlist ?? summary)
                    }
                }
            }
            if !songs.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    DownloadButton(songs: songs, allSongs: allSongs)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    if !songs.isEmpty {
                        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(songs) }
                        Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue(songs) }
                        AddToPlaylistMenu(songs: songs)
                    }
                    keepOffline
                    PinMenuItem(pin: .playlist(summary))
                    ShareLink(item: URL(string: "https://music.youtube.com/playlist?list=\(summary.id)")!) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    SendToFriendButton(item: CloudSendItem(playlist: state.value?.playlist ?? summary))
                    SendToDeviceMenu(item: CloudSendItem(playlist: state.value?.playlist ?? summary))
                    ownerItems
                }
            }
        }
        #endif
        .task { await palette.load(summary.artwork) }
        .task { if state.value == nil { await load() } }
        .modifier(ownerEditing(title: state.value?.playlist.title ?? summary.title))
    }

    private func play(shuffled: Bool) {
        guard !songs.isEmpty else { return }
        player.play(songs, startAt: shuffled ? Int.random(in: 0..<songs.count) : 0, shuffled: shuffled)
    }

    private func load() async {
        state = .loading
        do {
            let page = try await app.music.playlist(summary.id)
            songs = page.songs
            setVideoIds = page.setVideoIds
            continuation = page.continuation
            state = .loaded(page)
            // A signed-in page says whose the playlist is, which the library's list can't.
            if app.roster.active.isSignedIn { library.setOwned(playlist: summary.id, page.isEditable) }
            // By the saved id: the page may write its own another way.
            library.refreshCover(playlist: PlaylistSummary(id: summary.id, title: summary.title, artwork: page.playlist.artwork))
            if summary.artwork == nil { await palette.load(page.playlist.artwork) }
        } catch {
            state = .failed(error.friendlyMessage)
        }
    }

    /// Every song, loading the pages not scrolled to yet, for downloading the whole playlist.
    private func allSongs() async -> [Song] {
        while continuation != nil {
            if loadingMore {
                try? await Task.sleep(for: .milliseconds(100))
                continue
            }
            let before = songs.count
            await loadMore()
            // A page that failed to load: download what there is.
            if songs.count == before { break }
        }
        return songs
    }

    private func loadMore() async {
        guard !loadingMore, let token = continuation else { return }
        loadingMore = true
        defer { loadingMore = false }
        guard let page = try? await app.music.playlistMore(token) else { return }
        songs += page.songs
        setVideoIds += page.setVideoIds
        continuation = page.continuation
    }
}

/// The account playlist's editor sheet and its delete confirmation.
private struct OwnerEditing<Editor: View>: ViewModifier {
    @Binding var editing: Bool
    @Binding var confirmsDelete: Bool
    let title: String
    @ViewBuilder let editor: () -> Editor
    let delete: () -> Void

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $editing, content: editor)
            .confirmationDialog("Delete “\(title)”?", isPresented: $confirmsDelete, titleVisibility: .visible) {
                Button("Delete Playlist", role: .destructive, action: delete)
            } message: {
                Text("It's deleted from your YouTube Music account too, on every device.")
            }
    }
}
