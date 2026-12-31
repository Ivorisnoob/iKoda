import KodaCore
import SwiftUI

struct RootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @Environment(CloudFriends.self) private var friends
    @Environment(CloudRoom.self) private var room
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
    /// This season's "Recap is here" greeting while it is up, and whether it was answered with
    /// See My Recap (opened once the sheet has gone, since a cover can't rise under a sheet).
    @State private var recapSplash: RecapPreview?
    @State private var opensSplashRecap = false
    @Environment(\.scenePhase) private var scenePhase

    private var showsSnow: Bool {
        let videos = model.videos
        let videoShows = videos.current != nil && (videos.isPlaying || videos.isOnItsPage)
        // Now Playing covers the window, which only pauses the snow, so the drifts are still
        // there when it closes.
        return model.settings.mode == .music && !showsVideoBar && !videoShows
    }

    private var showsRoomBar: Bool {
        guard room.room != nil || room.joining != nil, !showsVideoBar else { return false }
        return player.current == nil || model.settings.mode == .video
    }

    private var showsVideoBar: Bool {
        let videos = model.videos
        return videos.current != nil && !videos.isOnItsPage && (model.settings.mode == .video || videos.isPlaying)
    }

    /// The current tab is showing Settings, which has the bottom of the screen to itself.
    private var isInSettings: Bool {
        let path = switch model.selectedTab {
        case .home: homePath
        case .radio: radioPath
        case .library: libraryPath
        case .search: searchPath
        case .videos: videosPath
        case .subscriptions: subscriptionsPath
        case .watched: watchedPath
        case .videoSearch: videoSearchPath
        }
        return path.contains(where: \.isSettings)
    }

    /// Nothing is in front: not the welcome, a profile, an update notice, Now Playing, a story,
    /// another device's controls, or any sheet or alert the root shows. A second sheet asked for
    /// while one is up is never shown, so it would wait unanswered.
    private var isUncovered: Bool {
        model.onboarding == nil && !model.isProfilePresented && model.updates.offered == nil && !showsNowPlaying
            && recapStory == nil && model.recapStory == nil && remoteSheet == nil && !model.isAddingProfile
            && model.playlistTarget == nil && model.shareTarget == nil && model.videoDownloadTarget == nil
            && model.spotifyTarget == nil && !model.isAdjustingSpeed && model.linkError == nil && model.sentOffer == nil
    }

    /// The splash due now, if nothing else is in front, in music mode (Recap is the music's).
    /// Asked for over another sheet it would also hold the update notice back.
    private var dueRecapSplash: RecapPreview? {
        guard !Platform.isMac, model.settings.mode == .music, isUncovered,
              model.friendsUI.sheet == nil, friends.openedInvite == nil else { return nil }
        return RecapSplash.due(on: .now, shownYear: model.settings.recapSplashYear(for: model.roster.activeID),
                               years: model.recap.previews[.year] ?? [])
    }

    /// Either answer, a swipe down included, is the answer for this season. See My Recap opens
    /// its page on the current tab with the story over it, so closing the story lands there.
    private func answeredRecapSplash() {
        defer { opensSplashRecap = false }
        guard let year = RecapSplash.year(on: .now) else { return }
        model.settings.setRecapSplashYear(year, for: model.roster.activeID)
        guard opensSplashRecap, let period = model.recap.previews[.year]?.first(where: {
            Calendar.current.component(.year, from: $0.period.start) == year
        })?.period else { return }
        model.open(.recap(period))
        recapStory = period
    }

    var body: some View {
        #if os(iOS)
        phone
        #else
        MacRootView()
        #endif
    }

#if os(iOS)
    /// Now Playing rises over whatever is there; the room's sheet, which leaves the bar under it
    /// free to tap, goes first.
    private func openNowPlaying() {
        guard model.friendsUI.isSheetUp else {
            showsNowPlaying = true
            return
        }
        Task {
            await model.friendsUI.clearSheet()
            showsNowPlaying = true
        }
    }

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
                        LibraryView().settingsButton().routeDestinations()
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
                        VideoLibraryView().settingsButton().routeDestinations()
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
        // A room with nothing on yet has a bar too: it is the way back to it.
        .modifier(MiniPlayerAccessory(isEnabled: !model.isSelectingSongs && !isInSettings
                                      && (showsVideoBar || showsRoomBar || ((player.current != nil || model.live.remote != nil) && model.settings.mode == .music))) {
            if showsVideoBar {
                VideoMiniPlayer(playback: model.videos) {
                    if let video = model.videos.current { model.open(.video(video)) }
                }
            } else if showsRoomBar {
                RoomMiniPlayer()
            } else if let remote = model.live.remote {
                // Another of the profile's devices plays and this one doesn't: show and control it there.
                RemoteMiniPlayer(peer: remote) { remoteSheet = RemoteSheetID(id: remote.id) }
            } else {
                MiniPlayer { openNowPlaying() }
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
        .onChange(of: model.isNowPlayingPresented) { _, shown in
            if !shown { showsNowPlaying = false } else if !showsNowPlaying { openNowPlaying() }
        }
        .onChange(of: showsNowPlaying) { _, shown in model.isNowPlayingPresented = shown }
        // Now Playing opens already in the song's colours, rather than fading into them mid-zoom.
        .task(id: player.current?.artwork) { await model.nowPlayingPalette.load(player.current?.artwork) }
        .playlistPicker(whenOnTop: !showsNowPlaying)
        .songSharer(whenOnTop: !showsNowPlaying)
        .speedAndPitch(whenOnTop: !showsNowPlaying)
        .videoDownloader(whenOnTop: !showsNowPlaying)
        .spotifyImporter(whenOnTop: !showsNowPlaying)
        .friendsLayer(whenOnTop: !showsNowPlaying && !model.videos.isFullScreen, isFree: isUncovered && recapSplash == nil)
        .modifier(FriendsRoot())
        .sheet(isPresented: $model.isProfilePresented) { ProfileView().appEnvironment(model) }
        // A new release found by the daily check, or asked for in Settings; never over the welcome.
        .sheet(item: Binding(get: { model.onboarding == nil && !model.isProfilePresented && recapSplash == nil && recapStory == nil
                                    ? model.updates.offered : nil },
                             set: { if $0 == nil { model.updates.dismiss() } })) { release in
            UpdateNoticeView(release: release).appEnvironment(model)
        }
        .sheet(isPresented: $model.isAddingProfile) { AddProfileView().appEnvironment(model) }
        // "Your 2026 Recap is here", once a season for a listener with a year to look back on.
        .sheet(item: $recapSplash, onDismiss: answeredRecapSplash) { preview in
            RecapSplashView(preview: preview) { opensSplashRecap = true }
                .appEnvironment(model)
        }
        .onChange(of: dueRecapSplash?.id, initial: true) {
            if recapSplash == nil, let due = dueRecapSplash { recapSplash = due }
        }
        // The splash needs this season's year read from the plays, which Home reads only with
        // its own Recap card on; asked again on coming back, as the season may have begun since.
        .task(id: RecapSplashCheck(phase: scenePhase, profile: model.roster.activeID)) {
            guard scenePhase == .active, let year = RecapSplash.year(on: .now), model.settings.recapSplashYear(for: model.roster.activeID) != year else { return }
            // A moment after launch, so it doesn't greet the listener before the app does.
            try? await Task.sleep(for: .seconds(1.5))
            await model.recap.refresh()
        }
        #if os(iOS)
        // The Christmas icon goes on by itself once a season (and comes off after it), a moment
        // after the app is in front and never over the welcome, since iOS confirms it with an alert.
        .task(id: FestiveIconCheck(phase: scenePhase, onboarding: model.onboarding != nil)) {
            guard scenePhase == .active, model.onboarding == nil else { return }
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            await FestiveIconAuto.check(settings: model.settings)
        }
        #endif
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
        // Also one asked for before the tabs were there, from a notification that opened Koda.
        .onChange(of: model.pendingRoute, initial: true) { _, route in
            guard let route else { return }
            model.pendingRoute = nil
            func push(_ path: inout [Route]) { if path.last != route { path.append(route) } }
            switch model.selectedTab {
            case .home: push(&homePath)
            case .radio: push(&radioPath)
            case .library: push(&libraryPath)
            case .videos: push(&videosPath)
            case .subscriptions: push(&subscriptionsPath)
            case .watched: push(&watchedPath)
            case .videoSearch: push(&videoSearchPath)
            case .search: push(&searchPath)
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

/// When to look at the Christmas icon again: coming back to the app, or the welcome closing.
private struct FestiveIconCheck: Equatable {
    var phase: ScenePhase
    var onboarding: Bool
}

/// When to read the plays for the Recap splash again: coming back to the app, or another profile.
private struct RecapSplashCheck: Equatable {
    var phase: ScenePhase
    var profile: UUID
}

