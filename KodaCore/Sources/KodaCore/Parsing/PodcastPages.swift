import Foundation

// A podcast is two pages of the same playlist. `MPSP…` has what the show is and its newest
// episodes as cards (what each is about, "1d ago", "2 hr 37 min"); `VL…` has every episode as a
// row, a hundred at a time, with exact lengths and dates. [shapes verified December 2026 against
// Koda for Android's captures]

extension Pages {
    /// A show from its own page, its playlist, or whichever of the two answered.
    static func podcast(show: JSON?, list: JSON?, id: String) -> PodcastPage? {
        let cards = show.map(episodes(cards:)) ?? []
        let rows = list.map(playlistSongs(_:)) ?? []
        let named = [show, list].compactMap { $0?.first("musicResponsiveHeaderRenderer") }.filter { !$0["title"].text.isEmpty }
        guard let header = named.first else { return nil }
        let title = header["title"].text
        func first(_ read: (JSON) -> String?) -> String? { named.lazy.compactMap(read).first }
        let podcast = PodcastSummary(
            id: id, title: title,
            author: first { Rows.plainText($0["straplineTextOne"].runs).nonEmptyString },
            artwork: named.lazy.compactMap { $0["thumbnail"].bestThumbnail }.first)

        // Most playlists of a show run newest first, as its page does; then the rows are the
        // whole list. One kept the other way round (oldest first) would open the show on its
        // first episodes, so there the page's cards lead.
        let agree = zip(cards, rows).allSatisfy { $0.song.id == $1.id } || cards.isEmpty
        var notes: [String: String] = [:]
        for card in cards { notes[card.song.id] = card.notes }
        let known = Dictionary(rows.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        var songs: [Song]
        var continuation: String?
        if agree, !rows.isEmpty {
            let covers = Dictionary(cards.map { ($0.song.id, $0.song.artwork) }, uniquingKeysWith: { first, _ in first })
            songs = rows.map { row in
                var row = row
                row.artwork = row.artwork ?? covers[row.id] ?? nil
                return row
            }
            continuation = list.flatMap(playlistContinuation)
        } else {
            // A card with its row's exact length and date where the first rows have it.
            songs = cards.map { known[$0.song.id] ?? $0.song }
            continuation = show.flatMap(podcastContinuation)
            if continuation == nil {
                let shown = Set(songs.map(\.id))
                songs += rows.filter { !shown.contains($0.id) }
                continuation = list.flatMap(playlistContinuation)
            }
        }
        return PodcastPage(podcast: podcast,
                           description: first { $0.first("musicDescriptionShelfRenderer")["description"].text.nonEmptyString },
                           episodes: dedupe(songs.map { $0.from(podcast) }), notes: notes, continuation: continuation)
    }

    /// The next page of a show's episodes, whichever of the two lists it continues.
    static func podcastMore(_ root: JSON, of podcast: PodcastSummary) -> (episodes: [Song], notes: [String: String], continuation: String?) {
        let cards = episodes(cards: root)
        let songs = cards.map(\.song) + playlistSongs(root)
        var notes: [String: String] = [:]
        for card in cards { notes[card.song.id] = card.notes }
        return (dedupe(songs.map { $0.from(podcast) }), notes, podcastContinuation(root) ?? playlistContinuation(root))
    }

    static func episodes(cards root: JSON) -> [(song: Song, notes: String?)] {
        root.objects("musicMultiRowListItemRenderer").compactMap(Rows.episode(multiRow:))
    }

    private static func podcastContinuation(_ root: JSON) -> String? {
        for scope in root.objects("musicShelfRenderer") + root.objects("musicShelfContinuation") {
            if let token = scope.objects("nextContinuationData").first?["continuation"].nonEmpty { return token }
            if let token = scope.objects("continuationItemRenderer").lazy
                .compactMap({ $0["continuationEndpoint"]["continuationCommand"]["token"].nonEmpty }).first { return token }
        }
        return nil
    }

    /// A page of shelves with only its podcasts and episodes: Explore's, and the Podcasts page's.
    static func podcastShelves(_ page: ShelfPage) -> [Shelf] {
        page.shelves.compactMap { shelf in
            var shelf = shelf
            shelf.items = shelf.items.filter { item in
                switch item {
                case .podcast: true
                case .song(let song): song.isEpisode
                default: false
                }
            }
            return shelf.items.isEmpty ? nil : shelf
        }
    }
}

private extension Song {
    /// An episode of `podcast`, named by it. A show's playlist holds nothing but episodes, so a
    /// row that doesn't say what it is counts as one too.
    func from(_ podcast: PodcastSummary) -> Song {
        var song = self
        var info = episode ?? EpisodeInfo()
        info.showId = podcast.id
        song.episode = info
        song.artistLine = podcast.title
        song.artists = []
        song.album = nil
        song.isVideo = false
        return song
    }
}
