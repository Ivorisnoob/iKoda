import Foundation

/// A place a friend might listen, for sharing a song in the app they use.
public enum MusicService: String, CaseIterable, Codable, Hashable, Sendable {
    case spotify, appleMusic, youTubeMusic, youTube, deezer, tidal, amazonMusic, soundCloud, jioSaavn, qobuz

    public var name: String {
        switch self {
        case .spotify: "Spotify"
        case .appleMusic: "Apple Music"
        case .youTubeMusic: "YouTube Music"
        case .youTube: "YouTube"
        case .deezer: "Deezer"
        case .tidal: "TIDAL"
        case .amazonMusic: "Amazon Music"
        case .soundCloud: "SoundCloud"
        case .jioSaavn: "JioSaavn"
        case .qobuz: "Qobuz"
        }
    }

    /// The service a link opens, read from its host and path, or nil for any other page.
    /// Only a song's own page counts: an album or artist link is never offered as the song.
    public init?(songURL url: URL) {
        guard url.scheme == "https", let host = url.host()?.lowercased() else { return nil }
        let path = url.path()
        // Each host is checked alone: a `where` after several patterns guards only the last.
        let service: MusicService? = switch host {
        case "open.spotify.com": path.hasPrefix("/track/") ? .spotify : nil
        case "music.apple.com", "geo.music.apple.com":
            path.contains("/song/") || (path.contains("/album/") && url.query()?.contains("i=") == true) ? .appleMusic : nil
        case "music.youtube.com": path == "/watch" ? .youTubeMusic : nil
        case "www.youtube.com", "youtube.com", "m.youtube.com": path == "/watch" ? .youTube : nil
        case "www.deezer.com", "deezer.com": path.contains("/track/") ? .deezer : nil
        case "tidal.com", "listen.tidal.com": path.hasPrefix("/track/") || path.hasPrefix("/browse/track/") ? .tidal : nil
        case "music.amazon.com": path.hasPrefix("/tracks/") ? .amazonMusic : nil
        case "soundcloud.com":
            // A track is /artist/track; /artist/sets and the like are lists.
            path.split(separator: "/").count == 2 && !["sets", "tracks", "albums", "likes", "reposts", "popular-tracks"]
                .contains(path.split(separator: "/")[1].lowercased()) ? .soundCloud : nil
        case "www.jiosaavn.com", "jiosaavn.com": path.hasPrefix("/song/") ? .jioSaavn : nil
        case "open.qobuz.com": path.hasPrefix("/track/") ? .qobuz : nil
        default: nil
        }
        guard let service else { return nil }
        self = service
    }
}

/// One way to hear the song: the song's own page on a service, or, where the service can't be
/// searched without signing in, a search for it there.
public struct ServiceLink: Hashable, Sendable {
    public var service: MusicService
    public var url: URL
    /// A search on the service rather than the song itself: offered only where Koda has no
    /// way to look the song up, and always said so.
    public var isSearch: Bool

    public init(service: MusicService, url: URL, isSearch: Bool = false) {
        self.service = service
        self.url = url
        self.isSearch = isSearch
    }
}
