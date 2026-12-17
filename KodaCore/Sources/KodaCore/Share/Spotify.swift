import Foundation

/// What a Spotify link names: a song, an album or a playlist.
///
/// Accepts open.spotify.com links in every shape Spotify's apps share them (with a
/// `/intl-xx/` prefix, an `/embed/` path, a `?si=` tag) and `spotify:` URIs.
public enum SpotifyLink: Hashable, Sendable {
    case track(id: String)
    case album(id: String)
    case playlist(id: String)

    public init?(_ url: URL) {
        let scheme = url.scheme?.lowercased()
        if scheme == "spotify" {
            // spotify:track:<id>
            self.init(parts: url.absoluteString.split(separator: ":").dropFirst().map(String.init))
            return
        }
        guard scheme == "https" || scheme == "http", url.host()?.lowercased() == "open.spotify.com" else { return nil }
        var parts = url.path().split(separator: "/").map(String.init)
        if parts.first?.hasPrefix("intl-") == true { parts.removeFirst() }
        if parts.first == "embed" { parts.removeFirst() }
        self.init(parts: parts)
    }

    private init?(parts: [String]) {
        guard parts.count >= 2, Self.isID(parts[1]) else { return nil }
        switch parts[0] {
        case "track": self = .track(id: parts[1])
        case "album": self = .album(id: parts[1])
        case "playlist": self = .playlist(id: parts[1])
        default: return nil
        }
    }

    /// The first Spotify link in shared text ("Listen to Cruel Summer on Spotify: https://…").
    public init?(text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: trimmed), let link = SpotifyLink(url) {
            self = link
            return
        }
        let pattern = #"(?:open\.spotify\.com/(?:intl-[a-zA-Z-]+/)?(?:embed/)?|spotify:)(track|album|playlist)[/:]([A-Za-z0-9]{22})"#
        guard let match = trimmed.firstMatch(of: try! Regex(pattern)),
              let kind = match.output[1].substring, let id = match.output[2].substring else { return nil }
        self.init(parts: [String(kind), String(id)])
    }

    /// A Spotify id: 22 letters and digits (base 62).
    private static func isID(_ id: String) -> Bool {
        id.count == 22 && id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) }
    }

    public var id: String {
        switch self {
        case .track(let id), .album(let id), .playlist(let id): id
        }
    }

    var kind: String {
        switch self {
        case .track: "track"
        case .album: "album"
        case .playlist: "playlist"
        }
    }

    /// The link as MusicBrainz keeps it, and as Spotify's own pages name it.
    public var url: URL { URL(string: "https://open.spotify.com/\(kind)/\(id)")! }

    /// Spotify's public embed page, the one a blog post showing the song or playlist loads.
    var embedURL: URL { URL(string: "https://open.spotify.com/embed/\(kind)/\(id)")! }

    /// A short link from Spotify's share menu (spotify.link, spotify.app.link), which leads to
    /// an open.spotify.com one.
    public static func isShortLink(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https" || url.scheme?.lowercased() == "http" else { return false }
        return ["spotify.link", "spotify.app.link"].contains(url.host()?.lowercased() ?? "")
    }

    /// Whether `url` is anything of Spotify's that Koda takes: a song, album or playlist link,
    /// or a short link that may lead to one.
    public static func handles(_ url: URL) -> Bool {
        SpotifyLink(url) != nil || isShortLink(url)
    }
}

/// A song as Spotify lists it: everything a link's page tells anyone, with no account.
public struct SpotifyTrack: Hashable, Sendable {
    /// Its Spotify id, when the page gave one (a podcast episode or a local file has none).
    public var id: String?
    public var title: String
    /// Each credited artist, whole: "Tyler, The Creator" is one.
    public var artists: [String]
    public var duration: TimeInterval?

    public init(id: String?, title: String, artists: [String], duration: TimeInterval?) {
        self.id = id
        self.title = title
        self.artists = artists
        self.duration = duration
    }

    public var artistLine: String { artists.joined(separator: ", ") }

    /// The track as a Koda song, for matching and showing; it has no YouTube id.
    var asSong: Song {
        Song(id: "", title: title, artistLine: artistLine, artists: artists.map { ArtistRef(id: nil, name: $0) }, duration: duration)
    }

    public var link: SpotifyLink? { id.map { .track(id: $0) } }
}

/// An album or playlist as Spotify's public page lists it.
public struct SpotifyCollection: Hashable, Sendable {
    public var link: SpotifyLink
    public var name: String
    /// The album's artist, or the playlist's owner.
    public var byline: String?
    public var artwork: Artwork?
    public var tracks: [SpotifyTrack]
    /// How many songs the playlist holds, when Spotify's web player said (`SpotifyWebList`).
    public var total: Int?

    /// The embed page lists no more than this many songs of a playlist and has no next page; the
    /// rest come from `SpotifyWebList`. [verified December 2026: 100, as Koda for
    /// Android found in October]
    public static let embedTrackLimit = 100

    /// Songs are missing from `tracks`, or may be: without a total, a playlist as long as the
    /// page's limit may have more.
    public var mayBeCut: Bool {
        guard case .playlist = link else { return false }
        if let total { return tracks.count < total }
        return tracks.count >= Self.embedTrackLimit
    }
}

/// Reading Spotify's public embed pages and MusicBrainz's answers about Spotify links. Nothing
/// here uses a Spotify account or key, or anything Spotify keeps behind one.
public enum SpotifyPages {
    /// The embed page's state, in its `__NEXT_DATA__` script: `props.pageProps.state`.
    /// [verified December 2026, anonymous]
    static func state(html: String) -> JSON? {
        let pattern = #"<script id="__NEXT_DATA__" type="application/json">(.*?)</script>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]),
              let match = regex.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
              let range = Range(match.range(at: 1), in: html),
              let json = try? JSON(data: Data(html[range].utf8)) else { return nil }
        let state = json["props"]["pageProps"]["state"]
        return state.isObject ? state : nil
    }

    /// What the page is about: the state's `data.entity`.
    static func entity(html: String) -> JSON? {
        guard let entity = state(html: html)?["data"]["entity"], entity.isObject else { return nil }
        return entity
    }

    /// A song's embed page: `title`, `artists` as `{name, uri}`, `duration` in milliseconds.
    static func track(_ entity: JSON) -> SpotifyTrack? {
        guard entity["type"].string ?? "track" == "track", let title = entity["title"].nonEmpty ?? entity["name"].nonEmpty else { return nil }
        let artists = entity["artists"].array.compactMap { $0["name"].nonEmpty }
        return SpotifyTrack(id: id(entity["uri"].string) ?? entity["id"].nonEmpty, title: title, artists: artists,
                            duration: seconds(entity["duration"]))
    }

    /// An album's or playlist's embed page: `name`, `subtitle` (the artist or the owner) and a
    /// `trackList` of `{uri, title, subtitle, duration, entityType}`, `subtitle` being the
    /// artists joined by a comma and a no-break space.
    static func collection(_ entity: JSON, link: SpotifyLink) -> SpotifyCollection? {
        let tracks = entity["trackList"].array.compactMap { item -> SpotifyTrack? in
            // A playlist can hold podcast episodes, which have no song to find.
            guard item["entityType"].string ?? "track" == "track", let title = item["title"].nonEmpty else { return nil }
            return SpotifyTrack(id: id(item["uri"].string), title: title, artists: artists(inSubtitle: item["subtitle"].string ?? ""),
                                duration: seconds(item["duration"]))
        }
        let name = entity["name"].nonEmpty ?? entity["title"].nonEmpty ?? ""
        guard !name.isEmpty || !tracks.isEmpty else { return nil }
        return SpotifyCollection(link: link, name: name, byline: entity["subtitle"].nonEmpty, artwork: artwork(entity), tracks: tracks)
    }

    /// The largest picture the page offers: a playlist's `coverArt`, else its `visualIdentity`.
    static func artwork(_ entity: JSON) -> Artwork? {
        let pictures = entity["coverArt"]["sources"].array + entity["visualIdentity"]["image"].array
        let best = pictures.max { ($0["maxWidth"].int ?? $0["width"].int ?? 0) < ($1["maxWidth"].int ?? $1["width"].int ?? 0) }
        guard let url = best?["url"].string.flatMap(URL.init(string:)), url.scheme == "https" else { return nil }
        let side = best?["maxWidth"].int ?? best?["width"].int ?? 0
        return Artwork(url: url, width: side, height: side)
    }

    /// Spotify joins a song's artists with ",\u{00A0}"; a name's own comma has a plain space
    /// after it, so splitting only there keeps "Tyler, The Creator" whole.
    static func artists(inSubtitle subtitle: String) -> [String] {
        subtitle.components(separatedBy: ",\u{00A0}").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    private static func id(_ uri: String?) -> String? {
        guard let uri, case .track(let id)? = SpotifyLink(text: uri) else { return nil }
        return id
    }

    private static func seconds(_ value: JSON) -> TimeInterval? {
        value.double.flatMap { $0 > 0 ? $0 / 1000 : nil }
    }

    // MARK: MusicBrainz

    /// MusicBrainz's entry for a Spotify link, with the recordings (or releases) it is on.
    static func musicBrainzLookup(_ link: SpotifyLink) -> URL? {
        let rels = if case .track = link { "recording-rels" } else { "release-rels" }
        return ServiceSearch.url("https://musicbrainz.org/ws/2/url", ["resource": link.url.absoluteString, "inc": rels, "fmt": "json"])
    }

    /// The recordings MusicBrainz says a Spotify song link plays.
    static func musicBrainzRecordings(_ json: JSON) -> [String] {
        json["relations"].array.compactMap { $0["target-type"].string == "recording" ? $0["recording"]["id"].string : nil }
    }

    static func musicBrainzReleases(_ json: JSON) -> [String] {
        json["relations"].array.compactMap { $0["target-type"].string == "release" ? $0["release"]["id"].string : nil }
    }

    static func musicBrainzRecording(id: String) -> URL? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        return URL(string: "https://musicbrainz.org/ws/2/recording/\(uuid.uuidString.lowercased())?inc=url-rels&fmt=json")
    }

    static func musicBrainzRelease(id: String) -> URL? {
        guard let uuid = UUID(uuidString: id) else { return nil }
        return URL(string: "https://musicbrainz.org/ws/2/release/\(uuid.uuidString.lowercased())?inc=url-rels&fmt=json")
    }

    /// The YouTube links MusicBrainz keeps on one recording: YouTube Music's own (the audio
    /// track) apart from youtube.com's (usually its music video).
    static func youTube(onRecording json: JSON) -> (music: [String], video: [String]) {
        var music: [String] = [], video: [String] = []
        for relation in json["relations"].array {
            guard let url = relation["url"]["resource"].string.flatMap(URL.init(string:)),
                  case .song(let videoId)? = YouTubeLink(url) else { continue }
            if url.host()?.lowercased() == "music.youtube.com" {
                if !music.contains(videoId) { music.append(videoId) }
            } else if !video.contains(videoId) {
                video.append(videoId)
            }
        }
        return (music, video)
    }

    /// The album's audio playlist (`OLAK5uy_…`) on YouTube Music, when MusicBrainz has it.
    static func youTubeAudioPlaylist(onRelease json: JSON) -> String? {
        for relation in json["relations"].array {
            guard let url = relation["url"]["resource"].string.flatMap(URL.init(string:)),
                  url.host()?.lowercased() == "music.youtube.com",
                  case .playlist(let id)? = YouTubeLink(url), id.hasPrefix("OLAK5uy_") else { continue }
            return id
        }
        return nil
    }

    /// The album an album's audio playlist belongs to: every song on its page says "Go to album"
    /// with the same `MPREb_` id. Nil unless there is exactly one.
    static func album(inAudioPlaylist root: JSON) -> String? {
        let ids = Set(root.strings("browseId").filter { $0.hasPrefix("MPREb_") })
        return ids.count == 1 ? ids.first : nil
    }

    // MARK: Matching on YouTube Music

    /// What to search YouTube Music for: the title and the first artist.
    public static func searchText(_ track: SpotifyTrack) -> String {
        SongQuery(track.asSong).searchText
    }

    /// The YouTube Music song that is this Spotify track: the same recording, by the same artist,
    /// at the same length (`SongMatching`, as the share sheet matches the other way). Nil when
    /// none can be told apart from a cover, a remix or another take.
    public static func bestSong(_ songs: [Song], for track: SpotifyTrack) -> Song? {
        let candidates = songs.compactMap { song -> SongCandidate? in
            guard let url = URL(string: "https://music.youtube.com/watch?v=\(song.id)") else { return nil }
            return SongCandidate(title: song.title, artist: song.artistLine, duration: song.duration, url: url)
        }
        guard let match = SongMatching.best(candidates, for: SongQuery(track.asSong)) else { return nil }
        return songs.first { "https://music.youtube.com/watch?v=\($0.id)" == match.url.absoluteString }
    }

    /// The YouTube Music album with the same name by the same artist; with several, YouTube's
    /// first. A remix album, a deluxe edition or a tribute has another name and isn't taken.
    public static func bestAlbum(_ albums: [AlbumSummary], named name: String, by artist: String?) -> AlbumSummary? {
        let core = SongMatching.comparable(name)
        guard !core.isEmpty, let artist, !artist.isEmpty else { return nil }
        let ours = artists(inSubtitle: artist).map(SongMatching.artist) + [SongMatching.artist(artist)]
        return albums.first { album in
            SongMatching.comparable(album.title) == core && SongMatching.sharesAnArtist(ours, album.artistLine)
        }
    }
}
