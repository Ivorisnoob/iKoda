import Foundation

/// What makes a `Song` a podcast episode: it plays through the same player and queue, and
/// everything that is only for music (AutoMix, radio, lyrics, Recap, likes) leaves it alone.
public struct EpisodeInfo: Hashable, Codable, Sendable {
    /// The show's `MPSP…` page; nil when the response named the show without a link.
    public var showId: String?
    /// When it came out, as YouTube writes it: "Dec 21, 2026", or "1d ago" on a show's newest.
    public var published: String?

    public init(showId: String? = nil, published: String? = nil) {
        self.showId = showId
        self.published = published
    }
}

extension Song {
    public var isEpisode: Bool { episode != nil }

    /// The show an episode belongs to, enough to open its page; nil for a song.
    public var show: PodcastSummary? {
        guard let id = episode?.showId else { return nil }
        return PodcastSummary(id: id, title: artistLine)
    }
}

public struct PodcastSummary: Identifiable, Hashable, Codable, Sendable {
    /// The show's `MPSP…` browse id.
    public var id: String
    public var title: String
    /// Who makes it.
    public var author: String?
    public var artwork: Artwork?

    public init(id: String, title: String, author: String? = nil, artwork: Artwork? = nil) {
        self.id = id
        self.title = title
        self.author = author
        self.artwork = artwork
    }

    static let prefix = "MPSP"

    /// A show is an ordinary playlist under its page: the id its episodes, its link and
    /// saving it on an account go by.
    public var playlistId: String { String(id.trimmingPrefix(Self.prefix)) }

    public var link: URL { URL(string: "https://music.youtube.com/playlist?list=\(playlistId)")! }
}

public struct PodcastPage: Sendable {
    public var podcast: PodcastSummary
    public var description: String?
    /// Newest first for most shows, in the order YouTube Music lists them.
    public var episodes: [Song]
    /// What each episode is about, by its id, for the ones YouTube gave a text for.
    public var notes: [String: String]
    public var continuation: String?

    public init(podcast: PodcastSummary, description: String? = nil, episodes: [Song], notes: [String: String] = [:], continuation: String? = nil) {
        self.podcast = podcast
        self.description = description
        self.episodes = episodes
        self.notes = notes
        self.continuation = continuation
    }
}
