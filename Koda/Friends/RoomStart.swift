import KodaCore
import SwiftUI

/// Getting into a room somebody else has: out of the one this device is in first, since there is
/// only ever one.
@MainActor
enum RoomJoin {
    static func answer(_ id: String, app: AppModel) async -> CloudFriends.Outcome {
        let room = app.friends.room
        if room.room != nil || room.joining != nil {
            room.leave()
            // The client refuses a second one until it has left the first.
            for _ in 0..<50 where app.friends.state.room != nil { try? await Task.sleep(for: .milliseconds(100)) }
        }
        return await app.friends.perform("room_answer", ["room": id, "join": true])
    }

    /// From a banner, with no button left to show how it goes.
    static func join(_ id: String, app: AppModel) {
        Task {
            switch await answer(id, app: app) {
            case .done: show(app: app)
            case .waiting: app.friendsUI.say("You join once you're back online", symbol: "clock.fill")
            case .refused(let problem): app.friends.problem = problem
            }
        }
    }

    /// The room comes up while the host lets this device in.
    static func show(app: AppModel) {
        if app.friends.state.room != nil { app.friendsUI.showRoom() }
    }
}

/// A new room, starting with what is on: its name, who is asked, and who may control it.
struct StartRoomView: View {
    @State var chosen: Set<String>
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var isOpen = true
    @State private var work = FriendsWork()

    var body: some View {
        let item = onNow
        let watches = item?.kind == "video"
        NavigationStack {
            Form {
                Section {
                    if let item {
                        HStack(spacing: 14) {
                            ItemArtwork(item: item, size: 56)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.title).font(.scaled(.headline)).lineLimit(2)
                                Text(item.artist).font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                            }
                        }
                        .accessibilityElement(children: .combine)
                    } else {
                        Label("Nothing is on yet. Whatever you play next, everyone hears.", systemImage: "music.note")
                            .font(.scaled(.subheadline))
                            .foregroundStyle(.secondary)
                    }
                    TextField("Name", text: $title.clipped(to: FriendsText.roomTitleBytes), prompt: Text(defaultTitle(watches)))
                    ProblemLine(text: work.problem)
                }
                Section {
                    FriendsPicker(chosen: $chosen)
                } header: {
                    Text("Who's Coming")
                } footer: {
                    Text("They can join as long as the room is on, and hear everything at the same moment as you. Each of you plays it on your own device.")
                }
                Section {
                    Toggle("Everyone Can Control", isOn: $isOpen)
                } footer: {
                    Text("Anyone in the room can play, pause, skip and add to the queue. You can change it any time.")
                }
            }
            .formStyle(.grouped)
            .navigationTitle(watches ? "Watch Together" : "Listen Together")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button { start(item, title: title.isEmpty ? defaultTitle(watches) : title) } label: {
                        WaitingLabel(title: "Start", isWaiting: work.isBusy)
                    }
                    .disabled(chosen.isEmpty || work.isBusy)
                }
            }
        }
        .frame(minWidth: Platform.isMac ? 460 : nil, minHeight: Platform.isMac ? 600 : nil)
    }

    /// The song or the video that is on: whichever sounds, else the one the listener is at.
    private var onNow: CloudSendItem? {
        let videos = app.videos
        if let video = videos.current, !videos.isLive, videos.isPlaying || (!player.wantsToPlay && (videos.isOnItsPage || player.current == nil)) {
            return CloudSendItem(video: video)
        }
        return player.current.map { CloudSendItem(heard: $0) }
    }

    private func defaultTitle(_ watches: Bool) -> String {
        let name = friends.state.me.name.firstName
        guard !name.isEmpty else { return watches ? "Watching Together" : "Listening Together" }
        return "\(name)'s Room"
    }

    private func start(_ item: CloudSendItem?, title: String) {
        let invite = friends.state.friends.map(\.id).filter(chosen.contains)
        work.run("start") {
            await friends.perform("room_start", ["title": title.trimmingCharacters(in: .whitespacesAndNewlines), "item": item.map { $0.json as Any } ?? NSNull(),
                                                 "invite": invite, "open_control": isOpen])
        } then: { _, isLater in
            guard !isLater else {
                app.friendsUI.say("The room starts once you're online", symbol: "clock.fill")
                return dismiss()
            }
            app.friendsUI.showRoom()
        }
    }
}

/// More people for the room that is on; the host's to do.
struct InviteToRoomView: View {
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @Environment(CloudRoom.self) private var room
    @Environment(\.dismiss) private var dismiss
    @State private var chosen: Set<String> = []
    @State private var work = FriendsWork()

    var body: some View {
        let already = Set((room.room?.members.map(\.id) ?? []) + (room.room?.invited ?? []))
        NavigationStack {
            Form {
                Section { FriendsPicker(chosen: $chosen, already: already) } footer: { ProblemLine(text: work.problem) }
            }
            .formStyle(.grouped)
            .navigationTitle("Invite to the Room")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: close) }
                ToolbarItem(placement: .confirmationAction) {
                    Button(action: invite) { WaitingLabel(title: "Invite", isWaiting: work.isBusy) }
                        .disabled(chosen.isEmpty || work.isBusy)
                }
            }
        }
        .frame(minWidth: Platform.isMac ? 420 : nil, minHeight: Platform.isMac ? 480 : nil)
    }

    private func invite() {
        let to = friends.state.friends.filter { chosen.contains($0.id) }
        work.run("invite") { await friends.perform("room_invite", ["invite": to.map(\.id)]) } then: { _, _ in
            app.friendsUI.say(to.count == 1 ? "Asked \(to[0].name.firstName)" : "Asked \(to.count) friends", symbol: "paperplane.fill")
            close()
        }
    }

    /// Back to the room it was opened from, which this sheet took the place of on the iPhone.
    private func close() {
        if Platform.isMac || app.videos.isFullScreen { dismiss() } else { app.friendsUI.showRoom() }
    }
}
