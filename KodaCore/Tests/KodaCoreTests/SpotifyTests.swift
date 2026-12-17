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

    // MARK: The whole playlist, from Spotify's web player

    @Test func readsAPlaylistsSongsWhole() throws {
        let web = try fixture("spotify-web")
        // The last entry is a file on the owner's computer.
        #expect(SpotifyWebList.trackIDs(web["playlist"])?.count == 3)
        #expect(SpotifyWebList.trackIDs(try JSON(data: Data(#"{"length":5,"contents":{"truncated":true,"items":[]}}"#.utf8))) == nil)
        #expect(SpotifyWebList.accessToken(state: try JSON(data: Data(#"{"settings":{"session":{"accessToken":"abc"}}}"#.utf8))) == "abc")

        // The request that was really sent, and Spotify's answer to one of four songs.
        let ids = ["1BxfuPKGuaTgP7aM0Bbdwr", "4UMIv5jd9gK98a39BQRD9X"]
        #expect(SpotifyWebList.detailsRequest(ids: ids).base64EncodedString() == web["request"].string)
        let answer = try #require(web["tracks"].string.flatMap { Data(base64Encoded: $0) })
        let tracks = SpotifyWebList.details(answer)
        #expect(tracks.count == 3, "one id was no song")
        #expect(tracks[ids[0]] == SpotifyTrack(id: ids[0], title: "Cruel Summer", artists: ["Taylor Swift"], duration: 178.426))
        #expect(tracks[ids[1]]?.artists == ["Pritam", "Arijit Singh", "Amitabh Bhattacharya"])
        #expect(tracks["5hVghJ4KaYES3BFUATCYn0"]?.artists == ["Tyler, The Creator"])
        // Cut short, or not protocol buffers at all: nothing, and no crash.
        for length in stride(from: 0, to: answer.count, by: 97) { _ = SpotifyWebList.details(answer.prefix(length)) }
        #expect(SpotifyWebList.details(Data("<html>Busy</html>".utf8)).isEmpty)
    }

    @Test func aKnownTotalSaysWhetherAPlaylistIsCut() {
        let song = SpotifyTrack(id: nil, title: "Song", artists: ["Artist"], duration: 180)
        var list = SpotifyCollection(link: .playlist(id: "37i9dQZF1DXcBWIGoYBM5M"), name: "Long", byline: nil, artwork: nil,
                                     tracks: Array(repeating: song, count: 98), total: 9918)
        // The page leaves local files out of its 100, so a long playlist can show fewer.
        #expect(list.mayBeCut)
        list.tracks = Array(repeating: song, count: 150)
        list.total = 150
        #expect(!list.mayBeCut)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["KODA_LIVE"] != nil))
    func liveLongSpotifyPlaylist() async throws {
        let resolver = SpotifyResolver(music: YouTubeMusic())
        let url = try #require(URL(string: "https://open.spotify.com/playlist/5Rrf7mqN8uus2AaQQQNdc1"))
        guard case .collection(let list) = try await resolver.resolve(url) else { Issue.record("no playlist"); return }
        #expect(list.tracks.count > 400)
        #expect(!list.mayBeCut)
        #expect(list.tracks.allSatisfy { !$0.title.isEmpty && !$0.artists.isEmpty && $0.duration != nil })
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

    /// Spotify's wording and YouTube Music's for the same recordings, from matching a real
    /// playlist of 500 (December 2026).
    @Test(arguments: [
        ("Get Up, Stand Up", "Bob Marley & The Wailers", 197.0, "Get Up, Stand Up", "Bob Marley & The Wailers", 198.0),
        ("Redemption Song", "Bob Marley & The Wailers", 227, "Redemption Song", "Bob Marley", 234),
        ("Green Onions", "Booker T. & the M.G.'s", 176, "Green Onions", "Booker T. & The MG's", 177),
        ("The Killing Moon", "Echo & the Bunnymen", 346, "The Killing Moon", "Echo And The Bunnymen", 349),
        ("Purple Haze", "Jimi Hendrix", 172, "Purple Haze", "The Jimi Hendrix Experience", 171),
        ("Dancing Barefoot - Digitally Remastered 1996", "Patti Smith", 256, "Dancing Barefoot", "Patti Smith Group", 257),
        ("Walk This Way", "Run–D.M.C.", 311, "Walk This Way (feat. Aerosmith)", "RUN DMC", 311),
        ("Wild World", "Yusuf / Cat Stevens", 200, "Wild World", "Cat Stevens", 201),
        ("The Tracks Of My Tears - Album Version (Stereo)", "Smokey Robinson & The Miracles", 175, "The Tracks Of My Tears", "The Miracles", 175),
        ("(I Can't Get No) Satisfaction - Mono Version / Remastered 2002", "The Rolling Stones", 222, "(I Can't Get No) Satisfaction (Mono)", "The Rolling Stones", 223),
        ("California Dreamin'", "The Mamas & The Papas", 157, "California Dreamin' (Single Version)", "The Mamas & The Papas", 163),
        ("Gimme Some Lovin' - Single Mix / U.S Version", "The Spencer Davis Group", 174, "Gimme Some Lovin' (Single Mix)", "The Spencer Davis Group", 179),
        ("Lola - Mono Single Version", "The Kinks", 246, "Lola", "The Kinks", 243),
        ("The Message", "Grandmaster Flash & The Furious Five", 431, "The Message (Extended Version)", "Grandmaster Flash & The Furious Five", 431),
    ])
    func matchesTheSameRecordingWordedDifferently(_ pair: (String, String, Double, String, String, Double)) {
        #expect(matches(pair), "\(pair)")
    }

    /// Other recordings of the same songs, which a looser match must not take.
    @Test(arguments: [
        ("Come Go With Me - Alternate Version", "The Del-Vikings", 162.0, "Come Go With Me", "The Del-Vikings", 163.0),
        ("Come Go With Me", "The Del-Vikings", 162, "Come Go With Me (Re-Recorded / Remastered)", "The Del Vikings", 156),
        ("Sweet Little Sixteen - Original Demo", "Chuck Berry", 180, "Sweet Little Sixteen", "Chuck Berry", 182),
        ("Wild Thing - Rerecorded", "The Troggs", 162, "Wild Thing (1993 Remastered)", "The Troggs", 161),
        ("Superstition - Single Version", "Stevie Wonder", 244, "Superstition", "Stevie Wonder", 267),
        ("Family Affair", "Sly & The Family Stone", 183, "It's a Family Affair (Sly & The Family Stone Cover)", "The Brothers Johnson", 182),
        ("Baby Love", "The Supremes", 156, "Baby Love (Live / Remastered 2009)", "The Supremes", 157),
        ("Gloria", "Them", 159, "Gloria (Club Mix)", "Them", 159),
        ("Shape of You", "Ed", 233, "Shape of You", "Ed Sheeran", 233),
        ("Song", "She & Him", 200, "Song", "Him", 200),
    ])
    func turnsDownOtherRecordings(_ pair: (String, String, Double, String, String, Double)) {
        #expect(!matches(pair), "\(pair)")
    }

    @Test func anotherArtistOnTheBylineComesLast() {
        func song(_ id: String, _ artist: String, _ duration: Double) -> Song {
            Song(id: id, title: "Redemption Song", artistLine: artist, artists: [], duration: duration)
        }
        let track = SpotifyTrack(id: nil, title: "Redemption Song", artists: ["Bob Marley & The Wailers"], duration: 227)
        let orchestra = song("orchestra", "Bob Marley & The Wailers & Chineke! Orchestra", 229)
        #expect(SpotifyPages.bestSong([orchestra, song("original", "Bob Marley", 234)], for: track)?.id == "original")
        // Two artists Spotify lists apart are the same two in one byline.
        let duet = SpotifyTrack(id: nil, title: "Redemption Song", artists: ["Rufus", "Chaka Khan"], duration: 229)
        #expect(SpotifyPages.bestSong([song("more", "Rufus, Chaka Khan & Someone", 229), song("same", "Rufus & Chaka Khan", 233)], for: duet)?.id == "same")
    }

    private func matches(_ pair: (String, String, Double, String, String, Double)) -> Bool {
        let track = SpotifyTrack(id: nil, title: pair.0, artists: [pair.1], duration: pair.2)
        let song = Song(id: "x", title: pair.3, artistLine: pair.4, artists: [], duration: pair.5)
        return SpotifyPages.bestSong([song], for: track) != nil
    }

    @Test func matchesAnAlbumByNameAndArtist() throws {
        let albums = Pages.search(try fixture("spotify-ytm-albums-lover")).albums
        #expect(SpotifyPages.bestAlbum(albums, named: "Lover", by: "Taylor Swift")?.id == "MPREb_6oiqzmwuS9F")
        // Piano covers of the album by others, and no artist at all, aren't it.
        #expect(SpotifyPages.bestAlbum(albums, named: "Lover", by: "Lily Lewis") == nil)
        #expect(SpotifyPages.bestAlbum(albums, named: "Lover", by: nil) == nil)
    }
}
