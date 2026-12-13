import Foundation

/// A Spotify app's Client ID and Secret, from the developer dashboard. Koda has none of its own:
/// a build gets one only when whoever builds it supplies theirs (CI fills them from repository
/// secrets). Without one, playlists stop where the embed page stops.
public struct SpotifyCredentials: Sendable, Equatable {
    public let clientID: String
    public let clientSecret: String

    /// Nil when either half is missing: an empty value, or a build setting that was never filled
    /// in and reached the app as its own `$(NAME)`.
    public init?(clientID: String?, clientSecret: String?) {
        func usable(_ value: String?) -> String? {
            guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty,
                  !value.hasPrefix("$(") else { return nil }
            return value
        }
        guard let id = usable(clientID), let secret = usable(clientSecret) else { return nil }
        self.clientID = id
        self.clientSecret = secret
    }
}

public enum SpotifyAPIError: Error, Sendable, Equatable {
    /// Spotify answered with this status (401 a key it refuses, 403 an app not allowed to read
    /// this, 404 a playlist it won't show, such as Spotify's own editorial ones).
    case status(Int)
    case unreadable
}

/// Spotify's Web API, signed as the app alone (client credentials: no listener's account), for
/// the one thing the embed page can't give: a long playlist's songs past its first 100.
actor SpotifyAPI {
    private let credentials: SpotifyCredentials
    private let session: URLSession
    private var token: (value: String, expires: ContinuousClock.Instant)?

    /// A playlist holds at most 10,000 songs, 100 a page; this stops a page that points at itself.
    static let pageLimit = 100

    init(credentials: SpotifyCredentials, session: URLSession) {
        self.credentials = credentials
        self.session = session
    }

    /// Every song of a playlist, in order, read a page at a time. Throws if any page fails, so a
    /// half-read playlist is never mistaken for a whole one.
    func playlistTracks(id: String, market: String = SpotifyAPI.market()) async throws -> [SpotifyTrack] {
        var tracks: [SpotifyTrack] = []
        // The February 2026 API names the list `items`; `tracks` is the older name, asked only if
        // `items` is refused on the first page.
        var paths = ["items", "tracks"]
        var next: URL? = Self.playlistURL(id: id, path: paths.removeFirst(), market: market)
        var pages = 0
        while let url = next, pages < Self.pageLimit {
            let json: JSON
            do {
                json = try await get(url)
            } catch SpotifyAPIError.status(let status) where pages == 0 && status != 401 && !paths.isEmpty {
                next = Self.playlistURL(id: id, path: paths.removeFirst(), market: market)
                continue
            }
            let page = SpotifyAPIPages.playlistPage(json)
            tracks += page.tracks
            next = page.next
            pages += 1
        }
        return tracks
    }

    /// A GET signed with the app's token; a token Spotify no longer takes (401) is renewed once,
    /// and a 429 waits as long as Spotify asks, up to half a minute, once.
    private func get(_ url: URL) async throws -> JSON {
        var renewed = false, waited = false
        while true {
            var request = URLRequest(url: url)
            request.setValue("Bearer \(try await accessToken())", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            let (data, response) = try await session.data(for: request)
            let http = response as? HTTPURLResponse
            switch http?.statusCode ?? 0 {
            case 200:
                guard let json = try? JSON(data: data), json.isObject else { throw SpotifyAPIError.unreadable }
                return json
            case 401 where !renewed:
                renewed = true
                token = nil
            case 429 where !waited:
                waited = true
                let seconds = min(Double(http?.value(forHTTPHeaderField: "Retry-After") ?? "") ?? 2, 30)
                try await Task.sleep(for: .seconds(seconds))
            case let status:
                throw SpotifyAPIError.status(status)
            }
        }
    }

    private func accessToken() async throws -> String {
        if let token, token.expires > ContinuousClock.now { return token.value }
        let (data, response) = try await session.data(for: Self.tokenRequest(credentials))
        guard let status = (response as? HTTPURLResponse)?.statusCode else { throw SpotifyAPIError.unreadable }
        guard status == 200 else { throw SpotifyAPIError.status(status) }
        guard let json = try? JSON(data: data), let answer = SpotifyAPIPages.token(json) else { throw SpotifyAPIError.unreadable }
        // A minute early, so a token never runs out between being read and being used.
        token = (answer.token, ContinuousClock.now + .seconds(max(answer.lifetime - 60, 0)))
        return answer.token
    }

    static func tokenRequest(_ credentials: SpotifyCredentials) -> URLRequest {
        var request = URLRequest(url: URL(string: "https://accounts.spotify.com/api/token")!)
        request.httpMethod = "POST"
        let basic = Data("\(credentials.clientID):\(credentials.clientSecret)".utf8).base64EncodedString()
        request.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Data("grant_type=client_credentials".utf8)
        return request
    }

    static func playlistURL(id: String, path: String, market: String) -> URL {
        var components = URLComponents(string: "https://api.spotify.com/v1/playlists/")!
        components.path += "\(id)/\(path)"
        components.queryItems = [
            URLQueryItem(name: "limit", value: "100"),
            URLQueryItem(name: "offset", value: "0"),
            // Without a market Spotify counts every song as unavailable and leaves its details out.
            URLQueryItem(name: "market", value: market),
            URLQueryItem(name: "additional_types", value: "track"),
        ]
        return components.url!
    }

    /// The device's region as Spotify's market code, else the US.
    static func market(_ region: String? = Locale.current.region?.identifier) -> String {
        guard let region, region.count == 2, region.allSatisfy({ $0.isASCII && $0.isLetter }) else { return "US" }
        return region.uppercased()
    }
}

/// Spotify's Web API answers, read.
enum SpotifyAPIPages {
    /// The client-credentials answer: `access_token` and `expires_in` seconds.
    static func token(_ json: JSON) -> (token: String, lifetime: Int)? {
        guard let token = json["access_token"].nonEmpty else { return nil }
        return (token, json["expires_in"].int ?? 3600)
    }

    /// One page of a playlist's items: each `item` (the older `track`) that is a song on Spotify,
    /// not a podcast episode, a local file or a gap left by a song taken down, and the next page.
    static func playlistPage(_ json: JSON) -> (tracks: [SpotifyTrack], next: URL?) {
        let tracks = json["items"].array.compactMap { entry -> SpotifyTrack? in
            let item = entry["item"].exists ? entry["item"] : entry["track"]
            guard item.isObject, item["type"].string ?? "track" == "track", item["is_local"].bool != true,
                  let id = item["id"].nonEmpty, let title = item["name"].nonEmpty else { return nil }
            let artists = item["artists"].array.compactMap { $0["name"].nonEmpty }
            let duration = item["duration_ms"].double.map { $0 / 1000 }
            return SpotifyTrack(id: id, title: title, artists: artists, duration: duration)
        }
        let next = json["next"].nonEmpty.flatMap { URL(string: $0) }.flatMap { url in
            // Only Spotify's own API is followed, whatever the answer says.
            url.scheme == "https" && url.host == "api.spotify.com" ? url : nil
        }
        return (tracks, next)
    }
}
