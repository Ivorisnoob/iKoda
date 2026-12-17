import Foundation
import Testing
@testable import KodaCore

/// Against real answers (December 2026) from Deezer's search, the iTunes Search API (India's
/// store), JioSaavn's search and MusicBrainz's ISRC lookups, trimmed to the fields read, for
/// songs picked for their awkward titles: credits, film songs, accents, kana, a dollar sign,
/// remasters, live takes, and karaoke and tribute copies around them.
@Suite struct SongLinksTests {
    private func answer(_ service: String, _ name: String) throws -> JSON {
        let url = try #require(Bundle.module.url(forResource: "share-services", withExtension: "json", subdirectory: "Fixtures"))
        return try JSON(data: Data(contentsOf: url))[service][name]
    }

    private func song(_ title: String, by artists: [String], line: String? = nil, duration: TimeInterval?, isVideo: Bool = false) -> Song {
        Song(id: "dQw4w9WgXcQ", title: title, artistLine: line ?? artists.joined(separator: ", "),
             artists: artists.map { ArtistRef(id: nil, name: $0) }, duration: duration, isVideo: isVideo)
    }

    private func deezer(_ name: String, _ song: Song) throws -> URL? {
        SongMatching.best(ServiceSearch.deezerCandidates(try answer("deezer", name)), for: SongQuery(song))?.url
    }

    private func apple(_ name: String, _ song: Song) throws -> URL? {
        SongMatching.best(ServiceSearch.appleCandidates(try answer("apple", name)), for: SongQuery(song))?.url
    }

    private func jioSaavn(_ name: String, _ song: Song) throws -> URL? {
        SongMatching.best(ServiceSearch.jioSaavnCandidates(try answer("jiosaavn", name)), for: SongQuery(song))?.url
    }

    // MARK: Matching real answers

    @Test func findsTheStudioSongAmongItsRemixesLiveTakesAndCovers() throws {
        let cruelSummer = song("Cruel Summer", by: ["Taylor Swift"], duration: 178)
        #expect(try deezer("cruel-summer", cruelSummer)?.absoluteString == "https://www.deezer.com/track/737967292")
        #expect(try apple("cruel-summer", cruelSummer)?.absoluteString == "https://music.apple.com/in/album/cruel-summer/1468058165?i=1468058171")
        // JioSaavn only has other artists' songs of that name.
        #expect(try jioSaavn("cruel-summer", cruelSummer) == nil)
    }

    @Test func readsAMusicVideosTitle() throws {
        let video = song("Taylor Swift - Cruel Summer (Official Video)", by: ["Taylor Swift"], duration: 186, isVideo: true)
        #expect(try deezer("cruel-summer", video)?.absoluteString == "https://www.deezer.com/track/737967292")
    }

    @Test func aCreditIsNotAVersion() throws {
        let despacito = song("Despacito (feat. Daddy Yankee)", by: ["Luis Fonsi", "Daddy Yankee"], line: "Luis Fonsi & Daddy Yankee", duration: 229)
        #expect(try deezer("despacito", despacito)?.absoluteString == "https://www.deezer.com/track/623698142")
        // Apple writes the byline "Luis Fonsi & Daddy Yankee" and has a remix, a pop version and a Mandarin one too.
        #expect(try apple("despacito", despacito)?.absoluteString == "https://music.apple.com/in/album/despacito/1447401519?i=1447401620")
    }

    @Test func aRemixFindsTheRemix() throws {
        let remix = song("Despacito (Remix)", by: ["Luis Fonsi"], duration: 229)
        #expect(try deezer("despacito", remix)?.absoluteString == "https://www.deezer.com/track/623698182")
        let appleLink = try #require(try apple("despacito", remix))
        #expect(appleLink.absoluteString.contains("despacito-feat-justin-bieber-remix"))
    }

    @Test func kanaTitlesMatchAndTheFirstTakeIsAnotherRecording() throws {
        let yoru = song("夜に駆ける", by: ["YOASOBI"], duration: 261)
        #expect(try deezer("yoru", yoru)?.absoluteString == "https://www.deezer.com/track/824731152")
        let appleLink = try #require(try apple("yoru", yoru))
        #expect(appleLink.absoluteString.contains("%E5%A4%9C%E3%81%AB%E9%A7%86%E3%81%91%E3%82%8B"))
    }

    @Test func aFilmSongsSourceIsNotAVersion() throws {
        let kesariya = song("Kesariya (From \"Brahmastra\")", by: ["Pritam", "Arijit Singh", "Amitabh Bhattacharya"],
                            line: "Pritam, Arijit Singh & Amitabh Bhattacharya", duration: 268)
        #expect(try deezer("kesariya", kesariya)?.absoluteString == "https://www.deezer.com/track/1828361287")
        let appleLink = try #require(try apple("kesariya", kesariya))
        #expect(appleLink.absoluteString.contains("/kesariya-from-brahmastra/"))
        // JioSaavn lists the song beside its dance mix, remix and teaser, with HTML in its titles.
        let saavn = try #require(try jioSaavn("kesariya", kesariya))
        #expect(saavn.host() == "www.jiosaavn.com")
        #expect(!["dance", "remix", "teaser"].contains { saavn.absoluteString.contains($0) })
    }

    @Test func accentsFoldAndTheCloserLengthWins() throws {
        let hoppipolla = song("Hoppípolla", by: ["Sigur Rós"], duration: 268)
        #expect(try deezer("hoppipolla", hoppipolla)?.absoluteString == "https://www.deezer.com/track/607726822")
        // Apple has it at 4:36 and 4:28; the 4:28 one is this recording.
        #expect(try apple("hoppipolla", hoppipolla)?.absoluteString.contains("697318976") == true)
        let unaccented = song("Hoppipolla", by: ["Sigur Ros"], duration: 268)
        #expect(try deezer("hoppipolla", unaccented)?.absoluteString == "https://www.deezer.com/track/607726822")
    }

    @Test func symbolsInNamesAndBracketedSubtitles() throws {
        let praise = song("Praise The Lord (Da Shine) (feat. Skepta)", by: ["A$AP Rocky", "Skepta"], duration: 206)
        // Not the fan edit with the same title by someone else.
        #expect(try deezer("asap", praise)?.absoluteString == "https://www.deezer.com/track/503169162")
        let appleLink = try #require(try apple("asap", praise))
        #expect(appleLink.absoluteString.contains("praise-the-lord-da-shine-feat-skepta"))
    }

    @Test func aRemasterIsTheSameSongButALiveTakeIsNot() throws {
        let bohemian = song("Bohemian Rhapsody (Remastered 2011)", by: ["Queen"], duration: 355)
        #expect(try deezer("bohemian", bohemian)?.absoluteString == "https://www.deezer.com/track/4091937401")
        let appleLink = try #require(try apple("bohemian", bohemian))
        #expect(!appleLink.absoluteString.contains("live") && !appleLink.absoluteString.contains("cappella"))

        let live = song("Blinding Lights (Live)", by: ["The Weeknd"], duration: 253)
        #expect(try deezer("blinding-live", live)?.absoluteString == "https://www.deezer.com/track/2166259437")
        #expect(try apple("blinding-live", live)?.absoluteString.contains("blinding-lights-live") == true)
        let studio = song("Blinding Lights", by: ["The Weeknd"], duration: 200)
        #expect(try deezer("blinding-live", studio)?.absoluteString == "https://www.deezer.com/track/908604612")
    }

    @Test func karaokeAndTributesAreLeftOut() throws {
        let springDay = song("Spring Day", by: ["BTS"], duration: 274)
        #expect(try deezer("spring-day", springDay)?.absoluteString == "https://www.deezer.com/track/1783253587")
        // Only karaoke, piano and tribute copies by others: nothing.
        let candidates = try ServiceSearch.deezerCandidates(answer("deezer", "spring-day")).filter { $0.artist != "BTS" }
        #expect(SongMatching.best(candidates, for: SongQuery(springDay)) == nil)
    }

    @Test func aSongWithNoArtistIsNotGuessedAt() throws {
        let unknown = song("Cruel Summer", by: [], line: "", duration: 178)
        #expect(!SongQuery(unknown).isSearchable)
        #expect(try deezer("cruel-summer", unknown) == nil)
    }

    // MARK: Odd titles

    @Test(arguments: ["", "   ", "()", "[ ]", "- -", "\u{200B}\u{FEFF}", "…!?"])
    func aTitleWithNothingInItFindsNothing(title: String) {
        let query = SongQuery(song(title, by: ["Someone"], duration: 200))
        #expect(!query.isSearchable)
        let candidate = SongCandidate(title: title, artist: "Someone", duration: 200, url: URL(string: "https://www.deezer.com/track/1")!)
        #expect(SongMatching.best([candidate], for: query) == nil)
    }

    @Test func emojiTitlesAreComparedAsThemselves() {
        let fire = SongQuery(song("🔥🔥🔥", by: ["Someone"], duration: 120))
        #expect(fire.isSearchable)
        let same = SongCandidate(title: "🔥🔥🔥", artist: "Someone", duration: 121, url: URL(string: "https://www.deezer.com/track/1")!)
        let other = SongCandidate(title: "💧", artist: "Someone", duration: 120, url: URL(string: "https://www.deezer.com/track/2")!)
        #expect(SongMatching.best([other, same], for: fire)?.url == same.url)
    }

    @Test func aLongTitleIsCutAtAWord() {
        let title = String(repeating: "Supercalifragilistic ", count: 12) + "Finale"
        let query = SongQuery(song(title, by: ["Someone"], duration: 300))
        #expect(query.searchText.count <= SongMatching.longestSearch)
        #expect(query.searchText.split(separator: " ").allSatisfy { $0 == "Supercalifragilistic" })
        let unbroken = SongQuery(song(String(repeating: "あ", count: 400), by: ["X"], duration: 300))
        #expect(unbroken.searchText.count == SongMatching.longestSearch)
    }

    @Test func unclosedAndNestedBracketsDontLoseTheName() {
        #expect(SongMatching.parts(of: "Song (Live", artists: []).name == "Song")
        #expect(SongMatching.parts(of: "Song (Live", artists: []).version == ["Live"])
        #expect(SongMatching.parts(of: "Song (Remix (Extended))", artists: []).version == ["Remix (Extended)"])
        #expect(SongMatching.parts(of: "Song】", artists: []).name == "Song】")
        #expect(SongMatching.parts(of: "Jay-Z Song", artists: []).name == "Jay-Z Song")
        #expect(SongMatching.parts(of: "Song ft. Someone", artists: []).name == "Song")
        #expect(SongMatching.parts(of: "Song - 2011 Remaster", artists: []).version.isEmpty)
        #expect(SongMatching.parts(of: "Song – Acoustic", artists: []).version == ["Acoustic"])
    }

    @Test func folding() {
        #expect(SongMatching.normalized("Sigur Rós") == "sigur ros")
        #expect(SongMatching.normalized("Ｆｕｌｌ　Ｗｉｄｔｈ") == "full width")
        #expect(SongMatching.normalized("Rock &amp; Roll") == "rock and roll")
        #expect(SongMatching.normalized("ガ") == "ガ")
        #expect(SongMatching.normalized("Zero\u{200B}Width") == "zerowidth")
        #expect(SongMatching.normalized("Добрый вечер") == "добрыи вечер")
        #expect(SongMatching.normalized("नमस्ते") == "नमस्ते")
        #expect(SongMatching.artist("The Weeknd") == SongMatching.artist("Weeknd"))
    }

    @Test func oneLetterOffInALongTitle() {
        #expect(SongMatching.nearlyEqual("don t stop me now", "dont stop me now"))
        #expect(!SongMatching.nearlyEqual("hello", "hallo"))
        #expect(!SongMatching.nearlyEqual("song number one", "song number two"))
        #expect(SongMatching.editDistance(Array("kitten"), Array("sitting"), limit: 5) == 3)
    }

    @Test func versions() {
        #expect(SongMatching.sameVersion([], []) == true)
        #expect(SongMatching.sameVersion(["live"], ["live at wembley"]) == false)
        #expect(SongMatching.sameVersion(["live"], ["live remix"]) == nil)
        #expect(SongMatching.sameVersion([], ["acoustic"]) == nil)
        #expect(SongMatching.sameVersion(["sped up"], ["slowed reverb"]) == nil)
    }

    @Test func artistsAreWholeWords() {
        #expect(SongMatching.sharesAnArtist(["pritam"], "Pritam, Arijit Singh & Amitabh Bhattacharya"))
        #expect(SongMatching.sharesAnArtist(["daddy yankee"], "Luis Fonsi & Daddy Yankee"))
        #expect(SongMatching.sharesAnArtist(["she and him"], "She & Him"))
        #expect(SongMatching.sharesAnArtist(["earth wind and fire"], "Earth, Wind & Fire"))
        #expect(SongMatching.sharesAnArtist(["weeknd"], "The Weeknd x Someone"))
        #expect(SongMatching.sharesAnArtist([SongMatching.artist("The The")], "The The"))
        #expect(!SongMatching.sharesAnArtist(["ed"], "Ed Sheeran"))
        #expect(!SongMatching.sharesAnArtist(["taylor swift"], "Swift Keys"))
        #expect(!SongMatching.sharesAnArtist([], "anyone"))
        // A byline with no linked artists is read as its names.
        let unlinked = SongQuery(Song(id: "x", title: "Despacito", artistLine: "Luis Fonsi & Daddy Yankee", duration: 229))
        #expect(SongMatching.sharesAnArtist(unlinked.artists, "Luis Fonsi"))
    }

    // MARK: Requests and answers

    @Test func queriesAreEncodedSoServicesReadThemAsTyped() throws {
        let odd = SongQuery(song("C++ & You #1 / 100% ?", by: ["AC/DC"], duration: 200))
        let url = try #require(ServiceSearch.deezerSearch(odd))
        #expect(url.absoluteString.contains("%2B%2B"))
        #expect(!url.absoluteString.contains("#"))
        let items = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(items.first { $0.name == "q" }?.value == "C++ & You #1 / 100% ? AC/DC")

        let kana = try #require(ServiceSearch.appleSearch(SongQuery(song("夜に駆ける", by: ["YOASOBI"], duration: 261)), country: "IN"))
        let kanaItems = try #require(URLComponents(url: kana, resolvingAgainstBaseURL: false)?.queryItems)
        #expect(kanaItems.first { $0.name == "term" }?.value == "夜に駆ける YOASOBI")
        #expect(kanaItems.first { $0.name == "country" }?.value == "in")
    }

    @Test func storefronts() {
        #expect(ServiceSearch.storefront("IN") == "in")
        #expect(ServiceSearch.storefront("") == "us")
        #expect(ServiceSearch.storefront("419") == "us")
        #expect(ServiceSearch.usesJioSaavn(country: "IN"))
        #expect(!ServiceSearch.usesJioSaavn(country: "US"))
    }

    @Test func appleLinksLoseTheirTrackingTag() {
        let url = URL(string: "https://music.apple.com/in/album/cruel-summer/1468058165?i=1468058171&uo=4")!
        #expect(ServiceSearch.withoutTracking(url).absoluteString == "https://music.apple.com/in/album/cruel-summer/1468058165?i=1468058171")
    }

    @Test func isrcs() throws {
        #expect(ServiceSearch.isrc("us-ug1-19-01472") == "USUG11901472")
        #expect(ServiceSearch.isrc("not an isrc") == nil)
        #expect(ServiceSearch.isrc("USUG1190147") == nil)
        #expect(try ServiceSearch.deezerISRC(answer("deezerTrack", "cruel-summer")) == "USUG11901472")
        let missing = try #require(Bundle.module.url(forResource: "share-services", withExtension: "json", subdirectory: "Fixtures"))
        #expect(try ServiceSearch.deezerISRC(JSON(data: Data(contentsOf: missing))["deezerMissing"]) == nil)
        #expect(try ServiceSearch.deezerCandidates(JSON(data: Data(contentsOf: missing))["deezerMissing"]).isEmpty)
        #expect(ServiceSearch.musicBrainz(isrc: "USUG11901472")?.absoluteString == "https://musicbrainz.org/ws/2/isrc/USUG11901472?inc=url-rels&fmt=json")
        #expect(ServiceSearch.deezerTrack(id: "../etc") == nil)
    }

    @Test func musicBrainzGivesEachServicesSongPage() throws {
        let links = ServiceSearch.musicBrainzISRCLinks(try answer("musicbrainz", "USUM71607007"),
                                                     for: SongQuery(song("Despacito", by: ["Luis Fonsi"], duration: 229)))
        let byService = Dictionary(links.map { ($0.service, $0.url.absoluteString) }, uniquingKeysWith: { first, _ in first })
        #expect(links.count == byService.count)
        #expect(byService[.spotify] == "https://open.spotify.com/track/6habFhsOp2NvshLv26DqMb")
        #expect(byService[.soundCloud] == "https://soundcloud.com/luisfonsiofficial/despacito")
        #expect(byService[.qobuz] == "https://open.qobuz.com/track/57355780")
        #expect(byService[.amazonMusic] == "https://music.amazon.com/tracks/B07LHB2VKC")
        #expect(byService[.tidal] == "https://tidal.com/track/103378046")
        #expect(byService[.appleMusic] == "https://music.apple.com/us/song/1447401620")
        // Audiomack isn't one Koda offers.
        #expect(!links.contains { $0.url.host()?.contains("audiomack") == true })

        let yoru = ServiceSearch.musicBrainzISRCLinks(try answer("musicbrainz", "JPP301900716"),
                                                    for: SongQuery(song("夜に駆ける", by: ["YOASOBI"], duration: 261)))
        #expect(yoru.first { $0.service == .spotify }?.url.absoluteString == "https://open.spotify.com/track/6MCjmGYlw6mQVWRFVgBRvB")
    }

    @Test func musicBrainzISRCNeverBorrowsLinksFromAnotherVersion() throws {
        let json = try JSON(data: Data(#"""
            {"recordings":[
                {"title":"As It Was","disambiguation":"live at Wembley",
                 "relations":[{"url":{"resource":"https://open.spotify.com/track/liveFixture"}}]},
                {"title":"As It Was","relations":[]}
            ]}
            """#.utf8))
        let query = SongQuery(song("As It Was", by: ["Harry Styles"], duration: 167))
        #expect(ServiceSearch.musicBrainzISRCLinks(json, for: query).isEmpty)
    }

    @Test func musicBrainzSearchRejectsOtherVersionsArtistsAndLengths() throws {
        let json = try JSON(data: Data(#"""
            {"recordings":[
                {"id":"11111111-1111-1111-1111-111111111111","title":"As It Was (Live)","length":167000,
                 "artist-credit":[{"name":"Harry Styles"}]},
                {"id":"22222222-2222-2222-2222-222222222222","title":"As It Was","length":167000,
                 "artist-credit":[{"name":"Another Artist"}]},
                {"id":"33333333-3333-3333-3333-333333333333","title":"As It Was","length":200000,
                 "artist-credit":[{"name":"Harry Styles"}]},
                {"id":"53969964-673a-4407-9396-3087be9245f6","title":"As It Was","length":167000,
                 "artist-credit":[{"name":"Harry Styles"}]}
            ]}
            """#.utf8))
        let query = SongQuery(song("As It Was", by: ["Harry Styles"], duration: 167))
        let url = try #require(ServiceSearch.musicBrainzSearch(query))
        let components = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(components.queryItems?.first { $0.name == "query" }?.value == #"recording:"As It Was" AND artist:"Harry Styles""#)
        let recording = ServiceSearch.musicBrainzMatch(json, for: query)
        #expect(recording?.url.lastPathComponent == "53969964-673a-4407-9396-3087be9245f6")
        #expect(ServiceSearch.musicBrainzRecording(id: "../search") == nil)
    }

    @Test(arguments: [true, false])
    func spotifyFallbackAfterEmptyDeezer(hasRecording: Bool) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [ShareFallbackURLProtocol.self]
        let finder = SongLinkFinder(session: URLSession(configuration: configuration))
        let input = song(hasRecording ? "As It Was" : "No Matching Recording", by: ["Harry Styles"], duration: 167)
        var spotify: [ServiceLink] = []
        var deezerMissing = false
        for await event in finder.links(for: input, country: "US") {
            if case .found(let link) = event, link.service == .spotify { spotify.append(link) }
            if case .missing(.deezer) = event { deezerMissing = true }
        }
        #expect(deezerMissing)
        #expect(spotify.count == 1)
        let link = try #require(spotify.first)
        #expect(link.isSearch == !hasRecording)
        if hasRecording {
            #expect(link.url.absoluteString == "https://open.spotify.com/track/4Dvkj6JhhA12EX05fT7y2e")
        } else {
            #expect(link.url.path.hasPrefix("/search/"))
        }
    }

    @Test func spotifyIsASearchWhenItIsNotKnown() throws {
        let url = try #require(ServiceSearch.spotifySearch(SongQuery(song("Despacito (feat. Daddy Yankee)", by: ["Luis Fonsi"], duration: 229))))
        #expect(url.absoluteString == "https://open.spotify.com/search/Despacito%20Luis%20Fonsi")
    }

    @Test func youTubeLinksComeFromTheVideoId() {
        #expect(ServiceSearch.youTubeLinks(videoId: "dQw4w9WgXcQ").map(\.url.absoluteString) ==
                ["https://music.youtube.com/watch?v=dQw4w9WgXcQ", "https://www.youtube.com/watch?v=dQw4w9WgXcQ"])
        #expect(ServiceSearch.youTubeLinks(videoId: "a&b=c").isEmpty)
        #expect(ServiceSearch.youTubeLinks(videoId: "").isEmpty)
    }

    @Test(arguments: [
        ("https://open.spotify.com/track/6habFhsOp2NvshLv26DqMb", MusicService.spotify),
        ("https://open.spotify.com/album/1", nil),
        ("https://music.apple.com/us/song/1447401620", .appleMusic),
        ("https://music.apple.com/in/album/despacito/1447401519?i=1447401620", .appleMusic),
        ("https://music.apple.com/in/album/despacito/1447401519", nil),
        ("https://music.youtube.com/watch?v=x", .youTubeMusic),
        ("https://www.youtube.com/watch?v=x", .youTube),
        ("https://youtube.com/watch?v=x", .youTube),
        ("https://youtube.com/channel/UC1", nil),
        ("https://www.deezer.com/track/1", .deezer),
        ("https://www.deezer.com/en/track/1", .deezer),
        ("https://deezer.com/album/1", nil),
        ("https://tidal.com/track/1", .tidal),
        ("https://tidal.com/browse/track/1", .tidal),
        ("https://music.amazon.com/tracks/B07", .amazonMusic),
        ("https://soundcloud.com/artist/song", .soundCloud),
        ("https://soundcloud.com/artist/sets", nil),
        ("https://soundcloud.com/artist", nil),
        ("https://www.jiosaavn.com/song/kesariya/AgIAQyBeWlI", .jioSaavn),
        ("https://open.qobuz.com/track/1", .qobuz),
        ("http://open.spotify.com/track/1", nil),
        ("https://example.com/track/1", nil),
    ] as [(String, MusicService?)])
    func linksAreReadBySiteAndPage(link: String, service: MusicService?) throws {
        #expect(MusicService(songURL: try #require(URL(string: link))) == service)
    }

    @Test func everyServiceIsOfferedInOneOrder() {
        #expect(SongLinkFinder.services(country: "US").first == .spotify)
        #expect(!SongLinkFinder.services(country: "US").contains(.jioSaavn))
        #expect(SongLinkFinder.services(country: "IN").contains(.jioSaavn))
    }

    /// Against the live services: `KODA_LIVE=1 swift test --filter liveSongLinks`.
    @Test(.enabled(if: ProcessInfo.processInfo.environment["KODA_LIVE"] == "1"),
          arguments: [
              Song(id: "ic8j13piAhQ", title: "Cruel Summer", artistLine: "Taylor Swift",
                   artists: [ArtistRef(id: nil, name: "Taylor Swift")], duration: 178),
              Song(id: "BddP6PYo2gs", title: "Kesariya (From \"Brahmastra\")", artistLine: "Pritam, Arijit Singh & Amitabh Bhattacharya",
                   artists: [ArtistRef(id: nil, name: "Pritam"), ArtistRef(id: nil, name: "Arijit Singh")], duration: 268),
              Song(id: "x8VYWazR5mE", title: "夜に駆ける", artistLine: "YOASOBI", artists: [ArtistRef(id: nil, name: "YOASOBI")], duration: 261),
          ])
    func liveSongLinks(song: Song) async {
        let finder = SongLinkFinder()
        var found: [MusicService: ServiceLink] = [:]
        var missing: [MusicService] = []
        for await event in finder.links(for: song, country: "IN") {
            switch event {
            case .found(let link): found[link.service] = link
            case .missing(let service): missing.append(service)
            }
        }
        for service in SongLinkFinder.services(country: "IN") {
            print("\(song.title) · \(service.name): \(found[service].map { ($0.isSearch ? "search " : "") + $0.url.absoluteString } ?? "none")")
        }
        #expect(Set(found.keys).union(missing).count == SongLinkFinder.services(country: "IN").count)
        #expect(found[.deezer] != nil)
        #expect(found[.appleMusic] != nil)
        // A second look is answered from memory.
        var again = 0
        for await event in finder.links(for: song, country: "IN") { if case .found = event { again += 1 } }
        #expect(again == found.count)
    }
}

/// The full resolver sees the empty Deezer payload from the report. Only MusicBrainz
/// can supply a direct Spotify link; the negative case stays a labelled search.
private final class ShareFallbackURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: 200,
                                                                    httpVersion: nil, headerFields: nil) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        let payload: String
        switch (url.host, url.path) {
        case ("api.deezer.com", "/search/track"):
            payload = #"{"total":66,"data":[]}"#
        case ("musicbrainz.org", "/ws/2/recording"):
            let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                .first { $0.name == "query" }?.value
            if query == #"recording:"As It Was" AND artist:"Harry Styles""# {
                payload = #"{"recordings":[{"id":"53969964-673a-4407-9396-3087be9245f6","title":"As It Was","length":167000,"artist-credit":[{"name":"Harry Styles"}]}]}"#
            } else {
                payload = #"{"recordings":[]}"#
            }
        case ("musicbrainz.org", "/ws/2/recording/53969964-673a-4407-9396-3087be9245f6"):
            payload = #"{"id":"53969964-673a-4407-9396-3087be9245f6","relations":[{"url":{"resource":"https://open.spotify.com/track/4Dvkj6JhhA12EX05fT7y2e"}}]}"#
        default:
            payload = #"{"results":[]}"#
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(payload.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
