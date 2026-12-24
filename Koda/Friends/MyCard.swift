import KodaCore
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The account's card, as its friends see it: changed in place, and kept as it is typed, so
/// there is no Save to forget.
struct MyCardView: View {
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @State private var name = ""
    @State private var bio = ""
    @State private var isLoaded = false
    /// The name and the words as the card last had them: only what is typed here goes out, not
    /// what another device changed meanwhile.
    @State private var kept = ["", ""]
    @State private var photo: PhotosPickerItem?
    @State private var picksPhoto = false
    @State private var picksFile = false
    @State private var picksSong = false
    @State private var pictureProblem: String?
    @State private var isDropTarget = false
    @State private var problem: String?

    private var me: FriendProfile { friends.state.me }

    var body: some View {
        Group {
            switch friends.access {
            case .open: form
            case .opening: ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .noAccount, .unavailable: FriendsView()
            }
        }
        .navigationTitle("Your Card")
    }

    private var form: some View {
        Form {
            Section {
                preview
            } footer: {
                Text("Your friends see this, and anyone you ask to be one. The server can't read it.")
                    .frame(maxWidth: .infinity, alignment: .center)
                    .multilineTextAlignment(.center)
            }
            Section {
                TextField("Name", text: $name.clipped(to: FriendsText.nameBytes), prompt: Text("What friends call you"))
                    #if os(iOS)
                    .textContentType(.name)
                    #endif
                HStack(alignment: .firstTextBaseline) {
                    TextField("About You", text: $bio.clipped(to: FriendsText.bioBytes), prompt: Text("A few words about you"), axis: .vertical)
                        .lineLimit(1...4)
                    BytesLeft(text: bio, limit: FriendsText.bioBytes)
                }
                ProblemLine(text: problem)
            }
            UsernameSection()
            Section("Favourite Song") {
                if let favourite = me.favourite {
                    HStack(spacing: 12) {
                        ItemArtwork(item: favourite, size: 44)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(favourite.title).lineLimit(1)
                            Text(favourite.artist).font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Button { set(["favourite": NSNull()]) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove Favourite Song")
                    }
                }
                Button(me.favourite == nil ? "Choose a Song…" : "Choose Another…") { picksSong = true }
            }
            Section {
                NavigationLink(value: Route.friendsPrivacy) {
                    LabeledContent {
                        Text(sharingLine)
                    } label: {
                        Label("Who Sees What You Play", systemImage: "eye")
                    }
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: Platform.isMac ? 640 : nil)
        .frame(maxWidth: .infinity)
        .onAppear(perform: load)
        // Said once the typing rests, and whatever is left when the page goes.
        .task(id: [name, bio]) {
            try? await Task.sleep(for: .seconds(1.2))
            if !Task.isCancelled { await save() }
        }
        .onDisappear { Task { await save() } }
        .onChange(of: [me.name, me.bio]) { _, now in
            if name == kept[0] { name = now[0] }
            if bio == kept[1] { bio = now[1] }
            kept = now
        }
        .photosPicker(isPresented: $picksPhoto, selection: $photo, matching: .images)
        .onChange(of: photo) { _, picked in
            guard let picked else { return }
            Task {
                use(try? await picked.loadTransferable(type: Data.self))
                photo = nil
            }
        }
        .fileImporter(isPresented: $picksFile, allowedContentTypes: [.image]) { result in
            guard case .success(let url) = result else { return }
            let opened = url.startAccessingSecurityScopedResource()
            defer { if opened { url.stopAccessingSecurityScopedResource() } }
            use(try? Data(contentsOf: url))
        }
        .sheet(isPresented: $picksSong) {
            NavigationStack {
                SongPicker(title: "Favourite Song") { item in
                    set(["favourite": item.json])
                    picksSong = false
                }
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { picksSong = false } } }
            }
            .frame(minWidth: Platform.isMac ? 460 : nil, minHeight: Platform.isMac ? 560 : nil)
            .appEnvironment(app)
        }
    }

    private var sharingLine: String {
        if !app.settings.savesListeningHistory { return "Paused" }
        if me.isHidden { return "Hidden" }
        let count = friends.state.friends.count(where: \.isSharing)
        return count == 0 ? "Nobody" : count == 1 ? "1 friend" : "\(count) friends"
    }

    // MARK: Preview

    /// Their page's top in small, as it is typed.
    private var preview: some View {
        let face = Face(id: me.account, name: name, picture: me.picture)
        return VStack(spacing: 10) {
            Menu { pictureItems } label: {
                FriendPicture(face, size: 112)
                    .overlay { if isDropTarget { Circle().strokeBorder(.tint, lineWidth: 4) } }
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(.tint, in: .circle)
                            .overlay(Circle().strokeBorder(Color.platformBackground, lineWidth: 3))
                    }
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Change Your Picture")
            .dropDestination(for: DroppedImage.self) { dropped, _ in
                use(dropped.first?.data)
                return !dropped.isEmpty
            } isTargeted: { isDropTarget = $0 }
            VStack(spacing: 3) {
                Text(name.isEmpty ? "Your Name" : name)
                    .font(.scaled(.title2).bold())
                    .foregroundStyle(name.isEmpty ? .tertiary : .primary)
                if let username = me.username { Text("@\(username)").font(.scaled(.subheadline)).foregroundStyle(.secondary) }
                if !bio.isEmpty {
                    Text(bio).font(.scaled(.body)).padding(.top, 4).fixedSize(horizontal: false, vertical: true)
                }
                if let favourite = me.favourite {
                    Label("\(favourite.title) · \(favourite.artist)", systemImage: "heart.fill")
                        .font(.scaled(.footnote))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .padding(.top, 4)
                }
            }
            .multilineTextAlignment(.center)
            .accessibilityElement(children: .combine)
            ProblemLine(text: pictureProblem)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var pictureItems: some View {
        Button("Choose from Photos…", systemImage: "photo.on.rectangle") { picksPhoto = true }
        Button("Choose a File…", systemImage: "folder") { picksFile = true }
        if app.profilePhotos.photo(for: app.roster.active) != nil {
            Button("Use Your Profile's Picture", systemImage: "person.crop.circle") {
                use(try? Data(contentsOf: app.roster.photoFile(for: app.roster.activeID)))
            }
        }
        if me.picture != nil {
            Divider()
            Button("Remove Picture", systemImage: "trash", role: .destructive) { set(["picture": NSNull()]) }
        }
    }

    // MARK: Changing it

    private func load() {
        guard !isLoaded else { return }
        isLoaded = true
        // Before there is a card, the profile's name is a good first word.
        name = me.name.isEmpty ? app.roster.active.name : me.name
        bio = me.bio
        kept = [me.name, me.bio]
    }

    private func save() async {
        guard isLoaded, friends.isOpen else { return }
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines), bio = bio.trimmingCharacters(in: .whitespacesAndNewlines)
        guard name != kept[0] || bio != kept[1] else { return }
        kept = [name, bio]
        problem = await friends.perform("set_profile", ["name": name, "bio": bio]).problem?.message
        // Refused: still to be said, once it is something else or the page goes.
        if problem != nil { kept = [me.name, me.bio] }
    }

    private func set(_ params: [String: Any]) {
        friends.send("set_profile", params)
    }

    private func use(_ data: Data?) {
        guard let data else { return pictureProblem = "That picture couldn't be used. Try another one." }
        Task {
            let small = await Task.detached { FriendPicture.jpeg(from: data) }.value
            guard let small else { return pictureProblem = "That picture couldn't be used. Try another one." }
            pictureProblem = nil
            set(["picture": small.base64EncodedString()])
        }
    }
}

/// A picture dropped from Photos, a web page or the Finder.
private struct DroppedImage: Transferable {
    let data: Data

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(importedContentType: .image) { DroppedImage(data: $0) }
    }
}

extension FriendPicture {
    /// A picture cropped to its middle square, small enough to travel with the card: 256 pixels,
    /// and less sharp before it gets smaller.
    nonisolated static func jpeg(from data: Data) -> Data? {
        for side in [FriendsText.pictureSide, 208, 160, 112] {
            for quality in [0.85, 0.7, 0.55] {
                guard let jpeg = PlatformImages.squareJPEG(data, maxSide: side, quality: quality) else { return nil }
                if jpeg.count <= FriendsText.pictureBytes { return jpeg }
            }
        }
        return nil
    }
}

// MARK: - Username

/// The @name others find this account by: checked as it is typed, taken with a button.
private struct UsernameSection: View {
    @Environment(CloudFriends.self) private var friends
    @State private var draft = ""
    @State private var isEditing = false
    /// What is wrong with it as typed; nil when it could be taken.
    @State private var hint: String?
    @State private var isGood = false
    @State private var work = FriendsWork()
    @State private var isGivingUp = false
    @FocusState private var isFocused: Bool

    var body: some View {
        let current = friends.state.me.username
        Section {
            if let current, !isEditing {
                LabeledContent("Username", value: "@\(current)")
                    .textSelection(.enabled)
                Button("Change…") {
                    draft = current
                    isEditing = true
                    isFocused = true
                }
                Button("Give It Up…", role: .destructive) { isGivingUp = true }
            } else {
                HStack(spacing: 2) {
                    Text("@").foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Username", text: $draft, prompt: Text("yourname"))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.asciiCapable)
                        #endif
                        .labelsHidden()
                        .focused($isFocused)
                        .onSubmit(take)
                    if isGood {
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).accessibilityLabel("This name works")
                    }
                    Button(action: take) { WaitingLabel(title: "Take It", isWaiting: work.isBusy) }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                        .controlSize(.small)
                        .disabled(!isGood || work.isBusy)
                }
                if isEditing { Button("Keep @\(current ?? "")") { isEditing = false } }
            }
            ProblemLine(text: work.problem)
        } header: {
            Text("Username")
        } footer: {
            Text(hint ?? "Friends can find you by it, on the same Koda Cloud server. Without one, they need your link or code.")
        }
        .task(id: draft) { await check() }
        .confirmationDialog("Give Up @\(current ?? "")?", isPresented: $isGivingUp, titleVisibility: .visible) {
            Button("Give It Up", role: .destructive) { work.run("clear") { await friends.perform("clear_username") } }
        } message: {
            Text("Nobody can find you by it any more, and after 30 days someone else can take it. Your friends stay.")
        }
    }

    private func check() async {
        let name = FriendsText.username(draft)
        isGood = false
        guard !name.isEmpty, name != friends.state.me.username else { return hint = nil }
        guard let answer = try? await friends.ask("check_username", ["username": name]), !Task.isCancelled else { return }
        isGood = answer["ok"] as? Bool ?? false
        hint = switch answer["problem"] as? String {
        case "short": "At least 3 characters."
        case "long": "At most 20 characters."
        case "letters": "Only the letters a to z, numbers and _."
        case "start": "It starts with a letter."
        default: nil
        }
    }

    private func take() {
        guard isGood else { return }
        let name = FriendsText.username(draft)
        work.run("take") { await friends.perform("set_username", ["username": name]) } then: { _, _ in
            isEditing = false
            isFocused = false
        }
    }
}

// MARK: - Privacy

/// Who sees what plays here: everyone's switch in one place, the one over all of them, and who
/// is blocked.
struct FriendsPrivacyView: View {
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @State private var query = ""

    var body: some View {
        let state = friends.state
        let shown = query.isEmpty ? state.friends : state.friends.filter { $0.matches(query) }
        Form {
            if !app.settings.savesListeningHistory {
                Section {
                    Label("Your listening history is paused, so nobody sees what you play for now.", systemImage: "pause.circle.fill")
                        .font(.scaled(.subheadline))
                }
            }
            Section {
                Toggle("Hide from Everyone", isOn: Binding(get: { state.me.isHidden }, set: { friends.send("set_hidden", ["hidden": $0]) }))
            } footer: {
                Text(state.me.isHidden ? "Nobody sees what you play. The switches below are kept for when you stop hiding."
                     : "The friends turned on below see what you're playing.")
            }
            Section {
                if state.friends.isEmpty {
                    Text("Your friends show up here, each turned off to start with.").foregroundStyle(.secondary)
                }
                if state.friends.count > 8 { FindField(query: $query, prompt: "Find a Friend") }
                ForEach(shown) { friend in
                    Toggle(isOn: Binding(get: { friend.isSharing }, set: { friends.send("set_sharing", ["account_id": friend.id, "share": $0]) })) {
                        HStack(spacing: 12) {
                            FriendPicture(Face(friend), size: 34)
                            Text(friend.name).lineLimit(1)
                        }
                    }
                    .disabled(friend.isForked)
                }
            } header: {
                Text("One by One")
            } footer: {
                Text("They see the song or video, how far you are, and the last few you played. It's locked before it leaves this \(Platform.isMac ? "Mac" : "iPhone"), so the server can't read it. Turning someone off clears what they had. Pausing your listening history hides it from everyone too.")
            }
            if !state.blocked.isEmpty {
                Section {
                    ForEach(state.blocked) { person in
                        HStack {
                            Text(person.name.isEmpty ? "Someone" : person.name).lineLimit(1)
                            Spacer()
                            Button("Unblock") { friends.send("unblock", ["account_id": person.id]) }
                        }
                    }
                } header: {
                    Text("Blocked")
                } footer: {
                    Text("They can't ask to be friends, and aren't told.")
                }
            }
        }
        .formStyle(.grouped)
        .frame(maxWidth: Platform.isMac ? 640 : nil)
        .frame(maxWidth: .infinity)
        .navigationTitle("Privacy")
    }
}

// MARK: - Picking a song

/// One song, from what is on, was played or is liked, or from a search: a favourite, or
/// something to send.
struct SongPicker: View {
    let title: String
    let choose: (CloudSendItem) -> Void
    @Environment(AppModel.self) private var app
    @Environment(Library.self) private var library
    @Environment(Player.self) private var player
    @State private var query = ""
    @State private var found: LoadState<[Song]>?

    var body: some View {
        List {
            if Platform.isMac { FindField(query: $query, prompt: "Songs and Artists").listRowSeparator(.hidden) }
            if trimmed.isEmpty {
                if let current = player.current { Section("On Now") { row(current) } }
                section("Recently Played", unique(library.recent).prefix(12))
                section("Liked Songs", library.liked.prefix(40))
                if player.current == nil, library.recent.isEmpty, library.liked.isEmpty {
                    Text("Search for a song. What you play shows up here later.").foregroundStyle(.secondary)
                }
            } else {
                section("Your Library", mine.prefix(6))
                Section("YouTube Music") {
                    switch found {
                    case .loaded(let songs) where songs.isEmpty: Text("Nothing found").foregroundStyle(.secondary)
                    case .loaded(let songs): ForEach(songs) { row($0) }
                    case .failed(let message): Text(message).foregroundStyle(.secondary)
                    case .loading, nil:
                        HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Searching").foregroundStyle(.secondary) }
                    }
                }
            }
        }
        .listStyle(.plain)
        #if os(iOS)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Songs and Artists")
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .navigationTitle(title)
        .task(id: trimmed) { await search() }
    }

    private var trimmed: String { query.trimmingCharacters(in: .whitespaces) }

    private var mine: [Song] {
        unique(library.liked + library.recent).filter { $0.title.localizedStandardContains(trimmed) || $0.artistLine.localizedStandardContains(trimmed) }
    }

    /// Each song once: a list may hold no two rows with one id.
    private func unique(_ songs: [Song]) -> [Song] {
        var seen = Set<String>()
        return songs.filter { seen.insert($0.id).inserted }
    }

    private func search() async {
        found = nil
        guard !trimmed.isEmpty else { return }
        try? await Task.sleep(for: .milliseconds(350))
        guard !Task.isCancelled else { return }
        do {
            let songs = try await app.music.search(trimmed, filter: .songs).songs
            if !Task.isCancelled { found = .loaded(unique(songs)) }
        } catch {
            if !Task.isCancelled { found = .failed(error.friendlyMessage) }
        }
    }

    @ViewBuilder
    private func section(_ title: String, _ songs: some Collection<Song>) -> some View {
        if !songs.isEmpty {
            Section(title) { ForEach(Array(songs)) { row($0) } }
        }
    }

    private func row(_ song: Song) -> some View {
        Button { choose(CloudSendItem(heard: song)) } label: {
            HStack(spacing: 12) {
                ArtworkView(artwork: song.artwork, size: 44, cornerRadius: 6)
                VStack(alignment: .leading, spacing: 1) {
                    Text(song.title).font(.scaled(.body)).lineLimit(1)
                    Text(song.artistLine).font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityElement(children: .combine)
    }
}
