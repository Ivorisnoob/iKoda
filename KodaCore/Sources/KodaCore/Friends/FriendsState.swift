import Foundation

/// Friends as koda-cloud's client describes them (`friends.state`, client/README.md), read
/// tolerantly: a field this version doesn't know is ignored, one that is missing gets its
/// default, and an entry without the id everything else hangs on is left out. The client holds
/// all of the protocol; these are only the values the app draws.
public struct FriendsState: Equatable, Sendable {
    public var version: Int64 = 0
    /// False until the client's first loop has ended: draw loading, not "no friends".
    public var isReady = false
    public var me = FriendProfile()
    public var friends: [Friend] = []
    public var incoming: [IncomingRequest] = []
    public var outgoing: [OutgoingRequest] = []
    public var blocked: [BlockedPerson] = []
    public var invites: [FriendInvite] = []
    public var received: [ReceivedItem] = []
    public var roomInvites: [RoomInvite] = []
    public var room: Room?
    public var playlistInvites: [PlaylistInvite] = []
    public var playlists: [SharedPlaylist] = []
    public var blendInvites: [BlendInvite] = []
    public var blends: [Blend] = []
    /// The actions still on their way, by name.
    public var busy: Set<String> = []

    public init() {}

    public init(_ object: [String: Any]) {
        let json = Fields(object)
        version = json.int("version")
        isReady = json.bool("ready")
        me = FriendProfile(json.object("me") ?? [:])
        friends = json.list("friends", Friend.init)
        incoming = json.list("incoming", IncomingRequest.init)
        outgoing = json.list("outgoing", OutgoingRequest.init)
        blocked = json.list("blocked", BlockedPerson.init)
        invites = json.list("invites", FriendInvite.init)
        received = json.list("received", ReceivedItem.init)
        roomInvites = json.list("room_invites", RoomInvite.init)
        room = json.object("room").flatMap(Room.init)
        playlistInvites = json.list("playlist_invites", PlaylistInvite.init)
        playlists = json.list("playlists", SharedPlaylist.init)
        blendInvites = json.list("blend_invites", BlendInvite.init)
        blends = json.list("blends", Blend.init)
        busy = Set(json.strings("busy"))
    }

    public func friend(_ account: String) -> Friend? { friends.first { $0.id == account } }

    /// Friends whose playing is live now, those heard from last first.
    public var listening: [Friend] {
        friends.filter(\.isListening).sorted { ($0.activity?.atMs ?? 0) > ($1.activity?.atMs ?? 0) }
    }

    /// What waits on an answer from the listener: requests and invitations.
    public var waiting: Int { incoming.count + roomInvites.count + playlistInvites.count + blendInvites.count }
    /// Songs and the rest a friend sent that haven't been looked at.
    public var unseen: Int { received.count { !$0.isSeen } }
    /// The friends this account's playing goes to now: none while it hides from everyone.
    public var listeners: Set<String> {
        me.isHidden ? [] : Set(friends.lazy.filter(\.isSharing).map(\.id))
    }

    /// `account`'s name as this account knows it, or nil when it knows no one by it.
    public func name(of account: String) -> String? {
        if let friend = friend(account) { return friend.name }
        if let member = room?.members.first(where: { $0.id == account }) { return member.name }
        for playlist in playlists { if let name = playlist.names[account] { return name } }
        return blocked.first { $0.id == account }?.name
    }
}

/// A card: the account's own, as its friends see it.
public struct FriendProfile: Equatable, Sendable {
    /// The account's own id, hex.
    public var account = ""
    public var username: String?
    public var name = ""
    public var bio = ""
    public var favourite: CloudSendItem?
    /// A square JPEG.
    public var picture: Data?
    /// Hiding from everyone: no friend is sent anything.
    public var isHidden = false
    /// Someone gets this account's activity now.
    public var isSharing = false

    public init() {}

    init(_ object: [String: Any]) {
        let json = Fields(object)
        account = json.string("account_id")
        username = json.text("username")
        name = json.string("name")
        bio = json.string("bio")
        favourite = CloudSendItem(json: object["favourite"])
        picture = json.data("picture")
        isHidden = json.bool("hidden")
        isSharing = json.bool("sharing")
    }
}

public struct Friend: Identifiable, Equatable, Sendable {
    /// The account's id, hex.
    public var id: String
    public var name: String
    public var username: String?
    public var bio: String
    public var favourite: CloudSendItem?
    public var picture: Data?
    public var since: Date?
    /// Added through an invite link or code rather than by username, so their keys came with it.
    public var cameByInvite: Bool
    /// Their safety code was compared.
    public var isVerified: Bool
    /// Their list of devices changed in a way it must not: nothing is sent to them.
    public var isForked: Bool
    /// They see what this account plays.
    public var isSharing: Bool
    /// They share what they play with this account.
    public var sharesWithMe: Bool
    public var activity: FriendActivity?

    public init?(_ object: [String: Any]) {
        let json = Fields(object)
        guard let id = json.text("account_id") else { return nil }
        self.id = id
        username = json.text("username")
        name = json.text("name") ?? username.map { "@\($0)" } ?? "Friend"
        bio = json.string("bio")
        favourite = CloudSendItem(json: object["favourite"])
        picture = json.data("picture")
        since = json.date("since_ms")
        cameByInvite = json.string("by") != "username"
        isVerified = json.bool("verified")
        isForked = json.text("warning") == "forked"
        isSharing = json.bool("sharing")
        sharesWithMe = json.bool("shares_with_me")
        activity = json.object("activity").map(FriendActivity.init)
    }

    /// Playing something this moment, as far as is known.
    public var isListening: Bool { activity?.playing != nil }
    /// Added by username and not compared since: calmly worth offering.
    public var couldVerify: Bool { !cameByInvite && !isVerified }
}

/// What a friend plays now and played last. Only ever of one who shares it.
public struct FriendActivity: Equatable, Sendable {
    public struct Now: Equatable, Sendable {
        public var item: CloudSendItem
        public var isPlaying: Bool
        public var positionMs: Int64
        /// The moment `positionMs` was true, on the server's clock.
        public var atServerMs: Int64
        public var rate: Double

        init?(_ object: [String: Any]) {
            let json = Fields(object)
            guard json.string("mode") != "idle", let item = CloudSendItem(json: object["item"]) else { return nil }
            self.item = item
            isPlaying = json.bool("playing")
            positionMs = json.int("position_ms")
            atServerMs = json.int("at_server_ms")
            rate = json.rate("rate_permille")
        }

        /// Where it is at `serverNow`, held inside the song.
        public func position(serverNow: Int64) -> TimeInterval {
            runForward(from: positionMs, at: atServerMs, playing: isPlaying, rate: rate, serverNow: serverNow, durationMs: item.durationMs)
        }

        /// How far through it, 0 to 1; nil when its length isn't known.
        public func fraction(serverNow: Int64) -> Double? {
            guard item.durationMs > 0 else { return nil }
            return min(1, position(serverNow: serverNow) * 1000 / Double(item.durationMs))
        }
    }

    public struct Played: Equatable, Sendable, Identifiable {
        public var item: CloudSendItem
        public var played: Date?
        public var id: String { "\(item.kind):\(item.youtubeID):\(played?.timeIntervalSince1970 ?? 0)" }

        init?(_ object: [String: Any]) {
            guard let item = CloudSendItem(json: object["item"]) else { return nil }
            self.item = item
            played = Fields(object).date("played_ms")
        }
    }

    public var now: Now?
    /// `now` is recent enough to be true.
    public var isLive: Bool
    public var atMs: Int64
    public var recent: [Played]

    init(_ object: [String: Any]) {
        let json = Fields(object)
        now = json.object("now").flatMap(Now.init)
        isLive = json.bool("live")
        atMs = json.int("at_ms")
        recent = json.list("recent", Played.init)
    }

    /// What is sounding there now, or nil.
    public var playing: Now? {
        guard isLive, let now, now.isPlaying else { return nil }
        return now
    }

    /// The last thing they had on, when nothing is on now.
    public var last: Played? { recent.first }
}

/// A position run forward from the moment it was true, held inside the item.
func runForward(from positionMs: Int64, at atServerMs: Int64, playing: Bool, rate: Double, serverNow: Int64, durationMs: Int64) -> TimeInterval {
    let elapsed = playing && atServerMs > 0 ? Double(max(0, serverNow - atServerMs)) * rate : 0
    let ms = Double(max(0, positionMs)) + elapsed
    return (durationMs > 0 ? min(ms, Double(durationMs)) : ms) / 1000
}

public struct IncomingRequest: Identifiable, Equatable, Sendable {
    public var id: String
    public var username: String?
    public var name: String
    public var picture: Data?
    public var note: String
    public var created: Date?
    /// False when it comes from a newer version than this one reads: only its name is known.
    public var isReadable: Bool

    init?(_ object: [String: Any]) {
        let json = Fields(object)
        guard let id = json.text("request_id") else { return nil }
        self.id = id
        username = json.text("username")
        name = json.text("name") ?? username.map { "@\($0)" } ?? "Someone"
        picture = json.data("picture")
        note = json.string("note")
        created = json.date("created_ms")
        isReadable = object["readable"] == nil || json.bool("readable")
    }
}

public struct OutgoingRequest: Identifiable, Equatable, Sendable {
    public var id: String
    public var username: String?
    public var created: Date?
    public var isSending: Bool

    init?(_ object: [String: Any]) {
        let json = Fields(object)
        guard let id = json.text("request_id") else { return nil }
        self.id = id
        username = json.text("username")
        created = json.date("created_ms")
        isSending = json.bool("sending")
    }
}

public struct BlockedPerson: Identifiable, Equatable, Sendable {
    public var id: String
    public var name: String

    init?(_ object: [String: Any]) {
        let json = Fields(object)
        guard let id = json.text("account_id") else { return nil }
        self.id = id
        name = json.text("name") ?? "Someone"
    }
}

public struct FriendInvite: Identifiable, Equatable, Sendable {
    public var id: String
    /// Nil until this device has it, for one another of the account's devices made.
    public var link: String?
    public var expires: Date?
    public var usesLeft: Int

    init?(_ object: [String: Any]) {
        let json = Fields(object)
        guard let id = json.text("invite_id") else { return nil }
        self.id = id
        link = json.text("link")
        expires = json.date("expires_ms")
        usesLeft = Int(clamping: json.int("uses_left"))
    }

    /// Still good for a while: an hour left at least, so a code shown now can be used.
    public func isUsable(at date: Date = Date()) -> Bool {
        link != nil && usesLeft > 0 && (expires.map { $0.timeIntervalSince(date) > 3600 } ?? true)
    }
}

/// Something a friend sent: a song, video, album, playlist or artist, with a few words.
public struct ReceivedItem: Identifiable, Equatable, Sendable {
    public var id: String
    public var from: String
    /// Whoever sent it, by the name they had: it stays when they are no longer a friend.
    public var name: String
    public var item: CloudSendItem
    public var note: String
    public var sent: Date?
    public var isSeen: Bool

    init?(_ object: [String: Any]) {
        let json = Fields(object)
        guard let id = json.text("letter_id"), let item = CloudSendItem(json: object["item"]) else { return nil }
        self.id = id
        self.item = item
        from = json.string("from")
        name = json.text("name") ?? "A friend"
        note = json.string("note")
        sent = json.date("sent_ms")
        isSeen = json.bool("seen")
    }
}

// MARK: - Rooms

public struct RoomInvite: Identifiable, Equatable, Sendable {
    public var id: String
    public var from: String
    public var title: String
    public var item: CloudSendItem?
    public var sent: Date?

    init?(_ object: [String: Any]) {
        let json = Fields(object)
        guard let id = json.text("room") else { return nil }
        self.id = id
        from = json.string("from")
        title = json.string("title")
        item = CloudSendItem(json: object["item"])
        sent = json.date("sent_ms")
    }
}

/// The room this device is in: who is there, what plays and what comes next.
public struct Room: Identifiable, Equatable, Sendable {
    public struct Member: Identifiable, Equatable, Sendable {
        public var id: String
        public var name: String
        public var picture: Data?
        public var isMe: Bool

        init?(_ object: [String: Any]) {
            let json = Fields(object)
            guard let id = json.text("account_id") else { return nil }
            self.id = id
            name = json.text("name") ?? "Friend"
            picture = json.data("picture")
            isMe = json.bool("me")
        }
    }

    /// One song or video of the room's queue.
    public struct Entry: Identifiable, Equatable, Sendable {
        /// The occurrence, 16 bytes in hex.
        public var id: String
        public var item: CloudSendItem
        /// The account that added it; nil when it isn't said.
        public var addedBy: String?

        init?(_ object: [String: Any]) {
            let json = Fields(object)
            guard let id = json.text("occurrence_id"), let item = CloudSendItem(json: object["item"]) else { return nil }
            self.id = id
            self.item = item
            addedBy = json.text("added_by")
        }
    }

    /// What the host last said is playing.
    public struct Playback: Equatable, Sendable {
        public var version: Int64
        public var current: Entry?
        public var positionMs: Int64
        public var atServerMs: Int64
        public var isPlaying: Bool
        public var rate: Double
        public var queue: [Entry]

        init(_ object: [String: Any]) {
            let json = Fields(object)
            version = json.int("version")
            current = json.object("current").flatMap(Entry.init)
            positionMs = json.int("position_ms")
            atServerMs = json.int("at_server_ms")
            isPlaying = json.bool("playing")
            rate = json.rate("rate_permille")
            queue = json.list("queue", Entry.init)
        }

        /// Where the room is at `serverNow`, held inside the item.
        public func position(serverNow: Int64) -> TimeInterval {
            runForward(from: positionMs, at: atServerMs, playing: isPlaying, rate: rate, serverNow: serverNow,
                       durationMs: current?.item.durationMs ?? 0)
        }
    }

    public struct ChatLine: Identifiable, Equatable, Sendable {
        /// Its place in the chat: the lines have no ids of their own.
        public var id: String
        public var from: String
        public var text: String
        public var sent: Date?
    }

    public var id: String
    public var title: String
    /// The host has let this device in; until then it is on its way there.
    public var isJoined: Bool
    /// The host's account.
    public var host: String
    public var isHosting: Bool
    /// Everyone may control and add; otherwise only the host.
    public var isOpen: Bool
    public var members: [Member]
    /// Accounts invited that haven't come.
    public var invited: [String]
    public var playback: Playback?
    public var chat: [ChatLine]
    public var canControl: Bool

    init?(_ object: [String: Any]) {
        let json = Fields(object)
        guard let id = json.text("room") else { return nil }
        self.id = id
        title = json.string("title")
        isJoined = object["joined"] == nil || json.bool("joined")
        host = json.string("host")
        isHosting = json.bool("hosting")
        isOpen = json.bool("open_control")
        members = json.list("members", Member.init)
        invited = json.strings("invited")
        playback = json.object("state").map(Playback.init)
        canControl = json.bool("can_control")
        var seen: [String: Int] = [:]
        chat = (object["chat"] as? [[String: Any]] ?? []).compactMap { line in
            let line = Fields(line)
            guard let text = line.text("text") else { return nil }
            let from = line.string("from"), at = line.int("at_ms")
            // The same person can say two things in one millisecond's rounding.
            let key = "\(from):\(at):\(text)"
            seen[key, default: 0] += 1
            return ChatLine(id: "\(key):\(seen[key]!)", from: from, text: text, sent: line.date("at_ms"))
        }
    }

    public func member(_ account: String) -> Member? { members.first { $0.id == account } }
    public var others: [Member] { members.filter { !$0.isMe } }
    /// The host's name as the room knows it; nil before its members came.
    public var hostName: String? { member(host)?.name }
    /// A video to watch rather than a song to hear.
    public var isWatching: Bool { playback?.current?.item.kind == "video" }
}

// MARK: - Shared playlists and blends

public struct PlaylistInvite: Identifiable, Equatable, Sendable {
    public var id: String
    public var from: String
    public var name: String
    public var songs: Int
    public var sent: Date?

    init?(_ object: [String: Any]) {
        let json = Fields(object)
        guard let id = json.text("playlist") else { return nil }
        self.id = id
        from = json.string("from")
        name = json.text("name") ?? "Playlist"
        songs = Int(clamping: json.int("songs"))
        sent = json.date("sent_ms")
    }
}

/// A playlist several friends keep together, as the list shows it; its songs come with `playlist_get`.
public struct SharedPlaylist: Identifiable, Equatable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var summary: String
    public var owner: String
    public var isMine: Bool
    public var members: [String]
    public var invited: [String]
    /// Every member's name by account, friends of this one or not.
    public var names: [String: String]
    public var songs: Int
    public var changed: Date?

    init?(_ object: [String: Any]) {
        let json = Fields(object)
        guard let id = json.text("playlist") else { return nil }
        self.id = id
        name = json.text("name") ?? "Playlist"
        summary = json.string("summary")
        owner = json.string("owner")
        isMine = json.bool("mine")
        members = json.strings("members")
        invited = json.strings("invited")
        names = (json.object("names") ?? [:]).compactMapValues { ($0 as? String).flatMap { $0.isEmpty ? nil : $0 } }
        songs = Int(clamping: json.int("songs"))
        changed = json.date("changed_ms")
    }
}

public struct BlendInvite: Identifiable, Equatable, Sendable {
    public var id: String
    public var from: String
    public var sent: Date?

    init?(_ object: [String: Any]) {
        let json = Fields(object)
        guard let id = json.text("blend") else { return nil }
        self.id = id
        from = json.string("from")
        sent = json.date("sent_ms")
    }
}

/// A week's playlist made from what two friends play.
public struct Blend: Identifiable, Equatable, Sendable {
    public enum Whose: String, Sendable { case both, me, them }

    public struct Song: Identifiable, Equatable, Sendable {
        public var item: CloudSendItem
        public var whose: Whose
        public var id: String { item.youtubeID }

        init?(_ object: [String: Any]) {
            guard let item = CloudSendItem(json: object["item"]) else { return nil }
            self.item = item
            whose = Whose(rawValue: Fields(object).string("from")) ?? .both
        }
    }

    public var id: String
    /// The friend it is with, an account id.
    public var with: String
    public var isReady: Bool
    /// Whole weeks since 1970: a new one is a new blend.
    public var week: Int
    public var songs: [Song]
    public var matchPercent: Int
    /// It waits for what this account plays most (`blend_sample`).
    public var needsSample: Bool

    init?(_ object: [String: Any]) {
        let json = Fields(object)
        guard let id = json.text("blend") else { return nil }
        self.id = id
        with = json.string("with")
        isReady = json.string("status") == "ready"
        week = Int(clamping: json.int("week"))
        songs = json.list("songs", Song.init)
        matchPercent = min(100, max(0, Int(clamping: json.int("match_percent"))))
        needsSample = json.bool("needs_sample")
    }
}

// MARK: - Reading

/// One JSON object, read by field with a default for whatever is missing or of another type.
struct Fields {
    let object: [String: Any]

    init(_ object: [String: Any]) { self.object = object }

    func string(_ key: String) -> String { object[key] as? String ?? "" }
    /// The string, or nil when it is missing or empty.
    func text(_ key: String) -> String? {
        guard let text = object[key] as? String, !text.isEmpty else { return nil }
        return text
    }
    func bool(_ key: String) -> Bool { object[key] as? Bool ?? false }
    func int(_ key: String) -> Int64 { (object[key] as? NSNumber)?.int64Value ?? 0 }
    func object(_ key: String) -> [String: Any]? { object[key] as? [String: Any] }
    func strings(_ key: String) -> [String] { (object[key] as? [Any] ?? []).compactMap { $0 as? String } }
    func date(_ key: String) -> Date? {
        let ms = int(key)
        return ms > 0 ? Date(timeIntervalSince1970: Double(ms) / 1000) : nil
    }
    func data(_ key: String) -> Data? { text(key).flatMap { Data(base64Encoded: $0) } }
    /// A rate in thousandths; one that is missing plays at its own speed.
    func rate(_ key: String) -> Double {
        let permille = int(key)
        return permille > 0 ? Double(permille) / 1000 : 1
    }
    /// The entries that could be read, each id once: a list that repeats one breaks SwiftUI's rows.
    func list<T: Identifiable>(_ key: String, _ read: ([String: Any]) -> T?) -> [T] {
        var seen: Set<T.ID> = []
        return (object[key] as? [Any] ?? []).compactMap { ($0 as? [String: Any]).flatMap(read) }.filter { seen.insert($0.id).inserted }
    }
}
