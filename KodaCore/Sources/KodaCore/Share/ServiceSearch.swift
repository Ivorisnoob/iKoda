import Foundation

/// The public searches the share sheet asks, and how their answers read. Every one is open to
/// anyone, with no account and no key: Deezer's API, Apple's iTunes Search, MusicBrainz (whose
/// recordings carry the links each service gave the same ISRC) and JioSaavn's web search.
/// The way of finding a song on each service and scoring the results follows I Don't Have
/// Spotify (github.com/sjdonado/idonthavespotify, MIT), with stricter matching.
public enum ServiceSearch {
    // MARK: Deezer

    static func deezerSearch(_ query: SongQuery) -> URL? {
        url("https://api.deezer.com/search/track", ["q": query.searchText, "limit": "10"])
    }

    static func deezerCandidates(_ json: JSON) -> [SongCandidate] {
        json["data"].array.compactMap { track in
            guard track["type"].string ?? "track" == "track", track["readable"].bool ?? true,
                  let title = track["title"].nonEmpty, let link = track["link"].string.flatMap(URL.init(string:)),
                  MusicService(songURL: link) == .deezer else { return nil }
            return SongCandidate(title: title, artist: track["artist"]["name"].string ?? "",
                                 duration: track["duration"].double, url: link, isrc: track["isrc"].nonEmpty)
        }
    }

    static func deezerTrack(id: String) -> URL? {
        guard !id.isEmpty, id.allSatisfy(\.isNumber) else { return nil }
        return URL(string: "https://api.deezer.com/track/\(id)")
    }

    /// The ISRC Deezer gives a track, when it's a well-formed one.
    static func deezerISRC(_ json: JSON) -> String? {
        json["isrc"].nonEmpty.flatMap(isrc)
    }

    // MARK: Apple Music, through the iTunes Search API

    static func appleSearch(_ query: SongQuery, country: String) -> URL? {
        url("https://itunes.apple.com/search",
            ["term": query.searchText, "media": "music", "entity": "song", "limit": "10", "country": storefront(country)])
    }

    static func appleCandidates(_ json: JSON) -> [SongCandidate] {
        json["results"].array.compactMap { song in
            guard song["kind"].string == "song", let title = song["trackName"].nonEmpty,
                  let link = song["trackViewUrl"].string.flatMap(URL.init(string:)).map(withoutTracking),
                  MusicService(songURL: link) == .appleMusic else { return nil }
            return SongCandidate(title: title, artist: song["artistName"].string ?? "",
                                 duration: song["trackTimeMillis"].double.map { $0 / 1000 }, url: link)
        }
    }

    /// iTunes Search tags its links for its affiliate program (`uo`); a shared link doesn't need it.
    static func withoutTracking(_ url: URL) -> URL {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return url }
        components.queryItems = components.queryItems?.filter { $0.name == "i" }
        if components.queryItems?.isEmpty == true { components.queryItems = nil }
        return components.url ?? url
    }

    /// A two-letter country Apple has a store in, else the US store.
    static func storefront(_ country: String) -> String {
        let code = country.lowercased()
        return code.count == 2 && code.allSatisfy { $0.isASCII && $0.isLetter } ? code : "us"
    }

    // MARK: JioSaavn

    static func jioSaavnSearch(_ query: SongQuery) -> URL? {
        url("https://www.jiosaavn.com/api.php",
            ["__call": "search.getResults", "_format": "json", "_marker": "0", "cc": "in", "p": "1", "n": "10", "q": query.searchText])
    }

    static func jioSaavnCandidates(_ json: JSON) -> [SongCandidate] {
        json["results"].array.compactMap { song in
            guard let title = (song["song"].nonEmpty ?? song["title"].nonEmpty),
                  let link = song["perma_url"].string.flatMap(URL.init(string:)),
                  MusicService(songURL: link) == .jioSaavn else { return nil }
            let artist = song["primary_artists"].nonEmpty ?? song["singers"].nonEmpty ?? song["music"].string ?? ""
            return SongCandidate(title: SongMatching.clean(title), artist: SongMatching.clean(artist),
                                 duration: song["duration"].double, url: link)
        }
    }

    /// JioSaavn is searched where it is used: South Asia.
    static func usesJioSaavn(country: String) -> Bool {
        ["in", "pk", "bd", "np", "lk", "bt", "mv"].contains(country.lowercased())
    }

    // MARK: MusicBrainz

    static func musicBrainz(isrc code: String) -> URL? {
        guard let code = isrc(code) else { return nil }
        return URL(string: "https://musicbrainz.org/ws/2/isrc/\(code)?inc=url-rels&fmt=json")
    }

    /// Each service's song page among the links MusicBrainz keeps for the recordings with this
    /// ISRC, the first of each in its order. Album, artist and playlist links are left out.
    static func musicBrainzLinks(_ json: JSON) -> [ServiceLink] {
        var found: [MusicService: ServiceLink] = [:]
        var order: [MusicService] = []
        for recording in json["recordings"].array {
            for relation in recording["relations"].array {
                guard let url = relation["url"]["resource"].string.flatMap(URL.init(string:)),
                      let service = MusicService(songURL: url), found[service] == nil else { continue }
                found[service] = ServiceLink(service: service, url: url)
                order.append(service)
            }
        }
        return order.compactMap { found[$0] }
    }

    /// An ISRC: two letters, three letters or digits, seven digits.
    static func isrc(_ value: String) -> String? {
        let code = value.uppercased().filter { $0 != "-" }
        guard code.count == 12, code.range(of: #"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$"#, options: .regularExpression) != nil else { return nil }
        return code
    }

    // MARK: Spotify, YouTube

    /// Spotify can't be searched without signing in to it, so where MusicBrainz has no link
    /// Koda offers a search for the song on Spotify instead, and says so.
    static func spotifySearch(_ query: SongQuery) -> URL? {
        guard let words = query.searchText.addingPercentEncoding(withAllowedCharacters: unreserved), !words.isEmpty else { return nil }
        return URL(string: "https://open.spotify.com/search/\(words)")
    }

    static func youTubeLinks(videoId: String) -> [ServiceLink] {
        guard !videoId.isEmpty, videoId.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }) else { return [] }
        return [
            URL(string: "https://music.youtube.com/watch?v=\(videoId)").map { ServiceLink(service: .youTubeMusic, url: $0) },
            URL(string: "https://www.youtube.com/watch?v=\(videoId)").map { ServiceLink(service: .youTube, url: $0) },
        ].compactMap { $0 }
    }

    // MARK: Building requests

    /// Only letters, digits and `-._~` go into a query as they are: `+`, `&`, `#`, quotes and
    /// every non-ASCII character are percent-encoded, so "C++", "AC/DC" or "夜に駆ける" reach the
    /// service as typed ("+" would otherwise read as a space).
    static let unreserved = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    static func url(_ base: String, _ parameters: KeyValuePairs<String, String>) -> URL? {
        let query = parameters.compactMap { name, value -> String? in
            guard let value = value.addingPercentEncoding(withAllowedCharacters: unreserved) else { return nil }
            return "\(name)=\(value)"
        }
        return URL(string: base + "?" + query.joined(separator: "&"))
    }
}
