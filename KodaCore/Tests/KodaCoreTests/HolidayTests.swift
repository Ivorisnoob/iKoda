import Foundation
import Testing
@testable import KodaCore

@Suite struct HolidayTests {
    var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Kolkata")!
        return calendar
    }

    func date(_ year: Int, _ month: Int, _ day: Int, _ hour: Int = 12) -> Date {
        calendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour))!
    }

    func song(_ id: String, _ title: String = "Song", album: String? = nil, artist: String = "UCa") -> Song {
        Song(id: id, title: title, artistLine: "Artist", artists: [ArtistRef(id: artist, name: "Artist")],
             album: album.map { AlbumRef(id: "MPRE\(id)", title: $0) })
    }

    @Test func thePresentShowsTheWeekBeforeAndOpensOnChristmasEve() {
        #expect(!FestiveSeason.showsPresent(on: date(2026, 12, 16), calendar: calendar))
        #expect(FestiveSeason.showsPresent(on: date(2026, 12, 17), calendar: calendar))
        #expect(FestiveSeason.showsPresent(on: date(2026, 12, 26, 23), calendar: calendar))
        #expect(!FestiveSeason.showsPresent(on: date(2026, 12, 27), calendar: calendar))
        #expect(!FestiveSeason.presentOpens(on: date(2026, 12, 23, 23), calendar: calendar))
        #expect(FestiveSeason.presentOpens(on: date(2026, 12, 24, 0), calendar: calendar))
        #expect(FestiveSeason.daysUntilChristmasEve(from: date(2026, 12, 17, 23), calendar: calendar) == 7)
        #expect(FestiveSeason.daysUntilChristmasEve(from: date(2026, 12, 25), calendar: calendar) == 0)
        #expect(FestiveSeason.christmasYear(of: date(2027, 1, 3), calendar: calendar) == 2026)
    }

    @Test func festiveSongsByTitleOrAlbum() {
        #expect(HolidayMusic.isFestive(song("a", "All I Want for Christmas Is You")))
        #expect(HolidayMusic.isFestive(song("b", "Last Christmas")))
        #expect(HolidayMusic.isFestive(song("c", "Feliz Navidad")))
        #expect(HolidayMusic.isFestive(song("d", "Santa Tell Me")))
        #expect(HolidayMusic.isFestive(song("e", "Underneath the Tree", album: "Wrapped in Red: Christmas")))
        #expect(HolidayMusic.isFestive(song("f", "Joyeux Noël")))
        // Words that only sound wintry, or that hide inside other words, aren't Christmas.
        #expect(!HolidayMusic.isFestive(song("g", "Snow (Hey Oh)")))
        #expect(!HolidayMusic.isFestive(song("h", "Holiday")))
        #expect(!HolidayMusic.isFestive(song("i", "Santana Medley")))
        #expect(!HolidayMusic.isFestive(song("j", "Blinding Lights", album: "After Hours")))
    }

    @Test func onlyYouTubeMusicsOwnPlaylists() {
        let found = [
            PlaylistSummary(id: "RDCLAK5uy_nctYaJlTEYxQZQtlgckX6yj49viNEQKtk", title: "Classic Soul Christmas", subtitle: "YouTube Music • 60 songs"),
            PlaylistSummary(id: "PLx1", title: "my christmas mix", subtitle: "Someone • 12 songs"),
            PlaylistSummary(id: "RDCLAK5uy_nctYaJlTEYxQZQtlgckX6yj49viNEQKtk", title: "Classic Soul Christmas"),
            PlaylistSummary(id: "RDCLAK5uy_l39bpxtMK-nGlOep-fF0yW_rFTdG0P5Ig", title: "Classic Christmas"),
        ]
        #expect(HolidayMusic.editorial(found).map(\.title) == ["Classic Soul Christmas", "Classic Christmas"])
    }

    @Test func thePresentWeavesDecemberComebacksAndTheYear() {
        var plays: [PlayEvent] = []
        func play(_ s: Song, _ month: Int, _ day: Int, year: Int = 2026) { plays.append(PlayEvent(song: s, date: date(year, month, day))) }
        // December favourites.
        for d in 1...5 { play(song("dec1"), 12, d) }
        for d in 1...3 { play(song("dec2"), 12, d) }
        // Came back to: played in summer, then not until December.
        play(song("back1"), 7, 1); play(song("back1"), 12, 10)
        // The year's favourites.
        for m in 2...6 { play(song("year1"), m, 1); play(song("year2"), m, 2); play(song("year3"), m, 3) }
        for m in 3...6 { play(song("year4"), m, 4); play(song("year5"), m, 5); play(song("year6"), m, 6) }
        // Last year's doesn't count.
        for d in 1...9 { play(song("old"), 12, d, year: 2025) }
        let gift = HolidayGift.songs(from: plays, year: 2026, calendar: calendar)
        let ids = gift.map(\.id)
        #expect(ids.first == "dec1")
        #expect(ids.prefix(3).contains("back1"))
        #expect(!ids.contains("old"))
        #expect(Set(ids).count == ids.count)
        #expect(ids.count == 9)
        // Too few songs is no present at all.
        #expect(HolidayGift.songs(from: Array(plays.prefix(6)), year: 2026, calendar: calendar).isEmpty)
    }

    @Test func lightsFlashOnTheBeatAndRest() {
        // Alternate bulbs take turns; the first beat of a bar lights them all.
        let onBeat = LightShow.brightness(of: 0, at: 1, pattern: .onBeat(index: 2, progress: 0))
        let offBeat = LightShow.brightness(of: 1, at: 1, pattern: .onBeat(index: 2, progress: 0))
        #expect(onBeat > 0.9 && offBeat < 0.55)
        #expect(LightShow.brightness(of: 1, at: 1, pattern: .onBeat(index: 4, progress: 0)) > 0.9)
        // The flash dies away through the beat.
        #expect(LightShow.brightness(of: 0, at: 1, pattern: .onBeat(index: 2, progress: 0.9)) < 0.45)
        for bulb in 0..<20 {
            let resting = LightShow.brightness(of: bulb, at: Double(bulb), pattern: .resting)
            #expect(resting > 0.7 && resting < 0.9)
            let twinkle = LightShow.brightness(of: bulb, at: Double(bulb) * 0.7, pattern: .twinkling)
            #expect(twinkle >= 0.2 && twinkle <= 1)
        }
    }

    @Test func beatsFromTheNearestGrid() throws {
        var analysis = TrackAnalysis(duration: 200, musicStart: 1, musicEnd: 199, bodyDb: -10, ending: .hard,
                                     introEnd: 10, bpm: 120, tempoConfidence: 0.9)
        analysis.intro = BeatGrid(period: 0.5, anchor: 2, strength: 2.5)
        let beat = try #require(LightShow.beat(in: analysis, at: 3.25))
        #expect(beat.index == 2)
        #expect(abs(beat.progress - 0.5) < 0.001)
        // Before the music starts there's no beat to follow.
        #expect(LightShow.beat(in: analysis, at: 0.5) == nil)
        // A weak grid isn't followed.
        analysis.intro = BeatGrid(period: 0.5, anchor: 2, strength: 1.05)
        #expect(LightShow.beat(in: analysis, at: 3.25) == nil)
    }
}
