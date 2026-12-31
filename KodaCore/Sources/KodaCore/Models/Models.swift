import Foundation

/// An image as InnerTube serves it, with the size it was served at.
public struct Artwork: Hashable, Codable, Sendable {
    public var url: URL
    public var width: Int
    public var height: Int

    public init(url: URL, width: Int = 0, height: Int = 0) {
        self.url = url
        self.width = width
        self.height = height
    }

    /// A video frame (16:9) rather than square cover art; drawn cropped to a square.
    public var isLandscape: Bool { width > 0 && height > 0 && Double(width) / Double(height) > 1.2 }

    /// The same image asked for at `pixels` on its longest side.
    ///
    /// Only Google's image hosts take a size, and the size directive lives
    /// after the last `=`: the opaque token before it can itself contain
    /// `s<digits>`, so rewriting the whole URL corrupts it into a 404.
    public func url(pixels: Int) -> URL {
        let string = url.absoluteString
        guard string.contains("googleusercontent.com") || string.contains("ggpht.com"),
              let separator = string.lastIndex(of: "=") else { return url }
        let head = string[..<separator]
        var directives = String(string[separator...])
        directives = directives.replacingOccurrences(of: #"w\d+-h\d+"#, with: "w\(pixels)-h\(pixels)", options: .regularExpression)
        directives = directives.replacingOccurrences(of: #"(?<![a-z])s\d+"#, with: "s\(pixels)", options: .regularExpression)
        return URL(string: head + directives) ?? url
    }
}

public struct ArtistRef: Hashable, Codable, Sendable {
    /// A `UC…` channel id; nil when the response named the artist without a link.
    public var id: String?
    public var name: String

    public init(id: String?, name: String) {
        self.id = id
        self.name = name
    }
}

public struct AlbumRef: Hashable, Codable, Sendable {
    /// An `MPRE…` browse id.
    public var id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }
}

public struct Song: Identifiable, Hashable, Codable, Sendable {
    /// The YouTube video id.
    public var id: String
    public var title: String
    /// The byline as YouTube wrote it ("A, B & C"), including artists it did not link.
    public var artistLine: String
    /// The artists YouTube linked, for navigation.
    public var artists: [ArtistRef]
    public var album: AlbumRef?
    public var duration: TimeInterval?
    public var artwork: Artwork?
    /// A music video or upload rather than the audio track itself.
    public var isVideo: Bool
    public var year: Int?
    /// Set for a podcast episode, whose `artistLine` is then the show; nil for a song.
    public var episode: EpisodeInfo?

    public init(
        id: String, title: String, artistLine: String, artists: [ArtistRef] = [], album: AlbumRef? = nil,
        duration: TimeInterval? = nil, artwork: Artwork? = nil, isVideo: Bool = false, year: Int? = nil,
        episode: EpisodeInfo? = nil
    ) {
        self.id = id
        self.title = title
        self.artistLine = artistLine
        self.artists = artists
        self.album = album
        self.duration = duration
        self.artwork = artwork
        self.isVideo = isVideo
        self.year = year
        self.episode = episode
    }
}

public enum ReleaseKind: String, Codable, Sendable, CaseIterable {
    case album = "Album", ep = "EP", single = "Single"
}

public struct AlbumSummary: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var title: String
    public var artistLine: String
    public var artists: [ArtistRef]
    public var year: Int?
    public var kind: ReleaseKind?
    public var artwork: Artwork?

    public init(id: String, title: String, artistLine: String, artists: [ArtistRef] = [], year: Int? = nil, kind: ReleaseKind? = nil, artwork: Artwork? = nil) {
        self.id = id
        self.title = title
        self.artistLine = artistLine
        self.artists = artists
        self.year = year
        self.kind = kind
        self.artwork = artwork
    }
}

public struct ArtistSummary: Identifiable, Hashable, Codable, Sendable {
    public var id: String
    public var name: String
    /// "238M monthly audience", "2.29M subscribers".
    public var subtitle: String?
    public var artwork: Artwork?

    public init(id: String, name: String, subtitle: String? = nil, artwork: Artwork? = nil) {
        self.id = id
        self.name = name
        self.subtitle = subtitle
        self.artwork = artwork
    }
}

public struct PlaylistSummary: Identifiable, Hashable, Codable, Sendable {
    /// The playlist id without the `VL` browse prefix.
    public var id: String
    public var title: String
    public var subtitle: String?
    public var artwork: Artwork?

    public init(id: String, title: String, subtitle: String? = nil, artwork: Artwork? = nil) {
        self.id = id
        self.title = title
        self.subtitle = subtitle
        self.artwork = artwork
    }
}

public enum MusicItem: Identifiable, Hashable, Codable, Sendable {
    case song(Song)
    case album(AlbumSummary)
    case artist(ArtistSummary)
    case playlist(PlaylistSummary)
    case podcast(PodcastSummary)

    public var id: String {
        switch self {
        case .song(let s): "s:" + s.id
        case .album(let a): "a:" + a.id
        case .artist(let a): "r:" + a.id
        case .playlist(let p): "p:" + p.id
        case .podcast(let p): "c:" + p.id
        }
    }

    public var title: String {
        switch self {
        case .song(let s): s.title
        case .album(let a): a.title
        case .artist(let a): a.name
        case .playlist(let p): p.title
        case .podcast(let p): p.title
        }
    }

    public var artwork: Artwork? {
        switch self {
        case .song(let s): s.artwork
        case .album(let a): a.artwork
        case .artist(let a): a.artwork
        case .playlist(let p): p.artwork
        case .podcast(let p): p.artwork
        }
    }
}

public struct Shelf: Identifiable, Hashable, Codable, Sendable {
    public var id: String { title + ":" + (items.first?.id ?? "") }
    public var title: String
    /// The small line YouTube puts above some titles ("FOR FEELING GOOD").
    public var strapline: String?
    public var items: [MusicItem]
    /// The whole list, when YouTube says the shelf is only the start of one.
    public var more: ShelfMore?
    /// Whose page the shelf is from. Its cards then show years, not the name they all share.
    public var artist: String?

    public init(title: String, strapline: String? = nil, items: [MusicItem], more: ShelfMore? = nil, artist: String? = nil) {
        self.title = title
        self.strapline = strapline
        self.items = items
        self.more = more
        self.artist = artist
    }
}

/// Where a shelf's "More" leads on YouTube Music. A shelf comes with its first ten or twenty
/// cards; the rest are behind this.
public struct ShelfMore: Hashable, Codable, Sendable {
    public var browseId: String
    public var params: String?

    public init(browseId: String, params: String? = nil) {
        self.browseId = browseId
        self.params = params
    }

    /// The playlist it opens, when the whole list is one: an artist's music videos, Trending.
    public var playlistId: String? { browseId.hasPrefix("VL") ? String(browseId.dropFirst(2)) : nil }
}

/// A mood or genre chip; browsing it opens a page of shelves.
public struct Mood: Identifiable, Hashable, Codable, Sendable {
    public var id: String { browseId + (params ?? "") }
    public var title: String
    public var browseId: String
    public var params: String?

    public init(title: String, browseId: String, params: String?) {
        self.title = title
        self.browseId = browseId
        self.params = params
    }
}

public struct ShelfPage: Sendable {
    public var shelves: [Shelf]
    public var moods: [Mood]
    /// The songs of the page's first shelf of song rows: signed in, the account's Quick picks on
    /// YouTube Music's Home, which is what Koda for Android takes for its own.
    public var quickPicks: [Song]
    /// The token for the shelves after these; nil at the end of the page.
    public var continuation: String?

    public init(shelves: [Shelf], moods: [Mood], quickPicks: [Song] = [], continuation: String? = nil) {
        self.shelves = shelves
        self.moods = moods
        self.quickPicks = quickPicks
        self.continuation = continuation
    }

    /// The next page of the same list: its shelves after these, Quick picks from the first that has them.
    public mutating func append(_ next: ShelfPage) {
        shelves += next.shelves
        if moods.isEmpty { moods = next.moods }
        if quickPicks.isEmpty { quickPicks = next.quickPicks }
    }

    /// Every shelf but Quick picks: signed in, the account's own (Listen again, mixes, albums
    /// for you), which Koda's Home shows after its Quick picks.
    public var shelvesBesideQuickPicks: [Shelf] {
        let picks = Set(quickPicks.map(\.id))
        return shelves.filter { shelf in
            guard !picks.isEmpty else { return true }
            let songs = shelf.items.compactMap { item -> String? in
                if case .song(let song) = item { return song.id }
                return nil
            }
            return songs.count < shelf.items.count || !picks.isSubset(of: Set(songs))
        }
    }

    /// Every artist on the page, in shelf order, each once: a chart's "Top artists".
    public var artists: [ArtistSummary] {
        var seen = Set<String>()
        return shelves.flatMap(\.items).compactMap { item in
            guard case .artist(let artist) = item, seen.insert(artist.id).inserted else { return nil }
            return artist
        }
    }

    /// Every song on the page, in shelf order, each once; podcast episodes aren't songs.
    public var songs: [Song] {
        var seen = Set<String>()
        return shelves.flatMap(\.items).compactMap { item in
            guard case .song(let song) = item, !song.isEpisode, !song.title.trimmingCharacters(in: .whitespaces).isEmpty,
                  seen.insert(song.id).inserted else { return nil }
            return song
        }
    }
}

public struct AlbumPage: Sendable {
    public var album: AlbumSummary
    public var description: String?
    /// "14 songs • 56 minutes".
    public var detailLine: String?
    public var songs: [Song]
    public var otherVersions: [AlbumSummary]
    /// The album's `OLAK5uy_…` audio playlist.
    public var audioPlaylistId: String?
}

public struct ArtistPage: Sendable {
    public var artist: ArtistSummary
    public var description: String?
    public var banner: Artwork?
    public var topSongs: [Song]
    /// The playlist behind the Top songs shelf's "See all".
    public var allSongsPlaylistId: String?
    public var albums: [AlbumSummary]
    public var singles: [AlbumSummary]
    public var featuredOn: [PlaylistSummary]
    public var similar: [ArtistSummary]
    /// "40.2M", from the header's subscribe button.
    public var subscribers: String? = nil
    /// Their music videos, and live performances, as YouTube's shelves list them (16:9 frames).
    public var videos: [Song] = []
    public var livePerformances: [Song] = []
    /// Playlists the artist's channel made.
    public var playlists: [PlaylistSummary] = []
    /// The whole list behind each shelf YouTube cut short: it sends ten of each.
    public var more: [Section: ShelfMore] = [:]

    /// The page's shelves, by the title Koda gives them.
    public enum Section: String, Hashable, Sendable, CaseIterable {
        case albums = "Albums"
        case singles = "Singles & EPs"
        case videos = "Videos"
        case livePerformances = "Live performances"
        case playlists = "Playlists"
        case featuredOn = "Featured on"
        case similar = "Fans also like"
    }

    /// A section as a shelf, which carries what See All needs to show all of it.
    public func shelf(_ section: Section) -> Shelf {
        let items: [MusicItem] = switch section {
        case .albums: albums.map(MusicItem.album)
        case .singles: singles.map(MusicItem.album)
        case .videos: videos.map(MusicItem.song)
        case .livePerformances: livePerformances.map(MusicItem.song)
        case .playlists: playlists.map(MusicItem.playlist)
        case .featuredOn: featuredOn.map(MusicItem.playlist)
        case .similar: similar.map(MusicItem.artist)
        }
        return Shelf(title: section.rawValue, strapline: artist.name, items: items, more: more[section], artist: artist.name)
    }
}

public struct PlaylistPage: Sendable {
    public var playlist: PlaylistSummary
    public var author: String?
    public var detailLine: String?
    public var description: String?
    public var songs: [Song]
    public var continuation: String?
    /// Whether the signed-in account owns it: YouTube Music wraps the header of a playlist
    /// the account can rename and delete in `musicEditablePlaylistDetailHeaderRenderer`.
    /// Never true signed out.
    public var isEditable: Bool = false
    /// Each row's own id in the playlist (`playlistSetVideoId`), beside `songs`. Edits name
    /// rows by it, since a song can be in a playlist twice; nil where YouTube gave none.
    public var setVideoIds: [String?] = []
}

public struct SearchResults: Sendable {
    /// The card YouTube puts first, usually an artist or album.
    public var top: MusicItem?
    /// Songs the top card offers alongside it.
    public var topSongs: [Song]
    public var songs: [Song]
    public var albums: [AlbumSummary]
    public var artists: [ArtistSummary]
    public var playlists: [PlaylistSummary]
    public var videos: [Song]
    /// Podcasts, and their episodes.
    public var podcasts: [PodcastSummary] = []
    public var episodes: [Song] = []

    public var isEmpty: Bool {
        top == nil && songs.isEmpty && albums.isEmpty && artists.isEmpty && playlists.isEmpty && videos.isEmpty
            && podcasts.isEmpty && episodes.isEmpty
    }

    public static let empty = SearchResults(top: nil, topSongs: [], songs: [], albums: [], artists: [], playlists: [], videos: [])
}

public enum SearchFilter: String, CaseIterable, Sendable, Identifiable {
    case all, songs, albums, artists, playlists, podcasts, episodes

    public var id: String { rawValue }

    /// The `params` the YouTube Music search chips send. [verified October 2026]
    var params: String? {
        switch self {
        case .all: nil
        case .songs: "EgWKAQIIAWoSEAUQCRADEAoQBBAQEBUQDhAR"
        case .albums: "EgWKAQIYAWoSEAUQCRADEAoQBBAQEBUQDhAR"
        case .artists: "EgWKAQIgAWoSEAUQCRADEAoQBBAQEBUQDhAR"
        case .playlists: "EgeKAQQoADgBahIQBRAJEAMQChAEEBAQFRAOEBE%3D"
        case .podcasts: "EgWKAQJQAWoSEAUQCRADEAoQBBAQEBUQDhAR"
        case .episodes: "EgWKAQJIAWoSEAUQCRADEAoQBBAQEBUQDhAR"
        }
    }
}
