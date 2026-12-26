import Foundation

/// The library as Koda Cloud syncs it: which items travel, how each is written as a change,
/// and how a change from another device merges in (koda-cloud spec/v1/collections.md).
///
/// Two collections so far. `likes` holds liked songs and saved albums, playlists and artists,
/// keyed `song:<id>`, `album:<id>`, `playlist:<id>`, `artist:<id>`; `playlists` holds the
/// listener's own playlists, keyed by their UUID. Each key is a last-writer-wins register: a
/// change carries the item, or nothing when it went, and the newest change by the op's clock
/// wins on every device.
///
/// What this device last synced is kept as a `CloudMirror`. A sync first turns every
/// difference between the library and the mirror into a change (so edits made offline, by
/// any path, are caught), then merges what other devices wrote, which leaves library and
/// mirror equal again, so nothing that arrived is sent back.
public enum CloudLibrary {
    public static let collections = ["likes", "playlists"]

    /// The clock of one change: ordered by time, counter, then writer, as every device orders it.
    public struct Version: Codable, Hashable, Comparable, Sendable {
        public var ms: Int64
        public var count: UInt32
        public var device: String

        public init(ms: Int64, count: UInt32, device: String) {
            self.ms = ms
            self.count = count
            self.device = device
        }

        public static func < (a: Version, b: Version) -> Bool {
            (a.ms, a.count, a.device) < (b.ms, b.count, b.device)
        }
    }

    /// A change to write: the collection, the key, and the item's JSON, or nil when it went.
    public struct Pending: Hashable, Sendable {
        public var collection: String
        public var key: String
        public var value: Data?
    }

    /// One of the listener's own playlists as it travels: its photo stays on each device.
    struct SyncedPlaylist: Codable, Equatable {
        var name: String
        var summary: String?
        var songs: [Song]
        var created: Date
    }

    static func encode(_ value: some Encodable) -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(value)) ?? Data()
    }

    /// Every item that syncs, per collection, as key → its JSON.
    @MainActor
    public static func state(of library: Library) -> [String: [String: Data]] {
        var likes: [String: Data] = [:]
        for song in library.liked { likes["song:\(song.id)"] = encode(song) }
        for album in library.albums { likes["album:\(album.id)"] = encode(album) }
        for playlist in library.playlists { likes["playlist:\(playlist.id)"] = encode(playlist) }
        for artist in library.artists { likes["artist:\(artist.id)"] = encode(artist) }
        var playlists: [String: Data] = [:]
        for p in library.userPlaylists {
            playlists[p.id.uuidString] = encode(SyncedPlaylist(name: p.name, summary: p.summary, songs: p.songs, created: p.created))
        }
        return ["likes": likes, "playlists": playlists]
    }

    /// What differs between the library and what was last synced, as changes to write; none
    /// for the collections in `skipping` (`playlists`, once own playlists sync through
    /// `own_playlists`). A saved album, playlist or artist with only a new cover isn't a change:
    /// every account sync brings fresh links, and writing them would outrank a removal made on
    /// another device.
    @MainActor
    public static func changes(in library: Library, since mirror: CloudMirror, skipping: Set<String> = []) -> [Pending] {
        var out: [Pending] = []
        let now = state(of: library)
        for collection in collections where !skipping.contains(collection) {
            let current = now[collection] ?? [:]
            let synced = mirror.values(of: collection)
            for (key, value) in current.sorted(by: { $0.key < $1.key }) where synced[key] != value {
                if collection == "likes", !key.hasPrefix("song:"), let old = synced[key], differsOnlyInCover(old, value) { continue }
                out.append(Pending(collection: collection, key: key, value: value))
            }
            for key in synced.keys.sorted() where current[key] == nil {
                out.append(Pending(collection: collection, key: key, value: nil))
            }
        }
        return out
    }

    private static func differsOnlyInCover(_ a: Data, _ b: Data) -> Bool {
        func uncovered(_ data: Data) -> NSDictionary? {
            guard var item = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
            item["artwork"] = nil
            return NSDictionary(dictionary: item)
        }
        guard let a = uncovered(a), let b = uncovered(b) else { return false }
        return a == b
    }

    /// A change as it goes in an op: `{"k": key, "v": item or null}`.
    public static func change(key: String, value: Data?) -> Data {
        var json = Data(#"{"k":"#.utf8)
        json.append(encode(key))
        json.append(Data(#","v":"#.utf8))
        json.append(value ?? Data("null".utf8))
        json.append(Data("}".utf8))
        return json
    }

    /// A change read back; nil if it isn't one.
    public static func read(change: Data) -> (key: String, value: Data?)? {
        guard let object = try? JSONSerialization.jsonObject(with: change) as? [String: Any],
              let key = object["k"] as? String else { return nil }
        guard let v = object["v"], !(v is NSNull) else { return (key, nil) }
        guard let value = try? JSONSerialization.data(withJSONObject: v) else { return nil }
        return (key, value)
    }

    // MARK: Snapshots

    /// One key of a snapshot: its newest change and that change's clock.
    public struct SnapshotItem: Equatable, Sendable {
        public var key: String
        public var value: Data?
        public var version: Version

        public init(key: String, value: Data?, version: Version) {
            self.key = key
            self.value = value
            self.version = version
        }
    }

    /// A snapshot's body (collections.md, "Snapshots"): `{"items": [{"k", "v", "c"}, …]}`,
    /// in key order by UTF-8 bytes, each key once.
    public static func snapshot(_ items: [SnapshotItem]) -> Data {
        let sorted = items.sorted { $0.key.utf8.lexicographicallyPrecedes($1.key.utf8) }
        var json = Data(#"{"items":["#.utf8)
        for (i, item) in sorted.enumerated() {
            if i > 0 { json.append(Data(",".utf8)) }
            json.append(Data(#"{"c":["#.utf8))
            json.append(Data("\(item.version.ms),\(item.version.count),".utf8))
            json.append(encode(item.version.device))
            json.append(Data(#"],"k":"#.utf8))
            json.append(encode(item.key))
            json.append(Data(#","v":"#.utf8))
            json.append(item.value ?? Data("null".utf8))
            json.append(Data("}".utf8))
        }
        json.append(Data("]}".utf8))
        return json
    }

    /// A snapshot's items read back; an item that can't be read is skipped, as a change would be.
    public static func readSnapshot(_ body: Data) -> [SnapshotItem]? {
        guard let object = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let items = object["items"] as? [[String: Any]] else { return nil }
        return items.compactMap { item in
            guard let key = item["k"] as? String, let clock = item["c"] as? [Any], clock.count == 3,
                  let ms = CloudHistory.int(clock[0]), let count = CloudHistory.int(clock[1]),
                  count >= 0, count <= Int64(UInt32.max), let device = clock[2] as? String else { return nil }
            var value: Data?
            if let v = item["v"], !(v is NSNull) {
                guard let data = try? JSONSerialization.data(withJSONObject: v, options: [.withoutEscapingSlashes]) else { return nil }
                value = data
            }
            return SnapshotItem(key: key, value: value, version: Version(ms: ms, count: UInt32(count), device: device))
        }
    }

    /// Merges a change another device made: applied when it is newer than what this device
    /// knows of the key, then remembered. Returns whether the library changed.
    @MainActor
    @discardableResult
    public static func merge(collection: String, key: String, value: Data?, version: Version,
                             into library: Library, mirror: inout CloudMirror) -> Bool {
        if let known = mirror.version(collection, key), known >= version { return false }
        guard apply(collection: collection, key: key, value: value, to: library) else { return false }
        mirror.set(collection, key, version: version, value: state(of: library)[collection]?[key])
        return true
    }

    /// Puts one item into the library, or takes it out; false for a change this version
    /// doesn't understand, which is then left for a later one.
    @MainActor
    static func apply(collection: String, key: String, value: Data?, to library: Library) -> Bool {
        let decoder = JSONDecoder()
        switch collection {
        case "likes":
            guard let colon = key.firstIndex(of: ":") else { return false }
            let kind = key[..<colon], id = String(key[key.index(after: colon)...])
            switch kind {
            case "song":
                if let value { guard let song = try? decoder.decode(Song.self, from: value) else { return false }
                    library.applySynced(liked: song, true)
                } else if let song = library.liked.first(where: { $0.id == id }) {
                    library.applySynced(liked: song, false)
                }
            case "album":
                if let value { guard let album = try? decoder.decode(AlbumSummary.self, from: value) else { return false }
                    library.applySynced(album: album, saved: true)
                } else if let album = library.albums.first(where: { $0.id == id }) {
                    library.applySynced(album: album, saved: false)
                }
            case "playlist":
                if let value { guard let playlist = try? decoder.decode(PlaylistSummary.self, from: value) else { return false }
                    library.applySynced(playlist: playlist, saved: true)
                } else if let playlist = library.playlists.first(where: { $0.id == id }) {
                    library.applySynced(playlist: playlist, saved: false)
                }
            case "artist":
                if let value { guard let artist = try? decoder.decode(ArtistSummary.self, from: value) else { return false }
                    library.applySynced(artist: artist, saved: true)
                } else if let artist = library.artists.first(where: { $0.id == id }) {
                    library.applySynced(artist: artist, saved: false)
                }
            default:
                return false
            }
            return true
        case "playlists":
            guard let id = UUID(uuidString: key) else { return false }
            if let value {
                guard let p = try? decoder.decode(SyncedPlaylist.self, from: value) else { return false }
                library.applySynced(userPlaylist: id, name: p.name, summary: p.summary, songs: p.songs, created: p.created)
            } else {
                library.applySyncedDelete(userPlaylist: id)
            }
            return true
        default:
            return false
        }
    }
}

/// What this device last synced: each key's item as written or merged, and the version of the
/// newest change it knows for the key (kept after an item goes, so an older change can't bring
/// it back). Decoded leniently so an older file always loads.
public struct CloudMirror: Codable, Sendable, Equatable {
    var values: [String: Data] = [:]
    var versions: [String: CloudLibrary.Version] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        values = (try? c.decodeIfPresent([String: Data].self, forKey: .values)) ?? [:]
        versions = (try? c.decodeIfPresent([String: CloudLibrary.Version].self, forKey: .versions)) ?? [:]
    }

    private static func id(_ collection: String, _ key: String) -> String { "\(collection)|\(key)" }

    /// Every key of `collection` with an item, as last written or merged.
    public func values(of collection: String) -> [String: Data] {
        let prefix = "\(collection)|"
        var out: [String: Data] = [:]
        for (k, v) in values where k.hasPrefix(prefix) { out[String(k.dropFirst(prefix.count))] = v }
        return out
    }

    public func version(_ collection: String, _ key: String) -> CloudLibrary.Version? {
        versions[Self.id(collection, key)]
    }

    /// Remembers a change this device wrote or merged.
    public mutating func set(_ collection: String, _ key: String, version: CloudLibrary.Version, value: Data?) {
        let id = Self.id(collection, key)
        versions[id] = version
        values[id] = value
    }

    public var isEmpty: Bool { values.isEmpty && versions.isEmpty }

    /// Every key of `collection` this device has written or merged, removals included, with
    /// its newest change: a snapshot's items.
    public func snapshotItems(of collection: String) -> [CloudLibrary.SnapshotItem] {
        let prefix = "\(collection)|"
        return versions.compactMap { id, version in
            guard id.hasPrefix(prefix) else { return nil }
            return CloudLibrary.SnapshotItem(key: String(id.dropFirst(prefix.count)), value: values[id], version: version)
        }
    }
}
