import Foundation

/// The account's devices as the server last saw them (`devices_seen` in `GET /v1/account`):
/// when each last signed in, and which have been quiet so long they are likely gone. An old
/// phone in a drawer keeps a place in the account and a key that opens it, so one not seen for
/// 90 days is offered for removal, as Koda for Android offers it.
public enum CloudDevices {
    /// A device not seen for this long is offered for removal.
    public static let staleAfter: TimeInterval = 90 * 24 * 60 * 60

    /// Since when a device has been quiet, in milliseconds since 1970: its last sign-in, or when
    /// it was added if the server has never seen it sign in (`lastSeenMs` 0). Nil when the
    /// server didn't say (an older server, or no answer yet), or a device never seen has no
    /// date of its own.
    public static func quietSinceMs(lastSeenMs: Int64?, addedMs: Int64?) -> Int64? {
        guard let lastSeenMs else { return nil }
        if lastSeenMs > 0 { return lastSeenMs }
        guard let addedMs, addedMs > 0 else { return nil }
        return addedMs
    }

    /// Whether to offer removing a device quiet since `quietSinceMs`. "Not now" keeps the quiet
    /// spell it was said for (`keptSinceMs`): the offer stays away until the device is seen
    /// again and then goes quiet again, which starts a new spell.
    public static func isStale(quietSinceMs: Int64?, keptSinceMs: Int64?, now: Date = Date()) -> Bool {
        guard let quietSinceMs else { return false }
        let nowMs = Int64(now.timeIntervalSince1970 * 1000)
        return nowMs - quietSinceMs > Int64(staleAfter * 1000) && keptSinceMs != quietSinceMs
    }
}
