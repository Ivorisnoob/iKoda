import KodaCore
import SwiftUI

/// Friends: what waits for an answer, who listens now, and everyone. The same content on both
/// platforms, in the page each has: the iPhone's scrolls under its bar, the Mac's lines up with
/// its other pages.
struct FriendsView: View {
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    /// Held here and not by the page that offers it, which goes the moment there is an account:
    /// its recovery words are still to be read then.
    @State private var isMakingAccount = false

    var body: some View {
        Group {
            switch friends.access {
            case .noAccount: FriendsNeedAccount { isMakingAccount = true }
            case .unavailable: FriendsUnavailable()
            case .opening, .open: page
            }
        }
        .navigationTitle("Friends")
        .onAppear { FriendsNotifications.clear() }
        .sheet(isPresented: $isMakingAccount) { MakeAccountSheet().appEnvironment(app) }
    }

    private var isOpening: Bool { friends.access == .opening }

    @ViewBuilder
    private var page: some View {
        if Platform.isMac {
            MacPage(spacing: 32) {
                MacPageTitle(title: "Friends") {
                    HStack(spacing: 10) {
                        Button("Add a Friend", systemImage: "person.badge.plus") { app.friendsUI.present(.addFriend) }
                            .buttonStyle(.glassProminent)
                        NavigationLink(value: Route.myCard) {
                            HStack(spacing: 8) {
                                FriendPicture(Face(friends.state.me), size: 20)
                                Text("Your Card")
                            }
                        }
                        .buttonStyle(.glass)
                    }
                    .controlSize(.large)
                    .disabled(isOpening)
                }
                sections
            }
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 28) { sections }
                    .padding(.top, 8)
                    .padding(.bottom, 32)
            }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Add a Friend", systemImage: "person.badge.plus") { app.friendsUI.present(.addFriend) }
                        .disabled(isOpening)
                }
                ToolbarItem(placement: .primaryAction) {
                    NavigationLink(value: Route.myCard) {
                        FriendPicture(Face(friends.state.me), size: 30)
                    }
                    .disabled(isOpening)
                    .accessibilityLabel("Your Card")
                }
            }
        }
    }

    @ViewBuilder
    private var sections: some View {
        let state = friends.state
        if isOpening {
            FriendRowsSkeleton().friendsMargin()
        } else {
            OfflineLine().friendsMargin()
            RoomHereCard().friendsMargin()
            WaitingCards()
            if !state.friends.isEmpty { NoticesCard().friendsMargin() }
            if state.friends.isEmpty, state.waiting == 0 {
                FriendsEmpty()
            } else if !state.friends.isEmpty {
                ListeningCards()
                Together()
                Everyone()
            }
            OutgoingRequests()
        }
    }
}

// MARK: - Without friends

/// Someone asked for friends and has no Koda Cloud account: what it would be, and the way there.
private struct FriendsNeedAccount: View {
    let make: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("Music Is Better with Friends", systemImage: "person.2.fill")
        } description: {
            Text("See what your friends are playing, send each other songs and listen together, wherever you are. Friends live in Koda Cloud. An account takes a moment and needs no email.")
        } actions: {
            Button("Set Up Koda Cloud", action: make)
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .controlSize(.large)
        }
    }
}

private struct FriendsUnavailable: View {
    var body: some View {
        ContentUnavailableView("Friends Aren't Here Yet", systemImage: "person.2.slash",
                               description: Text("The Koda Cloud server this profile uses doesn't have friends."))
    }
}

/// No friends yet: what there is to do together, and one button.
private struct FriendsEmpty: View {
    @Environment(AppModel.self) private var app

    private struct Idea: Identifiable {
        let symbol: String
        let tint: Color
        let title: String
        let text: String
        var id: String { symbol }
    }

    private let ideas = [
        Idea(symbol: "waveform", tint: .pink, title: "See What's Playing", text: "Theirs for you, and yours for whoever you choose."),
        Idea(symbol: "paperplane.fill", tint: .blue, title: "Send a Song", text: "Or an album, a playlist, a video. With a few words."),
        Idea(symbol: "person.2.wave.2.fill", tint: .orange, title: "Listen Together", text: "The same song at the same moment, and a place to talk about it."),
        Idea(symbol: "circle.lefthalf.filled", tint: .purple, title: "Blend", text: "One mix of what you both play, new every week."),
    ]

    var body: some View {
        VStack(spacing: 28) {
            VStack(spacing: 8) {
                Text("It's Quiet in Here").font(.scaled(.title2).bold())
                Text("Add someone, and music gets company.")
                    .font(.scaled(.body))
                    .foregroundStyle(.secondary)
            }
            .multilineTextAlignment(.center)
            VStack(alignment: .leading, spacing: 20) {
                ForEach(ideas) { idea in
                    HStack(alignment: .top, spacing: 16) {
                        Image(systemName: idea.symbol)
                            .font(.scaled(.body).weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(idea.tint.gradient, in: .rect(cornerRadius: 11, style: .continuous))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(idea.title).font(.scaled(.headline))
                            Text(idea.text).font(.scaled(.subheadline)).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Button { app.friendsUI.present(.addFriend) } label: {
                Text("Add a Friend").font(.scaled(.body).weight(.semibold)).frame(maxWidth: Platform.isMac ? 220 : .infinity)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .controlSize(.large)
        }
        .padding(.top, 24)
        .frame(maxWidth: 420)
        .frame(maxWidth: .infinity)
        .friendsMargin()
    }
}

private struct FriendRowsSkeleton: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Text("Everyone").font(.scaled(.title3).bold())
            ForEach(0..<7, id: \.self) { index in
                HStack(spacing: 14) {
                    Circle().fill(.quaternary).frame(width: 48, height: 48)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(index.isMultiple(of: 2) ? "A friend's name" : "A friend").font(.scaled(.body))
                        Text("A song they played · Its artist").font(.scaled(.subheadline))
                    }
                    Spacer(minLength: 0)
                }
            }
        }
        .loadingPlaceholder()
    }
}

// MARK: - The room, and what waits

/// The room this device is in or on its way into, on the Friends page and wherever else it helps.
struct RoomHereCard: View {
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @Environment(CloudRoom.self) private var room

    var body: some View {
        if let here = room.room ?? room.joining {
            Button { app.friendsUI.openRoom() } label: {
                HStack(spacing: 14) {
                    FacesStack(faces: here.members.map(Face.init), size: 40, ring: .clear)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(here.title.isEmpty ? "Your Room" : here.title).font(.scaled(.headline)).lineLimit(1)
                        HStack(spacing: 6) {
                            if room.room == nil {
                                ProgressView().controlSize(.mini)
                                Text("Joining")
                            } else {
                                LiveDot()
                                Text(here.playback?.current.map(\.item.title) ?? (here.isHosting ? "You're hosting" : "Hosted by \(here.hostName?.firstName ?? "a friend")"))
                                    .lineLimit(1)
                            }
                        }
                        .font(.scaled(.subheadline))
                        .foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 8)
                    Text("Open").font(.scaled(.subheadline).weight(.semibold)).foregroundStyle(.tint)
                }
                .padding(16)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .friendsCard()
            .transition(.opacity)
        }
    }
}

/// Requests and invitations, each answered where it is. The Mac lays them side by side.
struct WaitingCards: View {
    @Environment(CloudFriends.self) private var friends

    var body: some View {
        let state = friends.state
        if state.waiting > 0 {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: Platform.isMac ? 460 : .infinity), spacing: 16, alignment: .top)],
                      alignment: .leading, spacing: 16) {
                // The first is the one that won't wait.
                ForEach(state.roomInvites) { RoomInviteCard(invite: $0) }
                ForEach(state.incoming) { RequestCard(request: $0) }
                ForEach(state.playlistInvites) { PlaylistInviteCard(invite: $0) }
                ForEach(state.blendInvites) { BlendInviteCard(invite: $0) }
            }
            .friendsMargin()
            .animation(.smooth, value: state.waiting)
        }
    }
}

/// The shape all four share: who and what, then the two answers.
private struct InviteCard<Extra: View>: View {
    let face: Face
    let title: String
    var detail: String?
    let decline: String
    let accept: String?
    let work: FriendsWork
    let onDecline: () -> Void
    let onAccept: () -> Void
    @ViewBuilder var extra: () -> Extra

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 14) {
                FriendPicture(face, size: 48)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.scaled(.headline)).fixedSize(horizontal: false, vertical: true)
                    if let detail, !detail.isEmpty {
                        Text(detail).font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(4)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            extra()
            ProblemLine(text: work.problem)
            HStack(spacing: 10) {
                Button(action: onDecline) {
                    WaitingLabel(title: decline, isWaiting: work.isOn("decline")).frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                if let accept {
                    Button(action: onAccept) {
                        WaitingLabel(title: accept, isWaiting: work.isOn("accept")).frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
            .font(.scaled(.body).weight(.semibold))
            .buttonBorderShape(.capsule)
            .controlSize(Platform.isMac ? .large : .regular)
            .disabled(work.isBusy)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .friendsCard()
        .animation(.smooth, value: work.problem)
    }
}

private struct RequestCard: View {
    let request: IncomingRequest
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @State private var work = FriendsWork()
    /// Off until chosen: nobody sees what plays here by accident.
    @State private var shares = false

    var body: some View {
        let name = request.name.isEmpty ? request.username.map { "@\($0)" } ?? "Someone" : request.name
        InviteCard(face: Face(id: request.id, name: name, picture: request.picture),
                   title: "\(name) wants to be friends", detail: detail(name),
                   decline: "Decline", accept: request.isReadable ? "Accept" : nil, work: work) {
            work.run("decline") { await friends.perform("decline_request", ["request_id": request.id]) }
        } onAccept: {
            work.run("accept") { await friends.perform("accept_request", ["request_id": request.id, "share": shares]) }
        } extra: {
            if request.isReadable {
                Toggle(isOn: $shares) {
                    Text("Show \(name.firstName) what I play").font(.scaled(.subheadline))
                }
                .disabled(work.isBusy)
            }
        }
    }

    private func detail(_ name: String) -> String {
        guard request.isReadable else { return "This request can't be opened. Decline it and ask them to try again." }
        let handle = request.name.isEmpty ? nil : request.username.map { "@\($0)" }
        return [handle, request.note.isEmpty ? nil : "“\(request.note)”"].compactMap { $0 }.joined(separator: "\n")
    }
}

private struct RoomInviteCard: View {
    let invite: RoomInvite
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @Environment(CloudRoom.self) private var room
    @State private var work = FriendsWork()

    var body: some View {
        let face = friends.state.face(invite.from)
        InviteCard(face: face, title: "\(face.firstName) wants you to \(invite.item?.kind == "video" ? "watch" : "listen") along",
                   detail: invite.title, decline: "Not Now", accept: "Join", work: work) {
            work.run("decline") { await friends.perform("room_answer", ["room": invite.id, "join": false]) }
        } onAccept: {
            work.run("accept") { await RoomJoin.answer(invite.id, app: app) } then: { _, isLater in
                if !isLater { RoomJoin.show(app: app) }
            }
        } extra: {
            VStack(alignment: .leading, spacing: 10) {
                if let item = invite.item {
                    HStack(spacing: 10) {
                        ItemArtwork(item: item, size: 40, cornerRadius: 6)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(item.title).font(.scaled(.subheadline).weight(.medium)).lineLimit(1)
                            Text(item.artist).font(.scaled(.footnote)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if room.room != nil {
                    Text("You'll leave the room you're in.").font(.scaled(.footnote)).foregroundStyle(.secondary)
                }
            }
        }
    }
}

private struct PlaylistInviteCard: View {
    let invite: PlaylistInvite
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @State private var work = FriendsWork()

    var body: some View {
        let face = friends.state.face(invite.from)
        InviteCard(face: face, title: "\(face.firstName) shares “\(invite.name)” with you",
                   detail: "\(countOfSongs(invite.songs)). Everyone in it can add, move and remove songs.", decline: "Not Now", accept: "Join", work: work) {
            work.run("decline") { await friends.perform("playlist_answer", ["playlist": invite.id, "join": false]) }
        } onAccept: {
            let id = invite.id
            work.run("accept") { await friends.perform("playlist_answer", ["playlist": id, "join": true]) } then: { _, isLater in
                if !isLater { app.open(.sharedPlaylist(id)) }
            }
        } extra: {}
    }
}

private struct BlendInviteCard: View {
    let invite: BlendInvite
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @State private var work = FriendsWork()

    var body: some View {
        let face = friends.state.face(invite.from)
        InviteCard(face: face, title: "\(face.firstName) wants to blend with you",
                   detail: "One mix of what you both play most, new every week. For it, each of you gets the other's most played songs.",
                   decline: "Not Now", accept: "Blend", work: work) {
            work.run("decline") { await friends.perform("blend_answer", ["blend": invite.id, "join": false]) }
        } onAccept: {
            let id = invite.id
            work.run("accept") { await friends.perform("blend_answer", ["blend": id, "join": true]) } then: { _, isLater in
                if !isLater { app.open(.blend(id)) }
            }
        } extra: {}
    }
}

func countOfSongs(_ count: Int) -> String { count == 1 ? "1 song" : "\(count.formatted()) songs" }

// MARK: - Listening now

/// Friends with something on this moment: its cover, how far it is, and a way to join in.
private struct ListeningCards: View {
    @Environment(CloudFriends.self) private var friends

    var body: some View {
        let listening = friends.state.listening
        if !listening.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                title.friendsMargin()
                if Platform.isMac {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 300, maximum: 460), spacing: 16)], alignment: .leading, spacing: 16) {
                        ForEach(listening) { ListeningCard(friend: $0) }
                    }
                    .friendsMargin()
                } else {
                    // Two or three read best under each other; more scroll sideways, out of the way.
                    if listening.count <= 3 {
                        VStack(spacing: 12) { ForEach(listening) { ListeningCard(friend: $0) } }
                            .friendsMargin()
                    } else {
                        ScrollView(.horizontal) {
                            LazyHStack(spacing: 12) {
                                ForEach(listening) { ListeningCard(friend: $0).containerRelativeFrame(.horizontal) { width, _ in min(330, width * 0.86) } }
                            }
                            .scrollTargetLayout()
                        }
                        .scrollIndicators(.hidden)
                        .scrollTargetBehavior(.viewAligned)
                        .contentMargins(.horizontal, 20, for: .scrollContent)
                    }
                }
            }
            .transition(.opacity)
        }
    }

    @ViewBuilder
    private var title: some View {
        if Platform.isMac { MacSectionTitle(title: "Listening Now") } else { SectionHeader(title: "Listening Now") }
    }
}

struct ListeningCard: View {
    let friend: Friend
    /// In a row of cards, all as tall as each other.
    var height: CGFloat?
    @Environment(AppModel.self) private var app

    var body: some View {
        if let now = friend.activity?.playing {
            NavigationLink(value: Route.friend(friend.id)) {
                VStack(spacing: 12) {
                    HStack(spacing: 14) {
                        ItemArtwork(item: now.item, size: 64, cornerRadius: 10)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                FriendPicture(Face(friend), size: 20)
                                Text(friend.name).font(.scaled(.footnote).weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Text(now.item.title).font(.scaled(.headline)).lineLimit(1)
                            Text(now.item.artist).font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 4)
                        NowPlayingBars(isPlaying: true)
                    }
                    ActivityLine(now: now)
                }
                .padding(14)
                .frame(height: height)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .friendsCard(cornerRadius: 20)
            .contextMenu { FriendMenuItems(friend: friend) }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(friend.name) is playing \(now.item.title)\(now.item.artist.isEmpty ? "" : " by \(now.item.artist)")")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(named: "Play This Too") { app.friendsUI.play(now.item) }
            .accessibilityAction(named: "Listen Together") { app.friendsUI.startRoom(with: [friend.id]) }
        }
    }
}

/// What can be done with a friend, for a long press or a right click anywhere they are listed.
struct FriendMenuItems: View {
    let friend: Friend
    @Environment(AppModel.self) private var app

    var body: some View {
        if let now = friend.activity?.playing {
            Button(now.item.kind == "video" ? "Watch This Too" : "Play This Too", systemImage: "play") { app.friendsUI.play(now.item) }
        }
        if !friend.isForked {
            Button("Listen Together…", systemImage: "person.2.wave.2") { app.friendsUI.startRoom(with: [friend.id]) }
            Button("Send a Song…", systemImage: "paperplane") { app.friendsUI.send(nil, to: [friend.id]) }
        }
        Divider()
        Button("Show \(friend.name.firstName)", systemImage: "person.crop.circle") { app.open(.friend(friend.id)) }
    }
}

// MARK: - Together

/// What there is between friends: what they sent, and the blends.
private struct Together: View {
    @Environment(CloudFriends.self) private var friends

    var body: some View {
        let state = friends.state
        VStack(alignment: .leading, spacing: 12) {
            // The Mac has it in the sidebar, and here all the same: this is where one looks.
            NavigationLink(value: Route.received) { receivedRow(state) }
                .buttonStyle(.plain)
                .friendsCard(cornerRadius: 20)
                .friendsMargin()
            if !state.blends.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(spacing: 12) {
                        ForEach(state.blends) { blend in
                            NavigationLink(value: Route.blend(blend.id)) { BlendTile(blend: blend) }
                                .buttonStyle(.plain)
                        }
                    }
                }
                .scrollIndicators(.hidden)
                .contentMargins(.horizontal, Platform.isMac ? MacMetrics.gutter : 20, for: .scrollContent)
            }
        }
    }

    private func receivedRow(_ state: FriendsState) -> some View {
        HStack(spacing: 14) {
            Image(systemName: "tray.full.fill")
                .font(.scaled(.body).weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 40, height: 40)
                .background(Color.blue.gradient, in: .rect(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text("Sent to You").font(.scaled(.headline))
                Text(state.received.first.map { "“\($0.item.title)” from \($0.name.firstName)" } ?? "Songs from friends land here")
                    .font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if state.unseen > 0 {
                Text("\(state.unseen)")
                    .font(.scaled(.footnote).weight(.bold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(.tint, in: .capsule)
                    .accessibilityLabel("\(state.unseen) new")
            }
            Image(systemName: "chevron.right").font(.scaled(.footnote).weight(.semibold)).foregroundStyle(.tertiary)
        }
        .padding(14)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Everyone

private struct Everyone: View {
    @Environment(CloudFriends.self) private var friends
    @State private var query = ""

    var body: some View {
        let everyone = friends.state.friends
        let shown = query.isEmpty ? everyone : everyone.filter { $0.matches(query) }
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                if Platform.isMac { MacSectionTitle(title: "Everyone") } else { SectionHeader(title: "Everyone") }
                Spacer()
                Text(everyone.count == 1 ? "1 friend" : "\(everyone.count) friends")
                    .font(.scaled(.subheadline)).foregroundStyle(.secondary)
            }
            if everyone.count > 8 { FindField(query: $query, prompt: "Find a Friend") }
            LazyVStack(spacing: 0) {
                ForEach(shown) { friend in
                    NavigationLink(value: Route.friend(friend.id)) { FriendRow(friend: friend) }
                        .buttonStyle(FriendRowStyle())
                        .contextMenu { FriendMenuItems(friend: friend) }
                }
            }
            if shown.isEmpty {
                Text("Nobody called “\(query)” here").foregroundStyle(.secondary).padding(.vertical, 20)
            }
        }
        .friendsMargin()
    }
}

/// A field to narrow a list down, in the page rather than its bar: on the Mac the toolbar's is
/// the app's search.
struct FindField: View {
    @Binding var query: String
    let prompt: String

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            TextField(prompt, text: $query)
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .submitLabel(.done)
            if !query.isEmpty {
                Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Clear")
            }
        }
        .font(.scaled(.body))
        .padding(.horizontal, 14)
        .padding(.vertical, Platform.isMac ? 7 : 10)
        .background(.fill.tertiary, in: .capsule)
        .frame(maxWidth: Platform.isMac ? 320 : .infinity)
    }
}

/// A row lit under the pointer on the Mac, dimmed while pressed on both.
struct FriendRowStyle: ButtonStyle {
    @State private var isHovered = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(.primary.opacity(configuration.isPressed ? 0.08 : isHovered ? 0.05 : 0))
                    .padding(.horizontal, -10)
            }
            .onHover { isHovered = $0 }
            .animation(.easeOut(duration: 0.15), value: configuration.isPressed)
    }
}

private struct FriendRow: View {
    let friend: Friend

    var body: some View {
        HStack(spacing: 14) {
            FriendPicture(Face(friend), size: 48)
                .overlay(alignment: .bottomTrailing) {
                    if friend.isListening {
                        LiveDot(size: 11).padding(2).background(Color.platformBackground, in: .circle)
                    }
                }
            VStack(alignment: .leading, spacing: 2) {
                Text(friend.name).font(.scaled(.body).weight(.medium)).lineLimit(1)
                HStack(spacing: 5) {
                    if friend.isForked { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    Text(friend.statusLine).lineLimit(1)
                }
                .font(.scaled(.subheadline))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            if friend.isListening {
                NowPlayingBars(isPlaying: true)
            } else if let when = friend.lastPlayed?.when, !friend.isForked {
                Text(when.ago).font(.scaled(.footnote)).foregroundStyle(.tertiary).lineLimit(1).layoutPriority(-1)
            }
        }
        .padding(.vertical, 9)
        .contentShape(.rect)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
    }

    private var label: String {
        if friend.isListening { return "\(friend.name), listening to \(friend.statusLine)" }
        if let when = friend.lastPlayed?.when, !friend.isForked { return "\(friend.name), played \(friend.statusLine), \(when.ago)" }
        return "\(friend.name), \(friend.statusLine)"
    }
}

/// Requests of this account's own, until they are answered.
private struct OutgoingRequests: View {
    @Environment(CloudFriends.self) private var friends

    var body: some View {
        let outgoing = friends.state.outgoing
        if !outgoing.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                if Platform.isMac { MacSectionTitle(title: "Waiting for an Answer") } else { SectionHeader(title: "Waiting for an Answer") }
                ForEach(outgoing) { request in
                    HStack(spacing: 14) {
                        Image(systemName: request.isSending ? "arrow.up.circle" : "clock")
                            .font(.scaled(.title3))
                            .foregroundStyle(.secondary)
                            .frame(width: 32)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(request.username.map { "@\($0)" } ?? "Through a link").font(.scaled(.body)).lineLimit(1)
                            Text(request.isSending ? "Goes out when you're online" : request.created.map { "Asked \($0.ago)" } ?? "Asked")
                                .font(.scaled(.footnote)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Button("Take Back") { friends.send("withdraw_request", ["request_id": request.id]) }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                    }
                    .padding(.vertical, 4)
                }
            }
            .friendsMargin()
        }
    }
}
