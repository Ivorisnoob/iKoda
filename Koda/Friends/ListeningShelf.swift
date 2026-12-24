import KodaCore
import SwiftUI

/// Home's "Listening Now": friends with something on, and rooms to join. There only when
/// somebody is (`ListeningShelfPresence`), and every card is as tall as the next, so the page
/// under it stays where it is as friends come, change songs and go.
struct ListeningShelf: View {
    @Environment(CloudFriends.self) private var friends
    @ScaledMetric(relativeTo: .body) private var height: CGFloat = 118
    private static let width: CGFloat = 300

    var body: some View {
        if Platform.isMac {
            MacShelf(title: "Listening Now", seeAll: .friends) { cards }
        } else {
            ShelfView(title: "Listening Now", seeAll: .friends) { cards }
        }
    }

    @ViewBuilder
    private var cards: some View {
        let state = friends.state
        let listening = state.listening
        if listening.isEmpty, state.roomInvites.isEmpty {
            // The last one just stopped: the shelf goes the next time Home comes up.
            Label("Nobody is listening right now", systemImage: "moon.zzz")
                .font(.scaled(.subheadline))
                .foregroundStyle(.secondary)
                .frame(width: Self.width, height: height)
                .friendsCard(cornerRadius: 20)
        }
        ForEach(state.roomInvites) { RoomInviteTile(invite: $0).frame(width: Self.width, height: height).friendsCard(cornerRadius: 20) }
        ForEach(listening) { ListeningCard(friend: $0, height: height).frame(width: Self.width) }
    }
}

/// Whether Home has the shelf. It comes when Home does, or while Home is at its top and somebody
/// starts listening; it never comes or goes under someone who has scrolled past it.
struct ListeningShelfPresence: ViewModifier {
    @Binding var isShown: Bool
    @Environment(CloudFriends.self) private var friends
    @Environment(\.scenePhase) private var scenePhase
    @State private var isAtTop = true

    private var isWanted: Bool { friends.access == .open && !(friends.state.listening.isEmpty && friends.state.roomInvites.isEmpty) }

    func body(content: Content) -> some View {
        content
            .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top < 12 } action: { _, top in
                isAtTop = top
                if top { come() }
            }
            .onAppear { isShown = isWanted }
            .onChange(of: scenePhase) { _, phase in if phase == .active, isAtTop { withAnimation(.smooth) { isShown = isWanted } } }
            .onChange(of: isWanted) { come() }
            // Another profile's account, or none: these friends aren't theirs.
            .onChange(of: friends.access) { _, access in if access != .open { isShown = false } }
    }

    private func come() {
        if isWanted, isAtTop, !isShown { withAnimation(.smooth) { isShown = true } }
    }
}

/// A friend's room to join, straight from Home.
private struct RoomInviteTile: View {
    let invite: RoomInvite
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @State private var work = FriendsWork()

    var body: some View {
        let face = friends.state.face(invite.from)
        HStack(spacing: 14) {
            if let item = invite.item {
                ItemArtwork(item: item, size: 64, cornerRadius: 10)
                    .overlay(alignment: .bottomTrailing) { FriendPicture(face, size: 26, ring: .platformBackground).offset(x: 6, y: 6) }
            } else {
                FriendPicture(face, size: 64)
            }
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    LiveDot(size: 7)
                    Text(invite.item?.kind == "video" ? "Watch along" : "Listen along").font(.scaled(.footnote).weight(.medium)).foregroundStyle(.secondary)
                }
                Text(invite.title.isEmpty ? "\(face.firstName)'s Room" : invite.title).font(.scaled(.headline)).lineLimit(1)
                Text(invite.item?.title ?? "with \(face.firstName)").font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                work.run("join") { await RoomJoin.answer(invite.id, app: app) } then: { _, isLater in
                    if isLater { app.friendsUI.say("You join once you're back online", symbol: "clock.fill") } else { RoomJoin.show(app: app) }
                }
            } label: {
                WaitingLabel(title: "Join", isWaiting: work.isBusy)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .fontWeight(.semibold)
            .disabled(work.isBusy)
        }
        .padding(14)
        .onChange(of: work.problem) { _, problem in if let problem { app.friendsUI.say(problem, symbol: "exclamationmark.circle.fill") } }
    }
}

// MARK: - Ways in

/// Beside the profile's picture on the iPhone's Home, with how much waits there.
struct FriendsToolbarButton: View {
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends

    var body: some View {
        let count = friends.state.waiting + friends.state.unseen
        Button("Friends", systemImage: "person.2") { app.open(.friends) }
            .badge(count)
            .accessibilityValue(count == 0 ? "" : "\(count) new")
    }
}

/// Friends on the Profile page, also for someone with no account yet, whom the page invites.
struct ProfileFriendsRow: View {
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends

    var body: some View {
        if friends.access != .unavailable, !Platform.isMac {
            let state = friends.state
            let count = state.waiting + state.unseen
            Button { app.friendsUI.open(.friends) } label: {
                HStack(spacing: 14) {
                    if state.friends.isEmpty {
                        Image(systemName: "person.2.fill")
                            .font(.scaled(.body).weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 40, height: 40)
                            .background(Color.blue.gradient, in: .rect(cornerRadius: 10, style: .continuous))
                    } else {
                        FacesStack(faces: state.friends.prefix(3).map(Face.init), size: 36, limit: 3, ring: .clear)
                    }
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Friends").font(.scaled(.body).weight(.semibold))
                        Text(line(state)).font(.scaled(.footnote)).foregroundStyle(.secondary).lineLimit(2)
                    }
                    .multilineTextAlignment(.leading)
                    Spacer(minLength: 8)
                    if count > 0 {
                        Text("\(count)")
                            .font(.scaled(.footnote).weight(.bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 2)
                            .background(.red, in: .capsule)
                    }
                    Image(systemName: "chevron.right").font(.scaled(.footnote).weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(14)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .friendsCard(cornerRadius: 20)
            .accessibilityElement(children: .combine)
        }
    }

    private func line(_ state: FriendsState) -> String {
        guard friends.access != .noAccount, !state.friends.isEmpty else { return "Send songs, listen together, keep playlists together" }
        let listening = state.listening.count
        if listening > 0 { return listening == 1 ? "\(state.listening[0].name.firstName) is listening now" : "\(listening) are listening now" }
        return state.friends.count == 1 ? "1 friend" : "\(state.friends.count) friends"
    }
}

// MARK: - Shared playlists elsewhere

/// A shared playlist among the listener's own, in Library: its cover, with the faces of those in it.
struct SharedPlaylistTile: View {
    let playlist: SharedPlaylist
    let width: CGFloat
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @Environment(Player.self) private var player

    var body: some View {
        let model = app.friendsUI.playlist(playlist.id, friends)
        Group {
            if Platform.isMac {
                MacCoverCard(title: playlist.name, subtitle: countOfSongs(playlist.songs), width: width,
                             onPlay: model.rows.isEmpty ? nil : { player.play(model.songs) }) { cover(model, radius: 10) }
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    cover(model, radius: 10).zoomSource(.sharedPlaylist(playlist.id))
                    Text(playlist.name).font(.scaled(.subheadline).weight(.medium)).lineLimit(1)
                    Text(countOfSongs(playlist.songs)).font(.scaled(.footnote)).foregroundStyle(.secondary)
                }
                .frame(width: width, alignment: .leading)
                .contentShape(.rect)
            }
        }
        .contextMenu {
            Button("Play", systemImage: "play") { player.play(model.songs) }.disabled(model.rows.isEmpty)
            if playlist.isMine { Button("Invite Friends…", systemImage: "person.badge.plus") { app.friendsUI.present(.inviteToPlaylist(playlist.id)) } }
        }
        .task(id: playlist.changed) { model.read() }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(playlist.name), \(countOfSongs(playlist.songs)), shared with \(friends.state.faces(of: playlist).map(\.name).formatted(.list(type: .and)))")
        .accessibilityAddTraits(.isButton)
    }

    private func cover(_ model: SharedPlaylistModel, radius: CGFloat) -> some View {
        PlaylistMosaic(songs: model.songs, size: width, cornerRadius: radius)
            .overlay(alignment: .bottomLeading) {
                FacesStack(faces: friends.state.faces(of: playlist), size: 26, limit: 3).padding(8)
            }
    }
}

/// A shared playlist in Add to Playlist, ticked while it holds the songs, as the others there are.
struct SharedPlaylistCheckRow: View {
    let playlist: SharedPlaylist
    let songs: [Song]
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @State private var changes = 0

    var body: some View {
        let model = app.friendsUI.playlist(playlist.id, friends)
        let ids = Set(songs.map(\.id))
        let held = ids.intersection(model.songIDs).count
        let state = MembershipMark.State(held: held, of: ids.count)
        Button {
            changes += 1
            if state == .all { model.remove(songs) } else { model.add(songs) }
        } label: {
            HStack(spacing: 14) {
                PlaylistMosaic(songs: model.songs, size: 52, cornerRadius: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.name).font(.scaled(.body).weight(.medium)).lineLimit(1)
                    Text([countOfSongs(model.isLoaded ? model.rows.count : playlist.songs), state == .some ? "\(held) of these in it" : nil]
                        .compactMap { $0 }.joined(separator: " · "))
                        .font(.scaled(.subheadline)).foregroundStyle(.secondary)
                }
                Spacer()
                FacesStack(faces: friends.state.faces(of: playlist), size: 24, limit: 2)
                MembershipMark(state: state)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // Ticked or not isn't known until it was read.
        .disabled(!model.isLoaded)
        .task(id: playlist.changed) { model.read() }
        .sensoryFeedback(.selection, trigger: changes)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(state == .all ? .isSelected : [])
    }
}

/// Starts a shared playlist from one of the listener's own.
struct MakeSharedButton: View {
    let playlist: UserPlaylist
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends

    var body: some View {
        if friends.access == .open, !friends.state.friends.isEmpty {
            Button("Share with Friends…", systemImage: "person.2") {
                app.friendsUI.present(.newPlaylist(name: playlist.name, summary: playlist.summary ?? "", songs: playlist.songs))
            }
        }
    }
}
