import Foundation

/// When the "your Recap is here" splash greets the listener: once a season, for the year that
/// season closes, and only for someone whose year has a story to tell.
///
/// The season is December (the year so far, as Home's card offers it then) and January's first
/// two weeks (the year just ended). It is keyed to that year rather than to an app version, so
/// it comes once for each year whatever was installed when, and never outside the season.
public enum RecapSplash {
    /// The year whose Recap the splash would announce on `date`, or nil outside the season.
    public static func year(on date: Date, calendar: Calendar = .current) -> Int? {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        guard let year = parts.year, let month = parts.month, let day = parts.day else { return nil }
        if month == 12 { return year }
        if month == 1, day <= 14 { return year - 1 }
        return nil
    }

    /// The preview the splash should show on `date`, or nil: none in season, already shown for
    /// that year (`shownYear`), or a year too thin for a story (a new listener, a quiet year).
    public static func due(on date: Date, shownYear: Int?, years: [RecapPreview], calendar: Calendar = .current) -> RecapPreview? {
        guard let year = year(on: date, calendar: calendar), shownYear != year else { return nil }
        return years.first {
            $0.period.kind == .year && calendar.component(.year, from: $0.period.start) == year && $0.hasStory
        }
    }
}
