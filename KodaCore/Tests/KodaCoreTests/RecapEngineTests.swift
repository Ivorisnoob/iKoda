import Foundation
import Testing
@testable import KodaCore

@Suite struct RecapEngineTests {
    /// A fixed calendar, so days and weeks don't move with the machine running the tests.
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Europe/London")!
        calendar.firstWeekday = 2
        return calendar
    }

    func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12, _ minute: Int = 0) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    let bandA = ArtistRef(id: "UCa", name: "Band A")
    let bandB = ArtistRef(id: "UCb", name: "Band B")

    func song(_ id: String, _ artist: ArtistRef, album: String? = nil) -> Song {
        Song(id: id, title: id.uppercased(), artistLine: artist.name, artists: [artist],
             album: album.map { AlbumRef(id: $0, title: "Album \($0)") }, duration: 200)
    }

    func play(_ song: Song, _ at: Date, heard: TimeInterval? = 180) -> PlayEvent {
        PlayEvent(song: song, date: at, heard: heard)
    }

    @Test func periodsFollowTheCalendar() {
        let today = date(2026, 12, 3)
        let week = RecapPeriod.containing(.week, date(2026, 12, 3), today: today, firstEver: date(2026, 10, 1), calendar: calendar)
        // Weeks start on the calendar's first weekday: Monday 30 November.
        #expect(week.start == date(2026, 11, 30, 0))
        #expect(week.dayCount(calendar: calendar) == 7)
        #expect(week.inProgress)
        let november = RecapPeriod.containing(.month, date(2026, 11, 14), today: today, firstEver: date(2026, 10, 1), calendar: calendar)
        #expect(november.start == date(2026, 11, 1, 0) && november.end == date(2026, 12, 1, 0))
        #expect(!november.inProgress)
        let all = RecapPeriod.containing(.allTime, today, today: today, firstEver: date(2026, 10, 1, 18), calendar: calendar)
        #expect(all.start == date(2026, 10, 1, 0) && all.end == date(2026, 12, 4, 0))
    }

    @Test func theTopSongIsTheOneComeBackToMostDays() {
        let loop = song("loop", bandA), kept = song("kept", bandB)
        var plays: [PlayEvent] = []
        // Looped ten times one afternoon...
        for minute in 0..<10 { plays.append(play(loop, date(2026, 11, 2, 15, minute * 4))) }
        // ...against once a day for five days.
        for day in 3...7 { plays.append(play(kept, date(2026, 11, day))) }
        let november = RecapPeriod.containing(.month, date(2026, 11, 1), today: date(2026, 12, 3), firstEver: plays[0].date, calendar: calendar)
        let recap = RecapEngine.build(november, plays: plays.sorted { $0.date < $1.date }, today: date(2026, 12, 3), calendar: calendar)
        #expect(recap?.topSongs.map(\.song.id) == ["kept", "loop"])
        // Artists count plays.
        #expect(recap?.topArtists.first?.name == "Band A")
        #expect(recap?.activeDays == 6)
        #expect(recap?.songCount == 2 && recap?.artistCount == 2)
    }

    @Test func minutesComeFromTheDayTotals() {
        let a = song("a", bandA)
        let plays = [play(a, date(2026, 11, 2)), play(a, date(2026, 11, 3))]
        let daily = ["2026-11-02": 3_600.0, "2026-11-03": 1_800.0, "2026-10-31": 999.0]
        let period = RecapPeriod.containing(.month, date(2026, 11, 2), today: date(2026, 12, 3), firstEver: plays[0].date, calendar: calendar)
        let recap = RecapEngine.build(period, plays: plays, daily: daily, today: date(2026, 12, 3), calendar: calendar)
        #expect(recap?.heard == 5_400)
        #expect(recap?.measuredShare == 1)
    }

    @Test func unmeasuredPlaysAreCutShortByTheNext() {
        let a = song("a", bandA), b = song("b", bandA)
        // An old play of a 200 s song, the next starting 60 s later.
        let plays = [play(a, date(2026, 11, 2, 10, 0), heard: nil), play(b, date(2026, 11, 2, 10, 1), heard: nil)]
        #expect(RecapEngine.heardTimes(plays) == [60, 200])
    }

    @Test func theOvertakeIsToldOnlyWhenTheLeadChangedForGood() {
        let early = song("early", bandA), late = song("late", bandB)
        var plays: [PlayEvent] = []
        // early leads the first week, late takes over from the 10th and keeps it.
        for day in 1...6 { plays.append(play(early, date(2026, 11, day, 9))) }
        for day in 8...28 { plays.append(play(late, date(2026, 11, day, 20))) }
        let period = RecapPeriod.containing(.month, date(2026, 11, 1), today: date(2026, 12, 3), firstEver: plays[0].date, calendar: calendar)
        let race = RecapEngine.build(period, plays: plays, today: date(2026, 12, 3), calendar: calendar)?.race
        #expect(race?.leader.song.id == "late")
        #expect(race?.passed.song.id == "early")
        // On the 13th late has 6 plays to early's 6, a tie that keeps the leader; the 14th, 7.
        #expect(race?.day == 13)

        // A week is too short for a race.
        let week = RecapPeriod.containing(.week, date(2026, 11, 10), today: date(2026, 12, 3), firstEver: plays[0].date, calendar: calendar)
        #expect(RecapEngine.build(week, plays: plays, today: date(2026, 12, 3), calendar: calendar)?.race == nil)
    }

    @Test func aSongComingBackAfterWeeksIsTold() {
        let old = song("old", bandA), other = song("other", bandB)
        let plays = [
            play(old, date(2026, 9, 1)),
            play(other, date(2026, 10, 15)),
            play(old, date(2026, 11, 20)),
            play(old, date(2026, 11, 22)),
        ]
        let period = RecapPeriod.containing(.month, date(2026, 11, 20), today: date(2026, 12, 3), firstEver: plays[0].date, calendar: calendar)
        let back = RecapEngine.build(period, plays: plays, today: date(2026, 12, 3), calendar: calendar)?.cameBack
        #expect(back?.song.song.id == "old")
        #expect(back?.gapDays == 80)
        #expect(back?.playsWithinWeek == 2)
    }

    @Test func aNewArtistNeedsHistoryFromBefore() {
        let known = song("known", bandA), found = song("found", bandB)
        var plays = [play(known, date(2026, 10, 2))]
        for day in [3, 9, 17] { plays.append(play(found, date(2026, 11, day))) }
        let period = RecapPeriod.containing(.month, date(2026, 11, 3), today: date(2026, 12, 3), firstEver: plays[0].date, calendar: calendar)
        let recap = RecapEngine.build(period, plays: plays, today: date(2026, 12, 3), calendar: calendar)
        #expect(recap?.newArtist?.name == "Band B")
        #expect(recap?.newArtist?.days == 3)
        // With nothing before November, everything would be "new": nothing is said.
        let fresh = RecapEngine.build(period, plays: Array(plays.dropFirst()), today: date(2026, 12, 3), calendar: calendar)
        #expect(fresh?.newArtist == nil)
        #expect(fresh?.historyStarts == plays[1].date)
    }

    @Test func theLongestSittingHasNoHalfHourBreak() {
        let a = song("a", bandA)
        var plays: [PlayEvent] = []
        // Fifteen songs back to back from 20:00, then one alone at 23:00.
        for index in 0..<15 { plays.append(play(a, date(2026, 11, 7, 20).addingTimeInterval(Double(index) * 200), heard: 200)) }
        plays.append(play(a, date(2026, 11, 7, 23), heard: 200))
        let period = RecapPeriod.containing(.month, date(2026, 11, 7), today: date(2026, 12, 3), firstEver: plays[0].date, calendar: calendar)
        let sitting = RecapEngine.build(period, plays: plays, today: date(2026, 12, 3), calendar: calendar)?.longSitting
        #expect(sitting?.plays == 15)
        #expect(sitting?.heard == 3_000)
        #expect(sitting?.started == date(2026, 11, 7, 20))
    }

    @Test func dayPartsFollowWhenAnArtistWasPlayed() {
        let morning = song("m", bandA), night = song("n", bandB)
        var plays: [PlayEvent] = []
        for day in 1...5 {
            plays.append(play(morning, date(2026, 11, day, 8)))
            plays.append(play(night, date(2026, 11, day, 23, 30)))
        }
        let period = RecapPeriod.containing(.month, date(2026, 11, 1), today: date(2026, 12, 3), firstEver: plays[0].date, calendar: calendar)
        let artists = RecapEngine.build(period, plays: plays.sorted { $0.date < $1.date }, today: date(2026, 12, 3), calendar: calendar)?.topArtists ?? []
        let a = artists.first(where: { $0.name == "Band A" })
        let b = artists.first(where: { $0.name == "Band B" })
        let everyWeek = artists.allSatisfy(\.everyWeek)
        #expect(a?.dayPart == .morning)
        #expect(b?.dayPart == .night)
        #expect(everyWeek)
    }

    @Test func albumsAreRankedByPlays() {
        let one = song("one", bandA, album: "MPREa"), two = song("two", bandA, album: "MPREa"), single = song("s", bandB, album: "MPREb")
        let plays = [play(one, date(2026, 11, 1)), play(two, date(2026, 11, 2)), play(single, date(2026, 11, 3))]
        let period = RecapPeriod.containing(.month, date(2026, 11, 1), today: date(2026, 12, 3), firstEver: plays[0].date, calendar: calendar)
        let albums = RecapEngine.build(period, plays: plays, today: date(2026, 12, 3), calendar: calendar)?.topAlbums
        #expect(albums?.map(\.album.id) == ["MPREa", "MPREb"])
        #expect(albums?.first?.songs == 2)
    }

    @Test func milestonesAreDatedWhenReached() {
        let a = song("a", bandA)
        var plays: [PlayEvent] = []
        // 30 plays of one song: the 25th falls on 25 November.
        for day in 1...30 { plays.append(play(a, date(2026, 11, day), heard: 240)) }
        var daily: [String: TimeInterval] = [:]
        for day in 1...30 { daily[String(format: "2026-11-%02d", day)] = 2 * 3_600 }
        let period = RecapPeriod.containing(.month, date(2026, 11, 1), today: date(2026, 12, 3), firstEver: plays[0].date, calendar: calendar)
        let milestones = RecapEngine.build(period, plays: plays, daily: daily, today: date(2026, 12, 3), calendar: calendar)?.milestones ?? []
        func mark(_ kind: RecapMilestone.Kind) -> RecapMilestone? { milestones.first(where: { $0.kind == kind }) }
        // 120 minutes a day passes 1,000 on the 9th.
        #expect(mark(.minutes)?.value == 1_000)
        #expect(mark(.minutes)?.reached == date(2026, 11, 9, 0))
        #expect(mark(.songPlays)?.value == 25)
        #expect(mark(.songPlays)?.reached == date(2026, 11, 25))
        // Every day of the month: the longest mark passed, 30 days, is the one kept.
        #expect(mark(.streak)?.value == 30)
        // 4 minutes a play: 100 minutes with Band A on the 25th play.
        #expect(mark(.artistMinutes)?.value == 100)
    }

    @Test func previewsAreOnePerPeriodNewestFirst() {
        let a = song("a", bandA), b = song("b", bandB)
        let plays = [play(a, date(2026, 10, 5)), play(b, date(2026, 11, 2)), play(b, date(2026, 11, 3)), play(a, date(2026, 11, 4))]
        let previews = RecapEngine.previews(.month, plays: plays, today: date(2026, 12, 3), calendar: calendar)
        #expect(previews.map(\.plays) == [3, 1])
        #expect(previews.first?.topSongs.map(\.id) == ["b", "a"])
        #expect(RecapEngine.previews(.allTime, plays: plays, today: date(2026, 12, 3), calendar: calendar).count == 1)
    }

    @Test func aQuietWeekHasFiguresButNoStory() {
        let a = song("a", bandA)
        let plays = [play(a, date(2026, 11, 2)), play(a, date(2026, 11, 3))]
        let week = RecapPeriod.containing(.week, date(2026, 11, 2), today: date(2026, 12, 3), firstEver: plays[0].date, calendar: calendar)
        let recap = RecapEngine.build(week, plays: plays, today: date(2026, 12, 3), calendar: calendar)
        #expect(recap?.plays == 2)
        #expect(recap?.hasStory == false)
        #expect(recap?.race == nil && recap?.longSitting == nil && recap?.oddHour == nil)
    }

    @Test func aStoryNeedsPlaysOnSeveralDays() {
        // A binge on one day is not a week's story; the same plays over two days are.
        #expect(!Recap.hasStory(.week, plays: 40, activeDays: 1))
        #expect(Recap.hasStory(.week, plays: 10, activeDays: 2))
        #expect(!Recap.hasStory(.month, plays: 29, activeDays: 20))
        #expect(Recap.hasStory(.month, plays: 30, activeDays: 5))
        // A year asks for more than a month: a month of listening isn't a year's story.
        #expect(!Recap.hasStory(.year, plays: 180, activeDays: 30))
        #expect(Recap.hasStory(.year, plays: 200, activeDays: 30))
        let preview = RecapPreview(period: RecapPeriod(kind: .allTime, start: Date(timeIntervalSince1970: 0),
                                                       end: Date(timeIntervalSince1970: 86_400 * 10), inProgress: true),
                                   plays: 30, heard: 6_000, activeDays: 5, topSongs: [])
        #expect(preview.hasStory)
    }
}
