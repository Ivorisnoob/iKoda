import KodaCore
import SwiftUI

/// One mix out of what two friends play: how much they have in common, then the songs, each with
/// whose it is. Opening it brings the two portraits together and counts the number up.
struct BlendView: View {
    let id: String
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(\.dismiss) private var dismiss
    @State private var isEnding = false
    @State private var work = FriendsWork()

    var body: some View {
        if let blend = friends.state.blends.first(where: { $0.id == id }) {
            let friend = friends.state.face(blend.with)
            Group {
                if Platform.isMac { macPage(blend, friend) } else { phonePage(blend, friend) }
            }
            .navigationTitle("Blend")
            .confirmationDialog("End Your Blend with \(friend.firstName)?", isPresented: $isEnding, titleVisibility: .visible) {
                Button("End Blend", role: .destructive, action: end)
            } message: {
                Text("The mix goes away for both of you. Playlists saved from it stay, and so do you two.")
            }
            .alert("That Didn't Work", isPresented: Binding(get: { work.problem != nil }, set: { if !$0 { work.problem = nil } })) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(work.problem ?? "")
            }
        } else if friends.access == .opening || friends.state.busy.contains("blend_answer") {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ContentUnavailableView("This Blend Has Ended", systemImage: "circle.lefthalf.filled",
                                   description: Text("You can start a new one from your friend's page."))
        }
    }

    private func phonePage(_ blend: Blend, _ friend: Face) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                BlendReveal(blend: blend, me: Face(friends.state.me), friend: friend).padding(.bottom, 20)
                OfflineLine().padding(.horizontal, 20).padding(.bottom, 12)
                if blend.isReady {
                    let songs = songs(blend)
                    PlayShuffleButtons(play: { player.play(songs.map(\.song)) }, shuffle: { shuffle(songs) }).padding(.horizontal, 20).padding(.bottom, 12)
                    ForEach(Array(songs.enumerated()), id: \.element.song.id) { index, entry in
                        SongRow(song: entry.song, people: whose(entry.whose, friend)) { player.play(songs.map(\.song), startAt: index) }
                            .padding(.leading, 20)
                            .padding(.trailing, 12)
                    }
                }
            }
            .padding(.bottom, 24)
        }
        .background { BlendGlow(me: Face(friends.state.me), friend: friend) }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu("More", systemImage: "ellipsis") { actions(blend, friend) }
            }
        }
    }

    private func macPage(_ blend: Blend, _ friend: Face) -> some View {
        MacPage(spacing: 28) {
            BlendReveal(blend: blend, me: Face(friends.state.me), friend: friend).frame(maxWidth: .infinity)
            OfflineLine().padding(.horizontal, MacMetrics.gutter)
            if blend.isReady {
                let songs = songs(blend)
                HStack(spacing: 12) {
                    PlayShuffleButtons(play: { player.play(songs.map(\.song)) }, shuffle: { shuffle(songs) }).frame(maxWidth: 320)
                    MacMoreMenu { actions(blend, friend) }
                }
                .frame(maxWidth: .infinity)
                MacTrackList(songs: songs.map(\.song), play: { player.play(songs.map(\.song), startAt: $0) }, people: { whose(songs[$0].whose, friend) })
            } else {
                MacMoreMenu { actions(blend, friend) }.frame(maxWidth: .infinity)
            }
        }
        .background { BlendGlow(me: Face(friends.state.me), friend: friend) }
    }

    @ViewBuilder
    private func actions(_ blend: Blend, _ friend: Face) -> some View {
        if blend.isReady {
            let songs = songs(blend).map(\.song)
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { player.playNext(songs) }
            Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue(songs) }
            Button("Save as a Playlist", systemImage: "square.and.arrow.down") {
                let playlist = library.createPlaylist(named: "Blend with \(friend.firstName)", songs: songs)
                library.setPlaylistSummary(playlist.id, to: "Saved from a blend on \(Date().formatted(date: .long, time: .omitted))")
                app.friendsUI.say("Saved to your playlists")
            }
            Divider()
        }
        Button("Show \(friend.firstName)", systemImage: "person.crop.circle") { app.open(.friend(friend.id)) }
        Button("End Blend…", systemImage: "xmark.circle", role: .destructive) { isEnding = true }
    }

    private struct Entry { let song: Song, whose: Blend.Whose }

    /// Each song once, should both have it under one id twice.
    private func songs(_ blend: Blend) -> [Entry] {
        var seen = Set<String>()
        return blend.songs.compactMap { entry in
            guard let song = entry.item.song, seen.insert(song.id).inserted else { return nil }
            return Entry(song: song, whose: entry.whose)
        }
    }

    private func whose(_ whose: Blend.Whose, _ friend: Face) -> RowPeople {
        let me = Face(friends.state.me)
        return switch whose {
        case .both: RowPeople(faces: [me, friend], label: "You both play this")
        case .me: RowPeople(faces: [me], label: "From you")
        case .them: RowPeople(faces: [friend], label: "From \(friend.name)")
        }
    }

    private func shuffle(_ songs: [Entry]) {
        guard !songs.isEmpty else { return }
        player.play(songs.map(\.song), startAt: Int.random(in: songs.indices), shuffled: true)
    }

    private func end() {
        work.run("end") { await friends.perform("blend_end", ["blend": id]) } then: { _, isLater in
            if isLater { app.friendsUI.say("It ends once you're back online", symbol: "clock.fill") }
            dismiss()
        }
    }
}

/// The two portraits coming together and the number counting up between them, once a visit; with
/// Reduce Motion they are together from the start.
private struct BlendReveal: View {
    let blend: Blend
    let me: Face
    let friend: Face
    @State private var isTogether = false
    @State private var isCounted = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 18) {
            HStack(spacing: isTogether ? -34 : 44) {
                FriendPicture(me, size: 116, ring: .platformBackground)
                    .rotationEffect(.degrees(isTogether ? 0 : -8))
                FriendPicture(friend, size: 116, ring: .platformBackground)
                    .rotationEffect(.degrees(isTogether ? 0 : 8))
            }
            .shadow(color: .black.opacity(0.2), radius: 18, y: 10)
            .opacity(blend.isReady ? 1 : 0.85)
            .accessibilityHidden(true)
            VStack(spacing: 4) {
                if blend.isReady {
                    CountingPercent(value: isCounted ? Double(blend.matchPercent) : 0)
                        .font(.scaledSystem(size: 60, weight: .bold))
                        .fontDesign(.rounded)
                        .accessibilityLabel("\(blend.matchPercent) percent in common")
                    Text("You and \(friend.firstName)").font(.scaled(.title3).bold())
                    Text(words).font(.scaled(.subheadline)).foregroundStyle(.secondary)
                    Text("New every week").font(.scaled(.footnote)).foregroundStyle(.tertiary)
                } else {
                    Text("You and \(friend.firstName)").font(.scaled(.title2).bold())
                    Text("Your blend is ready as soon as you're both in it. It's made on your devices from what each of you plays most.")
                        .font(.scaled(.subheadline))
                        .foregroundStyle(.secondary)
                    Label("Waiting for \(friend.firstName)", systemImage: "clock").font(.scaled(.footnote).weight(.medium)).foregroundStyle(.secondary).padding(.top, 8)
                }
            }
            .multilineTextAlignment(.center)
            .frame(maxWidth: 380)
        }
        .padding(.horizontal, 24)
        .padding(.top, 24)
        .sensoryFeedback(.success, trigger: isCounted) { _, counted in counted && !reduceMotion }
        // The blend that becomes ready while its page is open is revealed too.
        .task(id: blend.isReady) {
            guard blend.isReady, !isCounted else { return }
            guard !reduceMotion else {
                isTogether = true
                isCounted = true
                return
            }
            try? await Task.sleep(for: .milliseconds(350))
            withAnimation(.spring(duration: 0.9, bounce: 0.35)) { isTogether = true }
            try? await Task.sleep(for: .milliseconds(450))
            withAnimation(.easeOut(duration: 1.3)) { isCounted = true }
        }
    }

    private var words: String {
        switch blend.matchPercent {
        case 70...: "You could share one pair of headphones"
        case 35..<70: "Enough in common to agree, enough to surprise you"
        default: "You two have a lot to show each other"
        }
    }
}

/// A whole number that passes through every one on its way.
private struct CountingPercent: View, Animatable {
    var value: Double

    nonisolated var animatableData: Double {
        get { value }
        set { value = newValue }
    }

    var body: some View { Text("\(Int(value.rounded()))%").monospacedDigit() }
}

/// Both portraits' colours, meeting behind the reveal.
private struct BlendGlow: View {
    let me: Face
    let friend: Face

    var body: some View {
        ZStack {
            LinearGradient(colors: [me.palette.mesh[4].opacity(0.45), .clear], startPoint: .topLeading, endPoint: .center)
            LinearGradient(colors: [friend.palette.mesh[4].opacity(0.45), .clear], startPoint: .topTrailing, endPoint: .center)
        }
        .frame(height: 520)
        .frame(maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// A blend among others: both portraits and how much they have in common.
struct BlendTile: View {
    let blend: Blend
    @Environment(CloudFriends.self) private var friends

    var body: some View {
        let friend = friends.state.face(blend.with)
        HStack(spacing: 12) {
            FacesStack(faces: [Face(friends.state.me), friend], size: 44, limit: 2, ring: .clear)
            VStack(alignment: .leading, spacing: 1) {
                Text("You and \(friend.firstName)").font(.scaled(.subheadline).weight(.semibold)).lineLimit(1)
                Text(blend.isReady ? "Blend, \(blend.matchPercent)% in common" : "Waiting for \(friend.firstName)")
                    .font(.scaled(.footnote)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .padding(.vertical, 12)
        .padding(.leading, 12)
        .padding(.trailing, 18)
        .contentShape(.rect)
        .friendsCard(cornerRadius: 20)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Blend with \(friend.name). \(blend.isReady ? "\(blend.matchPercent) percent in common" : "Waiting for them")")
        .accessibilityAddTraits(.isButton)
    }
}
