import KodaCore
import SwiftUI

extension View {
    /// Friends over this screen: the banner and the short words at its top, its sheets, and its
    /// alerts. One goes on the root and one on each thing that covers it (Now Playing, a
    /// full-screen video), as `playlistPicker` does; only the one on top shows anything.
    /// `isFree`: no other sheet or alert is up, which an invite and an alert wait for.
    func friendsLayer(whenOnTop isOnTop: Bool, isFree: Bool = true) -> some View {
        modifier(FriendsLayer(isOnTop: isOnTop, isFree: isFree))
    }
}

private struct FriendsLayer: ViewModifier {
    let isOnTop: Bool
    let isFree: Bool
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends

    private var ui: FriendsUI { app.friendsUI }

    /// What is asked for; an invite opened from outside waits for everything else to close.
    private var sheet: FriendsUI.Sheet? {
        guard isOnTop else { return nil }
        if let sheet = ui.sheet { return sheet }
        return isFree ? friends.openedInvite.map(FriendsUI.Sheet.invite) : nil
    }

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if isOnTop { FriendsNotices(showsToast: ui.sheet != .room) }
            }
            .sheet(item: Binding(get: { sheet }, set: { next in
                guard isOnTop, next == nil else { return }
                if ui.sheet != nil { ui.sheet = nil } else { friends.openedInvite = nil }
            })) { sheet in
                FriendsSheet(sheet: sheet)
                    .modifier(FriendsAlerts(isEnabled: true))
                    .onAppear { ui.isSheetUp = true }
                    .onDisappear { ui.isSheetUp = false }
                    .appEnvironment(app)
            }
            .modifier(FriendsAlerts(isEnabled: isOnTop && isFree && sheet == nil))
    }
}

/// The root's own part: what the room says is put into words once, whatever is on top.
struct FriendsRoot: ViewModifier {
    @Environment(AppModel.self) private var app
    @Environment(CloudRoom.self) private var room
    @Environment(CloudFriends.self) private var friends

    func body(content: Content) -> some View {
        content
            .onChange(of: room.note, initial: true) { _, note in
                guard let note else { return }
                room.note = nil
                app.friendsUI.say(note)
            }
            // A link was tapped to get here: what covers the app gives way to it.
            .onChange(of: friends.openedInvite, initial: true) { _, invite in
                guard invite != nil else { return }
                app.isNowPlayingPresented = false
                app.isProfilePresented = false
                app.videos.isFullScreen = false
                app.friendsUI.sheet = nil
            }
            .onChange(of: app.roster.activeID) { app.friendsUI.reset() }
            // The room goes along into full screen, from under the video to beside it.
            .onChange(of: app.videos.isFullScreen) { _, isFullScreen in
                let ui = app.friendsUI
                if isFullScreen {
                    ui.showsRoomBesideVideo = ui.sheet == .room || app.sidePanel == .room
                    if ui.sheet == .room { ui.sheet = nil }
                } else {
                    ui.showsRoomBesideVideo = false
                }
            }
    }
}

private struct FriendsSheet: View {
    let sheet: FriendsUI.Sheet

    var body: some View {
        switch sheet {
        case .addFriend: AddFriendView()
        case .send(let item, let to): SendToFriendView(item: item, chosen: to)
        case .startRoom(let invite): StartRoomView(chosen: invite)
        case .inviteToRoom: InviteToRoomView()
        case .newPlaylist(let name, let summary, let songs, let invite): NewSharedPlaylistView(name: name, summary: summary, songs: songs, chosen: invite)
        case .inviteToPlaylist(let id): InviteToPlaylistView(id: id)
        case .room: RoomSheet()
        case .invite(let invite): OpenedInviteView(link: invite.link)
        }
    }
}

/// A refusal of something with no button waiting for it, and leaving a room to play something else.
private struct FriendsAlerts: ViewModifier {
    let isEnabled: Bool
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @Environment(CloudRoom.self) private var room

    func body(content: Content) -> some View {
        content
            .alert("That Didn't Work", isPresented: Binding(get: { isEnabled && friends.problem != nil }, set: { if !$0 { friends.problem = nil } }),
                   presenting: friends.problem) { _ in
                Button("OK", role: .cancel) {}
            } message: { problem in
                Text(problem.message)
            }
            .alert("Leave the Room?", isPresented: Binding(get: { isEnabled && room.wayOut != nil }, set: { if !$0 { room.answerWayOut(leaving: false) } }),
                   presenting: room.wayOut) { _ in
                Button("Leave and Play") { room.answerWayOut(leaving: true) }
                Button("Stay", role: .cancel) { room.answerWayOut(leaving: false) }
            } message: { out in
                Text("Only \(room.room?.hostName ?? "the host") picks what plays in there. To play “\(out.title)” here, you leave the room.")
            }
    }
}

// MARK: - Banner and toast

/// What slides down at the top of whatever is on screen.
struct FriendsNotices: View {
    var showsToast = true
    @Environment(AppModel.self) private var app

    var body: some View {
        let ui = app.friendsUI
        VStack(spacing: 10) {
            if let banner = ui.banner {
                FriendBanner(notice: banner)
                    .id(banner.id)
                    .transition(.asymmetric(insertion: .move(edge: .top).combined(with: .opacity), removal: .move(edge: .top).combined(with: .opacity)))
            }
            if showsToast, let toast = ui.toast { ToastView(toast: toast) }
        }
        .padding(.horizontal, 12)
        .padding(.top, 6)
        .frame(maxWidth: Platform.isMac ? 460 : 520)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
    }
}

/// A short word on what was just done, in a capsule that goes by itself.
struct ToastView: View {
    let toast: FriendsUI.Toast

    var body: some View {
        Label(toast.text, systemImage: toast.symbol)
            .font(.scaled(.subheadline).weight(.semibold))
            .lineLimit(2)
            .multilineTextAlignment(.leading)
            .padding(.horizontal, 18)
            .padding(.vertical, 11)
            .glassEffect(.regular, in: .capsule)
            .id(toast.id)
            .transition(.scale(scale: 0.9).combined(with: .opacity))
            .allowsHitTesting(false)
            // Said aloud as it appears.
            .accessibilityHidden(true)
    }
}

/// Something from a friend. A tap goes there, a room is joined from its button, and a swipe up
/// puts it away sooner than the five seconds it stays.
private struct FriendBanner: View {
    let notice: FriendsUI.Notice
    @Environment(AppModel.self) private var app
    @Environment(CloudFriends.self) private var friends
    @State private var drag: CGFloat = 0
    @State private var isHovered = false

    var body: some View {
        HStack(spacing: 12) {
            Button { app.friendsUI.open(notice.place) } label: {
                HStack(spacing: 12) {
                    picture
                    VStack(alignment: .leading, spacing: 1) {
                        Text(notice.title).font(.scaled(.subheadline).weight(.semibold)).lineLimit(2)
                        Text(notice.text).font(.scaled(.footnote)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            if let room = notice.room {
                Button("Join") {
                    app.friendsUI.dismissBanner()
                    RoomJoin.join(room, app: app)
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .fontWeight(.semibold)
            } else if let item = notice.item {
                ItemArtwork(item: item, size: 40)
            }
            if Platform.isMac {
                Button { app.friendsUI.dismissBanner() } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
                }
                .buttonStyle(.plain)
                .opacity(isHovered ? 1 : 0)
                .accessibilityLabel("Dismiss")
            }
        }
        .padding(12)
        .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 26, style: .continuous))
        .offset(y: min(0, drag))
        .onHover { isHovered = $0 }
        .simultaneousGesture(
            DragGesture(minimumDistance: 8)
                .onChanged { drag = $0.translation.height }
                .onEnded { value in
                    if value.translation.height < -20 || value.predictedEndTranslation.height < -60 {
                        app.friendsUI.dismissBanner()
                    } else {
                        withAnimation(.spring(duration: 0.3)) { drag = 0 }
                    }
                })
        .sensoryFeedback(.impact(weight: .light), trigger: notice.id, condition: { _, _ in true })
        .accessibilityAction(named: "Dismiss") { app.friendsUI.dismissBanner() }
    }

    @ViewBuilder
    private var picture: some View {
        if let face = notice.face {
            FriendPicture(face, size: 42)
        } else {
            Image(systemName: "person.2.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 42, height: 42)
                .background(.tint, in: .circle)
        }
    }
}
