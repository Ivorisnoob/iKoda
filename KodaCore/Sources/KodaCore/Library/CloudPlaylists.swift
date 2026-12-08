import Foundation

/// The listener's own playlists as `own_playlists` syncs them (koda-cloud spec/v1/collections.md):
/// merged field by field and song by song by the Rust client's `playlists.*` calls, so a rename
/// on one device and a reorder on another both stay. This is the app's side of it: a playlist
/// as the client shows it, and a playlist of the library as the draft `playlists.edit` takes.
public enum CloudPlaylists {
    public static let collection = "own_playlists"
    /// The whole-playlist register it replaces, which the client converts from.
    public static let legacy = "playlists"
    /// The collections the client's playlists merge.
    public static let collections: Set<String> = [collection, legacy]

    /// A playlist as the client shows it (`playlists.get` / `playlists.list`).
    public struct Shown: Equatable, Sendable {
        public var id: UUID
        public var name: String
        public var summary: String?
        public var offline: Bool
        /// Nil for a playlist converted from one without a date (0).
        public var created: Date?
        public var songs: [Song]

        public init?(_ object: [String: Any]) {
            guard let text = object["id"] as? String, let id = UUID(uuidString: text) else { return nil }
            self.id = id
            name = object["name"] as? String ?? ""
            let summary = object["summary"] as? String
            self.summary = summary?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false ? summary : nil
            offline = object["offline"] as? Bool ?? false
            let ms = (object["created_ms"] as? NSNumber)?.int64Value ?? 0
            created = ms > 0 ? Date(timeIntervalSince1970: Double(ms) / 1000) : nil
            let decoder = JSONDecoder()
            songs = (object["songs"] as? [Any] ?? []).compactMap { song in
                guard let data = try? JSONSerialization.data(withJSONObject: song) else { return nil }
                return try? decoder.decode(Song.self, from: data)
            }
        }
    }

    /// Milliseconds since 1970, as `created_ms` counts.
    public static func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    /// `playlist` as the draft `playlists.edit` takes: the playlist as this device has it now,
    /// with `offline` as this device keeps it. A song that stays keeps the client's copy of it
    /// (`current`, the playlist as shown), so only what changed here is written.
    public static func draft(of playlist: UserPlaylist, current: [String: Any]?, offline: Bool) -> [String: Any] {
        var theirs: [String: [Any]] = [:]
        for song in current?["songs"] as? [Any] ?? [] {
            guard let id = (song as? [String: Any])?["id"] as? String else { continue }
            theirs[id, default: []].append(song)
        }
        var songs: [Any] = []
        for song in playlist.songs {
            if var copies = theirs[song.id], !copies.isEmpty {
                songs.append(copies.removeFirst())
                theirs[song.id] = copies
            } else if let object = try? JSONSerialization.jsonObject(with: CloudLibrary.encode(song)) {
                songs.append(object)
            }
        }
        let created = (current?["created_ms"] as? NSNumber)?.int64Value
        let summary = playlist.summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        return [
            "created_ms": created.flatMap { $0 > 0 ? $0 : nil } ?? ms(playlist.created),
            "name": playlist.name,
            "summary": summary?.isEmpty == false ? playlist.summary! as Any : NSNull(),
            "offline": offline,
            "songs": songs,
        ]
    }

    /// Whether a draft says what the client shows already: name, summary, offline, and the
    /// songs in the same order.
    public static func same(_ draft: [String: Any], _ current: [String: Any]) -> Bool {
        func summary(_ object: [String: Any]) -> String { (object["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "" }
        func ids(_ object: [String: Any]) -> [String] { (object["songs"] as? [Any] ?? []).map { ($0 as? [String: Any])?["id"] as? String ?? "" } }
        return draft["name"] as? String == current["name"] as? String
            && summary(draft) == summary(current)
            && (draft["offline"] as? Bool ?? false) == (current["offline"] as? Bool ?? false)
            && ids(draft) == ids(current)
    }
}
