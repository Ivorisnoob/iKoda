import Foundation

/// The small rules friends' words follow, as the client and server count them.
public enum FriendsText {
    /// What each may hold, in UTF-8 bytes.
    public static let noteBytes = 200
    public static let sendNoteBytes = 280
    public static let bioBytes = 160
    public static let nameBytes = 64
    public static let chatBytes = 500
    public static let roomTitleBytes = 64
    public static let playlistNameBytes = 256
    /// A picture on a card: a square JPEG.
    public static let pictureBytes = 24 * 1024
    public static let pictureSide = 256

    /// A username as it is kept, from what someone typed or pasted: no spaces around it, no
    /// leading @, lower case.
    public static func username(_ typed: String) -> String {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        while text.hasPrefix("@") { text.removeFirst() }
        return text
    }

    /// `text` cut to whole characters within `bytes` UTF-8 bytes.
    public static func clipped(_ text: String, to bytes: Int) -> String {
        guard text.utf8.count > bytes else { return text }
        var out = "", used = 0
        for character in text {
            let size = String(character).utf8.count
            guard used + size <= bytes else { break }
            out.append(character)
            used += size
        }
        return out
    }

    /// A safety code's digits in groups of five, as they are read aloud.
    public static func groups(ofDigits digits: String) -> [String] {
        let characters = Array(digits.filter(\.isNumber))
        return stride(from: 0, to: characters.count, by: 5).map { String(characters[$0..<min($0 + 5, characters.count)]) }
    }

    /// Why an action was refused (`error` events), in words. `code` is the client's or the
    /// server's; one this version doesn't know still says something true.
    public static func problem(_ code: String, action: String, retryAfter: TimeInterval? = nil) -> String {
        switch code {
        case "bad_link": return "That isn't a Koda invite, or part of it is missing."
        case "other_server": return "That invite is for another Koda Cloud server. Both of you need an account on the same one."
        case "yourself": return action == "add_by_username" ? "That's your own username." : "That's your own invite."
        case "already_friends": return "You're already friends."
        case "unreadable": return "This request can't be read by this version of Koda."
        case "username_taken": return "That username is taken."
        case "in_room": return "Leave the room you're in first."
        case "not_hosting": return "Only the host can do that."
        case "not_allowed": return "Only the host controls this room."
        case "not_owner": return "Only the playlist's owner can do that."
        case "unavailable": return "Friends aren't available right now."
        case "not_found", "gone":
            switch action {
            case "add_by_username": return "Nobody has that username."
            case "add_by_link": return "This invite has been used or has expired. Ask for a new one."
            case "room_answer": return "That room has ended."
            default: return "It isn't there any more."
            }
        case "limit_reached":
            switch action {
            case "room_start": return "You already have as many rooms open as your plan allows."
            case "room_answer", "room_invite": return "The room is full."
            default: return "You've reached your plan's limit for this."
            }
        case "rate_limited":
            guard let retryAfter, retryAfter >= 60 else { return "Too many tries. Wait a moment and try again." }
            let wait = Duration.seconds(retryAfter).formatted(.units(allowed: [.days, .hours, .minutes], width: .wide, maximumUnitCount: 1))
            return "Too many tries. Try again in \(wait)."
        case "maintenance": return "The server is down for maintenance. Try again later."
        default: return "That didn't work. Try again in a moment."
        }
    }

    /// A friend invite: `koda-cloud://invite?…`.
    public static func isInvite(_ url: URL) -> Bool {
        url.scheme?.lowercased() == "koda-cloud" && url.host()?.lowercased() == "invite"
    }

    /// An invite link in what was pasted, on its own or inside a message.
    public static func inviteLink(in text: String) -> String? {
        text.split(whereSeparator: \.isWhitespace).lazy.map(String.init).first { word in
            word.lowercased().hasPrefix("koda-cloud://invite?")
        }
    }

    /// The server an invite link names, for someone without an account to make one on it. Only
    /// what the link says: the client reads and checks the link itself.
    public static func server(ofInvite link: String) -> String? {
        guard let items = URLComponents(string: link)?.queryItems,
              let origin = items.first(where: { $0.name == "s" })?.value,
              let url = URL(string: origin), url.host()?.isEmpty == false else { return nil }
        return origin
    }
}

/// What this account plays most, for a blend: the songs of the last 90 days by how often each
/// was played (`blend_sample`), most first.
public enum BlendSample {
    public static let days = 90
    public static let limit = 150

    public struct Pick: Equatable, Sendable {
        public var song: Song
        public var plays: Int
    }

    /// Songs played as often as each other go by the one played last. `isHidden` leaves out what
    /// the listener asked not to hear about.
    public static func picks(from plays: [PlayEvent], now: Date = Date(), isHidden: (Song) -> Bool = { _ in false }) -> [Pick] {
        let since = now.addingTimeInterval(-Double(days) * 86_400)
        var counts: [String: (song: Song, plays: Int, last: Date)] = [:]
        for play in plays where play.date > since && play.date <= now {
            let known = counts[play.song.id]
            let newest = known.map { play.date > $0.last } ?? true
            counts[play.song.id] = (newest ? play.song : known!.song, (known?.plays ?? 0) + 1, newest ? play.date : known!.last)
        }
        return counts.values
            .filter { !isHidden($0.song) }
            .sorted { ($0.plays, $0.last, $0.song.id) > ($1.plays, $1.last, $1.song.id) }
            .prefix(limit)
            .map { Pick(song: $0.song, plays: $0.plays) }
    }

    /// As the client takes it.
    public static func json(_ picks: [Pick]) -> [[String: Any]] {
        picks.map { ["item": CloudSendItem(song: $0.song).json, "plays": $0.plays] }
    }
}

extension CloudSendItem {
    /// The video as the video player takes it; nil for anything else.
    public var video: Video? {
        guard kind == "video" else { return nil }
        let duration = Double(durationMs) / 1000
        return Video(id: youtubeID, title: title, channel: artist.isEmpty ? nil : ChannelRef(id: nil, name: artist),
                     thumbnail: artworkURL.flatMap(URL.init(string:)).map { Artwork(url: $0, width: 1280, height: 720) },
                     duration: duration > 0 ? duration : nil)
    }

    /// A song to hear, whatever YouTube has for it: a music video played as a song in the songs'
    /// player is `video` in an item, which in a room means watching.
    public init(heard song: Song) {
        self.init(song: song)
        kind = "song"
    }

    public var artwork: Artwork? { artworkURL.flatMap(URL.init(string:)).map { Artwork(url: $0) } }
}

/// A shared playlist's name, summary and songs (`playlist_get`), and the edit that makes it read
/// as this device now has it.
public struct SharedPlaylistSongs: Equatable, Sendable {
    public struct Entry: Identifiable, Equatable, Sendable {
        /// This device's own, so a song listed twice is two rows.
        public let id: UUID
        public var song: Song
        /// The account that added it.
        public var addedBy: String?
        /// The song as the client gave it, sent back untouched so an edit writes only what changed.
        fileprivate var raw: Data

        public init(song: Song, addedBy: String? = nil) {
            id = UUID()
            self.song = song
            self.addedBy = addedBy
            raw = CloudLibrary.encode(song)
        }
    }

    public var name: String
    public var summary: String
    public var entries: [Entry]

    public init(_ answer: [String: Any]) {
        let json = Fields(answer)
        name = json.text("name") ?? "Playlist"
        summary = json.string("summary")
        let decoder = JSONDecoder()
        entries = (answer["songs"] as? [Any] ?? []).compactMap { value in
            guard var object = value as? [String: Any] else { return nil }
            let addedBy = object.removeValue(forKey: "added_by") as? String
            guard let raw = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes]),
                  let song = try? decoder.decode(Song.self, from: raw) else { return nil }
            var entry = Entry(song: song, addedBy: addedBy?.isEmpty == false ? addedBy : nil)
            entry.raw = raw
            return entry
        }
    }

    public var songs: [Song] { entries.map(\.song) }

    /// The params of `playlist_edit` for the playlist as it is here.
    public var edit: [String: Any] {
        ["name": name, "summary": summary, "songs": entries.compactMap { try? JSONSerialization.jsonObject(with: $0.raw) }]
    }

    /// Songs as `playlist_create` and `playlist_edit` take them.
    public static func json(_ songs: [Song]) -> [Any] {
        songs.compactMap { try? JSONSerialization.jsonObject(with: CloudLibrary.encode($0)) }
    }
}
