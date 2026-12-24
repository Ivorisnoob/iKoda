import KodaCore
import SwiftUI

/// A playlist kept with friends: its songs with who added each, and everyone in it can add, move
/// and take out. Looks as the listener's own playlists do, with the people in it under its name.
struct SharedPlaylistView: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var showsPeople = false
    @State private var editsDetails = false
    @State private var draftName = ""
    @State private var draftSummary = ""
    @State private var query = ""
    @State private var palette = PaletteModel()
    @State private var work = FriendsWork()
    #if os(iOS)
    @State private var editMode: EditMode = .inactive
    #endif

    var body: some View {
        let model = app.friendsUI.playlist(id, friends)
        Group {
            if let playlist = friends.state.playlists.first(where: { $0.id == id }) {
                page(playlist, model)
                    .task(id: playlist.changed) { model.read() }
            } else if friends.access == .opening {
                placeholder
            } else {
                ContentUnavailableView("Not Shared With You Any More", systemImage: "music.note.list",
                                       description: Text("It was deleted, or you left it."))
            }
        }
        .task(id: model.songs.first?.artwork) { await palette.load(model.songs.first?.artwork) }
    }

    @ViewBuilder
    private func page(_ playlist: SharedPlaylist, _ model: SharedPlaylistModel) -> some View {
        #if os(iOS)
        if Platform.isMac { macPage(playlist, model) } else { list(playlist, model) }
        #else
        macPage(playlist, model)
        #endif
    }

    private var placeholder: some View {
        ScrollView {
            VStack(spacing: 14) {
                RoundedRectangle(cornerRadius: 16, style: .continuous).fill(.quaternary).frame(width: 232, height: 232)
                Text("A shared playlist").font(.scaled(.title2).bold()).loadingPlaceholder()
                SongListSkeleton()
            }
            .padding(.top, 8)
        }
    }

    // MARK: iPhone

    #if os(iOS)
    private func list(_ playlist: SharedPlaylist, _ model: SharedPlaylistModel) -> some View {
        List {
            Group {
                if editMode.isEditing { editableHeader(model) } else { header(playlist, model) }
                OfflineLine()
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 12, trailing: 20))
            if !model.isLoaded {
                if model.isUnreadable { unreadable(model) } else { SongListSkeleton(rows: max(3, min(8, playlist.songs))).listRowSeparator(.hidden).listRowInsets(EdgeInsets()) }
            } else if model.rows.isEmpty {
                empty.listRowSeparator(.hidden).listRowBackground(Color.clear)
            }
            songs(model)
        }
        .listStyle(.plain)
        .environment(\.editMode, $editMode)
        .searchable(text: $query, placement: .navigationBarDrawer, prompt: "Find in Playlist")
        .background { ArtworkGlow(palette: palette.palette) }
        .navigationBarTitleDisplayMode(.inline)
        .revealsTitle(name(playlist, model), after: 300)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button(editMode.isEditing ? "Done" : "Edit") { withAnimation { editMode = editMode.isEditing ? .inactive : .active } }
                    .fontWeight(editMode.isEditing ? .semibold : .regular)
                    .disabled(!model.isLoaded)
            }
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") { actions(playlist, model) }
            }
        }
        .onChange(of: editMode.isEditing) { _, editing in
            if editing {
                startDetails(model)
                query = ""
            } else {
                saveDetails(model)
            }
        }
        .onDisappear { if editMode.isEditing { saveDetails(model) } }
        .modifier(presentations(playlist, model))
    }

    @ViewBuilder
    private func songs(_ model: SharedPlaylistModel) -> some View {
        // While finding, places in the list no longer point into the playlist.
        let finding = !query.isEmpty
        let found = finding ? Set(LibrarySearch.songs(model.songs, matching: query).map(\.id)) : []
        let shown = finding ? model.rows.filter { found.contains($0.song.id) } : model.rows
        ForEach(shown) { row in
            SongRow(song: row.song, people: row.addedBy.map { .addedBy(friends.state.face($0)) }) { play(row, in: model) }
                .allowsHitTesting(!editMode.isEditing)
                .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 12))
                .listRowSeparator(.hidden)
                .swipeActions(edge: .leading) {
                    Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext([row.song]) }.tint(.indigo)
                }
        }
        .onDelete { offsets in
            // From the end: taking out the first of a song listed twice gives the second its id.
            for row in offsets.sorted(by: >).map({ shown[$0] }) { model.edit(.remove(row: row.id)) }
        }
        .onMove(perform: finding ? nil : { model.move(from: $0, to: $1) })
        if finding, shown.isEmpty {
            ContentUnavailableView.search(text: query).listRowSeparator(.hidden).listRowBackground(Color.clear)
        }
    }

    private func editableHeader(_ model: SharedPlaylistModel) -> some View {
        VStack(spacing: 14) {
            PlaylistMosaic(songs: model.songs, size: 232, cornerRadius: 16).shadow(color: .black.opacity(0.25), radius: 24, y: 12)
            TextField("Playlist Name", text: $draftName.clipped(to: FriendsText.playlistNameBytes))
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
    #endif

    private func header(_ playlist: SharedPlaylist, _ model: SharedPlaylistModel) -> some View {
        VStack(spacing: 14) {
            PlaylistMosaic(songs: model.songs, size: 232, cornerRadius: 16)
                .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
            VStack(spacing: 6) {
                Text(name(playlist, model)).font(.scaled(.title2).bold()).multilineTextAlignment(.center).lineLimit(3)
                peopleButton(playlist)
                Text(detail(playlist, model)).font(.scaled(.subheadline)).foregroundStyle(.secondary)
                if !model.summary.isEmpty {
                    Text(model.summary).font(.scaled(.footnote)).foregroundStyle(.secondary).multilineTextAlignment(.center)
                }
            }
            if !model.rows.isEmpty {
                PlayShuffleButtons(play: { player.play(model.songs) }, shuffle: { shuffle(model) }).padding(.top, 6)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: Mac

    private func macPage(_ playlist: SharedPlaylist, _ model: SharedPlaylistModel) -> some View {
        MacPage(spacing: 28) {
            MacCollectionHeader(kind: "Shared Playlist", title: name(playlist, model), byline: nil, detail: detail(playlist, model),
                                description: model.summary.isEmpty ? nil : model.summary, canPlay: !model.rows.isEmpty,
                                play: { player.play(model.songs) }, shuffle: { shuffle(model) }) { side in
                PlaylistMosaic(songs: model.songs, size: side, cornerRadius: 12)
            } actions: {
                peopleButton(playlist)
                MacMoreMenu { actions(playlist, model) }
            }
            OfflineLine().padding(.horizontal, MacMetrics.gutter)
            if !model.isLoaded {
                if model.isUnreadable { unreadable(model).frame(maxWidth: .infinity) } else { SongListSkeleton() }
            } else if model.rows.isEmpty {
                empty.frame(maxWidth: .infinity, minHeight: 280)
            } else {
                let rows = model.rows
                MacTrackList(songs: rows.map(\.song), play: { play(rows[$0], in: model) }, rowMenu: { index in
                    AnyView(Section {
                        Button("Move Up", systemImage: "arrow.up") { model.move(from: IndexSet(integer: index), to: index - 1) }.disabled(index == 0)
                        Button("Move Down", systemImage: "arrow.down") { model.move(from: IndexSet(integer: index), to: index + 2) }.disabled(index >= rows.count - 1)
                        Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive) { model.edit(.remove(row: rows[index].id)) }
                    })
                }, people: { rows[$0].addedBy.map { .addedBy(friends.state.face($0)) } }, move: { model.move(from: $0, to: $1) }, onDrag: { model.isDragged = $0 })
            }
        }
        .background { ArtworkGlow(palette: palette.palette) }
        .navigationTitle(name(playlist, model))
        .modifier(presentations(playlist, model))
    }

    // MARK: Both

    private func presentations(_ playlist: SharedPlaylist, _ model: SharedPlaylistModel) -> SharedPlaylistPresentations {
        SharedPlaylistPresentations(playlist: playlist, work: work, editsDetails: $editsDetails, name: $draftName, summary: $draftSummary,
                                    save: { saveDetails(model) }, left: { dismiss() })
    }

    /// Who is in it; opens the list of them.
    private func peopleButton(_ playlist: SharedPlaylist) -> some View {
        Button { showsPeople = true } label: {
            HStack(spacing: 8) {
                FacesStack(faces: friends.state.faces(of: playlist), size: 26, limit: 4, ring: .clear)
                Text(people(playlist)).font(.scaled(.subheadline).weight(.medium)).lineLimit(1)
                Image(systemName: "chevron.right").font(.scaled(.caption2).weight(.bold)).foregroundStyle(.secondary)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(people(playlist)). Show everyone in it")
        .accessibilityAddTraits(.isButton)
        .modifier(PeoplePresentation(isPresented: $showsPeople, id: id))
    }

    private func people(_ playlist: SharedPlaylist) -> String {
        let others = playlist.members.filter { $0 != friends.state.me.account }
        if others.isEmpty { return playlist.invited.isEmpty ? "Only you" : "Waiting for your friends" }
        if others.count == 1 { return "You and \(friends.state.faces(of: playlist).first { $0.id == others[0] }?.firstName ?? "a friend")" }
        return "You and \(others.count) others"
    }

    @ViewBuilder
    private func actions(_ playlist: SharedPlaylist, _ model: SharedPlaylistModel) -> some View {
        if !model.rows.isEmpty {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(model.songs) }
            Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue(model.songs) }
            Divider()
        }
        Button("People", systemImage: "person.2") { showsPeople = true }
        if playlist.isMine {
            Button("Invite Friends…", systemImage: "person.badge.plus") { app.friendsUI.present(.inviteToPlaylist(id)) }
        }
        if Platform.isMac {
            Button("Edit Details…", systemImage: "pencil") {
                startDetails(model)
                editsDetails = true
            }
            .disabled(!model.isLoaded)
        }
        Button("Save a Copy", systemImage: "square.on.square") {
            library.createPlaylist(named: name(playlist, model), songs: model.songs)
            app.friendsUI.say("Copied to your playlists")
        }
        .disabled(model.rows.isEmpty)
        Divider()
        SharedPlaylistWayOut(playlist: playlist)
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("No Songs Yet", systemImage: "music.note.list")
        } description: {
            Text(Platform.isMac ? "Right-click any song, choose Add to Playlist, and pick this one. Everyone here can."
                 : "Open any song's ••• menu, choose Add to Playlist, and pick this one. Everyone here can.")
        }
    }

    private func unreadable(_ model: SharedPlaylistModel) -> some View {
        ContentUnavailableView {
            Label("The Songs Couldn't Be Read", systemImage: "exclamationmark.triangle")
        } actions: {
            Button("Try Again") { model.read() }.buttonStyle(.glass)
        }
    }

    private func name(_ playlist: SharedPlaylist, _ model: SharedPlaylistModel) -> String { model.isLoaded ? model.name : playlist.name }

    private func detail(_ playlist: SharedPlaylist, _ model: SharedPlaylistModel) -> String {
        var parts = [countOfSongs(model.isLoaded ? model.rows.count : playlist.songs)]
        let minutes = Int(model.songs.compactMap(\.duration).reduce(0, +) / 60)
        if minutes > 0 { parts.append(minutes >= 60 ? "\(minutes / 60) hr \(minutes % 60) min" : "\(minutes) min") }
        return parts.joined(separator: " · ")
    }

    private func play(_ row: SharedPlaylistSongs.Row, in model: SharedPlaylistModel) {
        player.play(model.songs, startAt: model.rows.firstIndex { $0.id == row.id } ?? 0)
    }

    private func shuffle(_ model: SharedPlaylistModel) {
        guard !model.rows.isEmpty else { return }
        player.play(model.songs, startAt: Int.random(in: 0..<model.rows.count), shuffled: true)
    }

    private func startDetails(_ model: SharedPlaylistModel) {
        draftName = model.name
        draftSummary = model.summary
    }

    private func saveDetails(_ model: SharedPlaylistModel) {
        let name = draftName.trimmingCharacters(in: .whitespacesAndNewlines), summary = draftSummary.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name != model.name || summary != model.summary else { return }
        model.edit(.rename(name: name, summary: summary))
    }
}

/// Leaving, or deleting for everyone when it is this account's: asked for here, confirmed by the page.
private struct SharedPlaylistWayOut: View {
    let playlist: SharedPlaylist
    @Environment(AppModel.self) private var app

    var body: some View {
        if playlist.isMine {
            Button("Delete for Everyone…", systemImage: "trash", role: .destructive) { app.friendsUI.leaving = playlist.id }
        } else {
            Button("Leave Playlist…", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { app.friendsUI.leaving = playlist.id }
        }
    }
}

private struct SharedPlaylistPresentations: ViewModifier {
    let playlist: SharedPlaylist
    let work: FriendsWork
    @Binding var editsDetails: Bool
    @Binding var name: String
    @Binding var summary: String
    let save: () -> Void
    let left: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $editsDetails) {
                Details(name: $name, summary: $summary, save: save).appEnvironment(app)
            }
            .confirmationDialog(playlist.isMine ? "Delete “\(playlist.name)” for Everyone?" : "Leave “\(playlist.name)”?",
                                isPresented: Binding(get: { app.friendsUI.leaving == playlist.id }, set: { if !$0 { app.friendsUI.leaving = nil } }),
                                titleVisibility: .visible) {
                Button(playlist.isMine ? "Delete for Everyone" : "Leave Playlist", role: .destructive, action: leave)
            } message: {
                Text(playlist.isMine ? "It goes for everyone in it. Save a copy first to keep the songs."
                     : "You won't see it any more. To come back, you need to be invited again.")
            }
            .alert("That Didn't Work", isPresented: Binding(get: { work.problem != nil }, set: { if !$0 { work.problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(work.problem ?? "")
            }
    }

    private func leave() {
        let id = playlist.id, action = playlist.isMine ? "playlist_delete" : "playlist_leave"
        work.run("leave") { await friends.perform(action, ["playlist": id]) } then: { _, isLater in
            if isLater { app.friendsUI.say("It goes once you're back online", symbol: "clock.fill") }
            left()
        }
    }
}

/// The Mac's Edit Details, as its own playlists have.
private struct Details: View {
    @Binding var name: String
    @Binding var summary: String
    let save: () -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Edit Details").font(.scaled(.headline))
            Form {
                TextField("Name", text: $name.clipped(to: FriendsText.playlistNameBytes))
                TextField("Description", text: $summary, axis: .vertical).lineLimit(2...5)
            }
            Text("Everyone in the playlist sees these.").font(.scaled(.footnote)).foregroundStyle(.secondary)
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Button("Done") {
                    save()
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }
}

// MARK: - The people in it

/// A sheet on the iPhone, a popover on the Mac.
private struct PeoplePresentation: ViewModifier {
    @Binding var isPresented: Bool
    let id: String
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        if Platform.isMac {
            content.popover(isPresented: $isPresented, arrowEdge: .bottom) {
                SharedPlaylistPeople(id: id).frame(width: 320).frame(maxHeight: 420).appEnvironment(app)
            }
        } else {
            content.sheet(isPresented: $isPresented) {
                NavigationStack {
                    SharedPlaylistPeople(id: id)
                        .navigationTitle("People")
                        #if os(iOS)
                        .navigationBarTitleDisplayMode(.inline)
                        #endif
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done", systemImage: "checkmark") { isPresented = false } } }
                }
                .presentationDetents([.medium, .large])
                .appEnvironment(app)
            }
        }
    }
}

private struct SharedPlaylistPeople: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @Environment(\.dismiss) private var dismiss
    @State private var work = FriendsWork()
    @State private var removing: Face?

    var body: some View {
        if let playlist = friends.state.playlists.first(where: { $0.id == id }) {
            let faces = friends.state.faces(of: playlist)
            List {
                Section {
                    ForEach(faces) { face in row(face, in: playlist) }
                    ForEach(playlist.invited.filter { id in !faces.contains { $0.id == id } }, id: \.self) { id in
                        let face = friends.state.face(id)
                        HStack(spacing: 12) {
                            FriendPicture(face, size: 38).opacity(0.5)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(face.name).lineLimit(1)
                                Text("Invited").font(.scaled(.footnote)).foregroundStyle(.secondary)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    }
                    if playlist.isMine {
                        Button("Invite Friends…", systemImage: "person.badge.plus") {
                            dismiss()
                            app.friendsUI.present(.inviteToPlaylist(id))
                        }
                    }
                } footer: {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(playlist.isMine ? "Everyone here can add, move and remove songs. Only you decide who is in it."
                             : "Everyone here can add, move and remove songs.")
                        ProblemLine(text: work.problem)
                    }
                }
            }
            .confirmationDialog("Remove \(removing?.firstName ?? "Them") from the Playlist?", isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
                                titleVisibility: .visible, presenting: removing) { face in
                Button("Remove", role: .destructive) {
                    work.run(face.id) { await friends.perform("playlist_remove_member", ["playlist": id, "account_id": face.id]) }
                }
            } message: { _ in
                Text("The songs they added stay.")
            }
        } else {
            ContentUnavailableView("Not Shared With You Any More", systemImage: "music.note.list")
        }
    }

    private func row(_ face: Face, in playlist: SharedPlaylist) -> some View {
        let isMe = face.id == friends.state.me.account
        return HStack(spacing: 12) {
            FriendPicture(face, size: 38)
            VStack(alignment: .leading, spacing: 1) {
                Text(isMe ? "You" : face.name).lineLimit(1)
                if face.id == playlist.owner { Text("Made it").font(.scaled(.footnote)).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 4)
            if playlist.isMine, !isMe {
                if work.isOn(face.id) {
                    ProgressView().controlSize(.small)
                } else {
                    Button { removing = face } label: { Image(systemName: "minus.circle.fill").foregroundStyle(.secondary) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(face.name)")
                        .help("Remove from the Playlist")
                }
            }
        }
    }
}

// MARK: - Making one, and asking more people

/// A new shared playlist, empty or with the songs of one of the listener's own, which stays as it is.
struct NewSharedPlaylistView: View {
    @State var name: String
    @State var summary: String
    let songs: [Song]
    @State var chosen: Set<String>
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @Environment(\.dismiss) private var dismiss
    @State private var work = FriendsWork()

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 14) {
                        PlaylistMosaic(songs: songs, size: 64, cornerRadius: 10)
                        VStack(alignment: .leading, spacing: 4) {
                            TextField("Name", text: $name.clipped(to: FriendsText.playlistNameBytes), prompt: Text("Playlist Name"))
                                .labelsHidden()
                                .font(.scaled(.headline))
                            Text(songs.isEmpty ? "Starts empty" : countOfSongs(songs.count)).font(.scaled(.subheadline)).foregroundStyle(.secondary)
                        }
                    }
                    TextField("Description", text: $summary, prompt: Text("Description"), axis: .vertical).labelsHidden().lineLimit(1...4)
                    ProblemLine(text: work.problem)
                } footer: {
                    if !songs.isEmpty { Text("This makes a new playlist you all keep together. Yours stays as it is.") }
                }
                Section { FriendsPicker(chosen: $chosen) } header: { Text("Share With") } footer: {
                    Text("Everyone in it can add, move and remove songs.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle("New Shared Playlist")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: create) { WaitingLabel(title: "Create", isWaiting: work.isBusy) }
                        .disabled(chosen.isEmpty || work.isBusy || name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .frame(minWidth: Platform.isMac ? 460 : nil, minHeight: Platform.isMac ? 560 : nil)
    }

    private func create() {
        let invite = friends.state.friends.map(\.id).filter(chosen.contains)
        work.run("create") {
            await friends.perform("playlist_create", ["name": name.trimmingCharacters(in: .whitespacesAndNewlines),
                                                      "summary": summary.trimmingCharacters(in: .whitespacesAndNewlines),
                                                      "songs": SharedPlaylistSongs.json(songs), "invite": invite])
        } then: { answer, isLater in
            dismiss()
            if let id = answer.text("playlist"), !isLater {
                app.open(.sharedPlaylist(id))
            } else if isLater {
                app.friendsUI.say("Your friends get it once you're online", symbol: "clock.fill")
            }
        }
    }
}

struct InviteToPlaylistView: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<String> = []
    @State private var work = FriendsWork()

    var body: some View {
        let playlist = friends.state.playlists.first { $0.id == id }
        NavigationStack {
            Form {
                Section { FriendsPicker(chosen: $chosen, already: Set((playlist?.members ?? []) + (playlist?.invited ?? []))) } footer: {
                    ProblemLine(text: work.problem)
                }
            }
            .formStyle(.grouped)
            .navigationTitle("Invite Friends")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: invite) { WaitingLabel(title: "Invite", isWaiting: work.isBusy) }.disabled(chosen.isEmpty || work.isBusy)
                }
            }
        }
        .frame(minWidth: Platform.isMac ? 420 : nil, minHeight: Platform.isMac ? 460 : nil)
    }

    private func invite() {
        let to = friends.state.friends.filter { chosen.contains($0.id) }
        work.run("invite") { await friends.perform("playlist_invite", ["playlist": id, "invite": to.map(\.id)]) } then: { _, _ in
            app.friendsUI.say(to.count == 1 ? "Asked \(to[0].name.firstName)" : "Asked \(to.count) friends", symbol: "paperplane.fill")
            dismiss()
        }
    }
}
