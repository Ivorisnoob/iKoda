import KodaCore
import SwiftUI

/// One card of a recap's story.
nonisolated enum RecapCard: String, Hashable, Identifiable, Sendable {
    case opening, minutes, topSong, topSongs, race, topArtist, topArtists, ridge, topAlbum, hours, calendar
    case cameBack, sitting, newArtist, oddHour, milestones, pressing, closing
    var id: Self { self }
}

/// A recap as a story: the cards its plays support, in order, what each one plays and is
/// coloured by, and what the drawings on them are made of. A card whose story the plays don't
/// hold up is left out, never padded. Built off the main thread: a year's plays are read through.
nonisolated struct RecapStory: Sendable {
    let recap: Recap
    let cards: [RecapCard]
    /// The song heard most in each hour of the day, midnight first.
    let hourSongs: [Song?]
    /// Every play cut into the record, oldest first.
    let grooves: [RecapGroove]
    /// The record's catalogue number.
    let catalog: String
    /// The longest sitting's plays, in order.
    let sitting: [PlayEvent]
    /// Artists played enough for their day to have a shape, up to five.
    let ridgeArtists: [RecapArtist]
    /// The rings on the record: a day each, the period's days or as many as the plays reach.
    let pressingDays: Int
    /// The artist found in the period, among those ranked, for their face.
    let newArtistEntry: RecapArtist?

    init(_ recap: Recap) {
        let calendar = Calendar.current
        let ridgeArtists = Array(recap.topArtists.prefix(5).filter { $0.plays >= 5 })
        let grooves = recap.grooves(calendar: calendar)
        self.recap = recap
        self.hourSongs = Self.hourSongs(recap, calendar: calendar)
        self.grooves = grooves
        self.catalog = recap.catalogNumber
        self.sitting = Self.sittingPlays(recap)
        self.ridgeArtists = ridgeArtists
        self.pressingDays = max(1, recap.elapsedDays, (grooves.map(\.day).max() ?? 0) + 1)
        if let found = recap.newArtist, let id = found.ref?.id {
            self.newArtistEntry = recap.topArtists.first { $0.ref?.id == id }
        } else {
            self.newArtistEntry = nil
        }

        var cards: [RecapCard] = [.opening, .minutes]
        if !recap.topSongs.isEmpty { cards.append(.topSong) }
        if recap.topSongs.count >= 4 { cards.append(.topSongs) }
        if recap.race != nil { cards.append(.race) }
        if !recap.topArtists.isEmpty { cards.append(.topArtist) }
        if recap.topArtists.count >= 4 { cards.append(.topArtists) }
        if ridgeArtists.count >= 2 { cards.append(.ridge) }
        if Self.album(recap) != nil { cards.append(.topAlbum) }
        if recap.plays >= 20 { cards.append(.hours) }
        if recap.period.kind != .week, recap.activeDays >= 3 { cards.append(.calendar) }
        if recap.cameBack != nil { cards.append(.cameBack) }
        if recap.longSitting != nil { cards.append(.sitting) }
        if recap.newArtist != nil { cards.append(.newArtist) }
        if recap.oddHour != nil { cards.append(.oddHour) }
        if !recap.milestones.isEmpty { cards.append(.milestones) }
        if !grooves.isEmpty { cards.append(.pressing) }
        cards.append(.closing)
        self.cards = cards
    }

    /// The album worth a card: several of its songs, played a fair few times.
    static func album(_ recap: Recap) -> RecapAlbum? {
        guard let album = recap.topAlbums.first, album.songs >= 2, album.plays >= 5 else { return nil }
        return album
    }

    /// Seconds a card stays before the next; the closing card stays until closed.
    func duration(_ card: RecapCard) -> TimeInterval? {
        switch card {
        case .opening: 6
        case .topSong, .topArtist, .newArtist, .oddHour, .topAlbum: 7.5
        case .minutes, .cameBack: 8
        case .topSongs, .topArtists, .hours, .milestones: 8.5
        case .race, .ridge, .calendar, .sitting: 9.5
        case .pressing: 11
        case .closing: nil
        }
    }

    /// What plays under the card.
    func song(_ card: RecapCard) -> Song? {
        let top = recap.topSongs.first?.song
        switch card {
        case .opening, .minutes, .topSong, .closing: return top
        case .topSongs: return recap.topSongs.dropFirst().first?.song ?? top
        case .race: return recap.race?.leader.song ?? top
        case .topArtist: return recap.topArtists.first?.topSongs.first ?? top
        case .topArtists: return recap.topArtists.dropFirst().first?.topSongs.first ?? top
        case .ridge: return ridgeArtists.dropFirst().first?.topSongs.first ?? top
        case .topAlbum:
            guard let album = Self.album(recap) else { return top }
            return recap.topSongs.first { $0.song.album?.id == album.album.id }?.song ?? top
        case .hours: return recap.hours.bandSong ?? top
        case .calendar: return recap.days.max { $0.heard < $1.heard }?.song ?? top
        case .cameBack: return recap.cameBack?.song.song ?? top
        case .sitting: return recap.longSitting?.songs.first ?? top
        case .newArtist: return recap.newArtist?.song ?? top
        case .oddHour: return recap.oddHour?.song ?? top
        case .milestones: return recap.milestones.last { $0.song != nil }?.song ?? top
        case .pressing: return recap.topSongs.dropFirst(2).first?.song ?? top
        }
    }

    /// The covers the card's colours come from.
    func artworks(_ card: RecapCard) -> [Artwork] {
        switch card {
        case .opening, .closing, .topSongs, .pressing:
            return recap.topSongs.prefix(3).compactMap(\.song.artwork)
        case .topArtists:
            return recap.topArtists.prefix(3).compactMap { $0.topSongs.first?.artwork }
        case .ridge:
            return ridgeArtists.prefix(3).compactMap { $0.topSongs.first?.artwork }
        case .topAlbum:
            return Self.album(recap)?.artwork.map { [$0] } ?? []
        case .sitting:
            return recap.longSitting?.songs.prefix(3).compactMap(\.artwork) ?? []
        default:
            return song(card)?.artwork.map { [$0] } ?? []
        }
    }

    /// The songs whose colours the story draws in, the soonest seen first.
    var coloredSongs: [Song] {
        var songs: [Song] = recap.topSongs.prefix(12).map(\.song)
        songs += hourSongs.compactMap { $0 }
        songs += ridgeArtists.compactMap { $0.topSongs.first }
        songs += recap.days.compactMap(\.song)
        songs += sitting.map(\.song)
        songs += recap.topSongs.dropFirst(12).prefix(60).map(\.song)
        // Each is a palette read on the main thread: enough to colour what shows, no more.
        var seen = Set<String>()
        return Array(songs.filter { seen.insert($0.id).inserted }.prefix(220))
    }

    /// Up to six different covers of the period's top songs, the top song's first: what the
    /// opening flicks through.
    static func openingCovers(_ recap: Recap) -> [Artwork] {
        var seen = Set<Artwork>()
        var covers: [Artwork] = []
        for entry in recap.topSongs.prefix(10) {
            guard let artwork = entry.song.artwork, seen.insert(artwork).inserted else { continue }
            covers.append(artwork)
            if covers.count == 6 { break }
        }
        return covers
    }

    /// The song of `day`, else of the nearest day before it with any: a quiet day keeps the cover
    /// of the last one heard.
    static func song(near day: Int, in days: [RecapDay]) -> Song? {
        guard !days.isEmpty else { return nil }
        var index = min(day, days.count - 1)
        while index >= 0 {
            if let song = days[index].song { return song }
            index -= 1
        }
        return days.first { $0.song != nil }?.song
    }

    /// Days the minutes card's cover rides through as the days are drawn: as many as it can show
    /// at a readable pace, spread over the period.
    static func ridingDays(_ count: Int) -> [Int] {
        guard count > 0 else { return [] }
        let steps = min(count, RecapRide.steps)
        return (0..<steps).map { step in
            steps == 1 ? 0 : Int((Double(step) / Double(steps - 1) * Double(count - 1)).rounded())
        }
    }

    private static func hourSongs(_ recap: Recap, calendar: Calendar) -> [Song?] {
        var heard = Array(repeating: [String: TimeInterval](), count: 24)
        var songs: [String: Song] = [:]
        for play in recap.events {
            let hour = calendar.component(.hour, from: play.date)
            heard[hour][play.song.id, default: 0] += play.heard ?? play.song.duration ?? 180
            songs[play.song.id] = play.song
        }
        return heard.map { hour -> Song? in
            guard let best = hour.max(by: { $0.value < $1.value }) else { return nil }
            return songs[best.key]
        }
    }

    private static func sittingPlays(_ recap: Recap) -> [PlayEvent] {
        guard let session = recap.longSitting else { return [] }
        var plays: [PlayEvent] = []
        for play in recap.events.reversed() where play.date >= session.started.addingTimeInterval(-1) {
            if let last = plays.last {
                let end = last.date.addingTimeInterval(last.heard ?? last.song.duration ?? 180)
                if play.date.timeIntervalSince(end) > 30 * 60 { break }
            }
            plays.append(play)
            if plays.count >= session.plays { break }
        }
        return plays
    }
}

/// The minutes card's ride through the days: when it starts, how long, how many covers it shows.
nonisolated enum RecapRide {
    static let start = 0.6
    static let duration = 2.6
    static let steps = 22
}

// MARK: - Card views

/// The card showing now; `shown` turns on a moment after it appears, so its lines rise in.
struct RecapCardView: View {
    let card: RecapCard
    let story: RecapStory
    let shown: Bool

    var body: some View {
        Group {
            switch card {
            case .opening: OpeningCard(story: story, shown: shown)
            case .minutes: MinutesCard(story: story, shown: shown)
            case .topSong: TopSongCard(story: story, shown: shown)
            case .topSongs: ChartCard(story: story, shown: shown)
            case .race: RaceCard(story: story, shown: shown)
            case .topArtist: RecapArtistCard(story: story, shown: shown)
            case .topArtists: RegularsCard(story: story, shown: shown)
            case .ridge: RidgeCard(story: story, shown: shown)
            case .topAlbum: TopAlbumCard(story: story, shown: shown)
            case .hours: HoursCard(story: story, shown: shown)
            case .calendar: CalendarCard(story: story, shown: shown)
            case .cameBack: CameBackCard(story: story, shown: shown)
            case .sitting: SittingCard(story: story, shown: shown)
            case .newArtist: NewArtistCard(story: story, shown: shown)
            case .oddHour: OddHourCard(story: story, shown: shown)
            case .milestones: MilestonesCard(story: story, shown: shown)
            case .pressing: PressingCard(story: story, shown: shown)
            case .closing: ClosingCard(story: story, shown: shown)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

// MARK: - Type

/// The small line above a card's headline.
struct RecapEyebrow: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.scaled(.subheadline).weight(.semibold))
            .textCase(.uppercase)
            .tracking(0.6)
            .foregroundStyle(.white.opacity(0.75))
            .lineLimit(1)
    }
}

/// A card's headline, in the serif Apple sets its editorial pages in.
struct RecapHeadline: View {
    let text: Text
    var size: CGFloat = 38

    init(_ text: String, size: CGFloat = 38) {
        self.text = Text(text)
        self.size = size
    }

    init(_ text: Text, size: CGFloat = 38) {
        self.text = text
        self.size = size
    }

    var body: some View {
        text
            .font(.scaledSystem(size: size, weight: .bold, design: .serif))
            .fixedSize(horizontal: false, vertical: true)
            .minimumScaleFactor(0.6)
    }
}

/// Body text on a card.
struct RecapLine: View {
    let text: Text
    var quiet = false

    init(_ text: String, quiet: Bool = false) {
        self.text = Text(text)
        self.quiet = quiet
    }

    init(_ text: Text, quiet: Bool = false) {
        self.text = text
        self.quiet = quiet
    }

    var body: some View {
        text
            .font(.scaled(quiet ? .subheadline : .title3).weight(.medium))
            .foregroundStyle(.white.opacity(quiet ? 0.65 : 0.85))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A small label set in Koda's monospaced figures: dates under a line, a catalogue number.
struct RecapMark: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .semibold, design: .monospaced))
            .textCase(.uppercase)
            .tracking(0.8)
            .foregroundStyle(.white.opacity(0.6))
            .lineLimit(1)
    }
}

// MARK: - Closing

/// The recap at a glance: top songs and artists side by side, then the figures. The closing
/// card draws it, its top song's cover being where the travelling cover comes to rest.
struct RecapSummaryGrid: View {
    let recap: Recap
    let artistPhoto: Artwork?
    var showsNumbers = true
    /// The top song's cover is the story's travelling one rather than a picture of its own.
    var holdsCover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            // Each picture heads its own list, so the artist's circle stands over Top Artists
            // rather than beside the cover.
            HStack(alignment: .top, spacing: 16) {
                column("Top Songs", recap.topSongs.prefix(5).map(\.song.title)) {
                    if holdsCover {
                        Color.clear
                            .frame(width: RecapStory.Size.summary, height: RecapStory.Size.summary)
                            .recapSlot(RecapSlot(artwork: recap.topSongs.first?.song.artwork, roundness: 0.12))
                    } else {
                        ArtworkView(artwork: recap.topSongs.first?.song.artwork, size: RecapStory.Size.summary, cornerRadius: 10)
                            .shadow(color: .black.opacity(0.3), radius: 14, y: 8)
                    }
                }
                column("Top Artists", recap.topArtists.prefix(5).map(\.name)) {
                    if let artist = recap.topArtists.first {
                        ArtworkView(artwork: artistPhoto ?? artist.topSongs.first?.artwork, size: RecapStory.Size.summary, circle: true)
                            .shadow(color: .black.opacity(0.3), radius: 14, y: 8)
                    } else {
                        // Keeps both headings level.
                        Color.clear.frame(width: RecapStory.Size.summary, height: RecapStory.Size.summary)
                    }
                }
            }
            if showsNumbers {
                HStack(alignment: .top, spacing: 16) {
                    figure("Minutes", recap.heard.recapMinutes.formatted())
                    figure("Plays", recap.plays.formatted())
                }
            }
        }
    }

    private func column(_ title: String, _ names: [String], @ViewBuilder picture: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 22) {
            picture()
            VStack(alignment: .leading, spacing: 4) {
                Text(title)
                    .font(.scaled(.footnote).weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.white.opacity(0.7))
                ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                    Text("\(index + 1)  \(name)")
                        .font(.scaled(.subheadline).weight(.semibold))
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func figure(_ title: String, _ value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title)
                .font(.scaled(.footnote).weight(.semibold))
                .textCase(.uppercase)
                .foregroundStyle(.white.opacity(0.7))
            Text(value)
                .font(.scaledSystem(size: 34, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension RecapMilestone {
    var symbol: String {
        switch kind {
        case .minutes: "headphones"
        case .artistMinutes: "music.microphone"
        case .songPlays: "repeat"
        case .streak: "flame.fill"
        case .artists: "person.2.fill"
        }
    }

    var text: String {
        switch kind {
        case .minutes: "\(value.formatted()) minutes of music in all"
        case .artistMinutes: "\(value.formatted()) minutes of \(artist ?? "one artist")"
        case .songPlays: "\(song?.title ?? "One song") played \(value.formatted()) times"
        case .streak: "\(value) days in a row with music"
        case .artists: "\(value.formatted()) different artists"
        }
    }
}
