/// Which way a full-screen video wants the iPhone's screen: sideways for a wide picture, upright
/// for a tall or square one.
public enum FullScreenShape: Sendable, Equatable {
    case sideways, upright

    /// Nil until the picture's size is known, so the screen stays as it is between two videos.
    public init?(width: Double, height: Double) {
        guard width > 0, height > 0 else { return nil }
        self = width > height ? .sideways : .upright
    }
}

/// Turning the phone upright leaves a wide video's full screen, but only once the phone has been
/// held sideways: opened with the button in an upright hand, a small movement would close it.
public struct FullScreenTurns: Sendable, Equatable {
    public enum Phone: Sendable {
        case sideways, upright
        /// Flat on a table, upside down, or not known yet.
        case other
    }

    private var hasBeenSideways = false

    public init() {}

    /// The phone was moved to `phone`; true when that leaves full screen.
    public mutating func turned(to phone: Phone, showing shape: FullScreenShape) -> Bool {
        switch phone {
        case .sideways:
            hasBeenSideways = true
            return false
        case .upright:
            return hasBeenSideways && shape == .sideways
        case .other:
            return false
        }
    }
}
