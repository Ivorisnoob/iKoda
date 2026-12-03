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
        static let fan: CGFloat = 170
        static let cover: CGFloat = 270
        static let artist: CGFloat = 250
        static let moment: CGFloat = 230
        static let sittingFan: CGFloat = 160
        static let row: CGFloat = 64
        static let odd: CGFloat = 72
        static let summary: CGFloat = 120
        /// Apple's still of the top artist, in pixels.
        static let appleStill = 900
    }

    /// The pictures `card` draws.
    func pictures(_ card: RecapCard, photo: (RecapArtist) -> Artwork?) -> [RecapPicture] {
        func at(_ size: CGFloat, _ artworks: [Artwork?]) -> [RecapPicture] {
            artworks.compactMap { $0.map { RecapPicture(artwork: $0, points: size) } }
        }
        switch card {
        case .opening: return at(Size.fan, recap.topSongs.prefix(4).map(\.song.artwork))
        case .topSong: return at(Size.cover, [recap.topSongs.first?.song.artwork])
        case .topSongs: return at(Size.row, recap.topSongs.prefix(5).map(\.song.artwork))
        case .topArtist: return at(Size.artist, [recap.topArtists.first.flatMap(photo)])
        case .topArtists: return at(Size.row, recap.topArtists.prefix(5).map(photo))
        case .topAlbum: return at(Size.cover, [Self.album(recap)?.artwork])
        case .cameBack: return at(Size.moment, [recap.cameBack?.song.song.artwork])
        case .sitting: return at(Size.sittingFan, recap.longSitting?.songs.prefix(4).map(\.artwork) ?? [])
        case .newArtist: return at(Size.moment, [recap.newArtist?.song.artwork])
        case .oddHour: return at(Size.odd, [recap.oddHour?.song.artwork])
        case .closing:
            let artist = recap.topArtists.first
            return at(Size.summary, [recap.topSongs.first?.song.artwork, artist.flatMap(photo) ?? artist?.topSongs.first?.artwork])
        case .minutes, .race, .hours, .calendar, .milestones: return []
        }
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
            for url in Set(downloadedNow) {
                group.addTask { await ImagePipeline.shared.warm(url) }
            }
        }
        await appleArtist(of: story, app: app, scale: scale)
    }

    /// One card, just before it shows: its pictures decoded and its colours read.
    static func card(_ card: RecapCard, of story: RecapStory, app: AppModel, scale: CGFloat) async {
        let recap = app.recap
        var pictures: [(URL, Int)] = []
        for picture in story.pictures(card, photo: { recap.photo(of: $0) }) {
            let pixels = Int((picture.points * scale).rounded(.up))
            pictures.append((picture.artwork.url(pixels: pixels), pixels))
        }
        let palettes = story.artworks(card).map { $0.url(pixels: PaletteModel.pixels) }
        await withTaskGroup(of: Void.self) { group in
            for (url, pixels) in pictures {
                group.addTask { _ = await ImagePipeline.shared.image(url, pixels: pixels) }
            }
            for url in palettes {
                group.addTask { _ = await ImagePipeline.shared.image(url, pixels: PaletteModel.pixels) }
            }
        }
        if card == .topArtist { await appleArtist(of: story, app: app, scale: scale) }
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

    /// The top artist's card shows Apple's portrait when there is one: asked for and its still
    /// decoded ahead (both are kept, so asking again is free).
    private static func appleArtist(of story: RecapStory, app: AppModel, scale: CGFloat) async {
        guard story.cards.contains(.topArtist), let artist = story.recap.topArtists.first, let id = artist.ref?.id else { return }
        let apple = await app.appleArtist(ArtistSummary(id: id, name: artist.name, artwork: app.recap.photo(of: artist)))
        guard let still = apple?.still(.square, pixels: RecapStory.Size.appleStill) else { return }
        let pixels = Int((RecapStory.Size.artist * scale).rounded(.up))
        _ = await ImagePipeline.shared.image(still.url(pixels: pixels), pixels: pixels)
    }
}
