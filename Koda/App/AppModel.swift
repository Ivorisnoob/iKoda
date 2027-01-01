import KodaCore
import MediaPlayer
import SwiftUI

/// The app's long-lived objects, shared through the environment.
@MainActor
@Observable
final class AppModel {
    let music: YouTubeMusic
    let player: Player
    let library: Library
    let lyrics = LyricsClient()
    /// Animated album covers; the loops live in Caches, which the system may clear.
    let motionArtwork: MotionArtwork
    /// Albums whose animated covers are known, by YouTube album id, read once at launch and added
    /// to as pages find them: an album page lays itself out around the tall loop from its first
    /// frame when it's known, rather than shifting when it arrives.
    @ObservationIgnored var albumMotion: [String: MotionArtwork.Covers] = [:]
    let sleepTimer: SleepTimer
    /// Everyone who uses Koda on this device; the library is the active profile's.
    let roster: ProfileRoster
    let profilePhotos: ProfilePhotos
    /// The active profile's Home, shared by the phone's tab and the Mac's page; a new one per profile.
    private(set) var home: HomeModel
    /// The active profile's plays and the recaps told from them (Koda/Recap).
    let recap: RecapModel
    /// A recap's story asked for from outside a page (its notification, Siri), shown over the app.
    var recapStory: RecapPeriod?
    let settings = AppSettings()
    let downloads: Downloads
    /// Videos kept to watch without a connection (`VideoDownloads`).
    let videoDownloads: VideoDownloads
    /// A video whose download sheet is open (Download… in its menu or on its page).
    var videoDownloadTarget: Video?
    /// Keep offline (everywhere): saved albums, playlists and own playlists whose songs stay downloaded.
    let keeper: OfflineKeeper
    /// Something another device sent here to play, offered rather than played: a song or video
    /// opened there (Send to Device's Open There), or one played there too long ago.
    var sentOffer: SentOffer?
    let lastFM: LastFM
    /// The video player, beside the songs' (Koda/Video).
    let videos: VideoPlayback
    /// The playing song on Discord; the Mac only, where the Discord app takes it from Koda directly.
    let discord: DiscordPresence?
    /// Koda Cloud: the active profile's library in step with its other devices (Koda/Cloud).
    let cloud: CloudService
    /// Koda Cloud's live connection: the profile's other devices that are on, what they play,
    /// controlling them and Play Here (Cloud/CloudLive.swift).
    let live: CloudLive
    /// Friends of the active profile's Koda Cloud account, and the room this device is in.
    let friends: CloudFriends
    /// What Friends has open over the app, and its banners and notifications (Friends/).
    let friendsUI = FriendsUI()

    var isNowPlayingPresented = false
    /// A song list is selecting (iPhone): the mini player steps away with the tab bar, as
    /// Music's does, or it sat over the selection's action bar.
    var isSelectingSongs = false
    /// The panel Now Playing should show when it next opens or is already open: the Mac's
    /// player bar and menu bar open lyrics and the queue directly.
    var requestedPanel: NowPlayingView.Panel?
    /// The Mac's lyrics or queue beside the page, as Music shows them; nil when closed.
    var sidePanel: MacSidePanel?
    /// Profile and Settings, opened from Home or from the Mac's Settings menu item.
    var isProfilePresented = false
    /// File → New Playlist… on the Mac: the window asks for the name.
    var isNamingPlaylist = false
    /// A sidebar place for the Mac's window to go to, asked for from elsewhere, e.g. Settings.
    var requestedMacSection: MacSection?
    /// The playing song's colours, kept ready for Now Playing while it is closed.
    let nowPlayingPalette = PaletteModel()
    /// New releases of Koda: installed on the Mac, announced on the iPhone.
    let updates = UpdateCenter()
    /// Set to switch tabs from anywhere, e.g. "Go to artist" inside Now Playing.
    var selectedTab: AppTab = .home
    /// A page to open on the current tab's stack.
    var pendingRoute: Route?
    /// Songs waiting for the listener to pick a playlist for them.
    var playlistTarget: PlaylistTarget?
    /// The song the share sheet is finding on other services.
    var shareTarget: ShareTarget?
    /// The speed and pitch sheet is asked for (`speedAndPitch(whenOnTop:)`).
    var isAdjustingSpeed = false
    /// Finds songs on Spotify, Apple Music and the rest for the share sheet, and remembers
    /// what it found this run.
    let songLinks = SongLinkFinder(appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
    /// A shared link that could not be opened, shown as an alert.
    var linkError: String?
    /// A Spotify link being found on YouTube Music (`SpotifyImportSheet`).
    var spotifyTarget: SpotifyTarget?
    /// Turns Spotify links into YouTube Music songs, albums and playlists.
    let spotify: SpotifyResolver
    /// The sheet that adds a profile, asked for from a toolbar menu, the profile page or the Mac's sidebar.
    var isAddingProfile = false
    /// The pane the Mac's Settings window should show when it next opens or is already open.
    var requestedSettingsPane: MacSettingsPane?
    /// Onboarding over the app: the whole welcome on a first launch, or only taste setup when
    /// asked for again from Settings.
    var onboarding: OnboardingView.Start?
    /// Signed-in profiles' cookies (see Accounts.swift).
    let keychain: AccountKeychain
    /// The active profile's library is being brought in step with its account.
    var isSyncingAccount = false
    /// Session changes and writes to the account, one at a time and in the order asked, so a
    /// like is always sent as the profile it was made in, even after a quick switch.
    @ObservationIgnored var accountWork: Task<Void, Never>?
    /// The Keychain was locked when the active profile's session was read; read it again when the app comes back.
    @ObservationIgnored var needsSessionRead = false
    @ObservationIgnored var lastAccountSync: [UUID: Date] = [:]
    @ObservationIgnored var syncTask: Task<Void, Never>?
    /// Numbers each sync, so one that was overtaken doesn't clear `isSyncingAccount` for the next.
    @ObservationIgnored var syncRound = 0
    /// Each signed-in profile's `AccountMirror`, read from its folder on first use.
    @ObservationIgnored var mirrors: [UUID: AccountMirror] = [:]
    /// When a play has been heard long enough to go to the account's YouTube history.
    @ObservationIgnored var historyThreshold = HeardThreshold()
    /// Channels subscribed to or left from Koda this run, by id: newer than any page loaded
    /// before the change, so every page shows the same answer.
    var subscriptions: [String: Bool] = [:]
    /// The channels the active account subscribes to (the Mac's sidebar, the iPhone's Library);
    /// nil until asked for, empty signed out.
    var subscribedChannels: [ChannelRef]?
    var channelsByUpload: [ChannelRef] = []
    /// The active profile's video feeds, kept while the app runs: switching modes or sidebar
    /// places shows them at once instead of asking YouTube again.
    @ObservationIgnored private var videoFeeds: [VideoFeedModel.Kind: VideoFeedModel] = [:]
    /// Videos rated from Koda this run, by id, for the same reason.
    var videoRatings: [String: LikeStatus] = [:]
    /// Videos known to be in the account's Watch Later (true) or taken out (false): saved or
    /// removed from Koda this run, or seen on the Watch Later page. YouTube's other pages don't say.
    var watchLater: [String: Bool] = [:]
    /// The muted preview a video thumbnail plays while the pointer rests on it (Mac).
    let videoPreview = VideoHoverPreview()
    /// The video being reported to the account's YouTube history, and whose account it is.
    @ObservationIgnored var videoHistory: (session: VideoWatchSession, profile: UUID)?
    /// The widgets (iPhone and Mac), kept in step from here.
    @ObservationIgnored private var widgetBridge: WidgetBridge?
    #if os(iOS)
    /// The iPhone's downloads Live Activity.
    @ObservationIgnored private var downloadActivity: DownloadActivityController?
    #endif

    struct ShareTarget: Identifiable {
        let id = UUID()
        let song: Song
    }

    struct SpotifyTarget: Identifiable {
        let id = UUID()
        let url: URL
    }

    struct PlaylistTarget: Identifiable {
        let id = UUID()
        let songs: [Song]
        /// The Mac's New Playlist… asks only for a name; everything else opens the playlist checklist.
        var onlyNew = false
    }

    init() {
        let directory = URL.applicationSupportDirectory.appending(path: "Koda")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let keychain = AccountKeychain(directory: directory)
        self.keychain = keychain
        music = YouTubeMusic(accounts: AccountSessions(store: keychain))
        spotify = SpotifyResolver(music: music, appVersion: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "1.0")
        // A song that reached the player without its album is asked about once, so it can have its cover too.
        motionArtwork = MotionArtwork(directory: URL.cachesDirectory.appending(path: "MotionArtwork")) { [music] id in
            try await music.songDetails(id)?.album
        }
        player = Player(music: music, storageDirectory: directory)
        videos = VideoPlayback(music: music)
        // Before profiles the name lived in the defaults and the library at the top of the folder;
        // the roster moves both into the first profile.
        roster = ProfileRoster(root: directory, legacyName: UserDefaults.standard.string(forKey: "koda.profile.name"))
        profilePhotos = ProfilePhotos(roster: roster)
        library = Library(directory: roster.folder(for: roster.activeID))
        cloud = CloudService(library: library)
        cloud.profileName = { [roster] in roster.active.name }
        live = CloudLive(cloud: cloud, player: player, library: library, music: music)
        home = HomeModel(profile: roster.activeID)
        recap = RecapModel(library: library)
        sleepTimer = SleepTimer(player: player)
        let settings = settings
        // Songs can be gigabytes; they come back from YouTube, so they stay out of iCloud backups.
        var audioDirectory = directory.appending(path: "Audio")
        try? FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? audioDirectory.setResourceValues(values)
        let audio = AudioStore(directory: audioDirectory, cacheLimit: settings.cacheLimit.rawValue)
        player.audioStore = audio
        downloads = Downloads(store: audio, music: music)
        // Videos are hundreds of megabytes each and come back from YouTube, so they stay out of backups too.
        var videoDirectory = directory.appending(path: "Videos")
        try? FileManager.default.createDirectory(at: videoDirectory, withIntermediateDirectories: true)
        try? videoDirectory.setResourceValues(values)
        let videoDownloads = VideoDownloads(directory: videoDirectory, music: music)
        self.videoDownloads = videoDownloads
        // A downloaded video plays from its file, connection or not.
        videos.localFile = { id in videoDownloads.fileURL(for: id) }
        videoDownloads.onFinished = { _, file in
            guard Platform.isMac == false, settings.savesVideosToPhotos else { return }
            Task { try? await PhotosSaver.save(file) }
        }
        keeper = OfflineKeeper(downloads: downloads, music: music, library: library)
        cloud.keeper = keeper
        friends = CloudFriends(cloud: cloud, library: library, player: player, videos: videos) { !settings.savesListeningHistory }
        friends.live = live
        live.friends = friends
        cloud.friends = friends
        player.onSongStarted = { [videos] _ in
            // A song and a video never play over each other.
            videos.pause()
        }
        // A play enters the history once heard for 15 s, as on Android: skips leave nothing,
        // and each play keeps how long it was heard (what Recap is told from).
        player.onPlayCounted = { [library] id, song, started, heard in
            if settings.savesListeningHistory { library.recordPlay(song, at: started, heard: heard, id: id) }
        }
        // A play another device handed over with Play Here: the same play, under the moment it
        // started there, so the account's history keeps one play of it.
        player.onPlayCarried = { [library] id, song, started, heard in
            if settings.savesListeningHistory { library.recordCarriedPlay(song, at: started, heard: heard, id: id) }
        }
        player.onPlayHeard = { [library, cloud] id, heard in
            if settings.savesListeningHistory {
                library.amendPlay(id, heard: heard)
                cloud.heard(play: id, seconds: heard)
            }
        }
        videos.onWatch = { [library] video in
            if settings.savesListeningHistory { library.recordWatch(video) }
        }
        videos.resumePosition = { [library] id in library.videoProgress[id]?.resumeAt }
        videos.onProgress = { [library] id, position, duration in
            if settings.savesListeningHistory { library.setProgress(position, of: duration, for: id) }
        }
        videos.autoplays = { settings.autoplaysVideos }
        videos.defaultQuality = { settings.videoQuality }
        videos.skipsSponsors = { settings.skipsSponsors }
        videos.pauseMusic = { [player] in
            if player.wantsToPlay { player.pauseHere(from: "a video starting") }
        }
        player.onListened = { [library] song, seconds in
            if settings.savesListeningHistory, !song.isEpisode { library.addListening(seconds, to: song) }
        }
        // Episodes have their own place, Podcasts, with how far each got: not the history that
        // Recap, Home and the mixes are made from.
        player.resumePoint = { [library] episode in library.podcasts.resumePoint(of: episode) }
        player.onEpisodeProgress = { [library] episode, position, duration in
            if settings.savesListeningHistory { library.podcasts.note(episode, at: position, of: duration) }
        }
        player.onEpisodeFinished = { [library] episode in
            if settings.savesListeningHistory { library.podcasts.setPlayed(episode, true) }
        }
        player.isUnwanted = { [library] song in library.isHidden(song) }
        let lastFM = LastFM(directory: directory)
        self.lastFM = lastFM
        player.onItemStarted = { [lastFM, player] item in
            let song = item.song
            guard !song.isEpisode else { return }
            lastFM.started(item.id, artist: song.scrobbleArtist, track: song.title, album: song.album?.title ?? "",
                           duration: song.duration ?? player.duration, isVideo: song.isVideo)
        }
        lastFM.isPaused = !settings.savesListeningHistory
        // Play Here hands a play on with whether it was scrobbled, so it is scrobbled once.
        live.scrobbled = { [lastFM] occurrence in lastFM.hasScrobbled(occurrence) }
        live.carryScrobble = { [lastFM] occurrence, heard, started, scrobbled in
            lastFM.carryOn(occurrence, heard: heard, startedAt: started, scrobbled: scrobbled)
        }
        // Plays that waited out a network failure or a rate limit go when it's over.
        Task { [lastFM] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(300))
                lastFM.syncSoon()
            }
        }
        player.onItemHeard = { [lastFM, player] item, seconds in
            let song = item.song
            guard !song.isEpisode else { return }
            lastFM.heard(seconds, speed: player.restingRate, of: item.id, artist: song.scrobbleArtist, track: song.title, album: song.album?.title ?? "",
                         duration: song.duration ?? player.duration, isVideo: song.isVideo)
        }
        // Paused listening history keeps the song off Discord too, as it does Last.fm.
        discord = Platform.isMac
            ? DiscordPresence(isAllowed: { [settings] in settings.sharesOnDiscord && settings.savesListeningHistory }, player: player)
            : nil
        if Platform.isMac, UserDefaults.standard.object(forKey: "volume") != nil {
            player.volume = UserDefaults.standard.float(forKey: "volume")
        }
        player.artworkLoader = { @MainActor url in
            guard let image = await ImagePipeline.shared.image(url, pixels: 600) else { return nil }
            return ImagePipeline.nowPlayingArtwork(image)
        }
        player.animatedArtworkLoader = { @MainActor [weak self] song in
            guard let self else { return [:] }
            return await LockScreenAnimatedArt.artwork(for: song, app: self)
        }
        connectAccounts()
        // Koda Cloud: a mark kept offline syncs, the account's profile name becomes this
        // profile's, and what another device sends here is carried out.
        keeper.onChange = { [cloud] in cloud.syncSoon(after: .seconds(1)) }
        cloud.onProfileName = { [roster] id, name in roster.update(id) { $0.name = name } }
        cloud.carryOutSent = { [weak self] action, item, from in self?.carryOutSent(action, item: item, from: from) }
        live.carryOutSent = { [weak self] action, item, from in self?.carryOutSent(action, item: item, from: from) }
        keeper.open(folder: roster.folder(for: roster.activeID))
        cloud.open(profile: roster.activeID, folder: roster.folder(for: roster.activeID))
        live.start()
        friendsUI.start(self)
        Task { [weak self, motionArtwork] in
            let known = await motionArtwork.knownAlbumCovers()
            self?.albumMotion.merge(known) { found, _ in found }
        }
        widgetBridge = WidgetBridge(player: player, library: library)
        updates.beforeRelaunch = { [weak self] in self?.saveState() }
        updates.start()
        #if os(iOS)
        downloadActivity = DownloadActivityController(downloads: downloads)
        #endif
        if settings.mode == .video { selectedTab = .videos }
        // Someone upgrading already has a library; the welcome is for a new install.
        if !settings.hasSeenOnboarding {
            if library.liked.isEmpty, library.recent.isEmpty, roster.profiles.count == 1, !roster.active.isSignedIn {
                onboarding = .welcome
                // Nothing to look back on yet: this season's "Recap is here" isn't for them.
                settings.setRecapSplashYear(RecapSplash.year(on: .now), for: roster.activeID)
                // Nor is the Christmas icon: the Home Screen has only just placed the usual one.
                if FestiveSeason.isSnowing(on: .now) { settings.festiveIconYear = FestiveSeason.christmasYear(of: .now) }
            } else {
                settings.hasSeenOnboarding = true
            }
        }
    }

    /// Make another profile the active one: its library replaces this one's everywhere at once,
    /// with no network, so a switch works offline and lands on the next frame. The queue keeps
    /// playing; what is listened to from here on counts for the new profile. Its account, if it
    /// has one, signs requests from here on and its library is brought in step behind.
    func switchProfile(to id: UUID) {
        guard id != roster.activeID, let profile = roster.profile(id) else { return }
        let leaving = roster.active
        forgetVideoState()
        library.open(directory: roster.folder(for: id))
        home = HomeModel(profile: id)
        roster.setActive(id)
        keeper.open(folder: roster.folder(for: id))
        cloud.open(profile: id, folder: roster.folder(for: id))
        moveSession(from: leaving, to: profile)
    }

    /// Delete a profile and what it keeps on this device; another takes over if it was active.
    func deleteProfile(_ id: UUID) {
        guard let profile = roster.profile(id) else { return }
        var next: KodaProfile?
        if id == roster.activeID { cloud.leave() } else {
            CloudKeyStore(profile: id, folder: roster.folder(for: id)).delete()
        }
        let deleted = roster.delete(id) { nextID in
            library.open(directory: roster.folder(for: nextID))
            home = HomeModel(profile: nextID)
            next = roster.profile(nextID)
            keeper.open(folder: roster.folder(for: nextID))
            cloud.open(profile: nextID, folder: roster.folder(for: nextID))
        }
        guard deleted else { return }
        forgetVideoState()
        Snapshot.remove("home-\(id.uuidString)")
        forgetAccount(of: id)
        if let next { moveSession(from: profile, to: next) }
    }

    /// A video feed, made once per profile and kept.
    func videoFeed(_ kind: VideoFeedModel.Kind) -> VideoFeedModel {
        if let feed = videoFeeds[kind] { return feed }
        let feed = VideoFeedModel(kind: kind)
        videoFeeds[kind] = feed
        return feed
    }

    /// The channels the account subscribes to, from YouTube's sidebar (A to Z); none signed out.
    /// `channelsByUpload` is the same list with those that posted lately first, for the Mac sidebar.
    func loadSubscribedChannels() async {
        let profile = roster.active
        guard profile.isSignedIn, !profile.isExpired else {
            channelsByUpload = []
            return subscribedChannels = []
        }
        await accountWork?.value
        // The Subscriptions page's feed when it's loaded, so opening it costs nothing more.
        let shown = videoFeeds[.subscriptions]?.videos ?? []
        async let guide = try? music.subscribedChannels()
        async let fetched = shown.isEmpty ? try? music.videoSubscriptions() : nil
        let found = await guide
        let channels = found ?? subscribedChannels ?? []
        let page = await fetched
        let feed = shown.isEmpty ? page?.videos ?? [] : shown
        guard roster.activeID == profile.id else { return }
        subscribedChannels = channels
        channelsByUpload = ChannelRef.byLatestUpload(channels, feed: feed)
    }

    /// Another profile's feeds, subscriptions and ratings aren't this one's.
    private func forgetVideoState() {
        videoFeeds = [:]
        subscribedChannels = nil
        channelsByUpload = []
        subscriptions = [:]
        videoRatings = [:]
        watchLater = [:]
    }

    /// Open a page from outside a navigation stack: closes Now Playing and pushes it on the current
    /// tab. On the iPhone a video opened with a watch page on screen takes that page over.
    func open(_ route: Route) {
        isNowPlayingPresented = false
        if case .video(let video) = route, !Platform.isMac, videos.openInPage(video) { return }
        pendingRoute = route
    }

    /// A recap's story over the whole app; what covers the app gives way to it.
    func showRecapStory(_ period: RecapPeriod) {
        let covered = isNowPlayingPresented || isProfilePresented
        isNowPlayingPresented = false
        isProfilePresented = false
        // A cover can't be presented while another is still leaving: wait for it to go.
        Task {
            if covered { try? await Task.sleep(for: .milliseconds(600)) }
            recapStory = period
        }
    }

    /// Recap itself (Siri, Shortcuts): its page on the Library tab, or the Mac's Listening Stats.
    func showRecap() {
        if Platform.isMac {
            requestedMacSection = .stats
        } else {
            isProfilePresented = false
            go(to: .library)
            open(.recap(nil))
        }
    }

    /// Open Now Playing on one of its panels.
    func showNowPlaying(_ panel: NowPlayingView.Panel) {
        guard player.current != nil else { return }
        requestedPanel = panel
        isNowPlayingPresented = true
    }

    /// Lyrics or the queue: beside the page on the Mac (the same one again closes it), in Now
    /// Playing on the iPhone.
    func toggleLyricsOrQueue(_ panel: MacSidePanel) {
        guard let song = player.current, panel != .lyrics || !song.isEpisode || sidePanel == .lyrics else { return }
        if Platform.isMac {
            sidePanel = sidePanel == panel ? nil : panel
        } else {
            showNowPlaying(panel == .lyrics ? .lyrics : .queue)
        }
    }

    /// Switch tabs from the menu bar, closing Now Playing if it covers them.
    func go(to tab: AppTab) {
        isNowPlayingPresented = false
        settings.mode = tab.mode
        selectedTab = tab
    }

    enum Collection {
        case album(AlbumSummary)
        case playlist(PlaylistSummary)
    }

    /// Play a podcast from its card: the episode being heard, where it was left, or else the
    /// newest one not heard yet.
    func playPodcast(_ podcast: PodcastSummary) {
        Task {
            do {
                let episodes = try await music.podcast(podcast.id).episodes
                guard !episodes.isEmpty else { return }
                let next = library.podcasts.next(among: episodes)
                if player.current?.id == episodes[next].id { player.resume() } else { player.play(episodes, startAt: next) }
            } catch {
                linkError = error.friendlyMessage
            }
        }
    }

    /// Play an album or playlist from its card, without opening its page.
    func playCollection(_ collection: Collection, shuffled: Bool = false) {
        Task {
            do {
                let songs = switch collection {
                case .album(let album): try await music.album(album.id).songs
                case .playlist(let playlist): try await music.playlist(playlist.id).songs
                }
                guard !songs.isEmpty else { return }
                player.play(songs, startAt: shuffled ? Int.random(in: 0..<songs.count) : 0, shuffled: shuffled)
            } catch {
                linkError = error.friendlyMessage
            }
        }
    }

    /// A song or video another device sent, offered here with Play.
    struct SentOffer: Identifiable {
        let id = UUID()
        let song: Song
        let from: String
    }

    /// Something another device sent here (Koda Cloud's Send to Device), live or through the
    /// inbox: `play_item` plays it now, an album, playlist or artist from its first song;
    /// `open_item` opens its page, and a song or video is offered with Play, since it has no
    /// page of its own.
    func carryOutSent(_ action: String, item: CloudSendItem, from device: String) {
        if let song = item.song {
            if action == "play_item" {
                player.play([song])
            } else {
                sentOffer = SentOffer(song: song, from: device)
            }
            return
        }
        guard let route = Route(item) else { return }
        guard action == "play_item" else { return open(route) }
        Task {
            let songs: [Song]? = switch item.kind {
            case "album": try? await music.album(item.youtubeID).songs
            case "playlist": try? await music.playlist(item.youtubeID).songs
            case "artist": try? await music.artist(item.youtubeID).topSongs
            default: nil
            }
            // Nothing to play from it: its page instead.
            guard let songs, !songs.isEmpty else { return open(route) }
            player.play(songs)
        }
    }

    /// The playlist checklist for the songs: tick or untick each playlist, Koda's and the account's.
    func addToPlaylist(_ songs: [Song]) {
        guard !songs.isEmpty else { return }
        playlistTarget = PlaylistTarget(songs: songs)
    }

    /// The share sheet for a song: its link on each service a friend might use.
    func share(_ song: Song) {
        shareTarget = ShareTarget(song: song)
    }

    /// A new playlist from the songs (on the Mac, the small sheet that asks for its name).
    func newPlaylist(with songs: [Song]) {
        guard !songs.isEmpty else { return }
        playlistTarget = PlaylistTarget(songs: songs, onlyNew: true)
    }

    /// Open a YouTube, YouTube Music, Spotify or koda:// link: a song plays with its radio, anything else opens its page.
    @discardableResult
    func open(_ url: URL) -> Bool {
        // An invite to be friends, from a message or a scanned code.
        if FriendsText.isInvite(url) {
            friends.openedInvite = .init(link: url.absoluteString)
            return true
        }
        // The share extension hands a link over inside one of Koda's own.
        let url = YouTubeLink.unwrapped(url)
        // A Spotify link is found on YouTube Music first, by its link where it can be.
        if SpotifyLink.handles(url) {
            openSpotify(url)
            return true
        }
        guard let link = YouTubeLink(url) else { return false }
        // From YouTube itself, with Video Mode on, a video is one to watch and a channel a
        // channel; from YouTube Music, or with videos off, they are a song and an artist.
        if settings.videoModeEnabled, YouTubeLink.isVideoSite(url) {
            switch link {
            case .song(let videoId):
                // With a watch page on screen the video opens there, whichever side it is on.
                if Platform.isMac || videos.pageOnScreen == nil { showVideoSide() }
                open(.video(Video(id: videoId, title: "")))
                return true
            case .artist(let channelId):
                showVideoSide()
                open(.channel(id: channelId, name: ""))
                return true
            case .album, .playlist:
                break
            }
        }
        openLink(link)
        return true
    }

    /// The Spotify sheet for a link: a song plays and an album opens once found, a playlist
    /// lists its songs to add.
    func openSpotify(_ url: URL) {
        spotifyTarget = SpotifyTarget(url: url)
    }

    /// The iPhone's video tabs, for a page that belongs there; the Mac has one sidebar for both.
    private func showVideoSide() {
        if !Platform.isMac, settings.mode != .video { go(to: .videos) }
    }

    func openLink(_ link: YouTubeLink) {
        switch link {
        case .song(let videoId):
            Task { await playLinkedSong(videoId) }
        case .album(let browseId):
            open(.album(AlbumSummary(id: browseId, title: "", artistLine: "")))
        case .playlist(let id):
            open(.playlist(PlaylistSummary(id: id, title: "")))
        case .artist(let channelId):
            open(.artist(ArtistSummary(id: channelId, name: "")))
        }
    }

    /// A video id alone carries no title or artist; its radio starts with the song itself, which has both.
    private func playLinkedSong(_ videoId: String) async {
        do {
            let radio = try await music.radio(for: videoId)
            guard let seed = radio.songs.first(where: { $0.id == videoId }) ?? radio.songs.first else {
                linkError = "That song isn't available."
                return
            }
            player.play([seed] + radio.songs.filter { $0.id != seed.id })
            isNowPlayingPresented = true
        } catch {
            linkError = error.friendlyMessage
        }
    }

    /// The app is leaving the screen: write what is only kept in memory.
    func saveState() {
        player.persistQueueNow()
        player.checkpointListening()
        library.flush()
        cloud.save()
        friends.save()
        downloads.store.flush()
        if Platform.isMac { UserDefaults.standard.set(player.volume, forKey: "volume") }
    }
}

/// The iPhone's tabs: Home, Library and Search in music mode; Videos, Subscriptions, the
/// watched list and Search in video mode.
enum AppTab: Hashable {
    case home, radio, library, search
    case videos, subscriptions, watched, videoSearch

    var mode: AppSettings.Mode {
        switch self {
        case .home, .radio, .library, .search: .music
        case .videos, .subscriptions, .watched, .videoSearch: .video
        }
    }
}
