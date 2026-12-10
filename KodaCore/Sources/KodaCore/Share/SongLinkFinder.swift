import Foundation

/// What the share sheet hears as the search goes: a service's link, or that a service has no
/// song Koda is sure of.
public enum SongLinkEvent: Sendable, Equatable {
    case found(ServiceLink)
    case missing(MusicService)
}

/// Finds a song on other services, on the device: YouTube's links come from the song itself,
/// Deezer, Apple Music and JioSaavn are searched and their results matched by `SongMatching`,
/// and the ISRC of Deezer's match finds Spotify, TIDAL, Amazon Music, SoundCloud and Qobuz
/// through MusicBrainz. If that path finds no Spotify link, try MusicBrainz by title and artist.
/// Every service answers on its own, so a slow or failing one only leaves
/// its own row out.
public actor SongLinkFinder {
    /// What a finished search found, by song, so opening the sheet again costs nothing.
    private var found: [String: [ServiceLink]] = [:]
    private var foundOrder: [String] = []
    private let session: URLSession
    /// MusicBrainz asks for at most one request a second from an app.
    private var musicBrainzFree = ContinuousClock.now
    private let userAgent: String

    public init(appVersion: String = "1.0") {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 8
        configuration.timeoutIntervalForResource = 15
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        self.init(session: URLSession(configuration: configuration), appVersion: appVersion)
    }

    init(session: URLSession, appVersion: String = "1.0") {
        self.session = session
        userAgent = "Koda/\(appVersion) ( https://github.com/Ivorisnoob/iKoda )"
    }

    /// The services a search looks on, in the order they're shown.
    public static func services(country: String) -> [MusicService] {
        MusicService.allCases.filter { $0 != .jioSaavn || ServiceSearch.usesJioSaavn(country: country) }
    }

    /// Every link found for `song`, as each service answers; the stream ends once each of
    /// `services(country:)` is found or missing.
    public nonisolated func links(for song: Song, country: String) -> AsyncStream<SongLinkEvent> {
        AsyncStream { continuation in
            let task = Task {
                await self.search(song, country: country, continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func search(_ song: Song, country: String, _ out: AsyncStream<SongLinkEvent>.Continuation) async {
        let wanted = Self.services(country: country)
        if let known = found[song.id] {
            for link in known where wanted.contains(link.service) { out.yield(.found(link)) }
            for service in wanted where !known.contains(where: { $0.service == service }) { out.yield(.missing(service)) }
            return
        }
        var links = ServiceSearch.youTubeLinks(videoId: song.id)
        for link in links { out.yield(.found(link)) }

        let query = SongQuery(song)
        var complete = true
        var appleFromISRC: ServiceLink?
        if query.isSearchable {
            await withTaskGroup(of: Lookup.self) { group in
                group.addTask { await self.deezerAndMusicBrainz(query, out) }
                group.addTask { await self.apple(query, country: country, out) }
                if wanted.contains(.jioSaavn) { group.addTask { await self.jioSaavn(query, out) } }
                for await lookup in group {
                    complete = complete && lookup.complete
                    links += lookup.links
                    if lookup.appleFallback != nil { appleFromISRC = lookup.appleFallback }
                }
            }
        }
        guard !Task.isCancelled else { return }
        // Apple's own search finds most songs; where it didn't, MusicBrainz may know the link.
        if !links.contains(where: { $0.service == .appleMusic }), let appleFromISRC {
            links.append(appleFromISRC)
            out.yield(.found(appleFromISRC))
        }
        // Spotify can't be searched without signing in; offer a search for the song there.
        if !links.contains(where: { $0.service == .spotify }), !query.core.isEmpty, let url = ServiceSearch.spotifySearch(query) {
            let search = ServiceLink(service: .spotify, url: url, isSearch: true)
            links.append(search)
            out.yield(.found(search))
        }
        for service in wanted where !links.contains(where: { $0.service == service }) { out.yield(.missing(service)) }
        // An answer lost to the network isn't an answer: the next look asks again.
        if complete { remember(links, for: song.id) }
    }

    private func remember(_ links: [ServiceLink], for id: String) {
        if found[id] == nil { foundOrder.append(id) }
        found[id] = links
        while foundOrder.count > 100 { found[foundOrder.removeFirst()] = nil }
    }

    private struct Lookup: Sendable {
        var links: [ServiceLink] = []
        var appleFallback: ServiceLink?
        var complete = true
    }

    // MARK: Each service

    private func deezerAndMusicBrainz(_ query: SongQuery, _ out: AsyncStream<SongLinkEvent>.Continuation) async -> Lookup {
        var lookup = Lookup()

        func addMusicBrainz(_ links: [ServiceLink]) {
            for link in links {
                switch link.service {
                case .youTubeMusic, .youTube, .deezer, .jioSaavn: continue
                case .appleMusic:
                    if lookup.appleFallback == nil { lookup.appleFallback = link }
                default:
                    guard !lookup.links.contains(where: { $0.service == link.service }) else { continue }
                    lookup.links.append(link)
                    out.yield(.found(link))
                }
            }
        }

        if let url = ServiceSearch.deezerSearch(query), let json = await fetch(url), !json["error"].isObject {
            if let match = SongMatching.best(ServiceSearch.deezerCandidates(json), for: query) {
                let deezer = ServiceLink(service: .deezer, url: match.url)
                lookup.links.append(deezer)
                out.yield(.found(deezer))

                var isrc = match.isrc.flatMap(ServiceSearch.isrc)
                if isrc == nil, let id = match.url.pathComponents.last, let track = ServiceSearch.deezerTrack(id: id) {
                    if let json = await fetch(track), !json["error"].isObject {
                        isrc = ServiceSearch.deezerISRC(json)
                    } else {
                        lookup.complete = false
                    }
                }
                if let isrc, let url = ServiceSearch.musicBrainz(isrc: isrc) {
                    if let json = await fetchMusicBrainz(url) {
                        addMusicBrainz(ServiceSearch.musicBrainzISRCLinks(json, for: query))
                    } else {
                        lookup.complete = false
                    }
                }
            }
        } else {
            lookup.complete = false
        }

        guard !Task.isCancelled, !lookup.links.contains(where: { $0.service == .spotify }),
              let search = ServiceSearch.musicBrainzSearch(query) else { return lookup }
        guard let results = await fetchMusicBrainz(search) else { lookup.complete = false; return lookup }
        guard let match = ServiceSearch.musicBrainzMatch(results, for: query) else { return lookup }
        guard let recording = await fetchMusicBrainz(match.url) else { lookup.complete = false; return lookup }
        guard let id = recording["id"].string, ServiceSearch.musicBrainzRecording(id: id) == match.url else { return lookup }
        addMusicBrainz(ServiceSearch.musicBrainzLinks(recording))
        return lookup
    }

    private func apple(_ query: SongQuery, country: String, _ out: AsyncStream<SongLinkEvent>.Continuation) async -> Lookup {
        // The listener's own store first, where the song is listed in their language; the US
        // store, the largest, where theirs doesn't have it.
        let own = ServiceSearch.storefront(country)
        let stores = own == "us" ? ["us"] : [own, "us"]
        var complete = true
        for store in stores {
            guard let url = ServiceSearch.appleSearch(query, country: store), let json = await fetch(url) else { complete = false; continue }
            if let match = SongMatching.best(ServiceSearch.appleCandidates(json), for: query) {
                let link = ServiceLink(service: .appleMusic, url: match.url)
                out.yield(.found(link))
                return Lookup(links: [link])
            }
        }
        return Lookup(complete: complete)
    }

    private func jioSaavn(_ query: SongQuery, _ out: AsyncStream<SongLinkEvent>.Continuation) async -> Lookup {
        guard let url = ServiceSearch.jioSaavnSearch(query), let json = await fetch(url) else { return Lookup(complete: false) }
        guard let match = SongMatching.best(ServiceSearch.jioSaavnCandidates(json), for: query) else { return Lookup() }
        let link = ServiceLink(service: .jioSaavn, url: match.url)
        out.yield(.found(link))
        return Lookup(links: [link])
    }

    // MARK: Requests

    /// The answer as JSON, or nil for any failure: a refusal, a timeout, a page that isn't JSON.
    private func fetch(_ url: URL, headers: [String: String] = [:]) async -> JSON? {
        await Self.fetch(url, headers: headers, session: session).json
    }

    private nonisolated static func fetch(_ url: URL, headers: [String: String], session: URLSession) async -> (json: JSON?, status: Int?) {
        var request = URLRequest(url: url)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        guard let (data, response) = try? await session.data(for: request) else { return (nil, nil) }
        let status = (response as? HTTPURLResponse)?.statusCode
        guard status == 200, let json = try? JSON(data: data), json.isObject else { return (nil, status) }
        return (json, status)
    }

    /// MusicBrainz, a second apart and named, as it asks of apps; a busy answer (503) is
    /// asked once more.
    private func fetchMusicBrainz(_ url: URL) async -> JSON? {
        for attempt in 0..<2 {
            let wait = musicBrainzFree - .now
            musicBrainzFree = max(musicBrainzFree, .now) + .milliseconds(attempt == 0 ? 1100 : 1600)
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled else { return nil }
            let answer = await Self.fetch(url, headers: ["User-Agent": userAgent], session: session)
            if let json = answer.json { return json }
            guard answer.status == 503 else { return nil }
        }
        return nil
    }
}
