import Foundation

/// Something one of the account's devices sends another to play or open there (koda-cloud
/// spec/v1/live.md, "Items"): a song or video, or an album, playlist or artist, which travel
/// only to be played or opened. The same item goes in a live `command` and in the `inbox`.
public struct CloudSendItem: Equatable, Hashable, Sendable {
    /// `song`, `video`, `album`, `playlist` or `artist`.
    public var kind: String
    /// The video id, the album's browse id, the playlist's id without `VL`, or the artist's channel id.
    public var youtubeID: String
    public var title: String
    /// The artist, the channel, or a playlist's author; empty when there is none.
    public var artist: String
    public var artworkURL: String?
    public var durationMs: Int64

    public static let kinds: Set<String> = ["song", "video", "album", "playlist", "artist"]

    public init(kind: String, youtubeID: String, title: String, artist: String, artworkURL: String? = nil, durationMs: Int64 = 0) {
        self.kind = kind
        self.youtubeID = youtubeID
        self.title = title
        self.artist = artist
        self.artworkURL = artworkURL
        self.durationMs = durationMs
    }

    public init(song: Song) {
        self.init(kind: song.isVideo ? "video" : "song", youtubeID: song.id, title: song.title, artist: song.artistLine,
                  artworkURL: song.artwork.map { $0.url(pixels: 544).absoluteString }, durationMs: Int64((song.duration ?? 0) * 1000))
    }

    public init(album: AlbumSummary) {
        self.init(kind: "album", youtubeID: album.id, title: album.title, artist: album.artistLine,
                  artworkURL: album.artwork.map { $0.url(pixels: 544).absoluteString })
    }

    public init(playlist: PlaylistSummary) {
        self.init(kind: "playlist", youtubeID: Self.withoutVL(playlist.id), title: playlist.title, artist: playlist.subtitle ?? "",
                  artworkURL: playlist.artwork.map { $0.url(pixels: 544).absoluteString })
    }

    public init(video: Video) {
        self.init(kind: "video", youtubeID: video.id, title: video.title, artist: video.channel?.name ?? "",
                  artworkURL: video.thumbnailURL.absoluteString, durationMs: Int64((video.duration ?? 0) * 1000))
    }

    public init(artist: ArtistSummary) {
        self.init(kind: "artist", youtubeID: artist.id, title: artist.name, artist: "",
                  artworkURL: artist.artwork.map { $0.url(pixels: 544).absoluteString })
    }

    /// A song or video: a play of it, or nil for the kinds that hold songs.
    public var isSong: Bool { kind == "song" || kind == "video" }

    /// The song or video as the player takes it.
    public var song: Song? {
        guard isSong else { return nil }
        let duration = Double(durationMs) / 1000
        return Song(id: youtubeID, title: title, artistLine: artist, duration: duration > 0 ? duration : nil,
                    artwork: artworkURL.flatMap(URL.init(string:)).map { Artwork(url: $0) }, isVideo: kind == "video")
    }

    /// The item as the client writes it, for a command and for the inbox alike: every field
    /// present, the strings cut to what a message has room for.
    public var json: [String: Any] {
        [
            "kind": kind,
            "youtube_id": youtubeID,
            "title": String(title.prefix(300)),
            "artist": String(artist.prefix(300)),
            "artwork_url": artworkURL ?? "",
            "duration_ms": max(0, durationMs),
        ]
    }

    /// An item another device sent; nil for a kind this version doesn't know, or none.
    public init?(json value: Any?) {
        guard let object = value as? [String: Any], let kind = object["kind"] as? String, Self.kinds.contains(kind),
              let id = object["youtube_id"] as? String, !id.isEmpty else { return nil }
        let artwork = object["artwork_url"] as? String
        self.init(kind: kind, youtubeID: id, title: object["title"] as? String ?? "", artist: object["artist"] as? String ?? "",
                  artworkURL: artwork?.isEmpty == false ? artwork : nil,
                  durationMs: max(0, (object["duration_ms"] as? NSNumber)?.int64Value ?? 0))
    }

    static func withoutVL(_ id: String) -> String { id.hasPrefix("VL") ? String(id.dropFirst(2)) : id }
}

/// The `inbox` collection (koda-cloud spec/v1/collections.md): what a device sends one of the
/// account's devices that isn't connected, kept until that device next syncs. Each key is
/// written once by the sender and afterwards only removed; the target removes an item before
/// it carries it out, so it is carried out at most once.
public enum CloudInbox {
    public static let collection = "inbox"
    /// A `play_item` taken later than this after it was sent is opened instead: music starting
    /// by itself long after it was sent would surprise.
    public static let playWithin: TimeInterval = 10 * 60
    /// An item taken later than this after it was sent is dropped without being carried out.
    public static let dropAfter: TimeInterval = 30 * 24 * 60 * 60

    /// What taking an item addressed to this device comes to.
    public enum Taken: Equatable, Sendable {
        /// Carry it out as `action` (`play_item` or `open_item`).
        case carryOut(action: String, item: CloudSendItem)
        /// Too old: removed and not carried out.
        case drop
    }

    /// A fresh key: `send:` and 16 random bytes in lowercase hex.
    public static func newKey() -> String {
        var generator = SystemRandomNumberGenerator()
        return "send:" + (0..<16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max, using: &generator)) }.joined()
    }

    /// The item for a send: `to` (the target's device id, hex), `action`, `item`, `sent_ms`.
    public static func item(to device: String, action: String, item: CloudSendItem, sentMs: Int64) -> Data {
        let object: [String: Any] = ["to": device, "action": action, "item": item.json, "sent_ms": sentMs]
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys, .withoutEscapingSlashes])) ?? Data()
    }

    /// What to do with an item when this device (`me`) takes it, or nil when it isn't one to
    /// take: removed already, addressed to another device, or of a shape this version can't
    /// read (left alone, as collections.md asks).
    public static func take(key: String, value: Data?, me: String, now: Date = Date()) -> Taken? {
        guard key.hasPrefix("send:"), let value, !me.isEmpty,
              let object = (try? JSONSerialization.jsonObject(with: value)) as? [String: Any],
              let to = object["to"] as? String, to == me,
              let action = object["action"] as? String, action == "play_item" || action == "open_item",
              let item = CloudSendItem(json: object["item"]),
              let sent = object["sent_ms"] as? NSNumber, CFGetTypeID(sent) != CFBooleanGetTypeID() else { return nil }
        let age = now.timeIntervalSince1970 - sent.doubleValue / 1000
        if age > dropAfter { return .drop }
        return .carryOut(action: action == "play_item" && age > playWithin ? "open_item" : action, item: item)
    }
}
