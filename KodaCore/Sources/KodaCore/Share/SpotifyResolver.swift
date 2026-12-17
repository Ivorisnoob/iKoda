import Foundation

/// What a shared Spotify link comes to in Koda.
public enum SpotifyAnswer: Sendable, Equatable {
    /// The song, on YouTube Music: play it.
    case song(videoId: String)
    /// The album, on YouTube Music: open its page.
    case album(browseId: String)
    /// A playlist, or an album YouTube Music doesn't have whole: its songs, to find one by one.
    case collection(SpotifyCollection)
    /// A song Koda couldn't be sure of, with YouTube Music's nearest results for the listener
    /// to choose from.
    case unsure(SpotifyTrack, nearest: [Song])
}

public enum SpotifyError: Error, Sendable, Equatable {
    /// Spotify's page didn't answer, or wasn't a song, album or playlist.
    case unreadable
    /// Not a Spotify link Koda knows.
    case notSpotify
}

/// How a song in a playlist import was found.
public enum SpotifyMatch: Sendable, Equatable {
    /// MusicBrainz lists this YouTube Music song for the Spotify link: the same recording.
    case link
    /// Same title, version, artist and length on YouTube Music.
    case name
}

/// Turns a Spotify link into Koda's song, album or playlist, with no Spotify account and no key:
///
/// - Songs: MusicBrainz is asked which recording the Spotify link is, and if it lists that
///   recording on YouTube Music, that is the song. Otherwise Spotify's public embed page gives
///   the exact title, artists and length, and YouTube Music's songs are searched for the same
///   recording (`SongMatching`). Failing both, the recording's YouTube video, else the nearest
///   results to choose from.
/// - Albums: MusicBrainz's release for the link, and its YouTube Music audio playlist, which
///   names the album. Otherwise an album with the same name by the same artist, else its songs.
/// - Playlists: every song, read as Spotify's own web pages do (`SpotifyWebList`), or the embed
///   page's first 100 when that fails; each found by name at once and by its own Spotify link
///   through MusicBrainz as the listener looks them over; a link beats a name.
public actor SpotifyResolver {
    private let music: YouTubeMusic
    private let session: URLSession
    private let userAgent: String
    /// MusicBrainz asks for at most one request a second from an app.
    private var musicBrainzFree = ContinuousClock.now

    public init(music: YouTubeMusic, appVersion: String = "1.0") {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 10
        configuration.timeoutIntervalForResource = 20
        configuration.httpCookieAcceptPolicy = .never
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        self.music = music
        session = URLSession(configuration: configuration)
        userAgent = "Koda/\(appVersion) ( https://github.com/Ivorisnoob/iKoda )"
    }

    // MARK: Links

    /// What `url` is; a short link is followed to the page it leads to.
    public func link(for url: URL) async -> SpotifyLink? {
        if let link = SpotifyLink(url) { return link }
        guard SpotifyLink.isShortLink(url) else { return nil }
        var request = URLRequest(url: url)
        request.setValue(Self.browser, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request) else { return nil }
        if let final = response.url, let link = SpotifyLink(final) { return link }
        // Some short links land on a page that sends the browser on with a script.
        return String(data: data.prefix(200_000), encoding: .utf8).flatMap(SpotifyLink.init(text:))
    }

    public func resolve(_ url: URL) async throws -> SpotifyAnswer {
        guard let link = await link(for: url) else { throw SpotifyError.notSpotify }
        switch link {
        case .track: return try await track(link)
        case .album: return try await album(link)
        case .playlist:
            guard let collection = await playlist(link) else { throw SpotifyError.unreadable }
            return .collection(collection)
        }
    }

    // MARK: A song

    private func track(_ link: SpotifyLink) async throws -> SpotifyAnswer {
        async let page = embed(link)
        let linked = await youTube(forTrack: link)
        if let id = linked.music.first { return .song(videoId: id) }
        guard let entity = await page, let track = SpotifyPages.track(entity) else {
            if let id = linked.video.first { return .song(videoId: id) }
            throw SpotifyError.unreadable
        }
        let results = (try? await music.search(SpotifyPages.searchText(track), filter: .songs).songs) ?? []
        if let song = SpotifyPages.bestSong(results, for: track) { return .song(videoId: song.id) }
        if let id = linked.video.first { return .song(videoId: id) }
        return .unsure(track, nearest: Array(results.prefix(5)))
    }

    /// The YouTube songs MusicBrainz lists for a Spotify song link, through its recordings.
    private func youTube(forTrack link: SpotifyLink) async -> (music: [String], video: [String]) {
        guard let lookup = SpotifyPages.musicBrainzLookup(link), let json = await fetchMusicBrainz(lookup) else { return ([], []) }
        var music: [String] = [], video: [String] = []
        // A link is rarely on more than one recording; two at most are read.
        for id in SpotifyPages.musicBrainzRecordings(json).prefix(2) {
            guard let url = SpotifyPages.musicBrainzRecording(id: id), let recording = await fetchMusicBrainz(url) else { continue }
            let found = SpotifyPages.youTube(onRecording: recording)
            music += found.music.filter { !music.contains($0) }
            video += found.video.filter { !video.contains($0) }
            if !music.isEmpty { break }
        }
        return (music, video)
    }

    /// The song YouTube Music has for one track of a playlist, by its Spotify link alone:
    /// nil when MusicBrainz doesn't list it there.
    public func songByLink(_ track: SpotifyTrack) async -> String? {
        guard let link = track.link else { return nil }
        return await youTube(forTrack: link).music.first
    }

    /// The song YouTube Music has for one track, by its title, artists and length.
    public func songByName(_ track: SpotifyTrack) async throws -> Song? {
        SpotifyPages.bestSong(try await music.search(SpotifyPages.searchText(track), filter: .songs).songs, for: track)
    }

    // MARK: An album

    private func album(_ link: SpotifyLink) async throws -> SpotifyAnswer {
        async let page = collection(link)
        if let id = await albumByLink(link) { return .album(browseId: id) }
        guard let collection = await page else { throw SpotifyError.unreadable }
        let query = [collection.name, collection.byline ?? ""].joined(separator: " ")
        if let results = try? await music.search(query, filter: .albums).albums,
           let match = SpotifyPages.bestAlbum(results, named: collection.name, by: collection.byline) {
            return .album(browseId: match.id)
        }
        return .collection(collection)
    }

    private func albumByLink(_ link: SpotifyLink) async -> String? {
        guard let lookup = SpotifyPages.musicBrainzLookup(link), let json = await fetchMusicBrainz(lookup) else { return nil }
        for id in SpotifyPages.musicBrainzReleases(json).prefix(2) {
            guard let url = SpotifyPages.musicBrainzRelease(id: id), let release = await fetchMusicBrainz(url),
                  let playlist = SpotifyPages.youTubeAudioPlaylist(onRelease: release) else { continue }
            if let album = try? await music.albumId(forAudioPlaylist: playlist) { return album }
        }
        return nil
    }

    // MARK: A playlist

    /// The embed page's playlist, with all its songs where Spotify's web player gives them.
    private func playlist(_ link: SpotifyLink) async -> SpotifyCollection? {
        guard let state = await embedState(link), var collection = SpotifyPages.collection(state["data"]["entity"], link: link) else { return nil }
        // Asked for a short list too: the page leaves entries out of its 100, so its own count
        // doesn't tell whether there are more.
        guard let token = SpotifyWebList.accessToken(state: state), let ids = await trackIDs(link, token: token) else { return collection }
        collection.total = ids.count
        guard ids.count > collection.tracks.count else { return collection }
        let (tracks, isWhole) = await details(ids, token: token)
        if isWhole {
            collection.tracks = tracks
            // Songs Spotify took down have no details, and aren't missing.
            collection.total = tracks.count
        } else if tracks.count > collection.tracks.count {
            collection.tracks = tracks
        }
        return collection
    }

    private func trackIDs(_ link: SpotifyLink, token: String) async -> [String]? {
        guard let url = SpotifyWebList.playlistURL(id: link.id),
              let data = await webPlayer(URLRequest(url: url), accept: "application/json", token: token),
              let json = try? JSON(data: data) else { return nil }
        return SpotifyWebList.trackIDs(json)
    }

    /// The songs' titles, artists and lengths in the playlist's order, three batches at a time.
    /// When a batch fails, the songs before it are kept.
    private func details(_ ids: [String], token: String) async -> (tracks: [SpotifyTrack], isWhole: Bool) {
        let batches = stride(from: 0, to: ids.count, by: SpotifyWebList.batchSize).map {
            Array(ids[$0..<min($0 + SpotifyWebList.batchSize, ids.count)])
        }
        var tracks: [SpotifyTrack] = []
        for start in stride(from: 0, to: batches.count, by: 3) {
            let group = Array(batches[start..<min(start + 3, batches.count)])
            let answers = await withTaskGroup(of: (Int, [String: SpotifyTrack]?).self) { tasks in
                for (index, batch) in group.enumerated() {
                    tasks.addTask { (index, await self.details(batch: batch, token: token)) }
                }
                var answers: [Int: [String: SpotifyTrack]] = [:]
                for await (index, answer) in tasks { answers[index] = answer }
                return answers
            }
            for (index, batch) in group.enumerated() {
                guard let answer = answers[index] else { return (tracks, false) }
                tracks += batch.compactMap { answer[$0] }
            }
        }
        return (tracks, true)
    }

    private func details(batch ids: [String], token: String) async -> [String: SpotifyTrack]? {
        var request = URLRequest(url: SpotifyWebList.detailsURL)
        request.httpMethod = "POST"
        request.httpBody = SpotifyWebList.detailsRequest(ids: ids)
        request.setValue("application/x-protobuf", forHTTPHeaderField: "Content-Type")
        guard let data = await webPlayer(request, accept: "application/x-protobuf", token: token) else { return nil }
        let tracks = SpotifyWebList.details(data)
        // An answer with none of them is one Koda can't read, not a batch of removed songs.
        return tracks.isEmpty ? nil : tracks
    }

    private func webPlayer(_ request: URLRequest, accept: String, token: String) async -> Data? {
        var request = request
        request.setValue(Self.browser, forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }

    // MARK: Spotify's page

    private func collection(_ link: SpotifyLink) async -> SpotifyCollection? {
        guard let entity = await embed(link) else { return nil }
        return SpotifyPages.collection(entity, link: link)
    }

    private func embed(_ link: SpotifyLink) async -> JSON? {
        guard let entity = await embedState(link)?["data"]["entity"], entity.isObject else { return nil }
        return entity
    }

    /// The public embed page's state, as a browser asks for it.
    private func embedState(_ link: SpotifyLink) async -> JSON? {
        var request = URLRequest(url: link.embedURL)
        request.setValue(Self.browser, forHTTPHeaderField: "User-Agent")
        request.setValue("en", forHTTPHeaderField: "Accept-Language")
        guard let (data, response) = try? await session.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let html = String(data: data, encoding: .utf8) else { return nil }
        return SpotifyPages.state(html: html)
    }

    /// The embed page is the same for every browser; Safari's name is the one Koda's devices have.
    private static let browser = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.0 Safari/605.1.15"

    // MARK: MusicBrainz

    /// MusicBrainz, a second apart and named, as it asks of apps; a busy answer (503) is asked
    /// once more. Nil for anything else, a link it doesn't know (404) included.
    private func fetchMusicBrainz(_ url: URL) async -> JSON? {
        for attempt in 0..<2 {
            let wait = musicBrainzFree - .now
            musicBrainzFree = max(musicBrainzFree, .now) + .milliseconds(attempt == 0 ? 1100 : 1600)
            if wait > .zero { try? await Task.sleep(for: wait) }
            guard !Task.isCancelled else { return nil }
            var request = URLRequest(url: url)
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            request.setValue(userAgent, forHTTPHeaderField: "User-Agent")
            guard let (data, response) = try? await session.data(for: request) else { return nil }
            let status = (response as? HTTPURLResponse)?.statusCode
            if status == 200, let json = try? JSON(data: data), json.isObject { return json }
            guard status == 503 else { return nil }
        }
        return nil
    }
}

extension YouTubeMusic {
    /// The album an album's audio playlist (`OLAK5uy_…`) belongs to.
    func albumId(forAudioPlaylist id: String) async throws -> String? {
        try await page("audio-album|\(id)") { [api] in
            SpotifyPages.album(inAudioPlaylist: try await api.music("browse", ["browseId": "VL" + id]))
        }
    }
}
