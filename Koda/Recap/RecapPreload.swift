import KodaCore
import SwiftUI

/// A picture a story card draws, at the size it draws it.
struct RecapPicture: Hashable {
    let artwork: Artwork
    let points: CGFloat
}

extension RecapStory {
    /// The sizes the cards draw their pictures at: one place, so what is fetched ahead is exactly
    /// what the cards ask for (an image is cached per size, and a cover's address names its size).
    enum Size {
        /// The travelling cover, at any size it is shown.
        static let hero: CGFloat = 280
        /// The travelling cover while it is small and rides through many covers a second.
        static let heroSmall: CGFloat = 64
        static let row: CGFloat = 58
        static let passed: CGFloat = 40
        static let regular: CGFloat = 130
        static let avatar: CGFloat = 32
        static let label: CGFloat = 90
        static let ghost: CGFloat = 130
        static let badge: CGFloat = 44
        static let summary: CGFloat = 120
        /// Apple's still of the top artist, in pixels.
        static let appleStill = 900
    }

    /// The pictures `card` draws, decoded ahead so they show from its first frame.
    func pictures(_ card: RecapCard, photo: (RecapArtist) -> Artwork?) -> [RecapPicture] {
        func at(_ size: CGFloat, _ artworks: [Artwork?]) -> [RecapPicture] {
            artworks.compactMap { $0.map { RecapPicture(artwork: $0, points: size) } }
        }
        let top = recap.topSongs.first?.song.artwork
        let topArtist = recap.topArtists.first.flatMap(photo)
        switch card {
        case .opening:
            return at(Size.hero, Self.openingCovers(recap))
        case .minutes:
            let days = recap.days
            let busiest = days.indices.max { days[$0].heard < days[$1].heard }
            let riding = Self.ridingDays(days.count) + (busiest.map { [$0] } ?? [])
            return at(Size.heroSmall, riding.map { Self.song(near: $0, in: days)?.artwork })
        case .topSong, .pressing:
            return at(Size.hero, [top])
        case .topSongs:
            return at(Size.hero, [top]) + at(Size.row, recap.topSongs.dropFirst().prefix(4).map(\.song.artwork))
        case .race:
            return at(Size.hero, [recap.race?.leader.song.artwork]) + at(Size.passed, [recap.race?.passed.song.artwork])
        case .topArtist:
            return at(Size.hero, [topArtist])
        case .topArtists:
            return at(Size.hero, [topArtist]) + at(Size.regular, recap.topArtists.dropFirst().prefix(4).map(photo))
        case .ridge:
            return at(Size.hero, [topArtist]) + at(Size.avatar, ridgeArtists.dropFirst().map(photo))
        case .topAlbum:
            let album = Self.album(recap)?.artwork
            return at(Size.hero, [album]) + at(Size.label, [album])
        case .hours:
            return at(Size.hero, [recap.hours.bandSong?.artwork ?? top])
        case .calendar:
            return at(Size.heroSmall, [recap.days.max { $0.heard < $1.heard }?.song?.artwork])
        case .cameBack:
            let cover = recap.cameBack?.song.song.artwork
            return at(Size.hero, [cover]) + at(Size.ghost, [cover])
        case .sitting:
            var seen = Set<Artwork>()
            let covers = sitting.compactMap(\.song.artwork).filter { seen.insert($0).inserted }
            return at(Size.heroSmall, Array(covers.prefix(40)))
        case .newArtist:
            return at(Size.hero, [newArtistEntry.flatMap(photo) ?? recap.newArtist?.song.artwork])
        case .oddHour:
            return at(Size.hero, [recap.oddHour?.song.artwork])
        case .milestones:
            return at(Size.badge, recap.milestones.suffix(5).map { $0.song?.artwork })
        case .closing:
            return at(Size.hero, [top]) + at(Size.summary, [topArtist ?? recap.topArtists.first?.topSongs.first?.artwork])
        }
    }

    /// Pictures a card may show that aren't worth holding in memory ahead: downloaded only. A
    /// finger can take the calendar's cover to any day.
    func reachable(_ card: RecapCard) -> [RecapPicture] {
        guard card == .calendar else { return [] }
        var seen = Set<Artwork>()
        return recap.days.compactMap(\.song?.artwork)
            .filter { seen.insert($0).inserted }
            .map { RecapPicture(artwork: $0, points: Size.heroSmall) }
    }
}

/// Fetching a story's pictures and first song before they're wanted, so its cards open whole
/// instead of filling in. Started where a story can be opened from (Recap's page, Home's card),
/// and card by card ahead of the story itself.
@MainActor
enum RecapPreload {
    /// The whole story: the first `ready` cards' pictures decoded at their size, so they show
    /// from the first frame; the rest downloaded only, so they draw from disk without holding
    /// memory; every card's colours; the top artist's Apple portrait; the first song's stream.
    static func story(_ story: RecapStory, app: AppModel, scale: CGFloat, ready: Int = 2) async {
        let recap = app.recap
        let photo = { (artist: RecapArtist) in recap.photo(of: artist) }
        let music = app.music
        let firstSong = story.cards.first.flatMap(story.song)?.id
        var decoded: [(URL, Int)] = []
        var downloaded: [URL] = []
        var palettes: [URL] = []
        for (index, card) in story.cards.enumerated() {
            for picture in story.pictures(card, photo: photo) {
                let pixels = Int((picture.points * scale).rounded(.up))
                let url = picture.artwork.url(pixels: pixels)
                if index < ready { decoded.append((url, pixels)) } else { downloaded.append(url) }
            }
            palettes += story.artworks(card).map { $0.url(pixels: PaletteModel.pixels) }
        }
        // The songs the drawings are coloured by, the ones seen first.
        let songColors = story.coloredSongs.prefix(60).compactMap { $0.artwork?.url(pixels: PaletteModel.pixels) }
        let decodedNow = decoded, downloadedNow = downloaded, palettesNow = palettes
        await withTaskGroup(of: Void.self) { group in
            if let firstSong {
                group.addTask { _ = try? await music.stream(for: firstSong) }
            }
            for (url, pixels) in decodedNow {
                group.addTask { _ = await ImagePipeline.shared.image(url, pixels: pixels) }
            }
            for url in Set(palettesNow) {
                group.addTask { _ = await ImagePipeline.shared.image(url, pixels: PaletteModel.pixels) }
            }
            for url in Set(downloadedNow).union(songColors) {
                group.addTask { await ImagePipeline.shared.warm(url) }
            }
        }
        _ = await appleArtist(of: story, app: app, scale: scale)
    }

    /// One card, just before it shows: its pictures decoded and its colours read.
    static func card(_ card: RecapCard, of story: RecapStory, app: AppModel, scale: CGFloat) async {
        let recap = app.recap
        var pictures: [(URL, Int)] = []
        for picture in story.pictures(card, photo: { recap.photo(of: $0) }) {
            let pixels = Int((picture.points * scale).rounded(.up))
            pictures.append((picture.artwork.url(pixels: pixels), pixels))
        }
        let reachable = story.reachable(card).map { $0.artwork.url(pixels: Int(($0.points * scale).rounded(.up))) }
        let palettes = story.artworks(card).map { $0.url(pixels: PaletteModel.pixels) }
        await withTaskGroup(of: Void.self) { group in
            for (url, pixels) in pictures {
                group.addTask { _ = await ImagePipeline.shared.image(url, pixels: pixels) }
            }
            for url in palettes {
                group.addTask { _ = await ImagePipeline.shared.image(url, pixels: PaletteModel.pixels) }
            }
            for url in Set(reachable) {
                group.addTask { await ImagePipeline.shared.warm(url) }
            }
        }
        if [.topArtist, .topArtists, .ridge].contains(card) { _ = await appleArtist(of: story, app: app, scale: scale) }
    }

    /// How long a story waits for its first card's pictures and song before opening anyway.
    static let openingLimit: Duration = .milliseconds(1500)

    /// The first card, waited for at most `limit`: the story opens whole, or soon anyway. What
    /// isn't in by then carries on loading and fades in.
    static func opening(of story: RecapStory, app: AppModel, scale: CGFloat, limit: Duration = openingLimit) async {
        guard let first = story.cards.first else { return }
        let flag = Flag()
        Task {
            await card(first, of: story, app: app, scale: scale)
            flag.isDone = true
        }
        let clock = ContinuousClock()
        let deadline = clock.now + limit
        while !flag.isDone, clock.now < deadline, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    private final class Flag {
        var isDone = false
    }

    /// The top artist as Apple has them, when there is a card for them: asked for and the still
    /// decoded at the travelling cover's size (both are kept, so asking again is free).
    static func appleArtist(of story: RecapStory, app: AppModel, scale: CGFloat) async -> AppleArtist? {
        guard story.cards.contains(.topArtist), let artist = story.recap.topArtists.first, let id = artist.ref?.id else { return nil }
        let apple = await app.appleArtist(ArtistSummary(id: id, name: artist.name, artwork: app.recap.photo(of: artist)))
        guard let still = apple?.still(.square, pixels: RecapStory.Size.appleStill) else { return apple }
        let pixels = Int((RecapStory.Size.hero * scale).rounded(.up))
        _ = await ImagePipeline.shared.image(still.url(pixels: pixels), pixels: pixels)
        return apple
    }
}
