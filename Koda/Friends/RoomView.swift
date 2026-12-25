import KodaCore
import SwiftUI

/// The room this device is in: who is here, what plays, what comes next with who added it, and
/// the chat. One view in three places: a sheet on the iPhone, a column beside the page on the
/// Mac, and a panel beside a full-screen video on both.
struct RoomView: View {
    enum Place { case sheet, column, besideVideo }

    let place: Place
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @Environment(CloudRoom.self) private var room
    @State private var tab: Tab = .upNext
    @State private var isEnding = false
    /// Rows as they were just dragged, until the host's next word has them so.
    @State private var dragged: [String]?
    @State private var draft = ""
    @FocusState private var isTyping: Bool

    private enum Tab: Hashable { case upNext, chat }

    /// What is one tap away; the room takes any.
    static let reactions = ["❤️", "🔥", "😂", "🎉", "👏", "😮"]

    var body: some View {
        Group {
            if let here = room.room {
                content(here)
            } else if let joining = room.joining {
                Joining(room: joining)
            } else {
                ContentUnavailableView("The Room Is Over", systemImage: "person.2.slash")
            }
        }
        .confirmationDialog("End the Room?", isPresented: $isEnding, titleVisibility: .visible) {
            Button("End for Everyone", role: .destructive) { leave(ending: true) }
        } message: {
            Text("What you're playing plays on for you. To keep the room going without you, make someone else the host first.")
        }
    }

    private func leave(ending: Bool) {
        room.leave(endingForAll: ending)
        app.friendsUI.closeRoom()
    }

    // MARK: The list

    private func content(_ here: Room) -> some View {
        VStack(spacing: 0) {
            header(here)
            ScrollViewReader { proxy in
                List {
                    Group {
                        people(here)
                        RoomStateLine()
                        OnNowRow()
                        reactionBar
                    }
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 6, leading: margin, bottom: 6, trailing: margin))
                    Section {
                        switch tab {
                        case .upNext: queue(here)
                        case .chat: chat(here)
                        }
                    } header: {
                        tabs.textCase(nil)
                    }
                    .listRowBackground(Color.clear)
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .scrollEdgeEffectStyle(.soft, for: .all)
                .onChange(of: here.chat.last?.id) { _, last in
                    if tab == .chat, let last { withAnimation(.smooth) { proxy.scrollTo(last, anchor: .bottom) } }
                }
                .onChange(of: tab) { _, tab in
                    if tab == .chat, let last = here.chat.last?.id { withAnimation(.smooth) { proxy.scrollTo(last, anchor: .bottom) } }
                }
                .onChange(of: isTyping) { _, typing in
                    guard typing, let last = here.chat.last?.id else { return }
                    withAnimation(.smooth) { proxy.scrollTo(last, anchor: .bottom) }
                }
            }
            if tab == .chat { chatField }
        }
        .onChange(of: tab == .chat, initial: true) { _, isChat in room.isChatOnScreen = isChat }
        .onDisappear {
            room.isChatOnScreen = false
            app.friendsUI.isTyping = false
        }
        // The video's one-letter keys on the Mac stand back while a message is written.
        .onChange(of: isTyping) { _, isTyping in app.friendsUI.isTyping = isTyping }
        // The host has said how the queue is now, or never will.
        .onChange(of: here.playback?.version) { dragged = nil }
        .task(id: dragged) {
            guard dragged != nil else { return }
            try? await Task.sleep(for: .seconds(4))
            if !Task.isCancelled { dragged = nil }
        }
    }

    private var margin: CGFloat { place == .column ? 14 : 20 }

    private func header(_ here: Room) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                Text(here.title.isEmpty ? "Your Room" : here.title)
                    .font(.scaled(.headline))
                    .lineLimit(1)
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 6) {
                    LiveDot(size: 7)
                    Text(here.isHosting ? "You're hosting" : "Hosted by \(here.hostName?.firstName ?? "a friend")").lineLimit(1)
                }
                .font(.scaled(.footnote))
                .foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Menu {
                if here.isHosting {
                    Toggle("Everyone Can Control", systemImage: "slider.horizontal.3", isOn: Binding(get: { here.isOpen }, set: { room.setOpenToAll($0) }))
                    Button("Invite…", systemImage: "person.badge.plus") { app.friendsUI.present(.inviteToRoom) }
                    Divider()
                    Button("End Room…", systemImage: "xmark.circle", role: .destructive) { isEnding = true }
                } else {
                    if room.held == nil, room.canControl {
                        Button("Pause Only Here", systemImage: "pause.circle") { room.pauseHere() }
                    }
                    Button("Leave Room", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { leave(ending: false) }
                }
            } label: {
                Image(systemName: "ellipsis").font(.scaled(.body).weight(.semibold)).frame(width: 34, height: 34)
            }
            .menuStyle(.button)
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Room Options")
            if place != .sheet {
                Button { app.friendsUI.showRoom(false) } label: {
                    Image(systemName: "xmark").font(.scaled(.body).weight(.semibold)).frame(width: 34, height: 34)
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .accessibilityLabel("Close")
                .help("Close")
            }
        }
        .padding(.horizontal, margin)
        .padding(.top, place == .sheet ? 20 : 10)
        .padding(.bottom, 8)
    }

    // MARK: Who is here

    private func people(_ here: Room) -> some View {
        ScrollView(.horizontal) {
            HStack(alignment: .top, spacing: 14) {
                ForEach(here.members) { member in
                    PersonHere(member: member, isHost: member.id == here.host, canGiveHost: here.isHosting && !member.isMe)
                }
                ForEach(here.invited.filter { id in !here.members.contains { $0.id == id } }, id: \.self) { id in
                    let face = friends.state.face(id)
                    PersonCell(name: face.firstName, note: "Invited") { FriendPicture(face, size: 52).opacity(0.45) }
                }
                if here.isHosting {
                    Button { app.friendsUI.present(.inviteToRoom) } label: {
                        PersonCell(name: "Invite") {
                            Image(systemName: "plus").font(.scaled(.title3).weight(.semibold)).frame(width: 52, height: 52).background(.fill.tertiary, in: .circle)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
            .animation(.smooth, value: here.members.map(\.id))
        }
        .scrollIndicators(.hidden)
        .scrollClipDisabled()
    }

    // MARK: Reactions

    private var reactionBar: some View {
        HStack(spacing: 0) {
            ForEach(Self.reactions, id: \.self) { emoji in
                Button { room.react(emoji) } label: {
                    Text(emoji).font(.system(size: 26)).frame(maxWidth: .infinity, minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(ReactionStyle())
                .accessibilityLabel("React with \(emoji)")
            }
        }
        .padding(.horizontal, 6)
        .background(.fill.quaternary, in: .capsule)
        .sensoryFeedback(.impact(weight: .light), trigger: room.reactions.last { $0.isMine }?.id)
    }

    private var tabs: some View {
        Picker("Show", selection: $tab.animation(.smooth(duration: 0.25))) {
            Text("Up Next").tag(Tab.upNext)
            Text(room.unread > 0 ? "Chat (\(room.unread))" : "Chat").tag(Tab.chat)
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .padding(.vertical, 4)
        // The Mac's list gives a header no margin of its own; the iPhone's does.
        .padding(.horizontal, place == .column ? margin : 0)
    }

    // MARK: Up next

    private var rows: [CloudRoom.Row] {
        let rows = room.upNext
        guard let dragged else { return rows }
        let places = Dictionary(dragged.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return rows.sorted { (places[$0.id] ?? .max) < (places[$1.id] ?? .max) }
    }

    @ViewBuilder
    private func queue(_ here: Room) -> some View {
        let rows = rows
        if rows.isEmpty {
            Text(room.canControl ? "Nothing up next. Add songs from any song's menu, and everyone hears them." : "Nothing up next.")
                .font(.scaled(.subheadline))
                .foregroundStyle(.secondary)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 12, leading: margin, bottom: 12, trailing: margin))
        }
        ForEach(rows) { row in
            QueueLine(row: row, addedBy: row.addedBy.flatMap { $0 == here.host ? nil : friends.state.face($0) })
                .contentShape(.rect)
                .onTapGesture { if room.canControl { room.playNow(row) } }
                .contextMenu {
                    if room.canControl {
                        Button("Play Now", systemImage: "play") { room.playNow(row) }
                        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { move(row, in: rows, to: 0) }
                        Button("Remove for Everyone", systemImage: "minus.circle", role: .destructive) { room.remove(row) }
                        Divider()
                    }
                    if let song = row.item.song { AddToPlaylistMenu(songs: [song]) }
                }
                .swipeActions(edge: .trailing) {
                    if room.canControl { Button("Remove", systemImage: "minus.circle", role: .destructive) { room.remove(row) } }
                }
                .listRowInsets(EdgeInsets(top: 6, leading: margin, bottom: 6, trailing: margin))
                .accessibilityAddTraits(room.canControl ? .isButton : [])
        }
        .onMove(perform: room.canControl ? { source, destination in
            guard let from = source.first else { return }
            move(rows[from], in: rows, to: destination > from ? destination - 1 : destination)
        } : nil)
    }

    private func move(_ row: CloudRoom.Row, in rows: [CloudRoom.Row], to index: Int) {
        // The host's own player has it at once; anyone else waits for the host.
        if room.isFollowing {
            var ids = rows.map(\.id).filter { $0 != row.id }
            ids.insert(row.id, at: min(index, ids.count))
            dragged = ids
        }
        room.move(row, to: index)
    }

    // MARK: Chat

    @ViewBuilder
    private func chat(_ here: Room) -> some View {
        if here.chat.isEmpty {
            Text("Say something about what's on. The chat is only for those in the room, and goes with it.")
                .font(.scaled(.subheadline))
                .foregroundStyle(.secondary)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 12, leading: margin, bottom: 12, trailing: margin))
        }
        ForEach(Array(here.chat.enumerated()), id: \.element.id) { index, line in
            let isMine = line.from == friends.state.me.account
            let continues = index > 0 && here.chat[index - 1].from == line.from
            ChatBubble(text: line.text, face: friends.state.face(line.from), isMine: isMine, continues: continues)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: continues ? 2 : 8, leading: margin, bottom: 2, trailing: margin))
                .id(line.id)
        }
    }

    private var chatField: some View {
        HStack(alignment: .bottom, spacing: 8) {
            TextField("Message", text: $draft.clipped(to: FriendsText.chatBytes), prompt: Text("Message"), axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .focused($isTyping)
                .onSubmit(send)
                .submitLabel(.send)
                .padding(.horizontal, 14)
                .padding(.vertical, 9)
                .background(.fill.tertiary, in: .rect(cornerRadius: 19, style: .continuous))
            Button(action: send) {
                Image(systemName: "arrow.up").font(.scaled(.body).weight(.bold)).frame(width: 26, height: 26)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .disabled(trimmedDraft.isEmpty)
            .accessibilityLabel("Send")
        }
        .padding(.horizontal, margin)
        .padding(.vertical, 10)
    }

    private var trimmedDraft: String { draft.trimmingCharacters(in: .whitespacesAndNewlines) }

    private func send() {
        let text = trimmedDraft
        guard !text.isEmpty else { return }
        draft = ""
        isTyping = true
        friends.send("room_chat", ["text": text])
    }
}

/// The bar above the tabs while this iPhone is in a room and nothing plays yet: the way back to it.
struct RoomMiniPlayer: View {
    @Environment(AppModel.self) private var app
    @Environment(CloudRoom.self) private var room

    var body: some View {
        if let here = room.room ?? room.joining {
            Button { app.friendsUI.openRoom() } label: {
                HStack(spacing: 12) {
                    FacesStack(faces: here.members.map(Face.init), size: 30, limit: 3, ring: .clear)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(here.title.isEmpty ? "Your Room" : here.title).font(.scaled(.subheadline).weight(.semibold)).lineLimit(1)
                        Text(line(here)).font(.scaled(.caption)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if room.room == nil { ProgressView().controlSize(.small) } else { LiveDot() }
                }
                .padding(.leading, 10)
                .padding(.trailing, 16)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens the room")
        }
    }

    private func line(_ here: Room) -> String {
        if room.room == nil { return "Joining" }
        return here.isHosting ? "Play something, and everyone hears it" : "Waiting for \(here.hostName?.firstName ?? "the host")"
    }
}

/// The iPhone's sheet: half the screen, so what plays and the reactions over it stay in sight,
/// or under the video on its page.
struct RoomSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(CloudRoom.self) private var room
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        RoomView(place: .sheet)
            .overlay(alignment: .top) {
                // The layer under the sheet leaves these to it.
                if let toast = app.friendsUI.toast { ToastView(toast: toast).padding(.top, 10) }
            }
            #if os(iOS)
            .presentationDetents(detents)
            .presentationDragIndicator(.visible)
            .presentationBackgroundInteraction(.enabled(upThrough: detents.contains(.medium) ? .medium : under ?? .medium))
            #endif
            .onChange(of: room.room == nil && room.joining == nil) { _, isOver in if isOver { dismiss() } }
    }

    #if os(iOS)
    private var under: PresentationDetent? { app.friendsUI.spaceUnderVideo.map { .height($0) } }
    private var detents: Set<PresentationDetent> { [under ?? .medium, .large] }
    #endif
}

/// Asked, and not let in yet: the host's device answers, so it takes as long as that is away.
private struct Joining: View {
    let room: Room
    @Environment(AppModel.self) private var app
    @Environment(CloudRoom.self) private var here

    var body: some View {
        VStack(spacing: 16) {
            FacesStack(faces: room.members.map(Face.init), size: 56, ring: .clear)
            VStack(spacing: 4) {
                Text("Joining \(room.title.isEmpty ? "the Room" : room.title)").font(.scaled(.headline)).multilineTextAlignment(.center)
                Text("\(room.hostName?.firstName ?? "The host")'s device lets you in.").font(.scaled(.subheadline)).foregroundStyle(.secondary)
            }
            ProgressView()
            Button("Cancel") {
                here.leave()
                app.friendsUI.closeRoom()
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Pieces

private struct PersonCell<Picture: View>: View {
    let name: String
    var note: String?
    @ViewBuilder var picture: () -> Picture

    var body: some View {
        VStack(spacing: 5) {
            picture()
            VStack(spacing: 0) {
                Text(name).font(.scaled(.caption).weight(.medium)).lineLimit(1)
                if let note { Text(note).font(.scaled(.caption2)).foregroundStyle(.secondary).lineLimit(1) }
            }
        }
        .frame(width: 66)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// Someone in the room: the host wears a crown, and can hand it to anyone here.
private struct PersonHere: View {
    let member: Room.Member
    let isHost: Bool
    let canGiveHost: Bool
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends

    var body: some View {
        let isFriend = friends.state.friend(member.id) != nil
        if canGiveHost || isFriend {
            Menu {
                if canGiveHost {
                    Button("Make \(member.name.firstName) the Host", systemImage: "crown") {
                        friends.send("room_give_host", ["account_id": member.id])
                    }
                }
                if isFriend {
                    Button("Show \(member.name.firstName)", systemImage: "person.crop.circle") { app.friendsUI.open(.friend(member.id)) }
                }
            } label: {
                cell
            }
            .menuStyle(.button)
            .buttonStyle(.plain)
            .menuIndicator(.hidden)
        } else {
            cell
        }
    }

    private var cell: some View {
        PersonCell(name: member.isMe ? "You" : member.name.firstName, note: isHost ? "Host" : nil) {
            FriendPicture(Face(member), size: 52)
                .overlay(alignment: .topTrailing) {
                    if isHost {
                        Image(systemName: "crown.fill")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 20, height: 20)
                            .background(.orange, in: .circle)
                            .offset(x: 3, y: -3)
                    }
                }
        }
    }
}

/// Why this device isn't playing what the room does, or why nobody hears anything, with the way
/// out of it. Nothing while all is well.
struct RoomStateLine: View {
    @Environment(CloudFriends.self) private var friends
    @Environment(CloudRoom.self) private var room

    var body: some View {
        if room.held != nil {
            line("pause.circle.fill", "Paused here. The room plays on.", action: "Rejoin")
        } else if room.unplayable != nil {
            line("exclamationmark.circle.fill", "This one won't play here. You're back with everyone at the next.", action: "Try Again")
        } else if room.isOnlyHere {
            line("dot.radiowaves.left.and.right", "Live streams can't be shared. Everyone is back with you once something else is on.")
        } else if room.onNow == nil {
            line("music.note", room.role == .hosting ? "Play something, and everyone hears it."
                 : "Waiting for \(room.room?.hostName?.firstName ?? "the host") to play something.")
        } else if room.role == .hosting, room.room?.others.isEmpty == true {
            line("person.2", room.room?.invited.isEmpty == false ? "Nobody has come in yet. They can join as long as the room is on." : "It's only you here. Invite someone.")
        }
    }

    private func line(_ symbol: String, _ text: String, action: String? = nil) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(text).font(.scaled(.subheadline)).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let action {
                Button(action) { room.rejoin() }
                    .buttonStyle(.borderedProminent)
                    .buttonBorderShape(.capsule)
                    .controlSize(.small)
                    .fontWeight(.semibold)
            }
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 14)
        .background(.fill.quaternary, in: .rect(cornerRadius: 16, style: .continuous))
    }
}

private struct OnNowRow: View {
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @Environment(CloudRoom.self) private var room

    var body: some View {
        if let now = room.onNow {
            let playback = room.room?.playback
            HStack(spacing: 14) {
                ItemArtwork(item: now.item, size: 56)
                VStack(alignment: .leading, spacing: 3) {
                    Text(now.item.title).font(.scaled(.body).weight(.semibold)).lineLimit(1)
                    Text(byline(now)).font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                    if let playback, playback.current?.id == now.id, now.item.durationMs > 0 {
                        TimelineView(.periodic(from: .now, by: 1)) { context in
                            let position = playback.position(serverNow: app.live.serverMs(at: context.date))
                            ProgressView(value: min(1, max(0, position * 1000 / Double(now.item.durationMs))))
                                .progressViewStyle(.linear)
                        }
                        .accessibilityHidden(true)
                    }
                }
                if playback?.isPlaying == true { NowPlayingBars(isPlaying: true) }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func byline(_ now: CloudRoom.Row) -> String {
        let by = now.addedBy.flatMap { $0 == room.room?.host ? nil : friends.state.face($0).firstName }
        return [now.item.artist, by.map { "Added by \($0)" } ?? ""].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

private struct QueueLine: View {
    let row: CloudRoom.Row
    let addedBy: Face?

    var body: some View {
        HStack(spacing: 12) {
            ItemArtwork(item: row.item, size: 44, cornerRadius: 6)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.item.title).font(.scaled(.subheadline).weight(.medium)).lineLimit(1)
                Text(row.item.artist).font(.scaled(.caption)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            if let addedBy { FriendPicture(addedBy, size: 22).help("Added by \(addedBy.name)") }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(row.item.title), \(row.item.artist)\(addedBy.map { ", added by \($0.name)" } ?? "")")
    }
}

private struct ChatBubble: View {
    let text: String
    let face: Face
    let isMine: Bool
    /// The one before is by the same person: no second name and picture.
    let continues: Bool

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if isMine {
                Spacer(minLength: 40)
            } else {
                FriendPicture(face, size: 26).opacity(continues ? 0 : 1)
            }
            VStack(alignment: isMine ? .trailing : .leading, spacing: 3) {
                if !isMine, !continues { Text(face.firstName).font(.scaled(.caption)).foregroundStyle(.secondary).padding(.leading, 10) }
                Text(text)
                    .font(.scaled(.subheadline))
                    .foregroundStyle(isMine ? .white : .primary)
                    .textSelection(.enabled)
                    .padding(.horizontal, 13)
                    .padding(.vertical, 8)
                    .background(isMine ? AnyShapeStyle(.tint) : AnyShapeStyle(.fill.tertiary), in: .rect(cornerRadius: 17, style: .continuous))
            }
            if !isMine { Spacer(minLength: 40) }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(isMine ? "You" : face.name): \(text)")
    }
}

private struct ReactionStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 1.35 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.5), value: configuration.isPressed)
    }
}

// MARK: - Over what plays

/// Reactions rising over the cover or the video, each from where it was sent to nowhere in
/// three seconds and a half. With Reduce Motion they fade in place.
struct FloatingReactions: View {
    @Environment(CloudRoom.self) private var room
    @Environment(CloudFriends.self) private var friends

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                ForEach(room.reactions) { reaction in
                    FloatingReaction(emoji: reaction.emoji, face: reaction.isMine ? nil : friends.state.face(reaction.from),
                                     seed: reaction.id, size: geometry.size)
                        .transition(.asymmetric(insertion: .identity, removal: .opacity))
                }
            }
            .frame(width: geometry.size.width, height: geometry.size.height)
            .animation(.easeOut(duration: 0.4), value: room.reactions.map(\.id))
        }
        .allowsHitTesting(false)
    }
}

private struct FloatingReaction: View {
    let emoji: String
    let face: Face?
    let seed: Int
    let size: CGSize
    @State private var isIn = false
    @State private var isUp = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        // Spread by its number, so several at once don't cover one another.
        let across = CGFloat((seed * 47) % 100) / 100
        let sway = CGFloat((seed * 31) % 40) - 20
        VStack(spacing: -6) {
            Text(emoji).font(.system(size: 46))
            if let face { FriendPicture(face, size: 20, ring: .black.opacity(0.35)) }
        }
        .scaleEffect(isIn ? 1 : 0.3)
        .opacity(isIn ? (isUp && !reduceMotion ? 0.85 : 1) : 0)
        .position(x: size.width * (0.18 + 0.64 * across) + (isUp ? sway : 0),
                  y: reduceMotion ? size.height * 0.5 : isUp ? size.height * 0.12 : size.height * 0.86)
        .onAppear {
            withAnimation(reduceMotion ? .easeOut(duration: 0.3) : .spring(duration: 0.4, bounce: 0.45)) { isIn = true }
            withAnimation(.easeOut(duration: 3.6)) { isUp = true }
            if let face { AccessibilityNotification.Announcement("\(face.firstName) reacted with \(emoji)").post() }
        }
        .accessibilityHidden(true)
    }
}

/// The room, wherever something plays: the faces in it and a light that says it is live. Opens it.
struct RoomPill: View {
    enum Style {
        /// On its own over a cover or a page: glass, with who is here in words.
        case capsule
        /// The same without the words.
        case small
        /// In a bar that is glass already.
        case compact
    }

    var style: Style = .capsule
    @Environment(AppModel.self) private var app
    @Environment(CloudRoom.self) private var room

    var body: some View {
        if let here = room.room ?? room.joining {
            Button { app.friendsUI.openRoom() } label: {
                HStack(spacing: 7) {
                    FacesStack(faces: (here.others.isEmpty ? here.members : here.others).map(Face.init), size: style == .capsule ? 24 : 22, limit: style == .capsule ? 3 : 2, ring: .clear)
                    if room.room == nil {
                        ProgressView().controlSize(.mini)
                    } else if room.held != nil {
                        Image(systemName: "pause.fill").font(.system(size: 10, weight: .bold)).foregroundStyle(.orange)
                    } else {
                        LiveDot(size: 7)
                    }
                    if style == .capsule { Text(label(here)).font(.scaled(.footnote).weight(.semibold)).lineLimit(1) }
                    if room.unread > 0 {
                        Text("\(room.unread)")
                            .font(.system(size: 11, weight: .bold, design: .rounded))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 6)
                            .frame(minWidth: 18, minHeight: 18)
                            .background(.red, in: .capsule)
                    }
                }
                .padding(.leading, 6)
                .padding(.trailing, style == .capsule ? 12 : 8)
                .frame(height: style == .compact ? 32 : 36)
                .contentShape(.capsule)
                .background { if style == .compact { Capsule().fill(.fill.tertiary) } }
            }
            .buttonStyle(.plain)
            .glassEffect(style == .compact ? .identity : .regular.interactive(), in: .capsule)
            .fixedSize()
            .dynamicTypeSize(...DynamicTypeSize.accessibility1)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(here.title.isEmpty ? "Room" : here.title), \(label(here))\(room.unread > 0 ? ", \(room.unread) unread" : "")")
            .accessibilityHint("Opens the room")
            .accessibilityAddTraits(.isButton)
            .help("Show the Room")
        }
    }

    private func label(_ here: Room) -> String {
        if room.room == nil { return "Joining" }
        if room.held != nil { return "Paused Here" }
        if room.unplayable != nil { return "Won't Play Here" }
        let others = here.others
        if others.isEmpty { return "Only You" }
        return others.count == 1 ? "With \(others[0].name.firstName)" : "\(here.members.count) Together"
    }
}
