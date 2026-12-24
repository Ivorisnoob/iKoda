import KodaCore
import SwiftUI

/// A friend: their card, what they play, what there is between the two of you, and what they see.
struct FriendPage: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @State private var cover = PaletteModel()
    @State private var pull: CGFloat = 0
    @State private var isRemoving = false
    @State private var isBlocking = false
    @Environment(\.dismiss) private var dismiss

    private var friend: Friend? { friends.state.friend(id) }

    var body: some View {
        Group {
            if let friend {
                if Platform.isMac { macBody(friend) } else { phoneBody(friend) }
            } else if friends.access == .opening {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView("Not Friends Any More", systemImage: "person.slash",
                                       description: Text("You can add each other again any time."))
            }
        }
        .task(id: friend?.activity?.playing?.item.artworkURL) { await cover.load(friend?.activity?.playing?.item.artwork) }
        .confirmationDialog("Remove \(friend?.name ?? "")?", isPresented: $isRemoving, titleVisibility: .visible) {
            Button("Remove Friend", role: .destructive) { remove(blocking: false) }
        } message: {
            Text("You won't see what each other plays any more, or send each other songs. Your blend ends too. They aren't told.")
        }
        .confirmationDialog("Block \(friend?.name ?? "")?", isPresented: $isBlocking, titleVisibility: .visible) {
            Button("Block", role: .destructive) { remove(blocking: true) }
        } message: {
            Text("You won't be friends any more, and they can't ask again until you unblock them under Privacy.")
        }
    }

    private func remove(blocking: Bool) {
        friends.send("remove_friend", ["account_id": id, "block": blocking])
        dismiss()
    }

    /// The page stands in the colours of what they play, else in their picture's.
    private func palette(_ friend: Friend) -> Palette {
        friend.isListening && cover.palette != .fallback ? cover.palette : Face(friend).palette
    }

    // MARK: iPhone

    private func phoneBody(_ friend: Friend) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                stage(friend)
                sections(friend)
            }
            .padding(.bottom, 32)
        }
        .onScrollGeometryChange(for: CGFloat.self) { geometry in
            max(0, -(geometry.contentOffset.y + geometry.contentInsets.top))
        } action: { _, overscroll in
            pull = overscroll
        }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu("More", systemImage: "ellipsis") { moreItems(friend) }
            }
        }
        #endif
        .revealsTitle(friend.name, after: 280)
    }

    private func stage(_ friend: Friend) -> some View {
        VStack(spacing: 0) {
            FriendPicture(Face(friend), size: 176)
                .shadow(color: .black.opacity(0.22), radius: 22, y: 12)
                .scaleEffect(1 + min(pull, 240) / 900, anchor: .bottom)
                .padding(.top, 12)
            VStack(spacing: 6) {
                Text(friend.name)
                    .font(.scaledSystem(size: 32, weight: .bold))
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
                    .minimumScaleFactor(0.6)
                    .accessibilityAddTraits(.isHeader)
                byline(friend)
                if !friend.bio.isEmpty {
                    Text(friend.bio)
                        .font(.scaled(.body))
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.top, 6)
                }
            }
            .padding(.horizontal, 24)
            .padding(.top, 20)
            HStack(spacing: 12) {
                Button { app.friendsUI.startRoom(with: [id]) } label: {
                    Label("Listen Together", systemImage: "person.2.wave.2.fill").frame(maxWidth: .infinity)
                }
                Button { app.friendsUI.send(nil, to: [id]) } label: {
                    Label("Send", systemImage: "paperplane.fill").frame(maxWidth: .infinity)
                }
            }
            .font(.scaled(.body).weight(.semibold))
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .controlSize(.large)
            .buttonStyle(.glass)
            .disabled(friend.isForked)
            .padding(.horizontal, 20)
            .padding(.top, 20)
        }
        .frame(maxWidth: .infinity)
        .background { ArtistAmbience(palette: palette(friend)).animation(.easeInOut(duration: 0.6), value: friend.isListening) }
    }

    /// "@maya · Friends since May 2026", with a mark once the safety code was compared.
    private func byline(_ friend: Friend) -> some View {
        let since = friend.since.map { "Friends since \($0.formatted(.dateTime.month(.wide).year()))" }
        let line = [friend.username.map { "@\($0)" }, since].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 5) {
            Text(line)
            if friend.isVerified {
                Image(systemName: "checkmark.shield.fill").accessibilityLabel("Safety code compared")
            }
        }
        .font(.scaled(.subheadline))
        .foregroundStyle(.secondary)
        .multilineTextAlignment(.center)
    }

    // MARK: Mac

    private func macBody(_ friend: Friend) -> some View {
        MacPage {
            HStack(alignment: .bottom, spacing: 28) {
                FriendPicture(Face(friend), size: 176)
                    .shadow(color: .black.opacity(0.22), radius: 22, y: 12)
                VStack(alignment: .leading, spacing: 4) {
                    Text(friend.name)
                        .font(.scaledSystem(size: 42, weight: .heavy))
                        .lineLimit(2)
                        .minimumScaleFactor(0.5)
                        .accessibilityAddTraits(.isHeader)
                    byline(friend)
                    if !friend.bio.isEmpty {
                        Text(friend.bio).font(.scaled(.body)).textSelection(.enabled).padding(.top, 4)
                    }
                    HStack(spacing: 10) {
                        Button { app.friendsUI.startRoom(with: [id]) } label: {
                            Label("Listen Together", systemImage: "person.2.wave.2.fill").padding(.horizontal, 8)
                        }
                        .buttonStyle(.glassProminent)
                        Button { app.friendsUI.send(nil, to: [id]) } label: {
                            Label("Send", systemImage: "paperplane.fill").padding(.horizontal, 6)
                        }
                        .buttonStyle(.glass)
                        MacMoreMenu { moreItems(friend) }
                    }
                    .font(.scaled(.body).weight(.semibold))
                    .controlSize(.large)
                    .buttonBorderShape(.capsule)
                    .disabled(friend.isForked)
                    .padding(.top, 14)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, MacMetrics.gutter)
            .padding(.top, 40)
            .background(alignment: .top) {
                LinearGradient(colors: [palette(friend).mesh[4].opacity(0.55), .clear], startPoint: .top, endPoint: .bottom)
                    .frame(height: 420)
                    .offset(y: -120)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
            sections(friend)
        }
        .navigationTitle(friend.name)
    }

    @ViewBuilder
    private func moreItems(_ friend: Friend) -> some View {
        NavigationLink(value: Route.safetyCode(id)) { Label("Safety Code", systemImage: "checkmark.shield") }
        if let username = friend.username {
            Button("Copy @\(username)", systemImage: "doc.on.doc") { PlatformImages.copy("@\(username)") }
        }
        Divider()
        Button("Remove Friend…", systemImage: "person.badge.minus", role: .destructive) { isRemoving = true }
        Button("Block…", systemImage: "hand.raised", role: .destructive) { isBlocking = true }
    }

    // MARK: What is on the page

    @ViewBuilder
    private func sections(_ friend: Friend) -> some View {
        if friend.isForked { ForkedCard(friend: friend).friendsMargin() }
        if let now = friend.activity?.playing { NowCard(friend: friend, now: now).friendsMargin() }
        if let favourite = friend.favourite {
            VStack(alignment: .leading, spacing: 10) {
                heading("Favourite Song")
                ItemRow(item: favourite) { app.friendsUI.play(favourite) }
            }
            .friendsMargin()
        }
        recent(friend)
        TogetherWith(friend: friend).friendsMargin()
        SharingCard(friend: friend).friendsMargin()
    }

    @ViewBuilder
    private func heading(_ title: String) -> some View {
        if Platform.isMac { MacSectionTitle(title: title) } else { SectionHeader(title: title) }
    }

    @ViewBuilder
    private func recent(_ friend: Friend) -> some View {
        if friend.sharesWithMe {
            // The newest is what they last had on when nothing plays now.
            let played = friend.activity?.recent ?? []
            VStack(alignment: .leading, spacing: 10) {
                heading("Recently Played")
                if played.isEmpty {
                    Text("\(friend.name.firstName) hasn't played anything lately. A song from you might change that.")
                        .font(.scaled(.subheadline))
                        .foregroundStyle(.secondary)
                } else {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: Platform.isMac ? 320 : 280), spacing: 24, alignment: .top)], spacing: 2) {
                        // The same song twice is two plays: told apart by their place.
                        ForEach(Array(played.enumerated()), id: \.offset) { _, play in
                            ItemRow(item: play.item, detail: play.played?.ago) { app.friendsUI.play(play.item) }
                        }
                    }
                }
            }
            .friendsMargin()
        } else {
            Label("\(friend.name.firstName) keeps what they play to themselves. You can still send songs and listen together.", systemImage: "eye.slash")
                .font(.scaled(.subheadline))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .friendsMargin()
        }
    }
}

/// Anything a friend played, sent or likes, as a row: its cover, title and byline, with the
/// song's own menu when it is one.
struct ItemRow: View {
    let item: CloudSendItem
    var detail: String?
    var showsKind = false
    let action: () -> Void
    @Environment(Player.self) private var player

    var body: some View {
        let isCurrent = item.isSong && player.current?.id == item.youtubeID
        let byline = [showsKind ? item.kindLine : item.artist, detail ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
        HStack(spacing: 0) {
            Button(action: action) {
                HStack(spacing: 12) {
                    ItemArtwork(item: item, size: 48)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title)
                            .font(.scaled(.body))
                            .foregroundStyle(isCurrent ? Color.accentColor : .primary)
                            .lineLimit(1)
                        Text(byline).font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if isCurrent { NowPlayingBars(isPlaying: player.wantsToPlay) }
                }
                .padding(.vertical, 6)
                .contentShape(.rect)
            }
            .buttonStyle(RowButtonStyle())
            if let song = item.song { SongMenuButton(song: song) }
        }
        .contextMenu {
            if let song = item.song { SongMenuItems(song: song) } else { ItemMenuItems(item: item) }
        }
    }
}

/// For an album, playlist or artist somebody sent.
struct ItemMenuItems: View {
    let item: CloudSendItem
    @Environment(AppModel.self) private var app

    var body: some View {
        Button("Play", systemImage: "play") { app.friendsUI.play(item) }
        if let route = Route(item) {
            Button("Show \(item.kindName)", systemImage: item.symbol) { app.open(route) }
        }
        SendToFriendButton(item: item)
        SendToDeviceMenu(item: item)
    }
}

/// What they play this moment, large, with the two ways to join.
private struct NowCard: View {
    let friend: Friend
    let now: FriendActivity.Now
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 14) {
                ItemArtwork(item: now.item, size: 84, cornerRadius: 12)
                VStack(alignment: .leading, spacing: 3) {
                    HStack(spacing: 6) {
                        LiveDot()
                        Text(now.item.kind == "video" ? "Watching Now" : "Listening Now")
                    }
                    .font(.scaled(.footnote).weight(.semibold))
                    .foregroundStyle(.secondary)
                    Text(now.item.title).font(.scaled(.title3).bold()).lineLimit(2)
                    Text(now.item.artist).font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
            ActivityLine(now: now, height: 4)
            HStack(spacing: 10) {
                Button { app.friendsUI.play(now.item) } label: {
                    Label("Play This Too", systemImage: "play.fill").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                if let song = now.item.song {
                    Menu {
                        SongMenuItems(song: song)
                    } label: {
                        Image(systemName: "ellipsis").frame(width: 24, height: 20)
                    }
                    .buttonStyle(.bordered)
                    .menuIndicator(.hidden)
                    .fixedSize()
                    .accessibilityLabel("More")
                }
            }
            .font(.scaled(.body).weight(.semibold))
            .buttonBorderShape(.capsule)
            .controlSize(Platform.isMac ? .large : .regular)
        }
        .padding(16)
        .frame(maxWidth: Platform.isMac ? 520 : .infinity, alignment: .leading)
        .friendsCard()
    }
}

/// Their devices changed in a way they must not: said plainly, with what helps.
private struct ForkedCard: View {
    let friend: Friend

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label("Something changed", systemImage: "exclamationmark.triangle.fill")
                .font(.scaled(.headline))
                .foregroundStyle(.orange)
            Text("\(friend.name)'s account changed in a way it shouldn't. Koda sends nothing there for now. Ask them about it another way, and compare your safety code. If it differs, remove each other and add each other again.")
                .font(.scaled(.subheadline))
                .fixedSize(horizontal: false, vertical: true)
            NavigationLink("Compare Safety Code", value: Route.safetyCode(friend.id))
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
        }
        .padding(16)
        .frame(maxWidth: Platform.isMac ? 520 : .infinity, alignment: .leading)
        .friendsCard()
    }
}

/// The blend, the playlists both are in, and what they sent.
private struct TogetherWith: View {
    let friend: Friend
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @State private var work = FriendsWork()

    var body: some View {
        let state = friends.state
        let playlists = state.playlists.filter { $0.members.contains(friend.id) }
        let sent = state.received.filter { $0.from == friend.id }
        let blend = state.blends.first { $0.with == friend.id }
        let invite = state.blendInvites.first { $0.from == friend.id }
        VStack(alignment: .leading, spacing: 10) {
            if Platform.isMac { MacSectionTitle(title: "Together") } else { SectionHeader(title: "Together") }
            VStack(spacing: 0) {
                if let blend {
                    NavigationLink(value: Route.blend(blend.id)) {
                        row("Your Blend", blend.isReady ? "\(blend.matchPercent)% in common" : "Waiting for \(friend.name.firstName)",
                            symbol: "circle.lefthalf.filled", tint: .purple, goes: true)
                    }
                } else if let invite {
                    Button {
                        work.run("blend") { await friends.perform("blend_answer", ["blend": invite.id, "join": true]) } then: { _, isLater in
                            if !isLater { app.open(.blend(invite.id)) }
                        }
                    } label: {
                        row("Accept the Blend", "\(friend.name.firstName) wants one mix of what you both play", symbol: "circle.lefthalf.filled", tint: .purple, goes: false)
                    }
                } else {
                    Button(action: startBlend) {
                        row("Make a Blend", "One mix of what you both play, new every week. Each gets the other's most played songs for it.",
                            symbol: "circle.lefthalf.filled", tint: .purple, goes: false, isWaiting: work.isOn("blend"))
                    }
                    .disabled(friend.isForked || work.isBusy)
                }
                ForEach(playlists) { playlist in
                    divider
                    NavigationLink(value: Route.sharedPlaylist(playlist.id)) {
                        row(playlist.name, countOfSongs(playlist.songs), symbol: "music.note.list", tint: .pink, goes: true)
                    }
                }
                divider
                Button { app.friendsUI.present(.newPlaylist(name: "", summary: "", songs: [], invite: [friend.id])) } label: {
                    row("New Shared Playlist", "You both add to it", symbol: "plus", tint: .pink, goes: false)
                }
                .disabled(friend.isForked)
                if let last = sent.first {
                    divider
                    NavigationLink(value: Route.received) {
                        row(sent.count == 1 ? "Sent You 1 Thing" : "Sent You \(sent.count) Things", "Last: \(last.item.title)", symbol: "tray.full.fill", tint: .blue, goes: true)
                    }
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, 14)
            .friendsCard(cornerRadius: 20)
            ProblemLine(text: work.problem)
        }
        .frame(maxWidth: Platform.isMac ? 520 : .infinity, alignment: .leading)
    }

    private var divider: some View { Divider().padding(.leading, 50) }

    private func startBlend() {
        work.run("blend") { await friends.perform("blend_start", ["account_id": friend.id]) } then: { _, isLater in
            app.friendsUI.say(isLater ? "Goes out when you're back online" : "Asked \(friend.name.firstName) to blend", symbol: "paperplane.fill")
        }
    }

    private func row(_ title: String, _ detail: String, symbol: String, tint: Color, goes: Bool, isWaiting: Bool = false) -> some View {
        HStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.scaled(.subheadline).weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(tint.gradient, in: .rect(cornerRadius: 9, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.scaled(.body).weight(.medium)).lineLimit(1)
                Text(detail).font(.scaled(.footnote)).foregroundStyle(.secondary).lineLimit(3).fixedSize(horizontal: false, vertical: true)
            }
            .multilineTextAlignment(.leading)
            Spacer(minLength: 8)
            if isWaiting {
                ProgressView().controlSize(.small)
            } else if goes {
                Image(systemName: "chevron.right").font(.scaled(.footnote).weight(.semibold)).foregroundStyle(.tertiary)
            }
        }
        .padding(.vertical, 12)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// Whether they see what plays here, in plain words, and the safety code.
private struct SharingCard: View {
    let friend: Friend
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends

    var body: some View {
        let name = friend.name.firstName
        VStack(alignment: .leading, spacing: 10) {
            if Platform.isMac { MacSectionTitle(title: "What \(name) Sees") } else { SectionHeader(title: "What \(name) Sees") }
            VStack(alignment: .leading, spacing: 12) {
                Toggle(isOn: Binding(get: { friend.isSharing }, set: { friends.send("set_sharing", ["account_id": friend.id, "share": $0]) })) {
                    Text("Show \(name) What I Play").font(.scaled(.body))
                }
                .disabled(friend.isForked)
                Text(explanation(name))
                    .font(.scaled(.footnote))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Divider()
                NavigationLink(value: Route.safetyCode(friend.id)) {
                    HStack(spacing: 12) {
                        Image(systemName: friend.isVerified ? "checkmark.shield.fill" : "shield")
                            .foregroundStyle(friend.isVerified ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("Safety Code").font(.scaled(.body))
                            Text(friend.isVerified ? "Compared. It's really \(name)." : "Compare it to be sure it's really \(name).")
                                .font(.scaled(.footnote)).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right").font(.scaled(.footnote).weight(.semibold)).foregroundStyle(.tertiary)
                    }
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
            .padding(16)
            .friendsCard(cornerRadius: 20)
        }
        .frame(maxWidth: Platform.isMac ? 520 : .infinity, alignment: .leading)
    }

    private func explanation(_ name: String) -> String {
        if !app.settings.savesListeningHistory { return "Your listening history is paused, so nobody sees what you play for now." }
        if friends.state.me.isHidden { return "You're hiding from everyone for now. This is kept for when you stop." }
        return friend.isSharing
            ? "\(name) sees the song or video you're playing, how far you are, and the last few you played. Only the two of you can read it, not the server."
            : "\(name) doesn't see what you play. You can still send songs and listen together."
    }
}
