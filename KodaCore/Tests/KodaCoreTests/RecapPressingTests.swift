import Foundation
import Testing
@testable import KodaCore

@Suite struct RecapPressingTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        calendar.firstWeekday = 2
        return calendar
    }

    func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    let band = ArtistRef(id: "UCa", name: "Band A")

    func song(_ id: String) -> Song {
        Song(id: id, title: id.uppercased(), artistLine: band.name, artists: [band], duration: 200)
    }

    func november(_ plays: [PlayEvent]) -> Recap? {
        let period = RecapPeriod.containing(.month, date(2026, 11, 1), today: date(2026, 12, 3), firstEver: plays[0].date, calendar: calendar)
        return RecapEngine.build(period, plays: plays, today: date(2026, 12, 3), calendar: calendar)
    }

    @Test func eachPlayIsAGrooveOnItsDayFromItsMinute() throws {
        let plays = [
            PlayEvent(song: song("a"), date: date(2026, 11, 2, 15, 30), heard: 180),
            // Not measured: drawn at the song's length.
            PlayEvent(song: song("b"), date: date(2026, 11, 4, 9, 0), heard: nil),
        ]
        let grooves = try #require(november(plays)).grooves(calendar: calendar)
        #expect(grooves.count == 2)
        #expect(grooves[0] == RecapGroove(day: 1, minute: 930, length: 3, songID: "a"))
        #expect(grooves[1].day == 3 && grooves[1].minute == 540 && grooves[1].songID == "b")
        #expect(abs(grooves[1].length - 200.0 / 60) < 0.0001)
    }

    @Test func theSameListeningAlwaysPressesTheSameNumber() throws {
        let plays = (1...6).map { PlayEvent(song: song("s\($0 % 3)"), date: date(2026, 11, $0, 20)) }
        let number = try #require(november(plays)).catalogNumber
        #expect(number.count == 8 && number.allSatisfy(\.isHexDigit))
        #expect(try #require(november(plays)).catalogNumber == number)
        var other = plays
        other[2] = PlayEvent(song: song("x"), date: other[2].date)
        #expect(try #require(november(other)).catalogNumber != number)
    }

    @Test func anArtistsRidgePeaksWhenTheyWerePlayed() throws {
        var plays: [PlayEvent] = []
        for day in 1...5 { plays.append(PlayEvent(song: song("late"), date: date(2026, 11, day, 23, 10), heard: 200)) }
        let artist = try #require(november(plays)?.topArtists.first)
        let ridge = artist.ridge
        #expect(ridge.count == 97)
        #expect(ridge.max() == 1)
        // 23:30 is sample 94; the small hours carry its tail, midday doesn't.
        #expect(ridge.firstIndex(of: 1) == 94)
        #expect(ridge[2] > 0.1)
        #expect(ridge[48] < 0.001)
    }
}
