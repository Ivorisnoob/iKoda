import KodaCore
import SwiftUI

/// Every page a navigation stack can push.
enum Route: Hashable {
    case album(AlbumSummary)
    case artist(ArtistSummary)
    case playlist(PlaylistSummary)
    /// A podcast and its episodes, and the page of all of them.
    case podcast(PodcastSummary)
    case podcasts
    /// All of an artist's songs, by the playlist YouTube keeps them in (iPhone).
    case artistSongs(ArtistSummary, playlistId: String, searching: Bool = false)
    case mood(Mood)
    /// A plain list of songs the app already holds: liked, recently played.
    case songs(title: String, source: SongSource)
    case shelf(Shelf)
    /// A playlist made on this phone.
    case userPlaylist(UUID)
    /// Listening statistics in full (the Mac's; the iPhone has Recap).
    case stats
    /// Recap, opened on a period, or on the newest month when nil.
    case recap(RecapPeriod?)
    /// A period's top songs, up to a hundred.
    case recapSongs(RecapPeriod)
    /// Every play, by day.
    case history
    /// A YouTube video's watch page.
    case video(Video)
    /// A YouTube channel's page.
    case channel(id: String, name: String)
    /// The videos watched, most recent first.
    case watched
    /// A playlist of videos: Watch Later (`WL`), Liked Videos (`LL`).
    case videoPlaylist(id: String, title: String)
    /// Videos downloaded to watch without a connection.
    case videoDownloads
    /// A topic's shelves: Music, Live, News…
    case explore(ExploreTopic)
    /// The channels the account subscribes to.
    case subscribedChannels
    /// Songs the app put together, such as Your Mix.
    case songList(title: String, subtitle: String?, songs: [Song])
    /// The Christmas present's mix.
    case christmasMix([Song])
    /// Friends: who listens now, what waits for an answer, and everyone (Friends/).
    case friends
    /// A friend's page, by their account's id.
    case friend(String)
    /// What friends sent here, by day.
    case received
    /// What friends see of this account: its picture, name and favourite song.
    case myCard
    /// Who sees what plays here.
    case friendsPrivacy
    /// The code that shows nobody is between two friends.
    case safetyCode(String)
    /// A playlist kept with friends.
    case sharedPlaylist(String)
    /// One mix of what two friends play.
    case blend(String)
    /// Settings, or a page of it, lighting up a setting that search found (iPhone).
    case settings(SettingsPage = .main, highlighting: SettingsItem? = nil)
    /// The player, as a page of its own on the Mac, zooming out of the player bar's cover.
    case nowPlaying

    enum SongSource: Hashable {
        case liked, recent, downloaded
        /// Every song held whole on the device: downloads and songs kept from listening.
        case offline
    }

    init?(_ item: MusicItem) {
        switch item {
        case .album(let a): self = .album(a)
        case .artist(let a): self = .artist(a)
        case .playlist(let p): self = .playlist(p)
        case .podcast(let p): self = .podcast(p)
        case .song: return nil
        }
    }

    /// See All for a shelf: the whole list behind it on YouTube Music, or a grid of its own cards
    /// when that is all there is but more than sits on screen at once. Nil for a short row.
    static func seeAll(_ shelf: Shelf) -> Route? {
        if let playlistId = shelf.more?.playlistId {
            // As Top songs opens its own: songs to play, on a playlist's page.
            let title = shelf.artist.map { "\($0): \(shelf.title)" } ?? shelf.title
            return .playlist(PlaylistSummary(id: playlistId, title: title, artwork: shelf.items.first?.artwork))
        }
        return shelf.more != nil || shelf.items.count > (Platform.isMac ? 8 : 6) ? .shelf(shelf) : nil
    }

    /// The page of something a device or a friend sent; nil for a song or a video, which play.
    init?(_ item: CloudSendItem) {
        let artwork = item.artwork
        switch item.kind {
        case "album": self = .album(AlbumSummary(id: item.youtubeID, title: item.title, artistLine: item.artist, artwork: artwork))
        case "playlist":
            self = .playlist(PlaylistSummary(id: item.youtubeID, title: item.title, subtitle: item.artist.isEmpty ? nil : item.artist, artwork: artwork))
        case "artist": self = .artist(ArtistSummary(id: item.youtubeID, name: item.title, artwork: artwork))
        default: return nil
        }
    }
}

extension View {
    /// The destinations every tab's stack can reach.
    func routeDestinations() -> some View {
        modifier(RouteDestinations())
    }

    /// Marks the cover a page opens from, so the page zooms out of it (iPhone): the system's
    /// zoom transition, as Photos and the App Store open things.
    func zoomSource(_ route: Route?, shape: RoundedRectangle = RoundedRectangle(cornerRadius: 10, style: .continuous)) -> some View {
        modifier(ZoomSource(route: route, shape: shape))
    }
}

private struct RouteDestinations: ViewModifier {
    /// One per stack: a cover marked in it is found by the page pushed onto the same stack.
    @Namespace private var zoom

    func body(content: Content) -> some View {
        content
            .environment(\.routeZoom, zoom)
            .navigationDestination(for: Route.self) { route in
                destination(route)
                    .zoomTransition(route.zooms ? route : nil, in: zoom)
                    // Set again here: a pushed page doesn't always take the stack's root environment.
                    .environment(\.routeZoom, zoom)
            }
    }

    @ViewBuilder
    private func destination(_ route: Route) -> some View {
        switch route {
        case .album(let album): AlbumView(summary: album)
        case .artist(let artist): ArtistView(summary: artist)
        case .playlist(let playlist): PlaylistView(summary: playlist)
        case .podcast(let podcast): PodcastView(summary: podcast)
        case .podcasts: PodcastsView()
        // The Podcasts tile among Search's moods.
        case .mood(let mood) where mood.browseId == YouTubeMusic.podcastsPage: PodcastsView()
        case .artistSongs(let artist, let id, let searching): ArtistSongsView(artist: artist, playlistId: id, searching: searching)
        case .mood(let mood): MoodView(mood: mood)
        case .songs(let title, let source): SavedSongsView(title: title, source: source)
        case .shelf(let shelf): ShelfGridView(shelf: shelf)
        case .userPlaylist(let id): UserPlaylistView(id: id)
        case .stats: StatsView()
        case .recap(let period): RecapView(start: period)
        case .recapSongs(let period): RecapSongsView(period: period)
        case .history: HistoryView()
        case .video(let video): VideoWatchView(video: video)
        case .channel(let id, let name): ChannelView(channelId: id, name: name)
        case .watched: VideoLibraryView()
        case .videoPlaylist(let id, let title): VideoPlaylistView(playlistId: id, title: title)
        case .videoDownloads: VideoDownloadsView()
        case .explore(let topic): ExploreView(topic: topic)
        case .subscribedChannels: SubscribedChannelsView()
        case .songList(let title, let subtitle, let songs): SongListView(title: title, subtitle: subtitle, songs: songs)
        case .christmasMix(let songs): ChristmasMixView(songs: songs)
        case .friends: FriendsView()
        case .friend(let id): FriendPage(id: id)
        case .received: ReceivedView()
        case .myCard: MyCardView()
        case .friendsPrivacy: FriendsPrivacyView()
        case .safetyCode(let id): SafetyCodeView(id: id)
        case .sharedPlaylist(let id): SharedPlaylistView(id: id)
        case .blend(let id): BlendView(id: id)
        case .settings(let page, let item): SettingsDestination(page: page, highlighted: item)
        case .nowPlaying: NowPlayingPage()
        }
    }
}

extension Route {
    /// Pages that open out of a cover; the rest push as usual.
    var zooms: Bool {
        switch self {
        case .album, .artist, .playlist, .podcast, .userPlaylist: true
        default: false
        }
    }

    var isSettings: Bool {
        if case .settings = self { true } else { false }
    }

    /// What ties a cover to the page it opens: the item's id alone, so a cover or title that
    /// changes in Library while its page is open still takes the page back.
    var zoomID: Route {
        switch self {
        case .album(let album): .album(AlbumSummary(id: album.id, title: "", artistLine: ""))
        case .artist(let artist): .artist(ArtistSummary(id: artist.id, name: ""))
        case .playlist(let playlist): .playlist(PlaylistSummary(id: playlist.id, title: ""))
        case .podcast(let podcast): .podcast(PodcastSummary(id: podcast.id, title: ""))
        default: self
        }
    }
}

private struct ZoomSource: ViewModifier {
    let route: Route?
    /// The cover's own corners, which the page keeps as it grows out of them (a circle is a
    /// square rounded by half its side).
    let shape: RoundedRectangle
    @Environment(\.routeZoom) private var zoom

    func body(content: Content) -> some View {
        #if os(iOS)
        if let route, route.zooms, let zoom {
            content.matchedTransitionSource(id: route.zoomID, in: zoom) { $0.clipShape(shape) }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

private extension View {
    @ViewBuilder
    func zoomTransition(_ route: Route?, in zoom: Namespace.ID) -> some View {
        #if os(iOS)
        if let route {
            navigationTransition(.zoom(sourceID: route.zoomID, in: zoom))
        } else {
            self
        }
        #else
        self
        #endif
    }
}

extension EnvironmentValues {
    /// The stack's namespace for zoom transitions; nil outside a stack.
    @Entry var routeZoom: Namespace.ID? = nil
}

/// Now Playing pushed onto a page's stack, with the system's zoom out of the player bar's cover
/// (`matchedTransitionSource` "player" in the namespace the window provides).
struct NowPlayingPage: View {
    @Environment(\.nowPlayingZoom) private var zoom

    var body: some View {
        #if os(iOS)
        if let zoom {
            NowPlayingView()
                .navigationTitle("Now Playing")
                .navigationTransition(.zoom(sourceID: "player", in: zoom))
        } else {
            NowPlayingView()
                .navigationTitle("Now Playing")
        }
        #else
        // AppKit's SwiftUI has no zoom transition; the page pushes as any other does.
        NowPlayingView()
            .navigationTitle("Now Playing")
        #endif
    }
}

extension EnvironmentValues {
    /// The namespace the player bar's cover is marked in, for Now Playing to zoom out of.
    @Entry var nowPlayingZoom: Namespace.ID? = nil
}
