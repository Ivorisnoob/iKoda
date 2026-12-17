import KodaCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @State private var homePath: [Route] = []
    @State private var radioPath: [Route] = []
    @State private var libraryPath: [Route] = []
    @State private var searchPath: [Route] = []
    @State private var videosPath: [Route] = []
    @State private var subscriptionsPath: [Route] = []
    @State private var watchedPath: [Route] = []
    @State private var videoSearchPath: [Route] = []
    @Namespace private var playerTransition
    /// Now Playing's presentation, owned here rather than bound to the model: when the cover's
    /// binding comes from an @Observable model, the zoom out of the tab bar accessory finds no
    /// source view and falls back to a plain slide up (FB20772137, iOS 26.1 on). The model's
    /// `isNowPlayingPresented` mirrors it, for opening and closing from elsewhere.
    @State private var showsNowPlaying = false
    /// Another device's controls (Koda Cloud), opened from the mini player while it plays there.
    @State private var remoteSheet: RemoteSheetID?
    /// A recap's story asked for from outside a page (its notification, Siri); owned here for the
    /// same reason as Now Playing's, and mirrored from `AppModel.recapStory`.
    @State private var recapStory: RecapPeriod?

    private var showsSnow: Bool {
        let videos = model.videos
        let videoShows = videos.current != nil && (videos.isPlaying || videos.isOnItsPage)
        // Now Playing covers the window, which only pauses the snow, so the drifts are still
        // there when it closes.
        return model.settings.mode == .music && !showsVideoBar && !videoShows
    }

    private var showsVideoBar: Bool {
        let videos = model.videos
        return videos.current != nil && !videos.isOnItsPage && (model.settings.mode == .video || videos.isPlaying)
    }

    var body: some View {
        #if os(iOS)
        phone
        #else
        MacRootView()
        #endif
    }

#if os(iOS)
    private var phone: some View {
        @Bindable var model = model
        return TabView(selection: $model.selectedTab) {
            if model.settings.mode == .music {
                Tab("Home", systemImage: "house.fill", value: AppTab.home) {
                    NavigationStack(path: $homePath) {
                        // A fresh Home for each profile: its own mix, picks and snapshot.
                        HomeView().id(model.roster.activeID).routeDestinations()
                    }
                }
                Tab("Radio", systemImage: "dot.radiowaves.left.and.right", value: AppTab.radio) {
                    NavigationStack(path: $radioPath) {
                        RadioView().routeDestinations()
                    }
                }
                Tab("Library", systemImage: "square.stack.fill", value: AppTab.library) {
                    NavigationStack(path: $libraryPath) {
                        LibraryView().routeDestinations()
                    }
                }
                Tab(value: AppTab.search, role: .search) {
                    NavigationStack(path: $searchPath) {
                        SearchView().routeDestinations()
                    }
                }
            } else {
                Tab("Home", systemImage: "play.rectangle.fill", value: AppTab.videos) {
                    NavigationStack(path: $videosPath) {
                        // Each profile's own feed and watched list.
                        VideoHomeView(feed: model.videoFeed(.home)).id(model.roster.activeID).routeDestinations()
                    }
                }
                if model.roster.active.isSignedIn {
                    Tab("Subscriptions", systemImage: "person.2.crop.square.stack.fill", value: AppTab.subscriptions) {
                        NavigationStack(path: $subscriptionsPath) {
                            VideoHomeView(feed: model.videoFeed(.subscriptions)).id(model.roster.activeID).routeDestinations()
                        }
                    }
                }
                Tab("Library", systemImage: "rectangle.stack.fill", value: AppTab.watched) {
                    NavigationStack(path: $watchedPath) {
                        VideoLibraryView().routeDestinations()
                    }
                }
                Tab(value: AppTab.videoSearch, role: .search) {
                    NavigationStack(path: $videoSearchPath) {
                        VideoSearchView().routeDestinations()
                    }
                }
            }
        }
        // Each mode opens on its own Home.
        .onChange(of: model.settings.mode) { _, mode in
            if model.selectedTab.mode != mode { model.selectedTab = mode == .music ? .home : .videos }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        // iOS 27 made the automatic edge effect hard: an opaque band under the bars. A soft one
        // blurs content progressively instead. It applies to every scroll view below here.
        .scrollEdgeEffectStyle(.soft, for: .all)
        // One bar under the tabs: a video left playing away from its page (in video mode, or
        // still playing in music mode, so it can always be stopped), else the songs' player,
        // which belongs to music mode.
        .modifier(MiniPlayerAccessory(isEnabled: !model.isSelectingSongs
                                      && (showsVideoBar || ((player.current != nil || model.live.remote != nil) && model.settings.mode == .music))) {
            if showsVideoBar {
                VideoMiniPlayer(playback: model.videos) {
                    if let video = model.videos.current { model.open(.video(video)) }
                }
            } else if let remote = model.live.remote {
                // Another of the profile's devices plays and this one doesn't: show and control it there.
                RemoteMiniPlayer(peer: remote) { remoteSheet = RemoteSheetID(id: remote.id) }
            } else {
                MiniPlayer { showsNowPlaying = true }
                    .matchedTransitionSource(id: "player", in: playerTransition)
            }
        })
        // In season, snow over the music side, settling on Home's cards and the mini player.
        // Never over a video; a full-screen cover such as Now Playing pauses it.
        .overlay { SnowfallOverlay(isWanted: showsSnow, isPaused: showsNowPlaying || recapStory != nil || model.onboarding != nil) }
        .sheet(item: $remoteSheet) { sheet in
            RemotePlayerSheet(peerID: sheet.id).appEnvironment(model)
        }
        .fullScreenCover(isPresented: $showsNowPlaying) {
            NowPlayingView()
                .appEnvironment(model)
                .navigationTransition(.zoom(sourceID: "player", in: playerTransition))
        }
        .onChange(of: model.isNowPlayingPresented) { _, shown in showsNowPlaying = shown }
        .onChange(of: showsNowPlaying) { _, shown in model.isNowPlayingPresented = shown }
        // Now Playing opens already in the song's colours, rather than fading into them mid-zoom.
        .task(id: player.current?.artwork) { await model.nowPlayingPalette.load(player.current?.artwork) }
        .playlistPicker(whenOnTop: !showsNowPlaying)
        .songSharer(whenOnTop: !showsNowPlaying)
        .videoDownloader(whenOnTop: !showsNowPlaying)
        .spotifyImporter(whenOnTop: !showsNowPlaying)
        .sheet(isPresented: $model.isProfilePresented) { ProfileView().appEnvironment(model) }
        // A new release found by the daily check; never over the welcome or Settings, which
        // shows it itself when asked from there.
        .sheet(item: Binding(get: { model.onboarding == nil && !model.isProfilePresented ? model.updates.offered : nil },
                             set: { if $0 == nil { model.updates.dismiss() } })) { release in
            UpdateNoticeView(release: release).appEnvironment(model)
        }
        .sheet(isPresented: $model.isAddingProfile) { AddProfileView().appEnvironment(model) }
        .fullScreenCover(item: $model.onboarding) { start in
            OnboardingView(start: start, music: model.music, library: model.library).appEnvironment(model)
        }
        .recapStories($recapStory)
        .onChange(of: model.recapStory, initial: true) { _, period in
            guard let period else { return }
            recapStory = period
            model.recapStory = nil
        }
        // Pages opened in another profile (its playlists, its liked songs) aren't this one's.
        .onChange(of: model.roster.activeID) {
            homePath = []
            radioPath = []
            libraryPath = []
            searchPath = []
            videosPath = []
            subscriptionsPath = []
            watchedPath = []
            videoSearchPath = []
        }
        .onOpenURL { url in
            if !model.open(url) { model.linkError = "Koda can open links to YouTube and YouTube Music (songs, videos, albums, playlists, artists and channels) and Spotify (songs, albums and playlists)." }
        }
        // A command to another device (or something sent to one) that didn't get there; the
        // remote player's sheet shows it itself while it is up.
        .modifier(CommandFailureAlert(isEnabled: remoteSheet == nil && !showsNowPlaying && !model.isProfilePresented))
        // Something another device sent here to open; waits for the sheets to go.
        .modifier(SentOfferAlert(isEnabled: remoteSheet == nil && !showsNowPlaying && !model.isProfilePresented))
        .alert("Couldn't Open Link", isPresented: Binding(get: { model.linkError != nil }, set: { if !$0 { model.linkError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.linkError ?? "")
        }
        .onChange(of: model.pendingRoute) { _, route in
            guard let route else { return }
            model.pendingRoute = nil
            switch model.selectedTab {
            case .home: homePath.append(route)
            case .radio: radioPath.append(route)
            case .library: libraryPath.append(route)
            case .videos: videosPath.append(route)
            case .subscriptions: subscriptionsPath.append(route)
            case .watched: watchedPath.append(route)
            case .videoSearch: videoSearchPath.append(route)
            case .search: searchPath.append(route)
            }
        }
    }
#endif
}

/// Which device's controls are open.
struct RemoteSheetID: Identifiable, Hashable {
    let id: String
}

#if os(iOS)
/// The mini player as the tab bar's accessory; hidden while nothing is queued where the system allows it.
private struct MiniPlayerAccessory<Accessory: View>: ViewModifier {
    let isEnabled: Bool
    @ViewBuilder var accessory: () -> Accessory

    func body(content: Content) -> some View {
        if #available(iOS 26.1, *) {
            content.tabViewBottomAccessory(isEnabled: isEnabled, content: accessory)
        } else {
            content.tabViewBottomAccessory(content: accessory)
        }
    }
}
#endif
