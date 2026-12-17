import Foundation

/// When the holidays show in the app. Worked out from the date alone, every year, so the snow
/// arrives and leaves on its own without a release.
public enum FestiveSeason {
    /// Snow falls from 1 December through 6 January (Twelfth Night), in the listener's own calendar.
    public static func isSnowing(on date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.month, .day], from: date)
        guard let month = parts.month, let day = parts.day else { return false }
        return month == 12 || (month == 1 && day <= 6)
    }
}
