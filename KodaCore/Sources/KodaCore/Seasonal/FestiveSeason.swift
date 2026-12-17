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

    /// The present sits on Home, wrapped, for the week before Christmas Eve, and stays until
    /// Boxing Day is over.
    public static func showsPresent(on date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.month, .day], from: date)
        guard parts.month == 12, let day = parts.day else { return false }
        return (17...26).contains(day)
    }

    /// From Christmas Eve the present can be opened.
    public static func presentOpens(on date: Date, calendar: Calendar = .current) -> Bool {
        let parts = calendar.dateComponents([.month, .day], from: date)
        guard parts.month == 12, let day = parts.day else { return false }
        return (24...26).contains(day)
    }

    /// Whole days from `date` to this year's Christmas Eve; 0 on and after it.
    public static func daysUntilChristmasEve(from date: Date, calendar: Calendar = .current) -> Int {
        let year = calendar.component(.year, from: date)
        guard let eve = calendar.date(from: DateComponents(year: year, month: 12, day: 24)) else { return 0 }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: eve).day ?? 0
        return max(0, days)
    }

    /// The year whose Christmas this is: a January date belongs to the December before it.
    public static func christmasYear(of date: Date, calendar: Calendar = .current) -> Int {
        let parts = calendar.dateComponents([.year, .month], from: date)
        let year = parts.year ?? 0
        return parts.month == 1 ? year - 1 : year
    }
}
