import KodaCore
import PhotosUI
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// A playlist made on this phone: play it, find in it, reorder it, give it a photo, name and
/// description, or delete it.
struct UserPlaylistView: View {
    let id: UUID

    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var editingDetails = false
    @State private var draftName = ""
    @State private var draftSummary = ""
    @State private var photo: PhotosPickerItem?
    @State private var confirmDelete = false
    #if os(iOS)
    @State private var editMode: EditMode = .inactive
    /// The songs chosen while editing, for the bar along the bottom (`SongSelectionBar`).
    @State private var selection = Set<String>()
    #endif
    @State private var query = ""

    var body: some View {
        if let playlist = library.userPlaylist(id) {
            #if os(iOS)
            if Platform.isMac { macContent(playlist) } else { content(playlist) }
            #else
            macContent(playlist)
            #endif
        } else {
            ContentUnavailableView("Playlist Deleted", systemImage: "music.note.list")
        }
    }

#if os(iOS)
    private func content(_ playlist: UserPlaylist) -> some View {
        List(selection: $selection) {
            Group {
                if editMode.isEditing { editableHeader(playlist) } else { header(playlist) }
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 12, trailing: 20))

            // While finding, rows are the matches: offsets no longer point into the playlist, so
            // moving and deleting wait until the search is cleared.
            let finding = !query.isEmpty
            let shown = finding ? LibrarySearch.songs(playlist.songs, matching: query) : playlist.songs
            ForEach(shown) { song in
                SongRow(song: song) {
                    player.play(playlist.songs, startAt: playlist.songs.firstIndex { $0.id == song.id } ?? 0)
                }
                // While editing, a tap is the list's: it selects the row.
                .allowsHitTesting(!editMode.isEditing)
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 12))
                .listRowSeparator(.hidden)
                .swipeActions(edge: .leading) {
                    Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([song]) }
                        .tint(.indigo)
                }
            }
            .onDelete(perform: finding ? nil : { library.removeSongs(atOffsets: $0, fromPlaylist: id) })
            .onMove(perform: finding ? nil : { library.moveSongs(fromOffsets: $0, toOffset: $1, inPlaylist: id) })

            if finding, shown.isEmpty {
                ContentUnavailableView.search(text: query)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }

            if playlist.songs.isEmpty {
                ContentUnavailableView {
                    Label("No Songs Yet", systemImage: "music.note.list")
                } description: {
                    Text("Long-press any song, or open its ••• menu, and choose Add to Playlist.")
                } actions: {
                    Button("Find Music") {
                        app.selectedTab = .search
                    }
                    .buttonStyle(.glass)
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
        }
        .listStyle(.plain)
        .modifier(SongSelectionBar(selection: $selection, editMode: $editMode, songs: playlist.songs,
                                   removal: .init(title: "Remove from Playlist", systemImage: "minus.circle") { songs in
            let chosen = Set(songs.map(\.id))
            let offsets = IndexSet(playlist.songs.indices.filter { chosen.contains(playlist.songs[$0].id) })
            library.removeSongs(atOffsets: offsets, fromPlaylist: id)
        }))
        // However editing starts or ends (the button, an action in the bar, the system's own
        // two-finger select), the fields start from the playlist and what was typed is kept.
        .onChange(of: editMode.isEditing) { _, editing in
            if editing {
                draftName = playlist.name
                draftSummary = playlist.summary ?? ""
                query = ""
            } else {
                saveDetails()
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer, prompt: "Find in Playlist")
        .background { PlaylistGlow(songs: playlist.songs) }
        .navigationBarTitleDisplayMode(.inline)
        .revealsTitle(playlist.name, after: 300)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(editMode.isEditing ? "Done" : "Edit") {
                    withAnimation { editMode = editMode.isEditing ? .inactive : .active }
                }
                .fontWeight(editMode.isEditing ? .semibold : .regular)
            }
            if !playlist.songs.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    DownloadButton(songs: playlist.songs)
                }
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") {
                    if !playlist.songs.isEmpty {
                        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(playlist.songs) }
                        Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue(playlist.songs) }
                    }
                    KeepOfflineToggle(key: OfflineKeeper.key(own: playlist.id))
                    PinMenuItem(pin: .userPlaylist(playlist.id))
                    MakeSharedButton(playlist: playlist)
                    Button("Delete Playlist", systemImage: "trash", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task { await setPhoto(from: item) }
        }
        // Leaving mid-edit keeps what was typed, as Done would.
        .onDisappear { if editMode.isEditing { saveDetails() } }
        .confirmationDialog("Delete “\(playlist.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) {
                dismiss()
                library.deletePlaylist(id)
            }
        } message: {
            Text("The songs stay wherever else you saved them.")
        }
    }
#endif

    /// The Mac's playlist page: the mosaic beside the name, songs in columns, and each song's
    /// menu able to move it or take it out, where the phone drags and swipes.
    private func macContent(_ playlist: UserPlaylist) -> some View {
        MacPage(spacing: 28) {
            MacCollectionHeader(
                kind: "Your Playlist",
                title: playlist.name,
                byline: nil,
                detail: detail(playlist),
                description: playlist.summary,
                canPlay: !playlist.songs.isEmpty,
                play: { player.play(playlist.songs) },
                shuffle: { player.play(playlist.songs, startAt: Int.random(in: 0..<max(playlist.songs.count, 1)), shuffled: true) }
            ) { side in
                PlaylistCover(playlist: playlist, size: side, cornerRadius: 12)
            } actions: {
                if !playlist.songs.isEmpty {
                    DownloadButton(songs: playlist.songs)
                        .buttonStyle(MacIconButtonStyle())
                }
                MacMoreMenu {
                    if !playlist.songs.isEmpty {
                        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(playlist.songs) }
                        Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue(playlist.songs) }
                        Divider()
                    }
                    KeepOfflineToggle(key: OfflineKeeper.key(own: playlist.id))
                    PinMenuItem(pin: .userPlaylist(playlist.id))
                    MakeSharedButton(playlist: playlist)
                    Button("Edit Details…", systemImage: "pencil") { editingDetails = true }
                    Button("Delete Playlist…", systemImage: "trash", role: .destructive) { confirmDelete = true }
                }
            }
            if playlist.songs.isEmpty {
                ContentUnavailableView {
                    Label("No Songs Yet", systemImage: "music.note.list")
                } description: {
                    Text("Right-click any song, or open its ••• menu, and choose Add to Playlist.")
                }
                .frame(maxWidth: .infinity, minHeight: 280)
            } else {
                MacTrackList(songs: playlist.songs, play: { player.play(playlist.songs, startAt: $0) }, rowMenu: { index in
                    AnyView(Section {
                        Button("Move Up", systemImage: "arrow.up") {
                            library.moveSongs(fromOffsets: IndexSet(integer: index), toOffset: index - 1, inPlaylist: id)
                        }
                        .disabled(index == 0)
                        Button("Move Down", systemImage: "arrow.down") {
                            library.moveSongs(fromOffsets: IndexSet(integer: index), toOffset: index + 2, inPlaylist: id)
                        }
                        .disabled(index >= playlist.songs.count - 1)
                        Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive) {
                            library.removeSongs(atOffsets: IndexSet(integer: index), fromPlaylist: id)
                        }
                    })
                })
            }
        }
        .background { PlaylistGlow(songs: playlist.songs) }
        .navigationTitle(playlist.name)
        .sheet(isPresented: $editingDetails) {
            MacPlaylistDetailsSheet(playlist: playlist).appEnvironment(app)
        }
        .confirmationDialog("Delete “\(playlist.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) { library.deletePlaylist(id) }
        } message: {
            Text("The songs stay wherever else you saved them.")
        }
    }

    private func header(_ playlist: UserPlaylist) -> some View {
        VStack(spacing: 14) {
            PlaylistCover(playlist: playlist, size: 232, cornerRadius: 16)
                .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
            VStack(spacing: 4) {
                Text(playlist.name)
                    .font(.scaled(.title2).bold())
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                Text(detail(playlist))
                    .font(.scaled(.subheadline))
                    .foregroundStyle(.secondary)
                if let summary = playlist.summary {
                    Text(summary)
                        .font(.scaled(.footnote))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.top, 4)
                }
            }
            if !playlist.songs.isEmpty {
                PlayShuffleButtons(play: { player.play(playlist.songs) }, shuffle: {
                    player.play(playlist.songs, startAt: Int.random(in: 0..<playlist.songs.count), shuffled: true)
                })
                .padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity)
    }

    /// The header while editing, as Music's: the cover opens a menu to choose or remove a photo,
    /// and the name and description become fields. Saved with Done.
    private func editableHeader(_ playlist: UserPlaylist) -> some View {
        VStack(spacing: 14) {
            Menu {
                PhotosPicker(playlist.hasCover ? "Choose Another Photo" : "Choose Photo", selection: $photo, matching: .images)
                if playlist.hasCover {
                    Button("Remove Photo", systemImage: "trash", role: .destructive) { library.setPlaylistCover(nil, for: id) }
                }
            } label: {
                PlaylistCover(playlist: playlist, size: 232, cornerRadius: 16)
                    .overlay {
                        Image(systemName: "camera.fill")
                            .font(.scaled(.title2))
                            .foregroundStyle(.white)
                            .frame(width: 64, height: 64)
                            .glassEffect(.regular.interactive(), in: .circle)
                    }
                    .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
            }
            .accessibilityLabel("Playlist Photo")
            TextField("Playlist Name", text: $draftName)
                .font(.scaled(.title2).bold())
                .multilineTextAlignment(.center)
                .submitLabel(.done)
            TextField("Description", text: $draftSummary, axis: .vertical)
                .font(.scaled(.subheadline))
                .multilineTextAlignment(.center)
                .lineLimit(1...5)
        }
        .frame(maxWidth: .infinity)
    }

    private func saveDetails() {
        library.renamePlaylist(id, to: draftName)
        library.setPlaylistSummary(id, to: draftSummary)
    }

    private func setPhoto(from item: PhotosPickerItem) async {
        defer { photo = nil }
        guard let data = try? await item.loadTransferable(type: Data.self) else { return }
        let jpeg = await Task.detached { PlaylistCoverImages.squareJPEG(data) }.value
        if let jpeg { library.setPlaylistCover(jpeg, for: id) }
    }

    private func detail(_ playlist: UserPlaylist) -> String {
        var parts = ["Made by \(app.roster.active.displayName)"]
        parts.append(playlist.songs.count == 1 ? "1 song" : "\(playlist.songs.count) songs")
        let minutes = Int(playlist.duration / 60)
        if minutes > 0 { parts.append(minutes >= 60 ? "\(minutes / 60) hr \(minutes % 60) min" : "\(minutes) min") }
        return parts.joined(separator: " · ")
    }
}

/// A playlist's cover: the first four distinct covers in a grid, one when there are fewer, a gradient when there are none.
struct PlaylistMosaic: View {
    let songs: [Song]
    var size: CGFloat
    var cornerRadius: CGFloat = 10

    private var covers: [Artwork] {
        var seen = Set<URL>()
        return songs.compactMap(\.artwork).filter { seen.insert($0.url(pixels: 120)).inserted }.prefix(4).map { $0 }
    }

    var body: some View {
        let covers = covers
        ZStack {
            if covers.count >= 4 {
                let half = size / 2
                VStack(spacing: 0) {
                    HStack(spacing: 0) {
                        ArtworkView(artwork: covers[0], size: half, cornerRadius: 0)
                        ArtworkView(artwork: covers[1], size: half, cornerRadius: 0)
                    }
                    HStack(spacing: 0) {
                        ArtworkView(artwork: covers[2], size: half, cornerRadius: 0)
                        ArtworkView(artwork: covers[3], size: half, cornerRadius: 0)
                    }
                }
            } else if let first = covers.first {
                ArtworkView(artwork: first, size: size, cornerRadius: 0)
            } else {
                LinearGradient(colors: [Color.accentColor.opacity(0.85), Color.accentColor.opacity(0.35)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                Image(systemName: "music.note.list")
                    .font(.scaledSystem(size: size * 0.32, weight: .medium))
                    .foregroundStyle(.white.opacity(0.9))
            }
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(.primary.opacity(0.06), lineWidth: 0.5))
    }
}

/// One of the listener's playlists drawn as its photo when they chose one, else its mosaic.
struct PlaylistCover: View {
    let playlist: UserPlaylist
    var size: CGFloat
    var cornerRadius: CGFloat = 10
    @Environment(Library.self) private var library

    var body: some View {
        if playlist.hasCover, let image = PlaylistCoverImages.image(for: playlist, in: library) {
            Color.clear
                .frame(width: size, height: size)
                .overlay { Image(platformImage: image).resizable().scaledToFill() }
                .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: cornerRadius, style: .continuous).strokeBorder(.primary.opacity(0.06), lineWidth: 0.5))
        } else {
            PlaylistMosaic(songs: playlist.songs, size: size, cornerRadius: cornerRadius)
        }
    }
}

/// Playlist photos, read once each and kept by playlist and photo version, so a new photo is
/// never shown as the old one.
@MainActor
enum PlaylistCoverImages {
    private static var cache: [String: PlatformImage] = [:]

    static func image(for playlist: UserPlaylist, in library: Library) -> PlatformImage? {
        let key = "\(playlist.id)-\(playlist.coverVersion)"
        if let hit = cache[key] { return hit }
        guard let file = library.playlistCoverFile(playlist.id),
              let image = (try? Data(contentsOf: file)).flatMap(PlatformImage.init(data:)) else { return nil }
        cache[key] = image
        return image
    }

    /// A picked photo cropped to a square 1024 pixels wide, as JPEG; nil if it isn't an image.
    nonisolated static func squareJPEG(_ data: Data) -> Data? {
        PlatformImages.squareJPEG(data, maxSide: 1024)
    }
}

/// The colour of the playlist's first cover behind its header, as album pages have.
private struct PlaylistGlow: View {
    let songs: [Song]
    @State private var palette = PaletteModel()

    var body: some View {
        ArtworkGlow(palette: palette.palette)
            .task(id: songs.first?.artwork) { await palette.load(songs.first?.artwork) }
    }
}

/// The playlists some songs are in, as a checklist (issue #11): tick a playlist to add them, untick
/// it to take them out, as many as wanted before Done. Koda's own playlists change at once; signed
/// in, the account's own YouTube Music playlists follow, each change sent as it's made.
struct AddToPlaylistSheet: View {
    let target: AppModel.PlaylistTarget

    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(CloudFriends.self) private var friends
    @Environment(\.dismiss) private var dismiss
    @State private var naming = false
    @State private var draftName = ""
    @State private var changed = 0
    @State private var refused = 0
    /// The account's playlists; nil while they load, empty when there are none or they couldn't be read.
    @State private var accountPlaylists: [EditablePlaylist]?
    /// Account playlists with a change on its way.
    @State private var sending: Set<String> = []

    private var songIDs: Set<String> { Set(target.songs.map(\.id)) }
    private var signedIn: Bool { app.roster.active.isSignedIn && !app.roster.active.isExpired }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Button {
                        draftName = ""
                        naming = true
                    } label: {
                        HStack(spacing: 14) {
                            Image(systemName: "plus")
                                .font(.scaled(.title3).weight(.semibold))
                                .foregroundStyle(Color.accentColor)
                                .frame(width: 52, height: 52)
                                .background(.quaternary, in: .rect(cornerRadius: 8, style: .continuous))
                            Text("New Playlist").font(.scaled(.body).weight(.medium))
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                if !library.userPlaylists.isEmpty {
                    Section(signedIn ? "In Koda" : "Your Playlists") {
                        ForEach(library.userPlaylists) { playlist in
                            kodaRow(playlist)
                        }
                    }
                }
                if !friends.state.playlists.isEmpty {
                    Section("Shared with Friends") {
                        ForEach(friends.state.playlists) { SharedPlaylistCheckRow(playlist: $0, songs: target.songs) }
                    }
                }
                if signedIn { accountSection }
            }
            .navigationTitle(target.songs.count == 1 ? "Add to Playlist" : "Add \(target.songs.count) Songs")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
            .alert("New Playlist", isPresented: $naming) {
                TextField("Name", text: $draftName)
                Button("Cancel", role: .cancel) {}
                Button("Create") {
                    changed += 1
                    library.createPlaylist(named: draftName, songs: target.songs)
                    dismiss()
                }
            } message: {
                Text(target.songs.count == 1 ? "“\(target.songs[0].title)” will be its first song." : "These \(target.songs.count) songs will be its first.")
            }
        }
        .task {
            guard signedIn else { return }
            accountPlaylists = await app.accountPlaylists(holding: target.songs) ?? []
        }
        .presentationDetents([.medium, .large])
        .sensoryFeedback(.selection, trigger: changed)
        .sensoryFeedback(.error, trigger: refused)
        #if os(macOS)
        .frame(minWidth: 380, idealWidth: 420, minHeight: 440, idealHeight: 520)
        #endif
    }

    // MARK: Koda's playlists

    private func kodaRow(_ playlist: UserPlaylist) -> some View {
        let held = songIDs.intersection(playlist.songs.map(\.id)).count
        let state = MembershipMark.State(held: held, of: songIDs.count)
        return Button {
            changed += 1
            if state == .all {
                library.remove(target.songs, fromPlaylist: playlist.id)
            } else {
                library.add(target.songs, toPlaylist: playlist.id)
            }
        } label: {
            HStack(spacing: 14) {
                PlaylistCover(playlist: playlist, size: 52, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.name).font(.scaled(.body).weight(.medium)).lineLimit(1)
                    Text([playlist.songs.count == 1 ? "1 song" : "\(playlist.songs.count) songs",
                          state == .some ? "\(held) of these in it" : nil]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.scaled(.subheadline)).foregroundStyle(.secondary)
                }
                Spacer()
                MembershipMark(state: state)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(state == .all ? .isSelected : [])
    }

    // MARK: The account's playlists

    @ViewBuilder
    private var accountSection: some View {
        Section {
            if let accountPlaylists {
                ForEach(accountPlaylists) { accountRow($0) }
            } else {
                ForEach(0..<3, id: \.self) { _ in
                    accountRow(EditablePlaylist(id: "", title: "Playlist name", containsSongs: false))
                }
                .loadingPlaceholder()
            }
        } header: {
            Text("On YouTube Music")
        } footer: {
            if accountPlaylists?.isEmpty == true {
                Text("No playlists of your own on YouTube Music, or they couldn't be read just now.")
            } else {
                Text("Changes go straight to your YouTube Music account.")
            }
        }
    }

    private func accountRow(_ playlist: EditablePlaylist) -> some View {
        let state: MembershipMark.State? = playlist.containsSongs.map { $0 ? .all : .none }
        let artwork = library.playlists.first { $0.id == playlist.id }?.artwork
        return Button {
            toggle(playlist)
        } label: {
            HStack(spacing: 14) {
                Color.clear
                    .frame(width: 52, height: 52)
                    .overlay {
                        if let artwork {
                            ArtworkView(artwork: artwork, size: 52, cornerRadius: 8)
                        } else {
                            Image(systemName: "music.note.list")
                                .font(.scaled(.title3))
                                .foregroundStyle(.secondary)
                                .frame(width: 52, height: 52)
                                .background(.quaternary, in: .rect(cornerRadius: 8, style: .continuous))
                        }
                    }
                Text(playlist.title).font(.scaled(.body).weight(.medium)).lineLimit(1)
                Spacer()
                if sending.contains(playlist.id) {
                    ProgressView().controlSize(.small).frame(width: 24, height: 24)
                } else {
                    MembershipMark(state: state ?? .none)
                }
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(sending.contains(playlist.id))
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(state == .all ? .isSelected : [])
    }

    /// Ticked (or, where YouTube didn't say, not known to be) → added; ticked → taken out.
    private func toggle(_ playlist: EditablePlaylist) {
        guard !sending.contains(playlist.id) else { return }
        let adding = playlist.containsSongs != true
        sending.insert(playlist.id)
        changed += 1
        Task {
            let sent = await app.setSongs(target.songs, inAccountPlaylist: playlist.id, adding)
            sending.remove(playlist.id)
            if sent, let index = accountPlaylists?.firstIndex(where: { $0.id == playlist.id }) {
                accountPlaylists?[index].containsSongs = adding
            } else if !sent {
                refused += 1
            }
        }
    }
}

/// The tick at a row's end: filled when the playlist holds all the songs, a dash for some, an
/// empty ring for none, as the system's selection circles are drawn.
struct MembershipMark: View {
    enum State {
        case none, some, all

        init(held: Int, of count: Int) {
            self = held == 0 ? .none : held >= count ? .all : .some
        }
    }

    let state: State

    private var symbol: String {
        switch state {
        case .none: "circle"
        case .some: "minus.circle.fill"
        case .all: "checkmark.circle.fill"
        }
    }

    var body: some View {
        Image(systemName: symbol)
        .font(.scaled(.title2))
        .foregroundStyle(state == .none ? AnyShapeStyle(.tertiary) : AnyShapeStyle(Color.accentColor))
        .contentTransition(.symbolEffect(.replace))
        .animation(.snappy, value: state)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Shows the playlist picker when `AppModel.playlistTarget` is set and this screen is the one on top.
    func playlistPicker(whenOnTop isOnTop: Bool) -> some View {
        modifier(PlaylistPickerModifier(isOnTop: isOnTop))
    }
}

private struct PlaylistPickerModifier: ViewModifier {
    let isOnTop: Bool
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.sheet(item: Binding(
            get: { isOnTop ? app.playlistTarget : nil },
            set: { if isOnTop { app.playlistTarget = $0 } })) { target in
            Group {
                if Platform.isMac, target.onlyNew { MacNewPlaylistSheet(target: target) } else { AddToPlaylistSheet(target: target) }
            }
            .appEnvironment(app)
        }
    }
}

/// "Add to Playlist" in a song's or a collection's menu. On the Mac it is a submenu, as Music's
/// is: New Playlist… first, then each of Koda's playlists ticked when it holds the songs (choosing
/// a ticked one takes them out), and Choose Playlists… for the checklist with the account's own.
/// On the iPhone it opens the checklist.
struct AddToPlaylistMenu: View {
    let songs: [Song]
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(CloudFriends.self) private var friends

    var body: some View {
        if Platform.isMac {
            Menu("Add to Playlist", systemImage: "text.badge.plus") {
                Button("New Playlist…", systemImage: "plus") { app.newPlaylist(with: songs) }
                if !library.userPlaylists.isEmpty {
                    Divider()
                    ForEach(library.userPlaylists) { playlist in
                        let containsAll = Set(songs.map(\.id)).isSubset(of: Set(playlist.songs.map(\.id)))
                        Toggle(playlist.name, isOn: Binding(
                            get: { containsAll },
                            set: { isIn in
                                if isIn { library.add(songs, toPlaylist: playlist.id) } else { library.remove(songs, fromPlaylist: playlist.id) }
                            }))
                    }
                }
                if !friends.state.playlists.isEmpty {
                    Section("Shared with Friends") {
                        ForEach(friends.state.playlists) { playlist in
                            Button(playlist.name, systemImage: "person.2") {
                                let shared = app.friendsUI.playlist(playlist.id, friends)
                                let isIn = Set(songs.map(\.id)).isSubset(of: shared.songIDs)
                                if !isIn { shared.add(songs) }
                                app.friendsUI.say(isIn ? "Already in “\(playlist.name)”" : "Added to “\(playlist.name)”")
                            }
                        }
                    }
                }
                Divider()
                Button("Choose Playlists…", systemImage: "checklist") { app.addToPlaylist(songs) }
            }
        } else {
            Button("Add to Playlist…", systemImage: "text.badge.plus") { app.addToPlaylist(songs) }
        }
    }
}

/// A new playlist from songs on the Mac: a small sheet asking only for its name.
struct MacNewPlaylistSheet: View {
    let target: AppModel.PlaylistTarget
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 14) {
                PlaylistMosaic(songs: target.songs, size: 64, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text("New Playlist").font(.scaled(.headline))
                    Text(target.songs.count == 1 ? "With “\(target.songs[0].title)”" : "With these \(target.songs.count) songs")
                        .font(.scaled(.callout))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit(create)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Create Playlist", action: create)
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 400)
        .onAppear {
            name = "Playlist \(library.userPlaylists.count + 1)"
            focused = true
        }
    }

    private func create() {
        let trimmed = name.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { return }
        let playlist = library.createPlaylist(named: trimmed, songs: target.songs)
        dismiss()
        app.requestedMacSection = .userPlaylist(playlist.id)
    }
}

/// The Mac's Edit Details sheet: the photo with Choose and Remove beside it, then the name and
/// description, saved with Done.
struct MacPlaylistDetailsSheet: View {
    let playlist: UserPlaylist
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var summary = ""
    @State private var photo: PhotosPickerItem?

    private var current: UserPlaylist { library.userPlaylist(playlist.id) ?? playlist }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .top, spacing: 18) {
                PlaylistCover(playlist: current, size: 120, cornerRadius: 10)
                VStack(alignment: .leading, spacing: 8) {
                    Text("Edit Details").font(.scaled(.headline))
                    PhotosPicker(current.hasCover ? "Choose Another Photo…" : "Choose Photo…", selection: $photo, matching: .images)
                    if current.hasCover {
                        Button("Remove Photo", role: .destructive) { library.setPlaylistCover(nil, for: playlist.id) }
                    }
                }
            }
            Form {
                TextField("Name", text: $name)
                TextField("Description", text: $summary, axis: .vertical)
                    .lineLimit(3...6)
            }
            .formStyle(.columns)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Done") {
                    library.renamePlaylist(playlist.id, to: name)
                    library.setPlaylistSummary(playlist.id, to: summary)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
        .onAppear {
            name = playlist.name
            summary = playlist.summary ?? ""
        }
        .onChange(of: photo) { _, item in
            guard let item else { return }
            Task {
                defer { photo = nil }
                guard let data = try? await item.loadTransferable(type: Data.self) else { return }
                let jpeg = await Task.detached { PlaylistCoverImages.squareJPEG(data) }.value
                if let jpeg { library.setPlaylistCover(jpeg, for: playlist.id) }
            }
        }
    }
}
