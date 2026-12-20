import Foundation
import Testing
@testable import KodaCore

@Suite struct FestiveIconTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return calendar
    }

    func date(_ year: Int, _ month: Int, _ day: Int) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: 12))!
    }

    func step(_ date: Date, settled: Int = 0, snow: Bool = true, look: FestiveIcon.Look = .usual,
              dressed: Bool = false) -> FestiveIcon.Step {
        FestiveIcon.step(on: date, calendar: calendar, settledYear: settled, snowOn: snow, look: look,
                         dressedByKoda: dressed)
    }

    @Test func inSeasonTheUsualIconIsDressedOnce() {
        #expect(step(date(2026, 12, 20)) == .dress)
        #expect(step(date(2026, 12, 20), settled: 2026) == .nothing)
        // 6 January still belongs to December's season, so switching back sticks.
        #expect(step(date(2027, 1, 6), settled: 2026) == .nothing)
        // Next December asks again.
        #expect(step(date(2027, 12, 1), settled: 2026) == .dress)
    }

    @Test func aChosenIconOrSnowOffIsLeftAlone() {
        #expect(step(date(2026, 12, 20), snow: false) == .settle)
        #expect(step(date(2026, 12, 20), look: .christmas) == .settle)
        #expect(step(date(2026, 12, 20), look: .other) == .settle)
    }

    @Test func afterTheSeasonOnlyKodasOwnHatComesOff() {
        #expect(step(date(2027, 1, 7), settled: 2026, look: .christmas, dressed: true) == .undress)
        #expect(step(date(2027, 1, 7), settled: 2026, look: .christmas, dressed: false) == .nothing)
        #expect(step(date(2027, 1, 7), settled: 2026, look: .usual, dressed: true) == .nothing)
        #expect(step(date(2026, 11, 30)) == .nothing)
    }
}
