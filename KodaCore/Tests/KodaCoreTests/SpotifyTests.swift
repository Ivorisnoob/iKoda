import Foundation
import Testing
@testable import KodaCore

/// Against real answers (December 2026): Spotify's public embed pages for a few songs, an album
/// and a playlist (trimmed to the entity Koda reads), MusicBrainz's lookups of those links, and
/// YouTube Music's searches for them (`spotify-ytm-*`).
@Suite struct SpotifyTests {
    private func spotify(_ section: String, _ name: String) throws -> JSON {
        try fixture("spotify-links")[section][name]
    }

    private func track(_ name: String) throws -> SpotifyTrack {
        try #require(SpotifyPages.track(try spotify("embed", name)))
    }

    // MARK: Links

    @Test func readsEveryShapeOfSpotifyLink() throws {
        let id = "1BxfuPKGuaTgP7aM0Bbdwr"
        for text in [
            "https://open.spotify.com/track/\(id)",
            "https://open.spotify.com/track/\(id)?si=4f1c2d3e4b5a6978",
            "https://open.spotify.com/intl-de/track/\(id)",
            "https://open.spotify.com/embed/track/\(id)?utm_source=generator",
            "spotify:track:\(id)",
        ] {
            #expect(SpotifyLink(try #require(URL(string: text))) == .track(id: id), "\(text)")
        }
        #expect(SpotifyLink(text: "Listen to Cruel Summer on Spotify: https://open.spotify.com/track/\(id)?si=abc") == .track(id: id))
        #expect(SpotifyLink(URL(string: "https://open.spotify.com/album/1NAmidJlEaVgA3MpcPFYGq")!) == .album(id: "1NAmidJlEaVgA3MpcPFYGq"))
        #expect(SpotifyLink(URL(string: "https://open.spotify.com/playlist/37i9dQZF1DXcBWIGoYBM5M?si=x")!) == .playlist(id: "37i9dQZF1DXcBWIGoYBM5M"))
        #expect(SpotifyLink.track(id: id).url.absoluteString == "https://open.spotify.com/track/\(id)")
        #expect(SpotifyLink.track(id: id).embedURL.absoluteString == "https://open.spotify.com/embed/track/\(id)")
    }

    @Test func turnsDownWhatIsNotASongAlbumOrPlaylist() {
        for text in [
            "https://open.spotify.com/artist/06HL4z0CvFAxyc27GXpf02",
            "https://open.spotify.com/episode/4rOoJ6Egrf8K2IrywzwOMk",
            "https://open.spotify.com/track/short",
            "https://example.com/track/1BxfuPKGuaTgP7aM0Bbdwr",
            "https://music.youtube.com/watch?v=D_3nlLlPMxA",
        ] {
            #expect(SpotifyLink(URL(string: text)!) == nil, "\(text)")
        }
        #expect(SpotifyLink.isShortLink(URL(string: "https://spotify.link/AbCdEf123")!))
        #expect(SpotifyLink.handles(URL(string: "https://spotify.app.link/AbCdEf123")!))
        #expect(!SpotifyLink.handles(URL(string: "https://www.youtube.com/watch?v=D_3nlLlPMxA")!))
    }

    // MARK: Spotify's embed pages

    @Test func readsASongFromItsEmbedPage() throws {
        let entity = try spotify("embed", "track-kesariya")
        let html = "<html><head></head><body><div id=\"__next\"></div><script id=\"__NEXT_DATA__\" type=\"application/json\">"
            + #"{"props":{"pageProps":{"state":{"data":{"entity":"# + (String(data: try JSONSerialization.data(withJSONObject: try #require(entity.raw)), encoding: .utf8) ?? "")
            + "}}}}}</script></body></html>"
        let page = try #require(SpotifyPages.entity(html: html))
        let kesariya = try #require(SpotifyPages.track(page))
        #expect(kesariya.title == "Kesariya")
        #expect(kesariya.artists == ["Pritam", "Arijit Singh", "Amitabh Bhattacharya"])
        #expect(kesariya.id == "4UMIv5jd9gK98a39BQRD9X")
        #expect(abs((kesariya.duration ?? 0) - 268.164) < 0.01)
        #expect(SpotifyPages.entity(html: "<html>No state here</html>")?.isObject == nil)
    }

    @Test func readsAnAlbumAndAPlaylist() throws {
        let lover = try #require(SpotifyPages.collection(try spotify("embed", "album-lover"), link: .album(id: "1NAmidJlEaVgA3MpcPFYGq")))
        #expect(lover.name == "Lover")
        #expect(lover.byline == "Taylor Swift")
        #expect(lover.tracks.count == 18)
        #expect(lover.tracks[1].title == "Cruel Summer")
        #expect(lover.tracks[1].id == "1BxfuPKGuaTgP7aM0Bbdwr")
        #expect(lover.artwork != nil)
        #expect(!lover.mayBeCut)

        // A playlist the page cut shows exactly its limit; one a song shorter was shown whole.
        let song = SpotifyTrack(id: nil, title: "Song", artists: ["Artist"], duration: 180)
        let full = SpotifyCollection(link: .playlist(id: "37i9dQZF1DXcBWIGoYBM5M"), name: "Long", byline: nil, artwork: nil,
                                     tracks: Array(repeating: song, count: SpotifyCollection.embedTrackLimit))
        #expect(SpotifyCollection.embedTrackLimit == 100)
        #expect(full.mayBeCut)
        #expect(!SpotifyCollection(link: full.link, name: full.name, byline: nil, artwork: nil, tracks: Array(full.tracks.dropLast())).mayBeCut)
        // Read whole from Spotify's API, it is no longer cut however long it is.
        var whole = full
        whole.isWhole = true
        #expect(!whole.mayBeCut)

        let hits = try #require(SpotifyPages.collection(try spotify("embed", "playlist-top-hits"), link: .playlist(id: "37i9dQZF1DXcBWIGoYBM5M")))
        #expect(hits.name == "Today’s Top Hits")
        #expect(hits.byline == "Spotify")
        #expect(hits.tracks.count == 12)
        // The track list joins artists with a comma and a no-break space; a name's own "&" stays.
        #expect(hits.tracks[0].artists == ["Don Toliver", "Tame Impala", "FKA twigs"])
        #expect(hits.tracks[1].artists.last == "King Gizzard & The Lizard Wizard")
        #expect(hits.artwork != nil)
    }

    @Test func keepsANameWithItsOwnCommaWhole() {
        #expect(SpotifyPages.artists(inSubtitle: "Tyler, The Creator,\u{00A0}Kali Uchis") == ["Tyler, The Creator", "Kali Uchis"])
    }

    // MARK: MusicBrainz

    @Test func findsTheYouTubeMusicSongALinkPlays() throws {
        #expect(SpotifyPages.musicBrainzLookup(.track(id: "1BxfuPKGuaTgP7aM0Bbdwr"))?.absoluteString
                == "https://musicbrainz.org/ws/2/url?resource=https%3A%2F%2Fopen.spotify.com%2Ftrack%2F1BxfuPKGuaTgP7aM0Bbdwr&inc=recording-rels&fmt=json")
        #expect(SpotifyPages.musicBrainzRecordings(try spotify("musicbrainz", "url-cruel-summer")) == ["f7f6fb88-e5b8-49aa-ad11-75f5416bad56"])
        #expect(SpotifyPages.musicBrainzRecording(id: "f7f6fb88-e5b8-49aa-ad11-75f5416bad56")?.absoluteString
                == "https://musicbrainz.org/ws/2/recording/f7f6fb88-e5b8-49aa-ad11-75f5416bad56?inc=url-rels&fmt=json")
        #expect(SpotifyPages.musicBrainzRecording(id: "../../oops") == nil)

        let cruelSummer = SpotifyPages.youTube(onRecording: try spotify("musicbrainz", "recording-cruel-summer"))
        #expect(cruelSummer.music == ["D_3nlLlPMxA"])
        let despacito = SpotifyPages.youTube(onRecording: try spotify("musicbrainz", "recording-despacito"))
        #expect(despacito.music == ["FWOXAPI5kZg", "FXovf5dsRTw"])
        // Only the music video is listed for Kesariya, apart from the songs.
        let kesariya = SpotifyPages.youTube(onRecording: try spotify("musicbrainz", "recording-kesariya"))
        #expect(kesariya.music.isEmpty)
        #expect(kesariya.video == ["BddP6PYo2gs"])
        let yoru = SpotifyPages.youTube(onRecording: try spotify("musicbrainz", "recording-yoru"))
        #expect(yoru.music.isEmpty && yoru.video.isEmpty)
        // A link MusicBrainz doesn't know.
        #expect(SpotifyPages.musicBrainzRecordings(try spotify("musicbrainz", "url-never-gonna")).isEmpty)
    }

    @Test func findsAnAlbumThroughItsAudioPlaylist() throws {
        #expect(SpotifyPages.musicBrainzLookup(.album(id: "5C0YLr4OoRGFDaqdMQmkeH"))?.absoluteString.hasSuffix("&inc=release-rels&fmt=json") == true)
        #expect(SpotifyPages.musicBrainzReleases(try spotify("musicbrainz", "url-album-vida")) == ["de5997fc-0d90-4c45-a3ed-dab7d142ef23"])
        #expect(SpotifyPages.youTubeAudioPlaylist(onRelease: try spotify("musicbrainz", "release-vida")) == "OLAK5uy_maaVAsTyTB6c-EPSUeUskM-PwCMt5EqKA")
        #expect(SpotifyPages.youTubeAudioPlaylist(onRelease: try spotify("musicbrainz", "release-lover")) == nil)
        #expect(SpotifyPages.album(inAudioPlaylist: try fixture("spotify-ytm-audio-playlist")) == "MPREb_QqR6FQPQ76x")
    }

    // MARK: Matching on YouTube Music

    @Test func matchesTheSameRecordingByName() throws {
        let cruelSummer = try track("track-cruel-summer")
        #expect(SpotifyPages.searchText(cruelSummer) == "Cruel Summer Taylor Swift")
        let results = Pages.search(try fixture("spotify-ytm-songs-cruel-summer")).songs
        let match = try #require(SpotifyPages.bestSong(results, for: cruelSummer))
        #expect(match.title == "Cruel Summer")
        #expect(match.artistLine.contains("Taylor Swift"))

        // Kana titles, and the results' fan covers and other songs of the artist around it.
        let yoru = try #require(SpotifyPages.bestSong(Pages.search(try fixture("spotify-ytm-songs-yoru")).songs, for: try track("track-yoru")))
        #expect(yoru.title == "夜に駆ける")
        #expect(yoru.artistLine.contains("YOASOBI"))

        // Spotify leaves out the film YouTube Music names; the singer is one of Spotify's artists.
        let kesariya = try #require(SpotifyPages.bestSong(Pages.search(try fixture("spotify-ytm-songs-kesariya")).songs, for: try track("track-kesariya")))
        #expect(kesariya.title.hasPrefix("Kesariya (From"))
        #expect(kesariya.artistLine.contains("Arijit Singh"))
    }

    @Test func turnsDownAnotherArtistsSongOfTheSameName() throws {
        let results = Pages.search(try fixture("spotify-ytm-songs-cruel-summer")).songs
        let bananarama = SpotifyTrack(id: nil, title: "Cruel Summer", artists: ["Bananarama"], duration: 214)
        #expect(SpotifyPages.bestSong(results, for: bananarama) == nil)
        // The right artist, but far from the recording's length: another take.
        let long = SpotifyTrack(id: nil, title: "Cruel Summer", artists: ["Taylor Swift"], duration: 240)
        #expect(SpotifyPages.bestSong(results, for: long) == nil)
    }

    @Test func matchesAnAlbumByNameAndArtist() throws {
        let albums = Pages.search(try fixture("spotify-ytm-albums-lover")).albums
        #expect(SpotifyPages.bestAlbum(albums, named: "Lover", by: "Taylor Swift")?.id == "MPREb_6oiqzmwuS9F")
        // Piano covers of the album by others, and no artist at all, aren't it.
        #expect(SpotifyPages.bestAlbum(albums, named: "Lover", by: "Lily Lewis") == nil)
        #expect(SpotifyPages.bestAlbum(albums, named: "Lover", by: nil) == nil)
    }

    // MARK: Spotify's API (a build given a key)

    @Test func credentialsNeedBothHalvesFilledIn() {
        #expect(SpotifyCredentials(clientID: "abc", clientSecret: "def") != nil)
        #expect(SpotifyCredentials(clientID: " abc\n", clientSecret: "def")?.clientID == "abc")
        // A build with no secrets set gets empty values, or the setting's own name if left unresolved.
        #expect(SpotifyCredentials(clientID: "", clientSecret: "") == nil)
        #expect(SpotifyCredentials(clientID: "abc", clientSecret: "  ") == nil)
        #expect(SpotifyCredentials(clientID: nil, clientSecret: "def") == nil)
        #expect(SpotifyCredentials(clientID: "$(KODA_SPOTIFY_CLIENT_ID)", clientSecret: "def") == nil)
    }

    @Test func asksForTheAppsTokenAndEveryPageOfAPlaylist() throws {
        let request = SpotifyAPI.tokenRequest(try #require(SpotifyCredentials(clientID: "id", clientSecret: "secret")))
        #expect(request.httpMethod == "POST")
        #expect(request.url?.absoluteString == "https://accounts.spotify.com/api/token")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Basic " + Data("id:secret".utf8).base64EncodedString())
        #expect(request.httpBody == Data("grant_type=client_credentials".utf8))

        let token = try #require(SpotifyAPIPages.token(try fixture("spotify-api-playlist-items")["token"]))
        #expect(token.token == "BQDexampleAccessToken")
        #expect(token.lifetime == 3600)
        #expect(SpotifyAPIPages.token(JSON(["error": "invalid_client"])) == nil)

        let url = SpotifyAPI.playlistURL(id: "3cEYpjA9oz9GiPac4AsH4n", path: "items", market: "IN")
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.host == "api.spotify.com")
        #expect(components.path == "/v1/playlists/3cEYpjA9oz9GiPac4AsH4n/items")
        #expect(components.queryItems?.first { $0.name == "limit" }?.value == "100")
        #expect(components.queryItems?.first { $0.name == "market" }?.value == "IN")

        #expect(SpotifyAPI.market("in") == "IN")
        #expect(SpotifyAPI.market("001") == "US")
        #expect(SpotifyAPI.market(nil) == "US")
    }

    @Test func readsAPlaylistPageSkippingWhatIsntASong() throws {
        let pages = try fixture("spotify-api-playlist-items")
        let first = SpotifyAPIPages.playlistPage(pages["firstPage"])
        // A local file, a podcast episode and a song taken down (a null item) are left out.
        #expect(first.tracks.map(\.title) == ["Cruel Summer", "Tyler Herro"])
        #expect(first.tracks[0].id == "1BxfuPKGuaTgP7aM0Bbdwr")
        #expect(first.tracks[0].artists == ["Taylor Swift"])
        #expect(first.tracks[0].duration == 178.426)
        // The older shape names the song `track`, and an artist's own comma stays in the name.
        #expect(first.tracks[1].artists == ["Jack Harlow", "Tyler, The Creator"])
        #expect(first.next?.absoluteString == "https://api.spotify.com/v1/playlists/3cEYpjA9oz9GiPac4AsH4n/items?offset=100&limit=100&market=IN")

        let last = SpotifyAPIPages.playlistPage(pages["lastPage"])
        #expect(last.tracks.map(\.title) == ["Kesariya"])
        #expect(last.next == nil)

        // A next page anywhere but Spotify's API isn't followed.
        #expect(SpotifyAPIPages.playlistPage(pages["foreignNext"]).next == nil)
    }
}
