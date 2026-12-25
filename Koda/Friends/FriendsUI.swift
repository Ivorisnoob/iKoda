import KodaCore
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// What Friends has open over the app, and what it has to say: the one sheet, the banner that
/// slides down, the short confirmations, and where a notification leads. It hears every event
/// (`CloudFriends.onEvent`); drawn by `FriendsLayer` on whatever is on top.
@MainActor
@Observable
final class FriendsUI {
    enum Sheet: Identifiable, Equatable {
        case addFriend
        /// With no item, a song is picked first.
        case send(CloudSendItem?, to: Set<String>)
        case startRoom(invite: Set<String>)
        case inviteToRoom
        /// One of the listener's own playlists, or songs, made into a shared one.
        case newPlaylist(name: String, summary: String, songs: [Song], invite: Set<String> = [])
        case inviteToPlaylist(String)
        /// The room itself (iPhone; the Mac has it beside the page).
        case room
        case invite(CloudFriends.OpenedInvite)

        var id: String {
            switch self {
            case .addFriend: "add"
            case .send(let item, _): "send:\(item?.youtubeID ?? "")"
            case .startRoom: "startRoom"
            case .inviteToRoom: "inviteToRoom"
            case .newPlaylist: "newPlaylist"
            case .inviteToPlaylist(let id): "inviteToPlaylist:\(id)"
            case .room: "room"
            case .invite(let invite): invite.id.uuidString
            }
        }
    }

    /// Where a banner or a notification leads. Its text form travels in the notification.
    enum Place: Equatable {
        case friends, received, room
        case friend(String), safetyCode(String), playlist(String), blend(String)

        var text: String {
            switch self {
            case .friends: "friends"
            case .received: "received"
            case .room: "room"
            case .friend(let id): "friend:\(id)"
            case .safetyCode(let id): "safety:\(id)"
            case .playlist(let id): "playlist:\(id)"
            case .blend(let id): "blend:\(id)"
            }
        }

        init?(text: String) {
            let parts = text.split(separator: ":", maxSplits: 1).map(String.init)
            switch (parts.first, parts.count > 1 ? parts[1] : nil) {
            case ("friends", _): self = .friends
            case ("received", _): self = .received
            case ("room", _): self = .room
            case ("friend", let id?): self = .friend(id)
            case ("safety", let id?): self = .safetyCode(id)
            case ("playlist", let id?): self = .playlist(id)
            case ("blend", let id?): self = .blend(id)
            default: return nil
            }
        }
    }

    /// Something from a friend, said once: a banner here, a notification while Koda isn't in front.
    struct Notice: Identifiable, Equatable {
        let id = UUID()
        /// Whom it is from; nil for several at once.
        var face: Face?
        var title: String
        var text: String
        var item: CloudSendItem?
        var place: Place
        /// A room to join straight from the banner.
        var room: String?
        /// Told apart in Notification Centre: a second about the same thing replaces the first.
        var key: String
        /// Worth a notification while Koda is in the background.
        var notifies = true
    }

    /// A short word on something that was just done.
    struct Toast: Identifiable, Equatable {
        let id = UUID()
        var text: String
        var symbol: String
    }

    var sheet: Sheet?
    private(set) var banner: Notice?
    private(set) var toast: Toast?
    /// The height under the video of the watch page that is on screen (iPhone): where the room
    /// rests, leaving the video in sight. Nil away from one.
    var spaceUnderVideo: CGFloat?
    /// One of Friends' sheets is on screen, or still leaving it. A full-screen cover can't rise
    /// until it has gone (iPhone).
    var isSheetUp = false
    /// A message to the room is being written.
    var isTyping = false
    /// The shared playlist whose page asks whether to leave or delete it.
    var leaving: String?
    /// The room beside a full-screen video, where a sheet would cover it.
    var showsRoomBesideVideo = false

    @ObservationIgnored private var playlists: [String: SharedPlaylistModel] = [:]
    @ObservationIgnored private weak var app: AppModel?
    @ObservationIgnored private var waiting: [Notice] = []
    @ObservationIgnored private var showing: Task<Void, Never>?
    @ObservationIgnored private var toasting: Task<Void, Never>?
    /// Who was in the room at the last look, to say who came and went.
    @ObservationIgnored private var inRoom: (room: String, people: [String: String])?

    func start(_ app: AppModel) {
        self.app = app
        app.friends.onEvent = { [weak self] event in self?.heard(event) }
        app.friends.room.onWatching = { [weak self] video in self?.watch(video) }
        FriendsNotifications.start { [weak self] place, profile in self?.opened(place, of: profile) }
    }

    /// The profile changed: nothing of the last one stays up.
    func reset() {
        sheet = nil
        banner = nil
        toast = nil
        waiting = []
        showing?.cancel()
        toasting?.cancel()
        inRoom = nil
        showsRoomBesideVideo = false
        playlists = [:]
    }

    /// The songs of a shared playlist, and its edits: one for every place that shows it.
    func playlist(_ id: String, _ friends: CloudFriends) -> SharedPlaylistModel {
        if let playlist = playlists[id] { return playlist }
        let playlist = SharedPlaylistModel(id: id, friends: friends)
        playlists[id] = playlist
        return playlist
    }

    // MARK: Going places

    func open(_ place: Place) {
        dismissBanner()
        switch place {
        case .room: showRoom()
        case .friends: go(.friends)
        case .received: go(.received)
        case .friend(let id): go(.friend(id))
        case .safetyCode(let id): go(.safetyCode(id))
        case .playlist(let id): go(.sharedPlaylist(id))
        case .blend(let id): go(.blend(id))
        }
        #if os(macOS)
        // From Notification Centre with the window closed or behind another app's.
        if !NSApp.isActive { NSApp.activate() }
        #endif
    }

    private func go(_ route: Route) {
        guard let app else { return }
        sheet = nil
        app.isProfilePresented = false
        // The Mac keeps these two in the sidebar.
        if Platform.isMac {
            switch route {
            case .friends: app.requestedMacSection = .friends
            case .received: app.requestedMacSection = .received
            default: app.open(route)
            }
        } else {
            app.open(route)
        }
    }

    /// The room is on screen, in whatever way it is shown there.
    var isRoomOpen: Bool {
        guard let app else { return false }
        return app.videos.isFullScreen ? showsRoomBesideVideo : Platform.isMac ? app.sidePanel == .room : sheet == .room
    }

    /// The room, in the way that suits what is on screen: beside a full-screen video, beside the
    /// page on the Mac, as a sheet on the iPhone.
    func showRoom(_ shows: Bool = true) {
        guard let app, shows != isRoomOpen else { return }
        if app.videos.isFullScreen || Platform.isMac {
            // From the sheet that started it.
            sheet = nil
            if app.videos.isFullScreen { showsRoomBesideVideo = shows } else { app.sidePanel = shows ? .room : nil }
        } else if shows {
            present(.room)
        } else {
            sheet = nil
        }
    }

    /// From a button that stays in sight: asked again, the room closes.
    func openRoom() { showRoom(!isRoomOpen) }

    private func opened(_ place: Place, of profile: String) {
        // Another profile's friends: their ids mean nothing here.
        open(app?.roster.activeID.uuidString == profile ? place : .friends)
    }

    /// The room is on a video: its page comes up, or the watch page that is up becomes its page.
    private func watch(_ video: Video) {
        guard let app, !app.videos.isFullScreen, !app.videos.turnPage(to: video) else { return }
        app.open(.video(video))
    }

    // MARK: What friends play and send

    /// Plays it: a song with its radio after it, a video on its page with Video Mode on, an
    /// album, playlist or artist from its first song.
    func play(_ item: CloudSendItem) {
        guard let app else { return }
        if let video = item.video, app.settings.videoModeEnabled {
            app.open(.video(video))
        } else if let song = item.song {
            app.player.startRadio(from: song)
        } else {
            app.carryOutSent("play_item", item: item, from: "")
        }
    }

    /// Its page; a song or a video has none, and plays.
    func open(_ item: CloudSendItem) {
        if let route = Route(item) { app?.open(route) } else { play(item) }
    }

    // MARK: Asking for a sheet

    func send(_ item: CloudSendItem?, to friends: Set<String> = []) { present(.send(item, to: friends)) }

    func startRoom(with friends: Set<String> = []) {
        // One room at a time: the one it is in opens, and people are invited from there.
        if app?.friends.room.room != nil { return showRoom() }
        present(.startRoom(invite: friends))
    }

    /// Closes whatever sheet is up, and comes back once a cover can rise.
    func clearSheet() async {
        guard sheet != nil || isSheetUp else { return }
        sheet = nil
        for _ in 0..<20 where isSheetUp { try? await Task.sleep(for: .milliseconds(50)) }
    }

    func present(_ next: Sheet) {
        // A sheet can't rise while another is leaving.
        guard sheet != nil, sheet != next else { return sheet = next }
        sheet = nil
        Task {
            try? await Task.sleep(for: .milliseconds(500))
            if sheet == nil { sheet = next }
        }
    }

    // MARK: Banners

    private func heard(_ event: FriendsEvent) {
        switch event {
        case .playlistChanged(let id): playlists[id]?.read()
        // Nobody waits for an edit's answer, so its refusal is said from here.
        case .error("playlist_edit", let code, _, _): app?.friends.problem = CloudFriends.Problem(action: "playlist_edit", code: code)
        default: break
        }
        if let notice = notice(for: event) {
            if FriendsNotifications.isInFront {
                show(notice)
            } else if notice.notifies, let app {
                FriendsNotifications.post(notice, profile: app.roster.activeID.uuidString)
            }
        }
        lookAtRoom()
    }

    private func notice(for event: FriendsEvent) -> Notice? {
        guard let state = app?.friends.state else { return nil }
        /// The friend, by the name the event gives when the list doesn't have them.
        func face(_ account: String, _ name: String) -> Face {
            state.friend(account).map(Face.init) ?? Face(id: account, name: name)
        }
        switch event {
        case .requestReceived(let request, let name):
            let picture = state.incoming.first { $0.id == request }?.picture
            return Notice(face: Face(id: request, name: name, picture: picture), title: "\(name) wants to be friends",
                          text: "Open to answer", place: .friends, key: "request:\(request)")
        case .friendAdded(let account, let name):
            // Said by the sheet they were added in.
            switch sheet {
            case .addFriend, .invite: return nil
            default: break
            }
            return Notice(face: face(account, name), title: "You and \(name.firstName) are friends now",
                          text: "Send a song, or listen together", place: .friend(account), key: "friend:\(account)")
        case .itemReceived(let letter, let from, let name, let item, let note):
            let line = item.artist.isEmpty ? item.title : "\(item.title) · \(item.artist)"
            return Notice(face: face(from, name), title: "\(name.firstName) sent you \(item.kindInWords)",
                          text: note.isEmpty ? line : "“\(note)”", item: item, place: .received, key: "item:\(letter)")
        case .roomInvited(let room, let from, let name, let title):
            let watches = state.roomInvites.first { $0.id == room }?.item?.kind == "video"
            return Notice(face: face(from, name), title: "\(name.firstName) wants you to \(watches ? "watch" : "listen") along",
                          text: title.isEmpty ? "Join while it's on" : title, place: .friends, room: room, key: "room:\(room)")
        case .playlistInvited(let playlist, let from, let name, let title):
            return Notice(face: face(from, name), title: "\(name.firstName) shared a playlist with you",
                          text: title, place: .friends, key: "playlist:\(playlist)")
        case .blendInvited(let blend, let from, let name):
            return Notice(face: face(from, name), title: "\(name.firstName) wants to blend with you",
                          text: "One mix of what you both play", place: .friends, key: "blend:\(blend)")
        case .blendReady(let blend, let with):
            let name = state.name(of: with) ?? "your friend"
            return Notice(face: face(with, name), title: "Your blend with \(name.firstName) is ready",
                          text: "See how much you have in common", place: .blend(blend), key: "blend:\(blend)", notifies: false)
        case .playlistGone(_, let name):
            say("“\(name)” isn't shared with you any more", symbol: "music.note.list")
            return nil
        case .securityWarning(let account, let name):
            return Notice(face: face(account, name), title: "Something changed about \(name.firstName)",
                          text: "Compare your safety codes", place: .safetyCode(account), key: "safety:\(account)", notifies: false)
        default:
            return nil
        }
    }

    /// One at a time, five seconds each. What piles up meanwhile (a phone coming back after a
    /// week) is said as one.
    private func show(_ notice: Notice) {
        waiting.removeAll { $0.key == notice.key }
        waiting.append(notice)
        guard showing == nil else { return }
        showing = Task { [weak self] in
            // Those of one answer from the server come together.
            try? await Task.sleep(for: .milliseconds(250))
            while let self, let next = nextNotice(), !Task.isCancelled {
                withAnimation(.spring(duration: 0.45, bounce: 0.2)) { self.banner = next }
                AccessibilityNotification.Announcement("\(next.title). \(next.text)").post()
                let id = next.id
                for _ in 0..<50 where banner?.id == id { try? await Task.sleep(for: .milliseconds(100)) }
                if banner?.id == id { withAnimation(.smooth(duration: 0.3)) { self.banner = nil } }
                try? await Task.sleep(for: .milliseconds(400))
            }
            self?.showing = nil
        }
    }

    private func nextNotice() -> Notice? {
        guard waiting.count > 2 else { return waiting.isEmpty ? nil : waiting.removeFirst() }
        let count = waiting.count
        let onlyItems = waiting.allSatisfy { $0.place == .received }
        waiting = []
        return Notice(title: onlyItems ? "\(count) things sent to you" : "\(count) things from your friends",
                      text: "Open to see them", place: onlyItems ? .received : .friends, key: "several")
    }

    func dismissBanner() {
        guard banner != nil else { return }
        withAnimation(.smooth(duration: 0.3)) { banner = nil }
    }

    // MARK: Short words

    func say(_ text: String, symbol: String = "checkmark.circle.fill", for time: Duration = .seconds(2.6)) {
        toasting?.cancel()
        withAnimation(.spring(duration: 0.4, bounce: 0.2)) { toast = Toast(text: text, symbol: symbol) }
        AccessibilityNotification.Announcement(text).post()
        toasting = Task { [weak self] in
            try? await Task.sleep(for: time)
            guard !Task.isCancelled else { return }
            withAnimation(.smooth(duration: 0.3)) { self?.toast = nil }
        }
    }

    /// The room's own notes, in words.
    func say(_ note: CloudRoom.Note) {
        switch note {
        case .hostOnly(let host): say("Only \(host?.firstName ?? "the host") can do that", symbol: "person.badge.key")
        case .ended(let title, let wasLost):
            let room = title.isEmpty ? "The room" : "“\(title)”"
            say(wasLost ? "\(room) was lost" : "\(room) has ended", symbol: "person.2.slash")
        // Someone waited for this one, and it says what to do: a little longer to read.
        case .full: say("The room is full. Try again when someone leaves", symbol: "person.2.slash", for: .seconds(4.5))
        case .turnedAway(let name): say("\(name.firstName) couldn't join, the room is full", symbol: "person.2.slash", for: .seconds(4.5))
        case .nowHosting: say("You're the host now", symbol: "crown.fill")
        case .added(let title): say("Added “\(title)” for everyone", symbol: "text.line.last.and.arrowtriangle.forward")
        }
    }

    /// The room is over, or this device left it: nothing to show of it anywhere.
    func closeRoom() {
        if showsRoomBesideVideo { showsRoomBesideVideo = false }
        if sheet == .room || sheet == .inviteToRoom { sheet = nil }
        if app?.sidePanel == .room { app?.sidePanel = nil }
    }

    /// "Maya joined", from the state: the server only says that the room changed.
    private func lookAtRoom() {
        guard let room = app?.friends.state.room else {
            inRoom = nil
            closeRoom()
            return
        }
        // Still on its way in: nobody has come or gone yet.
        guard room.isJoined else { return }
        let people = Dictionary(room.others.map { ($0.id, $0.name) }, uniquingKeysWith: { a, _ in a })
        defer { inRoom = (room.id, people) }
        // The first look is who was there already.
        guard let before = inRoom, before.room == room.id else { return }
        let came = people.filter { before.people[$0.key] == nil }.map(\.value.firstName)
        let went = before.people.filter { people[$0.key] == nil }.map(\.value.firstName)
        if !came.isEmpty {
            say("\(came.formatted(.list(type: .and))) joined", symbol: "person.fill.checkmark")
        } else if !went.isEmpty {
            say("\(went.formatted(.list(type: .and))) left", symbol: "person.fill.xmark")
        }
    }
}
