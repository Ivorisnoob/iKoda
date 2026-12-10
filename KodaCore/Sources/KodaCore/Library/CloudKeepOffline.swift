import Foundation

/// The `keep_offline` collection (koda-cloud spec/v1/collections.md): saved albums and YouTube
/// playlists kept offline everywhere, keyed as `likes` keys them (`album:<id>`,
/// `playlist:<id>`), each a last-writer-wins register holding `{"offline":true}` or nothing.
/// A mark counts only while `likes` holds the key: one for an item not saved here is written
/// away by the next sync, and marking an unsaved item saves it first. Own playlists keep theirs
/// in `own_playlists` (`offline`).
public enum CloudKeepOffline {
    public static let collection = "keep_offline"
    /// The one item it holds.
    public static let item = Data(#"{"offline":true}"#.utf8)

    /// Whether this version reads `value` for `key`: a saved album's or playlist's key holding
    /// `offline` true. One it can't read is left alone, never written away.
    public static func isReadable(key: String, value: Data?) -> Bool {
        guard key.hasPrefix("album:") || key.hasPrefix("playlist:"), let value,
              let object = (try? JSONSerialization.jsonObject(with: value)) as? [String: Any],
              let offline = object["offline"] as? NSNumber, CFGetTypeID(offline) == CFBooleanGetTypeID() else { return false }
        return offline.boolValue
    }

    /// What this device holds: each saved album and playlist it keeps offline (`marks`, as
    /// `OfflineKeeper` keys them).
    @MainActor
    public static func state(of library: Library, marks: Set<String>) -> [String: Data] {
        var out: [String: Data] = [:]
        for album in library.albums where marks.contains(OfflineKeeper.key(album: album.id)) {
            out[OfflineKeeper.key(album: album.id)] = item
        }
        for playlist in library.playlists where marks.contains(OfflineKeeper.key(playlist: playlist.id)) {
            out[OfflineKeeper.key(playlist: playlist.id)] = item
        }
        return out
    }

    /// The changes that bring the account to `current` from what was last synced (`synced`):
    /// marks made, and marks gone, or held for an item not saved here. Items this version
    /// can't read are left out of both.
    public static func changes(current: [String: Data], synced: [String: Data]) -> [CloudLibrary.Pending] {
        let readable = synced.filter { isReadable(key: $0.key, value: $0.value) }
        var out: [CloudLibrary.Pending] = []
        for (key, value) in current.sorted(by: { $0.key < $1.key }) where readable[key] != value {
            out.append(CloudLibrary.Pending(collection: collection, key: key, value: value))
        }
        for key in readable.keys.sorted() where current[key] == nil {
            out.append(CloudLibrary.Pending(collection: collection, key: key, value: nil))
        }
        return out
    }
}
