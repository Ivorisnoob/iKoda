import Foundation

/// Something the client says happened (`events` of `friends.done`, `friends.act` and the live
/// `friends` answer). One it doesn't know from a later version reads as `changed`: the state is
/// read again either way.
public enum FriendsEvent: Equatable, Sendable {
    case changed
    /// An action refused: its name, the code, how long to wait, and the ids it was about.
    case error(action: String, code: String, retryAfterMs: Int64?, ids: [String: String])
    case inviteReady(String)
    case requestSent
    case requestReceived(request: String, name: String)
    case friendAdded(account: String, name: String)
    case itemReceived(letter: String, from: String, name: String, item: CloudSendItem, note: String)
    case roomInvited(room: String, from: String, name: String, title: String)
    case roomJoined(room: String)
    case roomChanged(room: String)
    case roomEnded(room: String, reason: String)
    /// To the host: someone asked to come in and there was no space.
    case roomFull(room: String, account: String, name: String)
    case roomHost(room: String, isHosting: Bool)
    /// The host carries it out, then says how the room is now.
    case roomCommand(RoomCommand, room: String, from: String)
    case roomReaction(room: String, from: String, emoji: String)
    case roomMessage(room: String, from: String, text: String)
    /// `name` is the friend's, `title` the playlist's.
    case playlistInvited(playlist: String, from: String, name: String, title: String)
    case playlistChanged(String)
    case playlistGone(String, name: String)
    case blendInvited(blend: String, from: String, name: String)
    case blendReady(String, with: String)
    case securityWarning(account: String, name: String)

    public init(_ object: [String: Any]) {
        let json = Fields(object)
        let name = json.text("name") ?? json.text("username").map { "@\($0)" } ?? "A friend"
        let room = json.string("room"), from = json.string("from")
        switch json.string("type") {
        case "error":
            var ids: [String: String] = [:]
            for (key, value) in object where !["type", "action", "code"].contains(key) {
                if let value = value as? String { ids[key] = value }
            }
            self = .error(action: json.string("action"), code: json.string("code"),
                          retryAfterMs: (object["retry_after_ms"] as? NSNumber)?.int64Value, ids: ids)
        case "invite_ready": self = .inviteReady(json.string("invite_id"))
        case "request_sent": self = .requestSent
        case "request_received": self = .requestReceived(request: json.string("request_id"), name: name)
        case "friend_added": self = .friendAdded(account: json.string("account_id"), name: name)
        case "item_received":
            guard let item = CloudSendItem(json: object["item"]) else { self = .changed; return }
            self = .itemReceived(letter: json.string("letter_id"), from: from, name: name, item: item, note: json.string("note"))
        case "room_invited": self = .roomInvited(room: room, from: from, name: name, title: json.string("title"))
        case "room_joined": self = .roomJoined(room: room)
        case "room_changed": self = .roomChanged(room: room)
        case "room_ended": self = .roomEnded(room: room, reason: json.string("reason"))
        case "room_full": self = .roomFull(room: room, account: json.string("account_id"), name: name)
        case "room_host": self = .roomHost(room: room, isHosting: json.bool("hosting"))
        case "room_command":
            guard let command = RoomCommand(event: object) else { self = .changed; return }
            self = .roomCommand(command, room: room, from: from)
        case "room_reaction":
            guard let emoji = json.text("emoji") else { self = .changed; return }
            self = .roomReaction(room: room, from: from, emoji: emoji)
        case "room_message":
            guard let text = json.text("text") else { self = .changed; return }
            self = .roomMessage(room: room, from: from, text: text)
        // Here `name` is the playlist's; the friend's is `by`.
        case "playlist_invited":
            self = .playlistInvited(playlist: json.string("playlist"), from: from, name: json.text("by") ?? "A friend", title: json.text("name") ?? "a playlist")
        case "playlist_changed": self = .playlistChanged(json.string("playlist"))
        case "playlist_gone": self = .playlistGone(json.string("playlist"), name: json.text("name") ?? "Playlist")
        case "blend_invited": self = .blendInvited(blend: json.string("blend"), from: from, name: name)
        case "blend_ready": self = .blendReady(json.string("blend"), with: json.string("with"))
        case "security_warning": self = .securityWarning(account: json.string("account_id"), name: name)
        default: self = .changed
        }
    }

    public static func read(_ value: Any?) -> [FriendsEvent] {
        (value as? [Any] ?? []).compactMap { ($0 as? [String: Any]).map(FriendsEvent.init) }
    }
}

/// What someone in a room asks of what everyone hears (`room_command`): sent by a member,
/// carried out by the host.
public enum RoomCommand: Equatable, Sendable {
    case play, pause, next, previous
    case seek(positionMs: Int64)
    case add(CloudSendItem, playNext: Bool)
    case move(entry: String, to: Int)
    case remove(entry: String)
    case playItem(CloudSendItem)

    /// A command as the host's client passes it on; nil for one this version doesn't know.
    init?(event: [String: Any]) {
        // The fields sit beside the command's name; one level down is read as well.
        var object = event
        for key in ["fields", "params"] { if let nested = event[key] as? [String: Any] { object.merge(nested) { kept, _ in kept } } }
        let json = Fields(object)
        let item = CloudSendItem(json: object["item"])
        switch json.string("command") {
        case "play": self = .play
        case "pause": self = .pause
        case "next": self = .next
        case "previous": self = .previous
        case "seek": self = .seek(positionMs: max(0, json.int("position_ms")))
        case "queue_add":
            guard let item, item.isSong else { return nil }
            self = .add(item, playNext: json.bool("play_next"))
        case "queue_move":
            guard let entry = json.text("occurrence_id") else { return nil }
            self = .move(entry: entry, to: max(0, Int(clamping: json.int("to_index"))))
        case "queue_remove":
            guard let entry = json.text("occurrence_id") else { return nil }
            self = .remove(entry: entry)
        case "play_item":
            guard let item, item.isSong else { return nil }
            self = .playItem(item)
        default: return nil
        }
    }

    /// The action's own params, every field Live gives a command present.
    public var params: [String: Any] {
        var out: [String: Any] = ["position_ms": 0, "item": NSNull(), "occurrence_id": NSNull(), "to_index": 0, "play_next": false]
        switch self {
        case .play: out["command"] = "play"
        case .pause: out["command"] = "pause"
        case .next: out["command"] = "next"
        case .previous: out["command"] = "previous"
        case .seek(let position):
            out["command"] = "seek"
            out["position_ms"] = position
        case .add(let item, let playNext):
            out["command"] = "queue_add"
            out["item"] = item.json
            out["play_next"] = playNext
        case .move(let entry, let to):
            out["command"] = "queue_move"
            out["occurrence_id"] = entry
            out["to_index"] = to
        case .remove(let entry):
            out["command"] = "queue_remove"
            out["occurrence_id"] = entry
        case .playItem(let item):
            out["command"] = "play_item"
            out["item"] = item.json
        }
        return out
    }
}

/// What a member's player should do to be with the room: the answer of `room_follow`.
public enum RoomStep: Equatable, Sendable {
    case none
    case rate(Double)
    case seek(TimeInterval)
    case play
    case pause
    case load(CloudSendItem, position: TimeInterval, playing: Bool)
    case stop

    public init(answer: [String: Any]) {
        let json = Fields(answer)
        let position = Double(max(0, json.int("position_ms"))) / 1000
        switch json.string("do") {
        case "rate": self = .rate(json.rate("rate_permille"))
        case "seek": self = .seek(position)
        case "play": self = .play
        case "pause": self = .pause
        case "load":
            guard let item = CloudSendItem(json: answer["item"]), item.isSong else { self = .none; return }
            self = .load(item, position: position, playing: json.bool("playing"))
        case "stop": self = .stop
        default: self = .none
        }
    }
}

/// How a member's player keeps with the room when its speed can't be touched while it plays.
///
/// The client closes a small gap by playing up to 3% faster or slower, and a large one with a
/// jump. On the iPhone a playing song's rate must not change (it can fall silent, see
/// `Player.follow`), so there a gap large enough to hear that stays is closed by one short jump
/// in each song. After it a gap is left alone until the client asks for a jump itself: hearing the
/// song skip now and then is worse than being a little behind someone far away.
public struct RoomPace: Sendable {
    /// Two phones in one room sound like an echo from about here.
    public static let audible: TimeInterval = 0.12
    /// From here on the client asks for a jump itself.
    public static let large: TimeInterval = 2
    /// Answers in a row that must say so, one a second: a single late sample isn't a gap.
    public static let patience = 3

    private var behind = 0
    private var lastJump: TimeInterval?
    /// The song playing, and whether its one short jump is spent.
    private var song: String?
    private var hasJumped = false
    /// How much a jump falls short by here, the time it takes to sound again: learned from where
    /// the last one landed, and added to the next.
    private var lead: TimeInterval = 0
    private var isLearning = false
    /// The rate asked for last. The client says it once, and a player that was still starting
    /// didn't take it.
    private var rate = 1.0

    public init() {}

    /// The step to take in place of `step`. `song` is the row playing, `position` where this
    /// player is in it and `expected` where the room is, nil while either stands still; `now` a
    /// clock that only goes forward.
    public mutating func adjust(_ step: RoomStep, of song: String?, position: TimeInterval, expected: TimeInterval?, canChangeRate: Bool, now: TimeInterval) -> RoomStep {
        if song != self.song {
            self.song = song
            behind = 0
            hasJumped = false
        }
        switch step {
        case .seek(let target):
            behind = 0
            guard !canChangeRate, expected != nil else { return step }
            return jump(to: target, now: now)
        case .rate(let asked): rate = asked
        case .none: break
        default:
            behind = 0
            isLearning = false
            rate = 1
            return step
        }
        // The client says a rate once and then nothing while it should be held.
        if canChangeRate { return .rate(rate) }
        guard let expected else {
            behind = 0
            return .none
        }
        if isLearning, let lastJump, now - lastJump >= 2 {
            isLearning = false
            let short = expected - position
            if abs(short) < Self.large { lead = min(max(lead + short, 0), 0.8) }
        }
        let gap = abs(position - expected)
        guard !hasJumped, gap >= Self.audible, gap <= Self.large else {
            behind = 0
            return .none
        }
        behind += 1
        guard behind >= Self.patience else { return .none }
        hasJumped = true
        return jump(to: expected, now: now)
    }

    private mutating func jump(to target: TimeInterval, now: TimeInterval) -> RoomStep {
        behind = 0
        lastJump = now
        isLearning = true
        return .seek(target + lead)
    }
}
