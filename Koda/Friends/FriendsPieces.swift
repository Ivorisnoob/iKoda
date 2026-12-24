import ImageIO
import KodaCore
import SwiftUI

// The pieces Friends' screens are drawn from: a face, several of them, what somebody plays, a
// card. They take plain values, so they read the same on every page, over Now Playing and over
// a video.

/// Someone to draw: a friend, a member of a room, this account.
struct Face: Identifiable, Equatable {
    /// The account's id.
    let id: String
    var name: String
    var picture: Data?

    init(id: String, name: String, picture: Data? = nil) {
        self.id = id
        self.name = name
        self.picture = picture
    }

    init(_ friend: Friend) { self.init(id: friend.id, name: friend.name, picture: friend.picture) }
    init(_ member: Room.Member) { self.init(id: member.id, name: member.name, picture: member.picture) }
    init(_ me: FriendProfile) { self.init(id: me.account, name: me.name, picture: me.picture) }

    /// The colours of their picture, or of the one drawn for them: what their page stands in.
    @MainActor
    var palette: Palette {
        if let picture, let palette = FriendPictures.palette(picture) { return palette }
        let tint = FriendPicture.tint(of: id)
        let mesh = [0.05, 0.2, 0.1, 0.3, 0.45, 0.25, 0.5, 0.6, 0.55].map { tint.mix(with: .black, by: $0) }
        return Palette(mesh: mesh, accent: tint, isLight: false)
    }

    /// The name in short, for a line that talks about them.
    var firstName: String { name.firstName }
}

extension String {
    /// "Maya" of "Maya Lindqvist"; a username or a single word as it is.
    var firstName: String { split(separator: " ").first.map(String.init) ?? self }
}

extension FriendsState {
    /// `account` as somebody to draw, by whatever this account knows of them.
    func face(_ account: String) -> Face {
        if account == me.account { return Face(me) }
        if let friend = friend(account) { return Face(friend) }
        if let member = room?.member(account) { return Face(member) }
        return Face(id: account, name: name(of: account) ?? "Someone")
    }

    /// The faces of a shared playlist, its owner first.
    func faces(of playlist: SharedPlaylist) -> [Face] {
        let members = playlist.members.contains(playlist.owner) ? playlist.members : [playlist.owner] + playlist.members
        return members.sorted { a, _ in a == playlist.owner }.map { account in
            var face = face(account)
            if friend(account) == nil, account != me.account, let name = playlist.names[account] { face.name = name }
            return face
        }
    }
}

// MARK: - Pictures

/// The small JPEGs friends' pictures come as, decoded once each.
@MainActor
private enum FriendPictures {
    /// Told apart by the whole picture, hashed by a few of its bytes: the start of a JPEG is the
    /// same in all of them, which is what `Data` hashes by.
    private struct Key: Hashable {
        let data: Data

        func hash(into hasher: inout Hasher) {
            hasher.combine(data.count)
            for index in stride(from: data.startIndex, to: data.endIndex, by: max(1, data.count / 32)) { hasher.combine(data[index]) }
        }
    }

    private static var images: [Key: PlatformImage] = [:]
    private static var palettes: [Key: Palette] = [:]

    static func palette(_ data: Data) -> Palette? {
        let key = Key(data: data)
        if let hit = palettes[key] { return hit }
        guard let image = image(data) else { return nil }
        let palette = PaletteExtractor.palette(for: image)
        palettes[key] = palette
        return palette
    }

    static func image(_ data: Data) -> PlatformImage? {
        let key = Key(data: data)
        if let hit = images[key] { return hit }
        let options = [kCGImageSourceShouldCacheImmediately: true] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let decoded = CGImageSourceCreateImageAtIndex(source, 0, options) else { return nil }
        if images.count > 400 { images.removeAll() }
        let image = PlatformImage(cgImage: decoded)
        images[key] = image
        return image
    }
}

/// A friend's round picture, or their initials on a colour of their own.
struct FriendPicture: View {
    let face: Face
    var size: CGFloat
    /// A ring in the colour behind it, for faces that overlap.
    var ring: Color?

    init(_ face: Face, size: CGFloat, ring: Color? = nil) {
        self.face = face
        self.size = size
        self.ring = ring
    }

    var body: some View {
        content
            .frame(width: size, height: size)
            .clipShape(.circle)
            .overlay(Circle().strokeBorder(.primary.opacity(0.08), lineWidth: 0.5))
            .background {
                if let ring { Circle().fill(ring).padding(-max(1.5, size * 0.06)) }
            }
            .accessibilityHidden(true)
    }

    @ViewBuilder
    private var content: some View {
        if let picture = face.picture, let image = FriendPictures.image(picture) {
            Image(platformImage: image).resizable().scaledToFill()
        } else {
            let tint = Self.tint(of: face.id)
            LinearGradient(colors: [tint.mix(with: .white, by: 0.28), tint], startPoint: .top, endPoint: .bottom)
                .overlay {
                    if initials.isEmpty {
                        Image(systemName: "person.fill").font(.system(size: size * 0.46, weight: .medium)).foregroundStyle(.white)
                    } else {
                        Text(initials)
                            .font(.system(size: size * (initials.count > 1 ? 0.38 : 0.46), weight: .semibold, design: .rounded))
                            .foregroundStyle(.white)
                    }
                }
        }
    }

    private var initials: String {
        let words = face.name.split(separator: " ").filter { $0.first?.isLetter == true }
        let picked = words.count > 1 ? [words.first, words.last].compactMap { $0 } : Array(words.prefix(1))
        return picked.compactMap(\.first).map { String($0).uppercased() }.joined()
    }

    private static let tints: [Color] = [.blue, .purple, .pink, .orange, .teal, .indigo, .green, .red, .cyan, .brown]

    /// The same colour for the same person, on every device and every launch.
    static func tint(of account: String) -> Color {
        let sum = account.utf8.reduce(into: UInt32(2_166_136_261)) { $0 = ($0 ^ UInt32($1)) &* 16_777_619 }
        return tints[Int(sum % UInt32(tints.count))]
    }
}

/// Several faces overlapping, the first in front, with how many more there are.
struct FacesStack: View {
    let faces: [Face]
    var size: CGFloat = 28
    var limit = 3
    /// The colour behind them, which parts one from the next.
    var ring: Color = .platformBackground

    var body: some View {
        let shown = faces.prefix(faces.count > limit ? limit : max(limit, 1))
        HStack(spacing: -size * 0.32) {
            ForEach(Array(shown.enumerated()), id: \.element.id) { index, face in
                FriendPicture(face, size: size, ring: ring)
                    .zIndex(Double(-index))
                    .transition(.scale(scale: 0.4).combined(with: .opacity))
            }
            if faces.count > shown.count {
                Text("+\(faces.count - shown.count)")
                    .font(.system(size: size * 0.36, weight: .bold, design: .rounded))
                    .foregroundStyle(.secondary)
                    .frame(width: size, height: size)
                    .background(.fill.tertiary, in: .circle)
                    .background { Circle().fill(ring).padding(-max(1.5, size * 0.06)) }
                    .zIndex(-10)
            }
        }
        .accessibilityElement()
        .accessibilityLabel(faces.map(\.name).formatted(.list(type: .and)))
    }
}

/// At a row's end, whose a song is: who added it, or which of two friends plays it.
struct RowPeople: View {
    let faces: [Face]
    /// The same in words.
    let label: String

    static func addedBy(_ face: Face) -> RowPeople { RowPeople(faces: [face], label: "Added by \(face.name)") }

    var body: some View {
        FacesStack(faces: faces, size: Platform.isMac ? 22 : 24, limit: 2)
            .help(label)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
    }
}

/// A small green light that breathes: this is happening now.
struct LiveDot: View {
    var size: CGFloat = 8
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Circle()
            .fill(.green)
            .frame(width: size, height: size)
            .phaseAnimator([false, true]) { dot, wide in
                dot.background {
                    Circle().fill(.green.opacity(reduceMotion ? 0 : wide ? 0 : 0.45))
                        .scaleEffect(wide && !reduceMotion ? 2.4 : 1)
                }
            } animation: { wide in wide ? .easeOut(duration: 1.5) : .linear(duration: 0.01).delay(0.5) }
            .accessibilityHidden(true)
    }
}

// MARK: - What somebody plays

extension CloudSendItem {
    var symbol: String {
        switch kind {
        case "video": "play.rectangle"
        case "album": "square.stack"
        case "playlist": "music.note.list"
        case "artist": "music.mic"
        default: "music.note"
        }
    }

    /// "Song", "Video", "Album"…
    var kindName: String {
        switch kind {
        case "video": "Video"
        case "album": "Album"
        case "playlist": "Playlist"
        case "artist": "Artist"
        default: "Song"
        }
    }

    /// "a song", "an album"… in a sentence.
    var kindInWords: String { (kind == "album" || kind == "artist" ? "an " : "a ") + kindName.lowercased() }

    /// "Song · The Weeknd", for a row that can hold any kind.
    var kindLine: String { artist.isEmpty ? kindName : "\(kindName) · \(artist)" }
}

/// An item's cover at a row's size: round for an artist.
struct ItemArtwork: View {
    let item: CloudSendItem
    var size: CGFloat
    var cornerRadius: CGFloat = 8

    var body: some View {
        ArtworkView(artwork: item.artwork, size: size, cornerRadius: cornerRadius, circle: item.kind == "artist")
    }
}

/// How far a friend is through what they play: a thin line that runs by itself on the server's clock.
struct ActivityLine: View {
    let now: FriendActivity.Now
    var height: CGFloat = 3
    @Environment(AppModel.self) private var app

    var body: some View {
        if now.item.durationMs > 0 {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                let fraction = now.fraction(serverNow: app.live.serverMs(at: context.date)) ?? 0
                GeometryReader { geometry in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.primary.opacity(0.12))
                        Capsule().fill(Color.accentColor)
                            .frame(width: max(height, geometry.size.width * fraction))
                            .animation(.linear(duration: 1), value: fraction)
                    }
                }
                .frame(height: height)
            }
            .accessibilityHidden(true)
        }
    }
}

extension Friend {
    /// The last thing they had on, and when, while nothing plays there.
    var lastPlayed: (item: CloudSendItem, when: Date?)? {
        guard sharesWithMe, let activity else { return nil }
        // What was on when they were last heard from, unless a play came after it.
        if let now = activity.now {
            let heard = Date(timeIntervalSince1970: Double(activity.atMs) / 1000)
            if (activity.last?.played ?? .distantPast) < heard { return (now.item, heard) }
        }
        return activity.last.map { ($0.item, $0.played) }
    }

    /// For VoiceOver and a list's second line.
    var statusLine: String {
        if isForked { return "Something changed. Open to check." }
        if let now = activity?.playing {
            return now.item.artist.isEmpty ? now.item.title : "\(now.item.title) · \(now.item.artist)"
        }
        if let last = lastPlayed { return last.item.artist.isEmpty ? last.item.title : "\(last.item.title) · \(last.item.artist)" }
        return sharesWithMe ? "Nothing played yet" : username.map { "@\($0)" } ?? "Keeps their music to themselves"
    }
}

extension Date {
    /// "2 hours ago", "yesterday"; "now" within a minute, which counting seconds would keep changing.
    var ago: String {
        abs(timeIntervalSinceNow) < 60 ? "just now" : formatted(.relative(presentation: .named))
    }
}

// MARK: - Cards and buttons

extension View {
    /// The panel Friends' cards sit on, as Recap's and Last.fm's do.
    func friendsCard(cornerRadius: CGFloat = 24) -> some View {
        background(.background.secondary, in: .rect(cornerRadius: cornerRadius, style: .continuous))
    }

    /// Room either side of a page's content, on either platform.
    func friendsMargin() -> some View {
        padding(.horizontal, Platform.isMac ? MacMetrics.gutter : 20)
    }
}

/// A button that waits on its action: the title gives way to a spinner without changing its size.
struct WaitingLabel: View {
    let title: String
    var systemImage: String?
    var isWaiting: Bool

    var body: some View {
        Group {
            if let systemImage { Label(title, systemImage: systemImage) } else { Text(title) }
        }
        .opacity(isWaiting ? 0 : 1)
        .overlay { if isWaiting { ProgressView().controlSize(.small) } }
        .accessibilityLabel(isWaiting ? "\(title), waiting" : title)
    }
}

/// Runs one action at a time for a button: what it is on now, and what went wrong last.
@MainActor
@Observable
final class FriendsWork {
    /// The name given with the action that runs.
    private(set) var current: String?
    /// A refusal, in words, until the next try.
    var problem: String?
    /// The action couldn't be sent yet; it goes out by itself later.
    private(set) var isWaiting = false

    var isBusy: Bool { current != nil }
    func isOn(_ name: String) -> Bool { current == name }

    /// Does `action` unless one is under way, then `then` once it happened, or once it is certain
    /// to go out by itself (`isLater`).
    func run(_ name: String, _ action: @escaping () async -> CloudFriends.Outcome, then: @escaping (_ answer: FriendsJSON, _ isLater: Bool) -> Void = { _, _ in }) {
        guard current == nil else { return }
        current = name
        problem = nil
        isWaiting = false
        Task {
            let outcome = await action()
            current = nil
            switch outcome {
            case .done(let answer): then(answer, false)
            case .waiting:
                isWaiting = true
                then(FriendsJSON(), true)
            case .refused(let refusal): problem = refusal.message
            }
        }
    }
}

/// Red, under a field or a button: why it didn't happen.
struct ProblemLine: View {
    let text: String?

    var body: some View {
        if let text {
            Label(text, systemImage: "exclamationmark.circle.fill")
                .font(.scaled(.footnote))
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .transition(.opacity)
        }
    }
}

/// Calm, at the top of a page: what is shown may be from before.
struct OfflineLine: View {
    @Environment(CloudFriends.self) private var friends

    var body: some View {
        if friends.isOffline {
            Label("You're offline. This is what Koda last heard, and anything you do goes out when you're back.", systemImage: "wifi.slash")
                .font(.scaled(.footnote))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .transition(.opacity)
        }
    }
}

/// Text that stays within so many UTF-8 bytes, which is how the server counts it.
extension Binding where Value == String {
    func clipped(to bytes: Int) -> Binding<String> {
        Binding(get: { wrappedValue }, set: { wrappedValue = FriendsText.clipped($0, to: bytes) })
    }
}

/// How much more fits, once it's nearly full.
struct BytesLeft: View {
    let text: String
    let limit: Int

    var body: some View {
        let left = limit - text.utf8.count
        Text("\(left)")
            .font(.scaled(.caption).monospacedDigit())
            .foregroundStyle(left < 10 ? AnyShapeStyle(.orange) : AnyShapeStyle(.tertiary))
            .opacity(left <= limit / 2 ? 1 : 0)
            .contentTransition(.numericText(countsDown: true))
            .accessibilityLabel("Room for \(left) more characters")
            .accessibilityHidden(left > limit / 2)
    }
}

// MARK: - Choosing friends

/// Friends to tick, those listening first, with a field to find one among many.
struct FriendsPicker: View {
    @Binding var chosen: Set<String>
    /// Those in already, shown ticked and left alone.
    var already: Set<String> = []
    @Environment(CloudFriends.self) private var friends
    @State private var query = ""

    var body: some View {
        // Nothing is sent to a friend whose devices changed.
        let everyone = friends.state.friends.filter { !$0.isForked }
        let ordered = everyone.sorted { ($0.isListening ? 0 : 1, $0.name.lowercased()) < ($1.isListening ? 0 : 1, $1.name.lowercased()) }
        let shown = query.isEmpty ? ordered : ordered.filter { $0.matches(query) }
        if everyone.count > 8 {
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Find a Friend", text: $query)
                    .textFieldStyle(.plain)
                    .autocorrectionDisabled()
            }
            .accessibilityElement(children: .contain)
        }
        ForEach(shown) { friend in
            row(friend)
        }
        if shown.isEmpty, !query.isEmpty {
            Text("Nobody called “\(query)”").foregroundStyle(.secondary)
        }
    }

    private func row(_ friend: Friend) -> some View {
        let isIn = already.contains(friend.id)
        let isChosen = chosen.contains(friend.id)
        return Button {
            if isChosen { chosen.remove(friend.id) } else { chosen.insert(friend.id) }
        } label: {
            HStack(spacing: 12) {
                FriendPicture(Face(friend), size: 40)
                VStack(alignment: .leading, spacing: 1) {
                    Text(friend.name).font(.scaled(.body)).lineLimit(1)
                    if isIn {
                        Text("Already in").font(.scaled(.footnote)).foregroundStyle(.secondary)
                    } else if friend.isListening {
                        Text("Listening now").font(.scaled(.footnote)).foregroundStyle(.green)
                    }
                }
                Spacer(minLength: 8)
                MembershipMark(state: isIn || isChosen ? .all : .none)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .disabled(isIn)
        .opacity(isIn ? 0.5 : 1)
        .sensoryFeedback(.selection, trigger: isChosen)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isIn || isChosen ? .isSelected : [])
    }
}

extension Friend {
    func matches(_ query: String) -> Bool {
        let text = query.trimmingCharacters(in: .whitespaces)
        return text.isEmpty || name.localizedStandardContains(text) || (username?.localizedStandardContains(FriendsText.username(text)) ?? false)
    }
}
