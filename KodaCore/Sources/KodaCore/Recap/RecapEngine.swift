import Foundation

/// Builds a recap from the listening history, on the device, for any period: Koda for
/// Android's `RecapEngine`, with top albums and milestones added.
///
/// Every story is worked out from the plays themselves (when they started, the songs, their
/// artists, the time heard) and is left out when the plays don't support it, rather than made
/// to fit: a quiet week says less, and says nothing false. There is no genre, mood or
/// "personality" anywhere, because the history holds none.
///
/// Pure, so it is tested without a device: the caller gives the plays, the day totals, today
/// and the calendar.
public enum RecapEngine {
    /// A silence this long between one play's end and the next one's start ends a sitting.
    static let sittingBreak: TimeInterval = 30 * 60
    /// What an old play without a length is taken to have lasted.
    static let typicalLength: TimeInterval = 210

    /// A play placed in its period.
    struct Placed {
        var event: PlayEvent
        var heard: TimeInterval
        var day: Int
        var hour: Int
        var dayStart: Date
    }

    // MARK: Heard time

    /// The time each play counts for, in the order given (oldest first): measured when it was,
    /// else the song's length, cut short by the next play's start.
    static func heardTimes(_ plays: [PlayEvent]) -> [TimeInterval] {
        plays.indices.map { index in
            let play = plays[index]
            if let heard = play.heard { return heard }
            let length = play.song.duration ?? typicalLength
            guard index + 1 < plays.count else { return length }
            return max(0, min(length, plays[index + 1].date.timeIntervalSince(play.date)))
        }
    }

    // MARK: Periods

    /// Every period of `kind` with any listening, newest first.
    public static func previews(_ kind: RecapPeriod.Kind, plays: [PlayEvent], daily: [String: TimeInterval] = [:],
                                today: Date = Date(), calendar: Calendar = .current) -> [RecapPreview] {
        guard let first = plays.first?.date else { return [] }
        let heard = heardTimes(plays)
        var groups: [Date: [Int]] = [:]
        var periods: [Date: RecapPeriod] = [:]
        let end = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: today)) ?? today
        for index in plays.indices where plays[index].date < end {
            let period = RecapPeriod.containing(kind, plays[index].date, today: today, firstEver: first, calendar: calendar)
            groups[period.start, default: []].append(index)
            periods[period.start] = period
        }
        return groups.compactMap { start, indexes -> RecapPreview? in
            guard let period = periods[start] else { return nil }
            let events = indexes.map { plays[$0] }
            let playsHeard = indexes.reduce(0) { $0 + heard[$1] }
            let days = Set(events.map { calendar.startOfDay(for: $0.date) })
            let ranked = rankSongs(indexes.map { (plays[$0], heard[$0], calendar.startOfDay(for: plays[$0].date)) })
            return RecapPreview(
                period: period,
                plays: events.count,
                heard: listened(in: period, daily: daily, today: today, calendar: calendar, fallback: playsHeard),
                activeDays: days.count,
                topSongs: Array(ranked.prefix(4))
            )
        }
        .sorted { $0.period.start > $1.period.start }
    }

    /// Time listened in the period: Koda's day totals, measured from the start, when there are
    /// any; else the plays' own time.
    static func listened(in period: RecapPeriod, daily: [String: TimeInterval], today: Date, calendar: Calendar,
                         fallback: TimeInterval) -> TimeInterval {
        guard !daily.isEmpty else { return fallback }
        var total: TimeInterval = 0
        var day = period.start
        let last = min(period.end, calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: today)) ?? period.end)
        while day < last {
            total += daily[Library.dayKey(day, calendar: calendar)] ?? 0
            guard let next = calendar.date(byAdding: .day, value: 1, to: day) else { break }
            day = next
        }
        // Stats reset part-way leave the day totals short of the plays themselves.
        return max(total, fallback)
    }

    /// Songs ranked as a recap ranks them: the one come back to on most days first.
    private static func rankSongs(_ plays: [(PlayEvent, TimeInterval, Date)]) -> [Song] {
        var bySong: [String: (song: Song, plays: Int, days: Set<Date>, heard: TimeInterval)] = [:]
        for (event, heard, day) in plays {
            var entry = bySong[event.song.id] ?? (event.song, 0, [], 0)
            entry.song = event.song
            entry.plays += 1
            entry.days.insert(day)
            entry.heard += heard
            bySong[event.song.id] = entry
        }
        let entries = Array(bySong.values)
        let sorted = entries.sorted { a, b in
            if a.days.count != b.days.count { return a.days.count > b.days.count }
            if a.plays != b.plays { return a.plays > b.plays }
            if a.heard != b.heard { return a.heard > b.heard }
            return a.song.title < b.song.title
        }
        return sorted.map(\.song)
    }

    // MARK: Building

    /// The recap of `period` from `plays` (the whole history, oldest first: what came before
    /// decides what is new and what came back). Nil when nothing was played in it.
    public static func build(_ period: RecapPeriod, plays all: [PlayEvent], daily: [String: TimeInterval] = [:],
                             today: Date = Date(), calendar: Calendar = .current) -> Recap? {
        let heardAll = heardTimes(all)
        var placed: [Placed] = []
        for index in all.indices where period.contains(all[index].date) {
            let event = all[index]
            let dayStart = calendar.startOfDay(for: event.date)
            placed.append(Placed(
                event: event,
                heard: heardAll[index],
                day: calendar.dateComponents([.day], from: period.start, to: dayStart).day ?? 0,
                hour: calendar.component(.hour, from: event.date),
                dayStart: dayStart
            ))
        }
        guard !placed.isEmpty else { return nil }

        let dayCount = period.dayCount(calendar: calendar)
        let elapsed: Int
        if period.inProgress {
            let todayIndex = calendar.dateComponents([.day], from: period.start, to: calendar.startOfDay(for: today)).day ?? 0
            elapsed = min(max(todayIndex + 1, 1), dayCount)
        } else {
            elapsed = dayCount
        }

        // Songs
        var bySong: [String: [Placed]] = [:]
        for play in placed { bySong[play.event.song.id, default: []].append(play) }
        let songs = bySong.mapValues(songOf)
        let topSongs = Array(songs.values.sorted(by: songOrder).prefix(100))

        // Artists
        let weeksWithListening = Set(placed.map { $0.day / 7 })
        var byArtist: [String: [Placed]] = [:]
        for play in placed {
            guard let lead = leadArtist(of: play.event.song) else { continue }
            byArtist[lead.key, default: []].append(play)
        }
        let artists = byArtist.values.map { artistOf($0, weeksWithListening: weeksWithListening) }
            .sorted { a, b in
                if a.plays != b.plays { return a.plays > b.plays }
                if a.heard != b.heard { return a.heard > b.heard }
                return a.name < b.name
            }
        let namedPlays = byArtist.values.reduce(0) { $0 + $1.count }

        // Albums
        var byAlbum: [String: [Placed]] = [:]
        for play in placed {
            guard let album = play.event.song.album, !album.id.isEmpty else { continue }
            byAlbum[album.id, default: []].append(play)
        }
        let albums = byAlbum.values.compactMap(albumOf).sorted { a, b in
            if a.plays != b.plays { return a.plays > b.plays }
            if a.heard != b.heard { return a.heard > b.heard }
            return a.album.title < b.album.title
        }

        // Hours
        var hourHeard = Array(repeating: TimeInterval(0), count: 24)
        for play in placed { hourHeard[play.hour] += play.heard }
        let pairs: [TimeInterval] = (0..<24).map { start in
            let first: TimeInterval = hourHeard[start]
            let second: TimeInterval = hourHeard[(start + 1) % 24]
            return first + second
        }
        let band = pairs.indices.max { pairs[$0] < pairs[$1] } ?? 0
        let inBand = placed.filter { $0.hour == band || $0.hour == (band + 1) % 24 }
        let hours = RecapHours(
            heard: hourHeard,
            bandStart: band,
            bandArtist: mostHeard(inBand, by: { leadArtist(of: $0.event.song)?.name }),
            bandSong: mostHeardSong(inBand)
        )

        // Calendar
        var byDay: [Int: [Placed]] = [:]
        for play in placed { byDay[play.day, default: []].append(play) }
        let days = (0..<elapsed).map { index -> RecapDay in
            let list = byDay[index] ?? []
            return RecapDay(
                index: index,
                date: calendar.date(byAdding: .day, value: index, to: period.start) ?? period.start,
                plays: list.count,
                heard: list.reduce(0) { $0 + $1.heard },
                song: mostHeardSong(list)
            )
        }

        let playsHeard = placed.reduce(0) { $0 + $1.heard }
        let firstEver = all.first?.date
        return Recap(
            period: period,
            events: placed.reversed().map(\.event),
            plays: placed.count,
            activeDays: byDay.count,
            elapsedDays: elapsed,
            heard: listened(in: period, daily: daily, today: today, calendar: calendar, fallback: playsHeard),
            measuredShare: Double(placed.count { $0.event.heard != nil }) / Double(placed.count),
            songCount: songs.count,
            artistCount: byArtist.count,
            topSongs: topSongs,
            topArtists: Array(artists.prefix(10)),
            topAlbums: Array(albums.prefix(10)),
            topArtistShare: namedPlays == 0 ? 0 : Double(artists.first?.plays ?? 0) / Double(placed.count),
            race: raceOf(placed, songs: songs, elapsed: elapsed),
            hours: hours,
            days: days,
            cameBack: cameBackOf(all, placed: placed, songs: songs, calendar: calendar),
            longSitting: longSittingOf(placed),
            newArtist: newArtistOf(all, period: period, placed: placed),
            oddHour: oddHourOf(placed),
            milestones: milestones(in: period, plays: all, heard: heardAll, daily: daily, calendar: calendar),
            longestStreak: longestRun(Set(byDay.keys)),
            historyStarts: firstEver.flatMap { period.contains($0) && period.kind != .allTime ? $0 : nil }
        )
    }

    // MARK: Pieces

    /// The lead artist of a song, as YouTube linked it (by channel), else the whole byline as it
    /// was written: never split on "&" or ",", which are part of some names.
    static func leadArtist(of song: Song) -> (key: String, name: String, ref: ArtistRef?)? {
        if let first = song.artists.first {
            let name = first.name.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return nil }
            return (first.id ?? name.lowercased(), name, first)
        }
        let line = song.artistLine.trimmingCharacters(in: .whitespaces)
        guard !line.isEmpty else { return nil }
        return (line.lowercased(), line, nil)
    }

    private static func songOrder(_ a: RecapSong, _ b: RecapSong) -> Bool {
        if a.days != b.days { return a.days > b.days }
        if a.plays != b.plays { return a.plays > b.plays }
        if a.heard != b.heard { return a.heard > b.heard }
        return a.song.title < b.song.title
    }

    private static func songOf(_ list: [Placed]) -> RecapSong {
        let dayIndexes = Array(Set(list.map(\.day))).sorted()
        // The newest copy of the song: titles and covers get better over time.
        return RecapSong(
            song: list.last?.event.song ?? list[0].event.song,
            plays: list.count,
            days: dayIndexes.count,
            heard: list.reduce(0) { $0 + $1.heard },
            dayIndexes: dayIndexes
        )
    }

    private static func artistOf(_ list: [Placed], weeksWithListening: Set<Int>) -> RecapArtist {
        var hours = Array(repeating: TimeInterval(0), count: 24)
        for play in list { hours[play.hour] += play.heard }
        // The three hours most listened in, centred on their middle hour.
        let windows: [TimeInterval] = (0..<24).map { start in
            let first: TimeInterval = hours[start]
            let second: TimeInterval = hours[(start + 1) % 24]
            let third: TimeInterval = hours[(start + 2) % 24]
            return first + second + third
        }
        let peak = windows.indices.max { windows[$0] < windows[$1] } ?? 0
        let peakHour = (peak + 1) % 24
        var counts: [String: (song: Song, plays: Int)] = [:]
        for play in list {
            counts[play.event.song.id, default: (play.event.song, 0)].plays += 1
            counts[play.event.song.id]?.song = play.event.song
        }
        let lead = leadArtist(of: list.last?.event.song ?? list[0].event.song)
        // The linked artist, wherever a play had one.
        let ref = list.reversed().lazy.compactMap { leadArtist(of: $0.event.song)?.ref }.first { $0.id != nil } ?? lead?.ref
        return RecapArtist(
            name: ref?.name ?? lead?.name ?? "",
            ref: ref,
            plays: list.count,
            days: Set(list.map(\.day)).count,
            songs: counts.count,
            heard: list.reduce(0) { $0 + $1.heard },
            hours: hours,
            peakHour: peakHour,
            dayPart: DayPart(hour: peakHour),
            topSongs: counts.values.sorted { $0.plays > $1.plays }.map(\.song),
            everyWeek: Set(list.map { $0.day / 7 }).isSuperset(of: weeksWithListening)
        )
    }

    private static func albumOf(_ list: [Placed]) -> RecapAlbum? {
        guard let newest = list.last?.event.song, let album = newest.album else { return nil }
        // A title the newest play lacks may be on an older one.
        let title = list.reversed().lazy.compactMap { $0.event.song.album?.title }.first { !$0.isEmpty } ?? album.title
        return RecapAlbum(
            album: AlbumRef(id: album.id, title: title),
            artistLine: newest.artistLine,
            artists: newest.artists,
            artwork: list.reversed().lazy.compactMap(\.event.song.artwork).first { !$0.isLandscape }
                ?? list.reversed().lazy.compactMap(\.event.song.artwork).first,
            plays: list.count,
            heard: list.reduce(0) { $0 + $1.heard },
            songs: Set(list.map(\.event.song.id)).count
        )
    }

    private static func mostHeard(_ list: [Placed], by key: (Placed) -> String?) -> String? {
        var totals: [String: TimeInterval] = [:]
        for play in list { if let k = key(play) { totals[k, default: 0] += play.heard } }
        return totals.max { $0.value < $1.value }?.key
    }

    private static func mostHeardSong(_ list: [Placed]) -> Song? {
        guard let id = mostHeard(list, by: { $0.event.song.id }) else { return nil }
        return list.last { $0.event.song.id == id }?.event.song
    }

    /// The song that ended with the most plays, and the day it last took the lead from another.
    /// Told only when the lead really changed: the period is at least two weeks long, the song
    /// it passed had led for at least three days and reached five plays, and the lead was never
    /// given back.
    static func raceOf(_ placed: [Placed], songs: [String: RecapSong], elapsed: Int) -> RecapRace? {
        guard elapsed >= 14 else { return nil }
        let contenders = songs.values.sorted { $0.plays > $1.plays }.prefix(10).map(\.song.id)
        guard contenders.count >= 2 else { return nil }
        var perDay: [String: [Int]] = [:]
        for id in contenders { perDay[id] = Array(repeating: 0, count: elapsed) }
        for play in placed where play.day < elapsed {
            perDay[play.event.song.id]?[play.day] += 1
        }
        var soFar: [String: [Int]] = [:]
        for (id, counts) in perDay {
            var sum = 0
            soFar[id] = counts.map { sum += $0; return sum }
        }
        // The leader at the end of each day; a tie keeps the one before.
        var leader: String?
        var leaders: [String?] = []
        for day in 0..<elapsed {
            var best = leader
            var bestCount = best.flatMap { soFar[$0]?[day] } ?? 0
            for id in contenders {
                let count = soFar[id]?[day] ?? 0
                if count > bestCount {
                    best = id
                    bestCount = count
                }
            }
            leader = best
            leaders.append(best)
        }
        guard let winner = leaders.last ?? nil,
              let change = (1..<elapsed).last(where: { leaders[$0] == winner && leaders[$0 - 1] != winner }),
              let passed = leaders[change - 1],
              let winnerSong = songs[winner], let passedSong = songs[passed],
              let leaderSoFar = soFar[winner], let passedSoFar = soFar[passed] else { return nil }
        let heldFor = (0..<change).count { leaders[$0] == passed }
        guard heldFor >= 3, (passedSoFar.last ?? 0) >= 5 else { return nil }
        return RecapRace(leader: winnerSong, passed: passedSong, day: change, leaderSoFar: leaderSoFar, passedSoFar: passedSoFar)
    }

    /// The longest gap (three weeks or more) a song was left for before being played again
    /// inside the period, gaps measured across the whole history.
    static func cameBackOf(_ all: [PlayEvent], placed: [Placed], songs: [String: RecapSong], calendar: Calendar) -> RecapReturn? {
        guard let periodStart = placed.first?.event.date else { return nil }
        var lastSeen: [String: Date] = [:]
        var best: RecapReturn?
        for (index, event) in all.enumerated() {
            let previous = lastSeen[event.song.id]
            lastSeen[event.song.id] = event.date
            guard let previous, event.date >= periodStart, let song = songs[event.song.id],
                  placed.last.map({ event.date <= $0.event.date }) ?? false else { continue }
            let gap = Int(event.date.timeIntervalSince(previous) / 86_400)
            guard gap >= 21, gap >= best?.gapDays ?? 0 else { continue }
            let weekLater = event.date.addingTimeInterval(7 * 86_400)
            var within = 0
            for later in all[index...] {
                if later.date >= weekLater { break }
                if later.song.id == event.song.id { within += 1 }
            }
            best = RecapReturn(song: song, gapDays: gap, lastBefore: previous, returned: event.date, playsWithinWeek: within)
        }
        return best
    }

    /// The longest sitting: plays with less than half an hour between one's end and the next
    /// one's start, at least four of them and forty minutes.
    static func longSittingOf(_ placed: [Placed]) -> RecapSession? {
        var best: RecapSession?
        var start = 0
        func close(_ end: Int) {
            let run = placed[start..<end]
            let heard = run.reduce(0) { $0 + $1.heard }
            guard run.count >= 4, heard >= 40 * 60, heard > best?.heard ?? 0, let first = run.first else { return }
            var seen = Set<String>()
            let songs = run.map(\.event.song).filter { seen.insert($0.id).inserted }
            best = RecapSession(started: first.event.date, heard: heard, plays: run.count, songs: songs)
        }
        for index in placed.indices.dropFirst() {
            let previous = placed[index - 1]
            if placed[index].event.date.timeIntervalSince(previous.event.date.addingTimeInterval(previous.heard)) >= sittingBreak {
                close(index)
                start = index
            }
        }
        close(placed.count)
        return best
    }

    /// An artist first heard in the period and played on at least three of its days. Only when
    /// there is listening from before it: in a history that starts here, everything is new.
    static func newArtistOf(_ all: [PlayEvent], period: RecapPeriod, placed: [Placed]) -> RecapNewArtist? {
        guard period.kind != .allTime, let first = all.first, first.date < period.start else { return nil }
        var firstPlayed: [String: Date] = [:]
        for event in all {
            guard let key = leadArtist(of: event.song)?.key, firstPlayed[key] == nil else { continue }
            firstPlayed[key] = event.date
        }
        var byArtist: [String: [Placed]] = [:]
        for play in placed {
            guard let key = leadArtist(of: play.event.song)?.key, let date = firstPlayed[key], date >= period.start else { continue }
            byArtist[key, default: []].append(play)
        }
        let candidates = byArtist.compactMap { key, list -> RecapNewArtist? in
            let days = Set(list.map(\.day)).count
            guard days >= 3, let lead = leadArtist(of: list[0].event.song), let date = firstPlayed[key] else { return nil }
            var counts: [String: (Song, Int)] = [:]
            for play in list { counts[play.event.song.id, default: (play.event.song, 0)].1 += 1 }
            guard let song = counts.values.max(by: { $0.1 < $1.1 })?.0 else { return nil }
            return RecapNewArtist(name: lead.name, ref: lead.ref, firstPlayed: date, days: days, song: song)
        }
        return candidates.max { $0.days < $1.days || ($0.days == $1.days && $0.firstPlayed > $1.firstPlayed) }
    }

    /// One play between one and five in the morning, at an hour that had three plays or fewer,
    /// in a period of twenty plays or more.
    static func oddHourOf(_ placed: [Placed]) -> PlayEvent? {
        guard placed.count >= 20 else { return nil }
        var perHour = Array(repeating: 0, count: 24)
        for play in placed { perHour[play.hour] += 1 }
        let candidates = placed.filter { (1...4).contains($0.hour) && perHour[$0.hour] <= 3 }
        return candidates.min { a, b in
            perHour[a.hour] != perHour[b.hour] ? perHour[a.hour] < perHour[b.hour] : a.event.date > b.event.date
        }?.event
    }

    private static func longestRun(_ days: Set<Int>) -> Int {
        var best = 0
        for day in days where !days.contains(day - 1) {
            var length = 1
            while days.contains(day + length) { length += 1 }
            best = max(best, length)
        }
        return best
    }

    // MARK: Milestones

    static let minuteMarks = [1_000, 5_000, 10_000, 25_000, 50_000, 100_000, 250_000]
    static let artistMinuteMarks = [100, 500, 1_000, 2_500, 5_000]
    static let songPlayMarks = [25, 50, 100, 250, 500]
    static let streakMarks = [7, 30, 100, 365]
    static let artistCountMarks = [50, 100, 250, 500, 1_000]

    /// The marks passed inside the period, counted across the whole history up to them: the
    /// highest of each kind, and per artist and song the highest each reached.
    static func milestones(in period: RecapPeriod, plays: [PlayEvent], heard: [TimeInterval],
                           daily: [String: TimeInterval], calendar: Calendar) -> [RecapMilestone] {
        var found: [RecapMilestone] = []

        // Minutes, from the day totals when there are any.
        var dayTotals: [(Date, TimeInterval)] = []
        if daily.isEmpty {
            var byDay: [Date: TimeInterval] = [:]
            for index in plays.indices { byDay[calendar.startOfDay(for: plays[index].date), default: 0] += heard[index] }
            dayTotals = byDay.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }
        } else {
            dayTotals = daily.compactMap { key, seconds in date(fromDayKey: key, calendar: calendar).map { ($0, seconds) } }
                .sorted { $0.0 < $1.0 }
        }
        var minutes: TimeInterval = 0
        var minuteMark: RecapMilestone?
        for (day, seconds) in dayTotals {
            let before = minutes
            minutes += seconds / 60
            for mark in minuteMarks where before < Double(mark) && minutes >= Double(mark) && period.contains(day) {
                minuteMark = RecapMilestone(kind: .minutes, value: mark, reached: day)
            }
        }
        if let minuteMark { found.append(minuteMark) }

        // Streaks: days with any listening.
        let activeDays = Set(dayTotals.filter { $0.1 > 0 }.map(\.0)).union(plays.map { calendar.startOfDay(for: $0.date) })
        var streak = 0
        var previous: Date?
        var streakMark: RecapMilestone?
        for day in activeDays.sorted() {
            if let previous, calendar.date(byAdding: .day, value: 1, to: previous) == day { streak += 1 } else { streak = 1 }
            previous = day
            if streakMarks.contains(streak), period.contains(day) {
                streakMark = RecapMilestone(kind: .streak, value: streak, reached: day)
            }
        }
        if let streakMark { found.append(streakMark) }

        // Artists, songs and the count of artists, play by play.
        var artistSeconds: [String: TimeInterval] = [:]
        var songPlays: [String: Int] = [:]
        var artistMarks: [String: RecapMilestone] = [:]
        var songMarks: [String: RecapMilestone] = [:]
        var artistCountMark: RecapMilestone?
        for index in plays.indices {
            let play = plays[index]
            guard play.date < period.end else { break }
            let inside = period.contains(play.date)
            if let lead = leadArtist(of: play.song) {
                let isNew = artistSeconds[lead.key] == nil
                let before = artistSeconds[lead.key] ?? 0
                let after = before + heard[index]
                artistSeconds[lead.key] = after
                if isNew, artistCountMarks.contains(artistSeconds.count), inside {
                    artistCountMark = RecapMilestone(kind: .artists, value: artistSeconds.count, reached: play.date)
                }
                for mark in artistMinuteMarks where before < Double(mark) * 60 && after >= Double(mark) * 60 && inside {
                    artistMarks[lead.key] = RecapMilestone(kind: .artistMinutes, value: mark, reached: play.date,
                                                           song: play.song, artist: lead.name, artistRef: lead.ref)
                }
            }
            let count = (songPlays[play.song.id] ?? 0) + 1
            songPlays[play.song.id] = count
            if songPlayMarks.contains(count), inside {
                songMarks[play.song.id] = RecapMilestone(kind: .songPlays, value: count, reached: play.date, song: play.song)
            }
        }
        if let artistCountMark { found.append(artistCountMark) }
        // The biggest few of each, so a big month doesn't list every artist that passed 100 minutes.
        found += artistMarks.values.sorted { $0.value != $1.value ? $0.value > $1.value : $0.reached < $1.reached }.prefix(3)
        found += songMarks.values.sorted { $0.value != $1.value ? $0.value > $1.value : $0.reached < $1.reached }.prefix(3)
        return found.sorted { $0.reached < $1.reached }
    }

    static func date(fromDayKey key: String, calendar: Calendar) -> Date? {
        let parts = key.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3 else { return nil }
        return calendar.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2]))
    }
}
