import Foundation
import MediaPlayer
import Testing
@testable import KodaCore

/// Podcasts: reading shows and episodes, and remembering what was heard. The show and its
/// playlist are one real podcast, captured signed out in December 2026.
@Suite struct PodcastParserTests {
    let showId = "MPSPPLPNW_gerXa4Pc8S2qoUQc5e8Ir97RLuVW"

    private func page() throws -> PodcastPage {
        try #require(Pages.podcast(show: fixture("podcast-show"), list: fixture("podcast-playlist"), id: showId))
    }

    @Test func aShowIsItsPageAndItsPlaylistTogether() throws {
        let page = try page()
        #expect(page.podcast.id == showId)
        #expect(page.podcast.title == "Huberman Lab")
        #expect(page.podcast.playlistId == "PLPNW_gerXa4Pc8S2qoUQc5e8Ir97RLuVW")
        #expect(page.podcast.link.absoluteString == "https://music.youtube.com/playlist?list=PLPNW_gerXa4Pc8S2qoUQc5e8Ir97RLuVW")
        #expect(page.episodes.map(\.id) == ["P6OZG0k3w_U", "U1mH5TvJCYc", "FKK-gwyFvz8"])
        let first = try #require(page.episodes.first)
        #expect(first.isEpisode)
        #expect(!first.isVideo)
        #expect(first.artistLine == "Huberman Lab")
        #expect(first.album == nil)
        #expect(first.duration == 9423, "the playlist's exact length, not the card's 2 hr 37 min")
        #expect(first.episode == EpisodeInfo(showId: showId, published: "Dec 21, 2026"))
        #expect(first.artwork != nil)
        #expect(first.show?.id == showId)
    }

    @Test func eitherPageAloneIsEnough() throws {
        let cards = try #require(Pages.podcast(show: fixture("podcast-show"), list: nil, id: showId))
        #expect(cards.episodes.map(\.duration) == [9420, 2220, 8820])
        #expect(cards.episodes.map { $0.episode?.published } == ["1d ago", "5d ago", "Dec 14"])
        #expect(cards.episodes.allSatisfy { $0.episode?.showId == showId && $0.artistLine == "Huberman Lab" })
        #expect(Pages.podcast(show: nil, list: nil, id: showId) == nil)
    }

    /// A show whose playlist runs oldest first still opens on its newest episodes, with their
    /// exact lengths where the playlist has them.
    @Test func anOldestFirstPlaylistDoesntTurnTheShowAround() throws {
        let list = try fixture("podcast-playlist")
        var root = try #require(list.raw as? [String: Any])
        func reversed(_ node: Any) -> Any {
            if var dict = node as? [String: Any] {
                if var shelf = dict["musicPlaylistShelfRenderer"] as? [String: Any], let rows = shelf["contents"] as? [Any] {
                    shelf["contents"] = Array(rows.reversed())
                    dict["musicPlaylistShelfRenderer"] = shelf
                    return dict
                }
                return dict.mapValues(reversed)
            }
            return (node as? [Any])?.map(reversed) ?? node
        }
        root = try #require(reversed(root) as? [String: Any])
        let page = try #require(Pages.podcast(show: fixture("podcast-show"), list: JSON(root), id: showId))
        #expect(page.episodes.map(\.id) == ["P6OZG0k3w_U", "U1mH5TvJCYc", "FKK-gwyFvz8"])
        #expect(page.episodes.first?.duration == 9423)
    }

    @Test func searchKeepsShowsAndEpisodesApartFromMusic() throws {
        let results = Pages.search(try fixture("search-all"))
        #expect(results.podcasts.map(\.title) == ["THE WEEKEND SHOW with MeidasTouch", "Call Her Daddy Podcast", "Our Weeknd Videos XO"])
        #expect(results.podcasts.first?.author == "FIVE MINUTE NEWS")
        #expect(results.podcasts.allSatisfy { $0.id.hasPrefix("MPSP") })
        #expect(results.episodes.count == 3)
        let episode = try #require(results.episodes.first)
        #expect(episode.artistLine == "THE TRUTH ABOUT JUSTIN & HAILEY BIEBER | Shallon Lester", "the show, not the date before it")
        #expect(episode.episode?.published == "May 17, 2019")
        #expect(episode.episode?.showId?.hasPrefix("MPSP") == true)
        #expect(!(results.songs + results.videos + results.topSongs).contains { $0.isEpisode })
        #expect(!results.playlists.contains { $0.id.hasPrefix("MPSP") })
    }

    @Test func exploresPopularEpisodesAreEpisodesAndNotSongs() throws {
        let page = Pages.shelves(try fixture("explore"))
        let shelves = Pages.podcastShelves(page)
        #expect(shelves.map(\.title) == ["Popular episodes"])
        let episodes = shelves.flatMap(\.items).compactMap { item -> Song? in if case .song(let song) = item { song } else { nil } }
        #expect(!episodes.isEmpty)
        #expect(episodes.allSatisfy { $0.isEpisode && !$0.artistLine.isEmpty && $0.episode?.showId != nil && ($0.duration ?? 0) > 0 })
        #expect(!page.songs.contains { $0.isEpisode })
        // Songs a label put in a "podcast" are marked as episodes too, with no show: still songs.
        let trending = try #require(page.shelves.first { $0.title == "Trending" })
        #expect(trending.items.contains { $0.id == "s:hpNimBHa1zI" })
        #expect(page.songs.contains { $0.id == "hpNimBHa1zI" })
    }

    @Test func aQueueEntryThatIsAnEpisodeSaysSo() throws {
        let panel = JSON([
            "videoId": "P6OZG0k3w_U",
            "title": ["runs": [["text": "How Psychedelics Change Your Brain"]]],
            "longBylineText": ["runs": [["text": "Huberman Lab", "navigationEndpoint": ["browseEndpoint": ["browseId": showId]]],
                                        ["text": " • "], ["text": "Dec 21, 2026"]]],
            "lengthText": ["runs": [["text": "2:37:03"]]],
            "navigationEndpoint": ["watchEndpoint": ["videoId": "P6OZG0k3w_U", "watchEndpointMusicSupportedConfigs":
                ["watchEndpointMusicConfig": ["musicVideoType": "MUSIC_VIDEO_TYPE_PODCAST_EPISODE"]]]],
        ] as [String: Any])
        let song = try #require(Rows.song(panel: panel))
        #expect(song.isEpisode)
        #expect(song.artistLine == "Huberman Lab")
        #expect(song.duration == 9423)
    }

    @Test func spokenLengths() {
        #expect(Rows.spokenDuration(" • 2 hr 37 min") == 9420)
        #expect(Rows.spokenDuration("37 min") == 2220)
        #expect(Rows.spokenDuration("45 sec") == 45)
        #expect(Rows.spokenDuration("1d ago") == nil)
        #expect(Rows.spokenDuration("Dec 14") == nil)
        #expect(Rows.spokenDuration("") == nil)
    }

    /// Songs saved before Koda had podcasts load as the songs they were.
    @Test func aSongSavedBeforePodcastsStillLoads() throws {
        let old = Data(#"{"id":"a","title":"A","artistLine":"X","artists":[],"isVideo":false}"#.utf8)
        let song = try JSONDecoder().decode(Song.self, from: old)
        #expect(!song.isEpisode)
    }
}

@MainActor
@Suite struct PodcastLibraryTests {
    let show = PodcastSummary(id: "MPSPPL1", title: "The Show", author: "Someone")
    let one = Song(id: "one", title: "One", artistLine: "The Show", duration: 3600, episode: EpisodeInfo(showId: "MPSPPL1"))
    let two = Song(id: "two", title: "Two", artistLine: "The Show", duration: 3600, episode: EpisodeInfo(showId: "MPSPPL1"))

    private func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appending(path: "podcasts-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test func anEpisodePicksUpWhereItWasLeft() {
        let podcasts = Library(directory: nil).podcasts
        #expect(podcasts.resumePoint(of: one) == 0)
        podcasts.note(one, at: 4, of: 3600)
        #expect(podcasts.progress.isEmpty, "a tap on the wrong row leaves nothing behind")
        podcasts.note(one, at: 1200, of: 3605)
        #expect(podcasts.resumePoint(of: one) == 1200)
        #expect(podcasts.underway.map(\.episode.id) == ["one"])
        #expect(podcasts.underway.first?.left == 2405)
        // Rewound to the top on purpose, it stays at the top.
        podcasts.note(one, at: 0, of: 3605)
        #expect(podcasts.resumePoint(of: one) == 0)
        #expect(podcasts.underway.isEmpty)
    }

    @Test func theCreditsCountAsPlayedAndPlayingAgainStartsOver() {
        let podcasts = Library(directory: nil).podcasts
        podcasts.note(one, at: 3500, of: 3600)
        #expect(!podcasts.isPlayed(one))
        podcasts.note(one, at: 3540, of: 3600)
        #expect(podcasts.isPlayed(one))
        #expect(podcasts.resumePoint(of: one) == 0)
        #expect(podcasts.underway.isEmpty)
        // Its first seconds, played again, don't lose the mark; going on listening does.
        podcasts.note(one, at: 5, of: 3600)
        #expect(podcasts.isPlayed(one))
        podcasts.note(one, at: 60, of: 3600)
        #expect(!podcasts.isPlayed(one))
        #expect(podcasts.resumePoint(of: one) == 60)
    }

    /// Play on a show means the episode being heard, then the newest one not heard yet.
    @Test func whatAShowsPlayButtonPlays() {
        let podcasts = Library(directory: nil).podcasts
        #expect(podcasts.next(among: [one, two]) == 0)
        podcasts.setPlayed(one, true)
        #expect(podcasts.next(among: [one, two]) == 1)
        podcasts.note(one, at: 300, of: 3600, on: Date(timeIntervalSince1970: 1))
        podcasts.note(two, at: 300, of: 3600, on: Date(timeIntervalSince1970: 2))
        #expect(podcasts.next(among: [one, two]) == 1)
        podcasts.setPlayed(one, true)
        podcasts.setPlayed(two, true)
        #expect(podcasts.next(among: [one, two]) == 0)
    }

    @Test func anEpisodeIsNeverALikedSong() {
        let library = Library(directory: nil)
        library.toggleLike(one)
        #expect(library.liked.isEmpty)
    }

    @Test func markingPlayedAndUnplayedByHand() {
        let podcasts = Library(directory: nil).podcasts
        podcasts.setPlayed(one, true)
        #expect(podcasts.isPlayed(one))
        podcasts.setPlayed(one, false)
        #expect(podcasts.progress.isEmpty)
    }

    @Test func theEpisodeHeardLastComesFirst() {
        let podcasts = Library(directory: nil).podcasts
        podcasts.note(one, at: 100, of: 3600, on: Date(timeIntervalSince1970: 10))
        podcasts.note(two, at: 100, of: 3600, on: Date(timeIntervalSince1970: 20))
        #expect(podcasts.underway.map(\.episode.id) == ["two", "one"])
        podcasts.note(one, at: 105, of: 3600, on: Date(timeIntervalSince1970: 30))
        #expect(podcasts.underway.map(\.episode.id) == ["one", "two"])
    }

    /// Half-heard episodes outlast finished ones when there are too many to keep.
    @Test func finishedEpisodesAreForgottenFirst() {
        let podcasts = Library(directory: nil).podcasts
        podcasts.note(one, at: 100, of: 3600, on: Date(timeIntervalSince1970: 1))
        for index in 0..<PodcastLibrary.progressLimit {
            podcasts.setPlayed(Song(id: "p\(index)", title: "P", artistLine: "S", duration: 60, episode: EpisodeInfo()), true,
                               on: Date(timeIntervalSince1970: TimeInterval(10 + index)))
        }
        #expect(podcasts.progress.count == PodcastLibrary.progressLimit)
        #expect(podcasts.resumePoint(of: one) == 100)
        #expect(podcasts.progress["p0"] == nil)
    }

    @Test func eachProfileKeepsItsOwn() throws {
        let first = try folder(), second = try folder()
        let library = Library(directory: first)
        library.podcasts.toggleFollow(show)
        library.podcasts.note(one, at: 1200, of: 3600)
        library.open(directory: second)
        #expect(library.podcasts.shows.isEmpty)
        #expect(library.podcasts.progress.isEmpty)
        library.open(directory: first)
        #expect(library.podcasts.shows == [show])
        #expect(library.podcasts.resumePoint(of: one) == 1200)
    }

    @Test func clearingTheHistoryForgetsEpisodesButKeepsShows() {
        let library = Library(directory: nil)
        library.podcasts.toggleFollow(show)
        library.podcasts.note(one, at: 1200, of: 3600)
        library.clearHistory()
        #expect(library.podcasts.progress.isEmpty)
        #expect(library.podcasts.isFollowing(show.id))
    }

    @Test func aBackupCarriesThem() throws {
        let library = Library(directory: nil)
        library.podcasts.toggleFollow(show)
        library.podcasts.note(one, at: 1200, of: 3600, on: Date(timeIntervalSince1970: 100))
        let data = try #require(library.backupData())
        let other = Library(directory: nil)
        try other.restore(from: data)
        #expect(other.podcasts.shows == [show])
        #expect(other.podcasts.resumePoint(of: one) == 1200)
    }

    @Test func followingIsToldToTheAccountAndSyncedBack() {
        let library = Library(directory: nil)
        var told: [LibraryChange] = []
        library.onChange = { told.append($0) }
        library.podcasts.toggleFollow(show)
        #expect(told == [.podcast(show, true)])

        var mirror = AccountMirror()
        for change in told { mirror.queue(change) }
        let theirs = PodcastSummary(id: "MPSPPL2", title: "Theirs")
        library.reconcile(with: AccountLibrary(podcasts: [theirs]), mirror: &mirror)
        #expect(library.podcasts.shows.map(\.id) == ["MPSPPL2", "MPSPPL1"], "a follow not sent yet stays")
        // The page couldn't be read this time: nothing goes for it.
        library.reconcile(with: AccountLibrary(podcasts: nil), mirror: &mirror)
        #expect(library.podcasts.shows.count == 2)
        // Unfollowed on the account.
        library.reconcile(with: AccountLibrary(podcasts: []), mirror: &mirror)
        #expect(library.podcasts.shows.map(\.id) == ["MPSPPL1"])
        #expect(told.count == 1, "what the account brings isn't sent back to it")
    }
}

/// What the player does with an episode before any sound: nothing here waits for YouTube.
@MainActor
@Suite struct EpisodePlaybackTests {
    let episode = Song(id: "episode", title: "One", artistLine: "The Show", duration: 3600, episode: EpisodeInfo(showId: "MPSPPL1"))
    let song = Song(id: "song", title: "A Song", artistLine: "Someone", duration: 200)

    private func player() -> Player {
        let player = Player(music: YouTubeMusic(defaultsSuite: "koda.episodetests"))
        player.resumePoint = { _ in 1200 }
        return player
    }

    @Test func anEpisodeStartsWhereItWasLeftAndASongAtTheTop() {
        let player = player()
        player.play([episode, song])
        #expect(player.position() == 1200)
        player.jump(to: player.upcoming[0].id)
        #expect(player.current?.id == "song")
        #expect(player.position() == 0)
        player.stop()
    }

    @Test func nextWithNothingAfterAnEpisodeKeepsItsPlace() {
        let player = player()
        player.startRadio(from: episode)
        player.next()
        #expect(player.current?.id == "episode")
        #expect(player.position() == 1200)
        #expect(player.wantsToPlay)
        player.stop()
    }

    @Test func previousGoesBackALittleInAnEpisodeRatherThanToTheTop() {
        let player = player()
        player.play([song, episode], startAt: 1)
        player.previous()
        #expect(player.current?.id == "episode")
        #expect(player.position() > 1100)
        player.stop()
    }

    @Test func theLockScreenSkipsWithinAnEpisodeOnly() {
        let player = player()
        let commands = MPRemoteCommandCenter.shared()
        player.play([episode])
        #expect(commands.skipForwardCommand.isEnabled)
        #expect(commands.skipBackwardCommand.isEnabled)
        player.offersTransport = false
        #expect(!commands.skipForwardCommand.isEnabled)
        player.offersTransport = true
        player.play([song])
        #expect(!commands.skipForwardCommand.isEnabled)
        player.stop()
    }
}
