import KodaCore
import SwiftUI

/// One card of a recap's story.
enum RecapCard: String, Hashable, Identifiable {
    case opening, minutes, topSong, topSongs, race, topArtist, topArtists, topAlbum, hours, calendar
    case cameBack, sitting, newArtist, oddHour, milestones, closing
    var id: Self { self }
}

/// A recap as a story: the cards its plays support, in order, and what each one plays and is
/// coloured by. A card whose story the plays don't hold up is left out, never padded.
struct RecapStory {
    let recap: Recap
    let cards: [RecapCard]

    init(_ recap: Recap) {
        self.recap = recap
        var cards: [RecapCard] = [.opening, .minutes]
        if !recap.topSongs.isEmpty { cards.append(.topSong) }
        if recap.topSongs.count >= 4 { cards.append(.topSongs) }
        if recap.race != nil { cards.append(.race) }
        if !recap.topArtists.isEmpty { cards.append(.topArtist) }
        if recap.topArtists.count >= 4 { cards.append(.topArtists) }
        if Self.album(recap) != nil { cards.append(.topAlbum) }
        if recap.plays >= 20 { cards.append(.hours) }
        if recap.period.kind != .week { cards.append(.calendar) }
        if recap.cameBack != nil { cards.append(.cameBack) }
        if recap.longSitting != nil { cards.append(.sitting) }
        if recap.newArtist != nil { cards.append(.newArtist) }
        if recap.oddHour != nil { cards.append(.oddHour) }
        if !recap.milestones.isEmpty { cards.append(.milestones) }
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
        case .opening: 5
        case .topSongs, .topArtists, .milestones, .race: 8.5
        case .closing: nil
        default: 7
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
        }
    }

    /// The covers the card's colours come from.
    func artworks(_ card: RecapCard) -> [Artwork] {
        switch card {
        case .opening, .closing, .topSongs:
            return recap.topSongs.prefix(3).compactMap(\.song.artwork)
        case .topArtists:
            return recap.topArtists.prefix(3).compactMap { $0.topSongs.first?.artwork }
        case .topAlbum:
            return Self.album(recap)?.artwork.map { [$0] } ?? []
        case .sitting:
            return recap.longSitting?.songs.prefix(3).compactMap(\.artwork) ?? []
        default:
            return song(card)?.artwork.map { [$0] } ?? []
        }
    }
}

// MARK: - Card views

/// The card showing now; `shown` turns on a moment after it appears, so its lines rise in.
struct RecapCardView: View {
    let card: RecapCard
    let story: RecapStory
    let shown: Bool
    let photo: (RecapArtist) -> Artwork?

    private var recap: Recap { story.recap }

    var body: some View {
        Group {
            switch card {
            case .opening: OpeningCard(recap: recap, shown: shown)
            case .minutes: MinutesCard(recap: recap, shown: shown)
            case .topSong: if let top = recap.topSongs.first { TopSongCard(entry: top, shown: shown) }
            case .topSongs: RankedSongsCard(songs: Array(recap.topSongs.prefix(5)), shown: shown)
            case .race: if let race = recap.race { RaceCard(race: race, period: recap.period, shown: shown) }
            case .topArtist: if let artist = recap.topArtists.first { TopArtistCard(artist: artist, recap: recap, photo: photo(artist), shown: shown) }
            case .topArtists: RankedArtistsCard(artists: Array(recap.topArtists.prefix(5)), photo: photo, shown: shown)
            case .topAlbum: if let album = RecapStory.album(recap) { TopAlbumCard(album: album, shown: shown) }
            case .hours: HoursCard(hours: recap.hours, shown: shown)
            case .calendar: CalendarCard(recap: recap, shown: shown)
            case .cameBack: if let back = recap.cameBack { CameBackCard(back: back, shown: shown) }
            case .sitting: if let sitting = recap.longSitting { SittingCard(sitting: sitting, shown: shown) }
            case .newArtist: if let found = recap.newArtist { NewArtistCard(found: found, shown: shown) }
            case .oddHour: if let play = recap.oddHour { OddHourCard(play: play, shown: shown) }
            case .milestones: MilestonesCard(milestones: recap.milestones, shown: shown)
            case .closing: ClosingCard(recap: recap, photo: recap.topArtists.first.flatMap(photo), shown: shown)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// The small line above a card's headline.
private struct Eyebrow: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.scaled(.subheadline).weight(.semibold))
            .textCase(.uppercase)
            .tracking(0.6)
            .foregroundStyle(.white.opacity(0.75))
    }
}

/// A card's headline, in the serif Apple sets its editorial pages in.
private struct Headline: View {
    let text: String
    var size: CGFloat = 38
    var body: some View {
        Text(text)
            .font(.scaledSystem(size: size, weight: .bold, design: .serif))
            .fixedSize(horizontal: false, vertical: true)
            .minimumScaleFactor(0.7)
    }
}

/// Body text on a card.
private struct Line: View {
    let text: String
    var body: some View {
        Text(text)
            .font(.scaled(.title3).weight(.medium))
            .foregroundStyle(.white.opacity(0.85))
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// A cover large and lifted off the card.
private struct BigCover: View {
    let artwork: Artwork?
    let size: CGFloat
    var circle = false
    var body: some View {
        ArtworkView(artwork: artwork, size: size, cornerRadius: size * 0.06, circle: circle)
            .background(Color(white: 0.18), in: circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: size * 0.06, style: .continuous)))
            .shadow(color: .black.opacity(0.4), radius: 30, y: 16)
    }
}

private struct OpeningCard: View {
    let recap: Recap
    let shown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Spacer(minLength: 0)
            CoverFan(covers: recap.topSongs.prefix(4).compactMap(\.song.artwork), size: RecapStory.Size.fan)
                .frame(maxWidth: .infinity)
                .scaleEffect(shown ? 1 : 0.85)
                .recapRise(shown)
            Spacer(minLength: 0)
            Eyebrow(text: "Koda Recap").recapRise(shown, delay: 0.3)
            Headline(text: recap.period.storyTitle, size: 52).recapRise(shown, delay: 0.45)
            Line(text: recap.period.caption(historyStarts: recap.historyStarts)).recapRise(shown, delay: 0.6)
        }
    }
}

private struct MinutesCard: View {
    let recap: Recap
    let shown: Bool

    var body: some View {
        let minutes = recap.heard.recapMinutes
        VStack(alignment: .leading, spacing: 14) {
            Spacer(minLength: 0)
            Eyebrow(text: "You listened for").recapRise(shown)
            RecapCount(value: minutes, shown: shown)
                .font(.scaledSystem(size: 92, weight: .heavy, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .recapRise(shown, delay: 0.1)
            Headline(text: minutes == 1 ? "minute" : "minutes", size: 34).recapRise(shown, delay: 0.25)
            Line(text: daysLine).recapRise(shown, delay: 0.9)
            if recap.longestStreak >= 3 {
                Line(text: "Your longest run was \(recap.longestStreak) days in a row.").recapRise(shown, delay: 1.1)
            }
            Spacer(minLength: 0)
            if recap.measuredShare < 0.5 {
                Text("Plays from before Koda measured listening are counted at the song's length.")
                    .font(.scaled(.footnote))
                    .foregroundStyle(.white.opacity(0.6))
                    .recapRise(shown, delay: 1.3)
            }
        }
    }

    private var daysLine: String {
        let hours = recap.heard / 3600
        let lead = hours >= 2 ? "That's \(Int(hours.rounded())) hours" : "That's \(recap.plays.counted("song", "songs"))"
        return "\(lead), on \(recap.activeDays) of \(recap.elapsedDays.counted("day", "days"))."
    }
}

private struct TopSongCard: View {
    let entry: RecapSong
    let shown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow(text: "Your top song").recapRise(shown)
            Spacer(minLength: 0)
            BigCover(artwork: entry.song.artwork, size: RecapStory.Size.cover)
                .frame(maxWidth: .infinity)
                .scaleEffect(shown ? 1 : 0.9)
                .recapRise(shown, delay: 0.1)
            Spacer(minLength: 0)
            Headline(text: entry.song.title).lineLimit(3).recapRise(shown, delay: 0.35)
            Line(text: entry.song.artistLine).recapRise(shown, delay: 0.45)
            Line(text: "\(entry.plays.counted("play", "plays")) on \(entry.days.counted("day", "different days")), \(entry.heard.recapMinutes.counted("minute", "minutes")) in all.")
                .recapRise(shown, delay: 0.8)
        }
    }
}

private struct RankedSongsCard: View {
    let songs: [RecapSong]
    let shown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Eyebrow(text: "Your top songs").recapRise(shown)
            Spacer(minLength: 0)
            ForEach(Array(songs.enumerated()), id: \.element.id) { index, entry in
                HStack(spacing: 14) {
                    Text("\(index + 1)")
                        .font(.scaledSystem(size: 28, weight: .bold, design: .serif))
                        .frame(width: 30)
                    ArtworkView(artwork: entry.song.artwork, size: RecapStory.Size.row, cornerRadius: 8)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.song.title).font(.scaled(.title3).weight(.semibold)).lineLimit(1)
                        Text("\(entry.song.artistLine) · \(entry.plays.counted("play", "plays"))")
                            .font(.scaled(.subheadline))
                            .foregroundStyle(.white.opacity(0.75))
                            .lineLimit(1)
                    }
                }
                .recapRise(shown, delay: 0.2 + Double(index) * 0.12)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct RaceCard: View {
    let race: RecapRace
    let period: RecapPeriod
    let shown: Bool

    var body: some View {
        let day = Calendar.current.date(byAdding: .day, value: race.day, to: period.start) ?? period.start
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow(text: "The overtake").recapRise(shown)
            Headline(text: "\(race.leader.song.title) took the lead on \(day.formatted(.dateTime.day().month(.wide))).")
                .recapRise(shown, delay: 0.15)
            Line(text: "It passed \(race.passed.song.title), which led until then, and never looked back.")
                .recapRise(shown, delay: 0.35)
            Spacer(minLength: 0)
            RecapRaceChart(race: race, tint: .white, shown: shown)
                .frame(height: 220)
            HStack(spacing: 16) {
                legend(race.leader, opacity: 1)
                legend(race.passed, opacity: 0.35)
            }
            .recapRise(shown, delay: 1.2)
        }
    }

    private func legend(_ entry: RecapSong, opacity: Double) -> some View {
        HStack(spacing: 8) {
            Capsule().fill(.white.opacity(opacity)).frame(width: 18, height: 4)
            Text("\(entry.song.title) · \(entry.plays)").font(.scaled(.footnote).weight(.medium)).lineLimit(1)
        }
    }
}

private struct TopArtistCard: View {
    let artist: RecapArtist
    let recap: Recap
    let photo: Artwork?
    let shown: Bool
    @Environment(AppModel.self) private var app
    @State private var apple: AppleArtist?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow(text: "Your top artist").recapRise(shown)
            Spacer(minLength: 0)
            ZStack {
                BigCover(artwork: apple?.still(.square, pixels: RecapStory.Size.appleStill) ?? photo, size: RecapStory.Size.artist, circle: true)
                MotionLoop(covers: apple?.motion, shape: .square, isPlaying: shown)
                    .frame(width: RecapStory.Size.artist, height: RecapStory.Size.artist)
                    .clipShape(.circle)
            }
            .frame(maxWidth: .infinity)
            .scaleEffect(shown ? 1 : 0.88)
            .recapRise(shown, delay: 0.1)
            Spacer(minLength: 0)
            Headline(text: artist.name, size: 44).lineLimit(2).recapRise(shown, delay: 0.35)
            Line(text: "\(artist.heard.recapMinutes.counted("minute", "minutes")), \(artist.songs.counted("song", "different songs")).")
                .recapRise(shown, delay: 0.55)
            Line(text: shareLine).recapRise(shown, delay: 0.8)
        }
        .task(id: artist.ref?.id) {
            guard let id = artist.ref?.id else { return }
            apple = await app.appleArtist(ArtistSummary(id: id, name: artist.name, artwork: photo))
        }
    }

    private var shareLine: String {
        let share = Int((recap.topArtistShare * 100).rounded())
        var line = share >= 5 ? "\(share)% of everything you played, mostly \(artist.dayPart.phrase)." : "Mostly \(artist.dayPart.phrase)."
        if artist.everyWeek, recap.elapsedDays >= 14 { line += " Every single week." }
        return line
    }
}

private struct RankedArtistsCard: View {
    let artists: [RecapArtist]
    let photo: (RecapArtist) -> Artwork?
    let shown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Eyebrow(text: "Your top artists").recapRise(shown)
            Spacer(minLength: 0)
            ForEach(Array(artists.enumerated()), id: \.element.id) { index, artist in
                HStack(spacing: 14) {
                    Text("\(index + 1)")
                        .font(.scaledSystem(size: 28, weight: .bold, design: .serif))
                        .frame(width: 30)
                    ArtworkView(artwork: photo(artist), size: RecapStory.Size.row, circle: true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(artist.name).font(.scaled(.title3).weight(.semibold)).lineLimit(1)
                        Text(artist.heard.recapMinutes.counted("minute", "minutes"))
                            .font(.scaled(.subheadline))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
                .recapRise(shown, delay: 0.2 + Double(index) * 0.12)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct TopAlbumCard: View {
    let album: RecapAlbum
    let shown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow(text: "Your top album").recapRise(shown)
            Spacer(minLength: 0)
            BigCover(artwork: album.artwork, size: RecapStory.Size.cover)
                .frame(maxWidth: .infinity)
                .rotation3DEffect(.degrees(shown ? 0 : 25), axis: (x: 0, y: 1, z: 0), perspective: 0.6)
                .recapRise(shown, delay: 0.1)
            Spacer(minLength: 0)
            Headline(text: album.album.title).lineLimit(3).recapRise(shown, delay: 0.35)
            Line(text: album.artistLine).recapRise(shown, delay: 0.45)
            Line(text: "\(album.plays.counted("play", "plays")) across \(album.songs) of its songs.").recapRise(shown, delay: 0.75)
        }
    }
}

private struct HoursCard: View {
    let hours: RecapHours
    let shown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow(text: "Your hour").recapRise(shown)
            Headline(text: "You listened most from \(RecapHoursDial.hourText(hours.bandStart)) to \(RecapHoursDial.hourText((hours.bandStart + 2) % 24)).")
                .recapRise(shown, delay: 0.15)
            Spacer(minLength: 0)
            RecapHoursDial(hours: hours, tint: .white, shown: shown)
                .frame(maxWidth: 320, maxHeight: 320)
                .frame(maxWidth: .infinity)
                .recapRise(shown, delay: 0.3)
            Spacer(minLength: 0)
            if let artist = hours.bandArtist {
                Line(text: "Mostly with \(artist)\(hours.bandSong.map { ", and \($0.title) more than anything" } ?? "").")
                    .recapRise(shown, delay: 1)
            }
        }
    }
}

private struct CalendarCard: View {
    let recap: Recap
    let shown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Eyebrow(text: "Your days").recapRise(shown)
            Headline(text: "Music on \(recap.activeDays) of \(recap.elapsedDays.counted("day", "days")).")
                .recapRise(shown, delay: 0.15)
            Spacer(minLength: 0)
            RecapCalendarGrid(days: recap.days, tint: .white, shown: shown)
                .frame(maxWidth: recap.days.count > 62 ? .infinity : 320)
                .frame(maxWidth: .infinity)
            Spacer(minLength: 0)
            if let busiest = recap.days.max(by: { $0.heard < $1.heard }), busiest.heard > 0 {
                Line(text: "Your biggest day was \(busiest.date.formatted(.dateTime.weekday(.wide).day().month(.wide))): \(busiest.heard.recapMinutes.counted("minute", "minutes")).")
                    .recapRise(shown, delay: 1.1)
            }
        }
    }
}

private struct CameBackCard: View {
    let back: RecapReturn
    let shown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow(text: "Back again").recapRise(shown)
            Spacer(minLength: 0)
            BigCover(artwork: back.song.song.artwork, size: RecapStory.Size.moment)
                .frame(maxWidth: .infinity)
                .recapRise(shown, delay: 0.1)
            Spacer(minLength: 0)
            Headline(text: "\(back.gapDays) days without \(back.song.song.title).").recapRise(shown, delay: 0.35)
            Line(text: "Then on \(back.returned.formatted(.dateTime.day().month(.wide))) it came back\(back.playsWithinWeek > 1 ? ", and you played it \(back.playsWithinWeek) times that week" : "").")
                .recapRise(shown, delay: 0.7)
        }
    }
}

private struct SittingCard: View {
    let sitting: RecapSession
    let shown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow(text: "Your longest session").recapRise(shown)
            Spacer(minLength: 0)
            CoverFan(covers: sitting.songs.prefix(4).compactMap(\.artwork), size: RecapStory.Size.sittingFan)
                .frame(maxWidth: .infinity)
                .recapRise(shown, delay: 0.1)
            Spacer(minLength: 0)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                RecapCount(value: sitting.heard.recapMinutes, shown: shown)
                    .font(.scaledSystem(size: 64, weight: .heavy, design: .rounded))
                Text("minutes").font(.scaledSystem(size: 28, weight: .bold, design: .serif))
            }
            .recapRise(shown, delay: 0.3)
            Line(text: "\(sitting.plays) songs without a break, \(sitting.started.formatted(.dateTime.weekday(.wide).day().month(.wide))) from \(sitting.started.formatted(.dateTime.hour().minute())).")
                .recapRise(shown, delay: 0.7)
        }
    }
}

private struct NewArtistCard: View {
    let found: RecapNewArtist
    let shown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow(text: "New to you").recapRise(shown)
            Spacer(minLength: 0)
            BigCover(artwork: found.song.artwork, size: RecapStory.Size.moment)
                .frame(maxWidth: .infinity)
                .recapRise(shown, delay: 0.1)
            Spacer(minLength: 0)
            Headline(text: "You found \(found.name) on \(found.firstPlayed.formatted(.dateTime.day().month(.wide))).")
                .recapRise(shown, delay: 0.35)
            Line(text: "Since then they've been back on \(found.days.counted("day", "days")), \(found.song.title) most of all.")
                .recapRise(shown, delay: 0.7)
        }
    }
}

private struct OddHourCard: View {
    let play: PlayEvent
    let shown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Eyebrow(text: "In the small hours").recapRise(shown)
            Spacer(minLength: 0)
            Text(play.date.formatted(.dateTime.hour().minute()))
                .font(.scaledSystem(size: 88, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .recapRise(shown, delay: 0.1)
            Line(text: play.date.formatted(.dateTime.weekday(.wide).day().month(.wide))).recapRise(shown, delay: 0.25)
            Spacer(minLength: 0)
            HStack(spacing: 14) {
                ArtworkView(artwork: play.song.artwork, size: RecapStory.Size.odd, cornerRadius: 9)
                VStack(alignment: .leading, spacing: 2) {
                    Text(play.song.title).font(.scaled(.title3).weight(.semibold)).lineLimit(2)
                    Text(play.song.artistLine).font(.scaled(.subheadline)).foregroundStyle(.white.opacity(0.75)).lineLimit(1)
                }
            }
            .recapRise(shown, delay: 0.5)
            Line(text: "An hour you hardly ever listen at, and this is what was on.").recapRise(shown, delay: 0.8)
        }
    }
}

private struct MilestonesCard: View {
    let milestones: [RecapMilestone]
    let shown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Eyebrow(text: "Milestones").recapRise(shown)
            Spacer(minLength: 0)
            ForEach(Array(milestones.suffix(5).enumerated()), id: \.element.id) { index, milestone in
                HStack(spacing: 14) {
                    Image(systemName: milestone.symbol)
                        .font(.scaled(.title3).weight(.semibold))
                        .frame(width: 44, height: 44)
                        .background(.white.opacity(0.16), in: .circle)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(milestone.text).font(.scaled(.title3).weight(.semibold)).fixedSize(horizontal: false, vertical: true)
                        Text(milestone.reached.formatted(.dateTime.day().month(.wide)))
                            .font(.scaled(.subheadline))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                }
                .recapRise(shown, delay: 0.2 + Double(index) * 0.15)
            }
            Spacer(minLength: 0)
        }
    }
}

private struct ClosingCard: View {
    let recap: Recap
    let photo: Artwork?
    let shown: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            Eyebrow(text: recap.period.storyTitle).recapRise(shown)
            Spacer(minLength: 0)
            RecapSummaryGrid(recap: recap, artistPhoto: photo)
                .recapRise(shown, delay: 0.15)
            Spacer(minLength: 0)
            // Room for the share and play buttons, which the story lays over the card.
            Color.clear.frame(height: 60)
        }
    }
}

/// The recap at a glance: top songs and artists side by side, then the figures. The closing
/// card and the shared image draw the same thing.
struct RecapSummaryGrid: View {
    let recap: Recap
    let artistPhoto: Artwork?
    var showsNumbers = true

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            // Each picture heads its own list, so the artist's circle stands over Top Artists
            // rather than beside the cover.
            HStack(alignment: .top, spacing: 16) {
                column("Top Songs", recap.topSongs.prefix(5).map(\.song.title)) {
                    ArtworkView(artwork: recap.topSongs.first?.song.artwork, size: RecapStory.Size.summary, cornerRadius: 10)
                }
                column("Top Artists", recap.topArtists.prefix(5).map(\.name)) {
                    if let artist = recap.topArtists.first {
                        ArtworkView(artwork: artistPhoto ?? artist.topSongs.first?.artwork, size: RecapStory.Size.summary, circle: true)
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
                .shadow(color: .black.opacity(0.3), radius: 14, y: 8)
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
