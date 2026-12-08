import Foundation

/// The `profile` collection (koda-cloud spec/v1/collections.md): the Koda profile the account
/// belongs to, so a device that joins takes the profile's name instead of giving it one. One
/// last-writer-wins register so far, `name`; a picture waits for blobs.
public enum CloudProfile {
    public static let collection = "profile"
    public static let nameKey = "name"

    /// The `name` item for `name`, trimmed and cut to whole characters within 64 bytes of
    /// UTF-8; nil when nothing is left to write.
    public static func nameItem(_ name: String) -> Data? {
        let cut = clipped(name.trimmingCharacters(in: .whitespacesAndNewlines))
        guard !cut.isEmpty else { return nil }
        return try? JSONSerialization.data(withJSONObject: ["name": cut], options: [.sortedKeys, .withoutEscapingSlashes])
    }

    /// The name an item holds; nil for one this version leaves alone: no name, or one outside
    /// 1 to 64 bytes, or only spaces.
    public static func name(in value: Data?) -> String? {
        guard let value, let object = (try? JSONSerialization.jsonObject(with: value)) as? [String: Any],
              let name = object["name"] as? String, (1...64).contains(name.utf8.count),
              !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return name
    }

    /// `name` cut to whole characters within 64 UTF-8 bytes, as labels and names allow.
    public static func clipped(_ name: String) -> String {
        var out = ""
        for character in name {
            guard out.utf8.count + String(character).utf8.count <= 64 else { break }
            out.append(character)
        }
        return out
    }
}
