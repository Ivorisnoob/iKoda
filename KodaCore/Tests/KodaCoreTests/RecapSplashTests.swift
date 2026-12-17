import Foundation
import Testing
@testable import KodaCore

@Suite struct RecapSplashTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return calendar
    }

    func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    func year(_ year: Int, plays: Int = 400, days: Int = 120) -> RecapPreview {
        let start = date(year, 1, 1)
        let period = RecapPeriod(kind: .year, start: calendar.startOfDay(for: start),
                                 end: calendar.startOfDay(for: date(year + 1, 1, 1)), inProgress: year == 2026)
        return RecapPreview(period: period, plays: plays, heard: TimeInterval(plays) * 200, activeDays: days, topSongs: [])
    }

    @Test func seasonIsDecemberAndJanuarysFirstTwoWeeks() {
        #expect(RecapSplash.year(on: date(2026, 12, 1), calendar: calendar) == 2026)
        #expect(RecapSplash.year(on: date(2026, 12, 31), calendar: calendar) == 2026)
        #expect(RecapSplash.year(on: date(2027, 1, 1), calendar: calendar) == 2026)
        #expect(RecapSplash.year(on: date(2027, 1, 14), calendar: calendar) == 2026)
        #expect(RecapSplash.year(on: date(2027, 1, 15), calendar: calendar) == nil)
        #expect(RecapSplash.year(on: date(2026, 11, 30), calendar: calendar) == nil)
        #expect(RecapSplash.year(on: date(2026, 6, 1), calendar: calendar) == nil)
    }

    @Test func dueOnceForTheSeasonsYear() {
        let years = [year(2025), year(2026)]
        let december = RecapSplash.due(on: date(2026, 12, 17), shownYear: nil, years: years, calendar: calendar)
        #expect(december?.period == years[1].period)
        // Seen (either button) for 2026: not again in December, nor in January for the same year.
        #expect(RecapSplash.due(on: date(2026, 12, 20), shownYear: 2026, years: years, calendar: calendar) == nil)
        #expect(RecapSplash.due(on: date(2027, 1, 3), shownYear: 2026, years: years, calendar: calendar) == nil)
        // Last year's stamp doesn't stop this year's.
        #expect(RecapSplash.due(on: date(2026, 12, 17), shownYear: 2025, years: years, calendar: calendar) != nil)
        // January points at the year just ended, even while the new year has plays.
        let january = RecapSplash.due(on: date(2027, 1, 3), shownYear: nil, years: years + [year(2027, plays: 20, days: 2)], calendar: calendar)
        #expect(january?.period == years[1].period)
    }

    @Test func neededAStory() {
        // A new listener, or a year too quiet for a story: nothing to announce.
        #expect(RecapSplash.due(on: date(2026, 12, 17), shownYear: nil, years: [year(2026, plays: 40, days: 9)], calendar: calendar) == nil)
        #expect(RecapSplash.due(on: date(2026, 12, 17), shownYear: nil, years: [], calendar: calendar) == nil)
        #expect(RecapSplash.due(on: date(2026, 10, 17), shownYear: nil, years: [year(2026)], calendar: calendar) == nil)
    }
}
