import KodaCore
import SwiftUI

/// "Send to a Friend…" beside Send to Device in every menu; nothing without friends.
struct SendToFriendButton: View {
    let item: CloudSendItem
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends

    var body: some View {
        if friends.access == .open, !friends.state.friends.isEmpty {
            Button("Send to a Friend…", systemImage: "paperplane") { app.friendsUI.send(item) }
        }
    }
}

/// Sending something: what, to whom, and a few words. Without an item, a song is picked first.
struct SendToFriendView: View {
    let item: CloudSendItem?
    @State var chosen: Set<String>
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @Environment(\.dismiss) private var dismiss
    @State private var picked: CloudSendItem?
    @State private var note = ""
    @State private var work = FriendsWork()

    var body: some View {
        NavigationStack {
            Group {
                if let item = item ?? picked {
                    form(item)
                } else {
                    SongPicker(title: "Send a Song") { song in withAnimation(.smooth) { picked = song } }
                }
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
        }
        .frame(minWidth: Platform.isMac ? 460 : nil, minHeight: Platform.isMac ? 560 : nil)
        #if os(iOS)
        .presentationDetents(item == nil ? [.large] : [.medium, .large])
        #endif
    }

    private func form(_ item: CloudSendItem) -> some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    ItemArtwork(item: item, size: 56)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(item.title).font(.scaled(.headline)).lineLimit(2)
                        Text(item.kindLine).font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .accessibilityElement(children: .combine)
                HStack(alignment: .firstTextBaseline) {
                    TextField("Message", text: $note.clipped(to: FriendsText.sendNoteBytes), prompt: Text("Say something (optional)"), axis: .vertical)
                        .labelsHidden()
                        .lineLimit(1...4)
                    BytesLeft(text: note, limit: FriendsText.sendNoteBytes)
                }
                ProblemLine(text: work.problem)
            }
            Section("To") { FriendsPicker(chosen: $chosen) }
        }
        .formStyle(.grouped)
        .navigationTitle("Send to a Friend")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button { send(item) } label: { WaitingLabel(title: "Send", isWaiting: work.isBusy) }
                    .disabled(chosen.isEmpty || work.isBusy)
            }
        }
    }

    private func send(_ item: CloudSendItem) {
        // In the order of the list, and only those who still are friends.
        let to = friends.state.friends.filter { chosen.contains($0.id) }
        guard !to.isEmpty else { return }
        work.run("send") {
            await friends.perform("send_item", ["to": to.map(\.id), "item": item.json, "note": note.trimmingCharacters(in: .whitespacesAndNewlines)])
        } then: { _, isLater in
            let names = to.count == 1 ? to[0].name.firstName : "\(to.count) friends"
            app.friendsUI.say(isLater ? "Goes to \(names) when you're back online" : "Sent to \(names)", symbol: "paperplane.fill")
            dismiss()
        }
    }
}

// MARK: - Sent to You

/// What friends sent, newest first by day. An item counts as seen once it was on screen for a
/// moment, or was played or opened.
struct ReceivedView: View {
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends

    private struct Day: Identifiable {
        let id: Date
        var items: [ReceivedItem]
    }

    private var days: [Day] {
        var days: [Day] = []
        for item in friends.state.received {
            let day = Calendar.current.startOfDay(for: item.sent ?? .distantPast)
            if days.last?.id == day { days[days.count - 1].items.append(item) } else { days.append(Day(id: day, items: [item])) }
        }
        // Lists come newest first; one that doesn't still has each day once.
        var merged: [Date: Int] = [:], out: [Day] = []
        for day in days {
            if let index = merged[day.id] { out[index].items += day.items } else { merged[day.id] = out.count; out.append(day) }
        }
        return out
    }

    var body: some View {
        Group {
            switch friends.access {
            case .noAccount, .unavailable: FriendsView()
            case .opening: SongListSkeleton().frame(maxHeight: .infinity, alignment: .top).padding(.top, 20)
            case .open where friends.state.received.isEmpty: empty
            case .open: list
            }
        }
        .navigationTitle("Sent to You")
        .onAppear { FriendsNotifications.clear() }
    }

    private var empty: some View {
        ContentUnavailableView {
            Label("Nothing Yet", systemImage: "tray")
        } description: {
            Text("Songs, albums and videos your friends send you land here. Send one first, it's contagious.")
        } actions: {
            if !friends.state.friends.isEmpty {
                Button("Send a Song…") { app.friendsUI.send(nil) }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
            }
        }
    }

    @ViewBuilder
    private var list: some View {
        if Platform.isMac {
            MacPage(spacing: 26) {
                MacPageTitle(title: "Sent to You") {
                    Button("Send a Song", systemImage: "paperplane") { app.friendsUI.send(nil) }
                        .buttonStyle(.glass)
                        .controlSize(.large)
                        .disabled(friends.state.friends.isEmpty)
                }
                OfflineLine().friendsMargin()
                LazyVStack(alignment: .leading, spacing: 26) {
                    ForEach(days) { day in
                        VStack(alignment: .leading, spacing: 6) {
                            MacSectionTitle(title: title(day.id))
                            ForEach(day.items) { item in
                                ReceivedRow(item: item)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 8)
                                    .friendsCard(cornerRadius: 16)
                                    .contextMenu { ReceivedMenuItems(item: item) }
                            }
                        }
                    }
                }
                .frame(maxWidth: 760, alignment: .leading)
                .friendsMargin()
            }
        } else {
            List {
                if friends.isOffline { OfflineLine().listRowSeparator(.hidden) }
                ForEach(days) { day in
                    Section(title(day.id)) {
                        ForEach(day.items) { item in
                            ReceivedRow(item: item)
                                .contextMenu { ReceivedMenuItems(item: item) }
                                .swipeActions(edge: .trailing) {
                                    Button("Remove", systemImage: "trash", role: .destructive) { friends.send("remove_item", ["letter_id": item.id]) }
                                    if friends.state.friend(item.from) != nil {
                                        Button("Reply", systemImage: "arrowshape.turn.up.left.fill") { app.friendsUI.send(nil, to: [item.from]) }
                                            .tint(.blue)
                                    }
                                }
                        }
                    }
                }
            }
            .listStyle(.plain)
            .animation(.smooth, value: friends.state.received.map(\.id))
        }
    }

    private func title(_ day: Date) -> String {
        if day < .init(timeIntervalSince1970: 0) { return "Earlier" }
        if Calendar.current.isDateInToday(day) { return "Today" }
        if Calendar.current.isDateInYesterday(day) { return "Yesterday" }
        let isThisYear = Calendar.current.isDate(day, equalTo: .now, toGranularity: .year)
        return isThisYear ? day.formatted(.dateTime.weekday(.wide).day().month(.wide)) : day.formatted(.dateTime.day().month(.wide).year())
    }
}

private struct ReceivedRow: View {
    let item: ReceivedItem
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @Environment(Player.self) private var player

    var body: some View {
        let face = friends.state.friend(item.from).map(Face.init) ?? Face(id: item.from, name: item.name)
        HStack(alignment: .top, spacing: 12) {
            Button(action: open) {
                HStack(alignment: .top, spacing: 14) {
                    ItemArtwork(item: item.item, size: 60)
                        .overlay {
                            if item.item.isSong, player.current?.id == item.item.youtubeID {
                                RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.black.opacity(0.45))
                                NowPlayingBars(isPlaying: player.wantsToPlay)
                            }
                        }
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 6) {
                            FriendPicture(face, size: 18)
                            Text(item.name).font(.scaled(.footnote).weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
                            if !item.isSeen {
                                Circle().fill(.tint).frame(width: 8, height: 8).accessibilityLabel("New")
                            }
                        }
                        Text(item.item.title).font(.scaled(.body).weight(.medium)).lineLimit(2)
                        Text(item.item.kindLine).font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                        if !item.note.isEmpty {
                            Text("“\(item.note)”")
                                .font(.scaled(.subheadline))
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.top, 2)
                        }
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if Platform.isMac { MacMoreMenu(size: 28, isGlass: false) { ReceivedMenuItems(item: item) } }
        }
        .padding(.vertical, Platform.isMac ? 0 : 4)
        // Looked at for a moment is seen; scrolled past isn't.
        .task(id: item.isSeen) {
            guard !item.isSeen else { return }
            try? await Task.sleep(for: .seconds(2.5))
            if !Task.isCancelled { friends.send("seen_item", ["letter_id": item.id]) }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAction(named: "Reply with a Song") { app.friendsUI.send(nil, to: [item.from]) }
        .accessibilityAction(named: "Remove") { friends.send("remove_item", ["letter_id": item.id]) }
    }

    private func open() {
        if !item.isSeen { friends.send("seen_item", ["letter_id": item.id]) }
        app.friendsUI.open(item.item)
    }
}

private struct ReceivedMenuItems: View {
    let item: ReceivedItem
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends

    var body: some View {
        if friends.state.friend(item.from) != nil {
            Button("Reply with a Song…", systemImage: "arrowshape.turn.up.left") { app.friendsUI.send(nil, to: [item.from]) }
            Button("Show \(item.name.firstName)", systemImage: "person.crop.circle") { app.open(.friend(item.from)) }
        }
        Section {
            if let song = item.item.song { SongMenuItems(song: song) } else { ItemMenuItems(item: item.item) }
        }
        Section {
            Button("Remove", systemImage: "trash", role: .destructive) { friends.send("remove_item", ["letter_id": item.id]) }
        }
    }
}
