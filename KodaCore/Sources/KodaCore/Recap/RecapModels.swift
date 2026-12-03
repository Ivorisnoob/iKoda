import Foundation

/// A span of days a recap covers: a week, a month, a year, or everything since the first play.
public struct RecapPeriod: Hashable, Codable, Sendable, Identifiable {
    public enum Kind: String, Codable, Sendable, CaseIterable, Identifiable {
        case week, month, year, allTime
        public var id: Self { self }
    }

    public var kind: Kind
    /// The start of its first day.
    public var start: Date
    /// The start of the day after its last.
    public var end: Date
    /// Today falls inside it: everything counts to today, and it keeps changing.
    public var inProgress: Bool

    public init(kind: Kind, start: Date, end: Date, inProgress: Bool) {
        self.kind = kind
        self.start = start
        self.end = end
        self.inProgress = inProgress
    }

    /// Stable across launches.
    public var id: String { "\(kind.rawValue):\(Int(start.timeIntervalSince1970))" }

    public func contains(_ date: Date) -> Bool { date >= start && date < end }

    /// Days from the first to the last, both counted.
    public func dayCount(calendar: Calendar = .current) -> Int {
        max(1, calendar.dateComponents([.day], from: start, to: end).day ?? 1)
    }

    /// The period of `kind` holding `date`. `firstEver` (the first play) is where All Time starts.
    public static func containing(_ kind: Kind, _ date: Date, today: Date, firstEver: Date, calendar: Calendar = .current) -> RecapPeriod {
        let day = calendar.startOfDay(for: date)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: today)) ?? today
        let start: Date
        let end: Date
        switch kind {
        case .week:
            start = calendar.dateInterval(of: .weekOfYear, for: day)?.start ?? day
            end = calendar.date(byAdding: .day, value: 7, to: start) ?? day
        case .month:
            let interval = calendar.dateInterval(of: .month, for: day)
            start = interval?.start ?? day
            end = interval?.end ?? day
        case .year:
            let interval = calendar.dateInterval(of: .year, for: day)
            start = interval?.start ?? day
            end = interval?.end ?? day
        case .allTime:
            start = calendar.startOfDay(for: min(firstEver, day))
            end = tomorrow
        }
        let todayStart = calendar.startOfDay(for: today)
        return RecapPeriod(kind: kind, start: start, end: end, inProgress: todayStart >= start && todayStart < end)
    }
}

/// When in the day: the middle of an artist's busiest three hours decides it.
public enum DayPart: String, Sendable, Hashable, CaseIterable {
    case morning, afternoon, evening, night

    public init(hour: Int) {
        switch hour {
        case 5...11: self = .morning
        case 12...16: self = .afternoon
        case 17...20: self = .evening
        default: self = .night
        }
    }
}

/// A song's part in one recap.
public struct RecapSong: Hashable, Sendable, Identifiable {
    public var song: Song
    public var plays: Int
    /// Days of the period it was played on.
    public var days: Int
    public var heard: TimeInterval
    /// The period's days it was played on, as indexes from its first day.
    public var dayIndexes: [Int]
    public var id: String { song.id }
}

/// An artist's part in one recap: the lead artist of each song, as YouTube linked it.
public struct RecapArtist: Hashable, Sendable, Identifiable {
    public var name: String
    public var ref: ArtistRef?
    public var plays: Int
    public var days: Int
    /// Different songs of theirs played.
    public var songs: Int
    public var heard: TimeInterval
    /// Time heard by the hour each play started in, 0 to 23.
    public var hours: [TimeInterval]
    /// The middle of the three hours holding most of their listening.
    public var peakHour: Int
    public var dayPart: DayPart
    /// Their songs, most played first.
    public var topSongs: [Song]
    /// Every week of the period that had any listening had them in it.
    public var everyWeek: Bool
    public var id: String { ref?.id ?? name.lowercased() }
}

public struct RecapAlbum: Hashable, Sendable, Identifiable {
    public var album: AlbumRef
    public var artistLine: String
    public var artists: [ArtistRef]
    public var artwork: Artwork?
    public var plays: Int
    public var heard: TimeInterval
    /// Different songs of it played.
    public var songs: Int
    public var id: String { album.id }
}

/// The day a song took the lead in plays for good, and the song it passed.
public struct RecapRace: Hashable, Sendable {
    public var leader: RecapSong
    public var passed: RecapSong
    /// Index of the day the lead changed hands.
    public var day: Int
    /// Plays so far at the end of each day, for both.
    public var leaderSoFar: [Int]
    public var passedSoFar: [Int]
}

public struct RecapHours: Hashable, Sendable {
    /// Time heard by the hour each play started in.
    public var heard: [TimeInterval]
    /// The first hour of the two-hour band holding the most listening.
    public var bandStart: Int
    public var bandArtist: String?
    public var bandSong: Song?
}

/// One day of the calendar, with what was heard most on it.
public struct RecapDay: Hashable, Sendable, Identifiable {
    public var index: Int
    public var date: Date
    public var plays: Int
    public var heard: TimeInterval
    public var song: Song?
    public var id: Int { index }
}

/// A song left alone for a long time, then played again inside the period.
public struct RecapReturn: Hashable, Sendable {
    public var song: RecapSong
    public var gapDays: Int
    public var lastBefore: Date
    public var returned: Date
    /// Its plays in the week from its return.
    public var playsWithinWeek: Int
}

/// The longest stretch of listening without a half-hour break.
public struct RecapSession: Hashable, Sendable {
    public var started: Date
    public var heard: TimeInterval
    public var plays: Int
    /// Its songs in order, each once.
    public var songs: [Song]
}

/// An artist first heard inside the period who then kept coming back.
public struct RecapNewArtist: Hashable, Sendable {
    public var name: String
    public var ref: ArtistRef?
    public var firstPlayed: Date
    public var days: Int
    public var song: Song
}

/// A mark passed, and the day it was.
public struct RecapMilestone: Hashable, Sendable, Identifiable {
    public enum Kind: String, Sendable, Hashable {
        /// Minutes of listening in all.
        case minutes
        /// Minutes with one artist.
        case artistMinutes
        /// Plays of one song.
        case songPlays
        /// Days in a row with listening.
        case streak
        /// Different artists heard.
        case artists
    }

    public var kind: Kind
    public var value: Int
    public var reached: Date
    public var song: Song?
    public var artist: String?
    public var artistRef: ArtistRef?
    public var id: String { "\(kind.rawValue):\(value):\(song?.id ?? artistRef?.id ?? artist ?? "")" }
}

/// Everything one recap can tell. A story is nil when the plays don't support it, and its
/// card is left out: a quiet week is a short story, never a padded one.
public struct Recap: Sendable {
    public var period: RecapPeriod
    /// Plays inside the period, newest first: the proof behind every figure.
    public var events: [PlayEvent]
    public var plays: Int
    public var activeDays: Int
    /// Days counted so far: all of them, or up to today while in progress.
    public var elapsedDays: Int
    /// Time listened: the day totals Koda measured all along, else the plays' own.
    public var heard: TimeInterval
    /// The share of plays whose time was measured rather than worked out.
    public var measuredShare: Double
    public var songCount: Int
    public var artistCount: Int
    /// Up to 100, the most kept-coming-back-to first.
    public var topSongs: [RecapSong]
    public var topArtists: [RecapArtist]
    public var topAlbums: [RecapAlbum]
    /// The top artist's part of all plays.
    public var topArtistShare: Double
    public var race: RecapRace?
    public var hours: RecapHours
    public var days: [RecapDay]
    public var cameBack: RecapReturn?
    public var longSitting: RecapSession?
    public var newArtist: RecapNewArtist?
    /// One play in the small hours, at an hour that almost never had any.
    public var oddHour: PlayEvent?
    /// Marks passed inside the period, in the order they were.
    public var milestones: [RecapMilestone]
    /// The longest run of days in a row with listening inside the period.
    public var longestStreak: Int
    /// When the history starts, if inside the period: the recap says "since" then.
    public var historyStarts: Date?

    /// Enough listening for a story rather than figures alone.
    public var hasStory: Bool { Self.hasStory(period.kind, plays: plays, activeDays: activeDays) }

    public static func hasStory(_ kind: RecapPeriod.Kind, plays: Int, activeDays: Int) -> Bool {
        switch kind {
        case .week: plays >= 10 && activeDays >= 2
        case .month: plays >= 30 && activeDays >= 5
        case .year: plays >= 200 && activeDays >= 30
        case .allTime: plays >= 30 && activeDays >= 5
        }
    }

    /// Plays of a song in the period, newest first.
    public func plays(of songId: String) -> [PlayEvent] { events.filter { $0.song.id == songId } }

    /// Plays of an artist in the period, newest first.
    public func plays(of artist: RecapArtist) -> [PlayEvent] {
        events.filter { RecapEngine.leadArtist(of: $0.song)?.key == artist.id }
    }
}

/// A period on the shelf: enough to draw its card without building the whole recap.
public struct RecapPreview: Hashable, Sendable, Identifiable {
    public var period: RecapPeriod
    public var plays: Int
    public var heard: TimeInterval
    public var activeDays: Int
    /// The most kept-coming-back-to songs, up to four: the card's covers.
    public var topSongs: [Song]
    public var id: String { period.id }
    public var hasStory: Bool { Recap.hasStory(period.kind, plays: plays, activeDays: activeDays) }

    public init(period: RecapPeriod, plays: Int, heard: TimeInterval, activeDays: Int, topSongs: [Song]) {
        self.period = period
        self.plays = plays
        self.heard = heard
        self.activeDays = activeDays
        self.topSongs = topSongs
    }
}
