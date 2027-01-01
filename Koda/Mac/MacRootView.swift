import KodaCore
import SwiftUI

/// A place in the Mac's sidebar.
enum MacSection: Hashable {
    case home, radio, browse, search
    case recent, history, liked, albums, playlists, artists, podcasts, downloads, offline, stats
    case lastFM
    case userPlaylist(UUID)
    /// One of the YouTube Music account's own playlists, listed with Koda's own.
    case accountPlaylist(PlaylistSummary)
    /// An album, playlist or artist pinned to the top of the sidebar.
    case pinned(Pin)
    /// YouTube: the Home feed, the subscriptions feed, and search results.
    case videos, subscriptions, watched, videoSearch
    /// YouTube: Watch Later or Liked Videos, a subscribed channel, a topic, every channel.
    case videoPlaylist(String), channel(String), explore(ExploreTopic), channels
    /// Videos downloaded to watch without a connection.
    case videoDownloads
    /// Friends, what they sent here, and a playlist kept with them.
    case friends, received, sharedPlaylist(String)

    /// Video mode's places: the toolbar's search finds videos while one is open.
    var isVideo: Bool {
        switch self {
        case .videos, .subscriptions, .watched, .videoSearch, .videoPlaylist, .channel, .explore, .channels, .videoDownloads: true
        default: false
        }
    }
}

/// Koda on the Mac: a sidebar of everything there is to go to, the page on the right, and the
/// player bar under it. The pages inside are the Mac's own; the models and menus are the phone's.
struct MacRootView: View {
    @Environment(AppModel.self) private var model
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(Downloads.self) private var downloads
    @Environment(CloudFriends.self) private var friends
    @Environment(CloudRoom.self) private var room
    @State private var section: MacSection? = .home
    /// Each section's own trail of pages, so going back to a section returns to where you were.
    @State private var paths: [MacSection: [Route]] = [:]
    @State private var search = SearchModel()
    @State private var videoSearch = VideoSearchModel()
    @FocusState private var searchFocused: Bool
    /// The namespace the player bar's cover is the zoom source in.
    @Namespace private var playerZoom
    @State private var namingPlaylist = false
    @State private var draftName = ""
    @State private var renaming: UserPlaylist?
    @State private var deleting: UserPlaylist?
    /// The sidebar's height: a short window leaves the list its room rather than the glance.
    @State private var sidebarHeight: CGFloat = 800
    /// Which of the sidebar's groups are open, kept between launches as the Mac's sidebars keep
    /// them. Someone who never watches videos folds Videos away once.
    @AppStorage("koda.mac.sidebar.music") private var musicExpanded = true
    @AppStorage("koda.mac.sidebar.pinned") private var pinnedExpanded = true
    @AppStorage("koda.mac.sidebar.library") private var libraryExpanded = true
    @AppStorage("koda.mac.sidebar.playlists") private var playlistsExpanded = true
    @AppStorage("koda.mac.sidebar.friends") private var friendsExpanded = true
    @AppStorage("koda.mac.sidebar.videos") private var videosExpanded = true
    @AppStorage("koda.mac.sidebar.channels") private var channelsExpanded = true
    @AppStorage("koda.mac.sidebar.explore") private var exploreExpanded = false
    @Environment(\.openWindow) private var openWindow
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif

    var body: some View {
        friendsLayers(dialogs(nowPlayingLayer(routing(searching(splitView)))))
            // In season, snow over the music side, settling on Home's covers and the player bar.
            // Never over a video, and not behind Now Playing's lyrics.
            .overlay { SnowfallOverlay(isWanted: showsSnow) }
            #if os(macOS)
            // Space plays and pauses here, as in Music (issue #26); a video's page keeps it.
            .playsOnSpaceBar(yieldsToVideoPage: true)
            // A daily check that finds a release opens Software Update, as Sparkle's apps do.
            .onChange(of: model.updates.offered) { _, release in
                if release != nil { openWindow(id: SoftwareUpdateView.windowID) }
            }
            // A full-screen video gets a window of its own (MacVideoWindow), so this window and
            // its toolbar never change for it; that window closes itself when the video leaves.
            .onChange(of: model.videos.isFullScreen) { _, isFullScreen in
                if isFullScreen { openWindow(id: MacVideoWindow.windowID, value: MacVideoWindow.windowID) }
            }
            #endif
    }

    private var splitView: some View {
        NavigationSplitView {
            sidebarColumn
                .navigationSplitViewColumnWidth(min: 210, ideal: 236, max: 320)
        } detail: {
            // Now Playing is pushed onto the section's stack like any page, zooming out of the
            // player bar's cover with the system's transition. The window's toolbar and its
            // sidebar button are never changed directly: doing so left the button stuck before.
            page
        }
        // Lyrics or Up Next beside the page, from the player bar, as Music has them; Now
        // Playing has its own, so the panel steps aside while it's open. The room a friend is in
        // stays: it is nowhere else. On the split view, a
        // trailing column of the window: inside the detail column, hiding the sidebar with the
        // panel open rebuilt the toolbar without the sidebar button.
        .inspector(isPresented: Binding(get: { model.sidePanel != nil && (!showsNowPlaying || model.sidePanel == .room) },
                                        set: { if !$0 { model.sidePanel = nil } })) {
            MacSidePanelView()
                .inspectorColumnWidth(min: 250, ideal: 300, max: 420)
        }
    }

    /// The selected section's pages, with the player bar under them.
    private var page: some View {
        NavigationStack(path: path) {
            detail
                .routeDestinations()
        }
        // The Mac's stack is only as tall as its page: one that is just a few words in the middle
        // (an empty Sent to You) drew the player bar right under them, halfway up the window.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        // Over whatever page is open, under the toolbar's field: what is typed shows where it was
        // typed, and clearing it gives the page back as it was.
        .overlay {
            if showsSuggestions {
                MacSearchSuggestions(query: search.query, suggestions: search.suggestions) { submit($0) }
            }
        }
        .environment(\.nowPlayingZoom, playerZoom)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            playerBars
                // Only the bars animate. Animating the stack with them (as a modifier on the
                // whole page did) put the push of a video's page, which also hides the video bar,
                // inside the bar's animation, and the Mac's navigation stack then left the page
                // underneath on screen, drawn through the new one.
                .animation(.smooth(duration: 0.35), value: player.current == nil && !isInRoom)
                .animation(.smooth(duration: 0.35), value: showsVideoBar)
                .animation(.smooth(duration: 0.25), value: showsNowPlaying)
        }
        .onChange(of: player.current == nil) { _, isEmpty in if isEmpty, model.sidePanel != .room { model.sidePanel = nil } }
    }

    /// The bar is whatever is playing: a video away from its page, or the song. With both
    /// paused, the one that belongs where you are.
    @ViewBuilder
    private var playerBars: some View {
        ZStack {
            if showsVideoBar {
                MacVideoBar(playback: model.videos) {
                    if let video = model.videos.current { model.open(.video(video)) }
                }
                .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if player.current != nil || isInRoom {
                // Under Now Playing the bar only repeats it, so it steps out of sight; it stays in
                // place, as the cover the player zooms back into.
                MacPlayerBar(openNowPlaying: openNowPlaying, zoom: playerZoom)
                    .opacity(showsNowPlaying ? 0 : 1)
                    .allowsHitTesting(!showsNowPlaying)
                    .accessibilityHidden(showsNowPlaying)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
    }

    /// The bar stays for a room that waits for its host to play something: it is the way to it.
    private var isInRoom: Bool { room.room != nil || room.joining != nil }

    private var showsSnow: Bool {
        let videos = model.videos
        let videoShows = videos.current != nil && (videos.isPlaying || videos.isOnItsPage)
        return !(section ?? .home).isVideo && !showsNowPlaying && !showsVideoBar && !videoShows
    }

    private var showsVideoBar: Bool {
        let videos = model.videos
        guard videos.current != nil, !videos.isOnItsPage else { return false }
        return videos.isPlaying || player.current == nil || (!player.wantsToPlay && (section ?? .home).isVideo)
    }

    private func searching<V: View>(_ content: V) -> some View {
        @Bindable var search = search
        return content
        // At the trailing end of the toolbar, as Mail, Finder and Notes keep it on the Mac. In the
        // sidebar (a navigation bar drawer, or the .sidebar placement) Catalyst draws it the iPad's
        // way, a band of its own at the top of the floating sidebar, which never looked right.
        .searchable(text: $search.query, placement: .toolbar,
                    prompt: (section ?? .home).isVideo ? "Search YouTube" : "Search")
        .searchFocused($searchFocused)
        .onSubmit(of: .search) {
            if (section ?? .home).isVideo { submitVideoSearch(search.query) } else { submit(search.query) }
        }
        .onChange(of: search.query) { _, text in
            if text.isEmpty {
                search.clear()
                if section == .videoSearch {
                    videoSearch.clear()
                    section = .videos
                }
            }
        }
        .task(id: search.query) { await search.suggest(music: model.music) }
    }

    private func routing<V: View>(_ content: V) -> some View {
        content
        .onChange(of: model.selectedTab) { _, tab in
            switch tab {
            // From the menu bar: open the group it lands in, if it was folded away.
            case .home:
                musicExpanded = true
                section = .home
            case .radio:
                musicExpanded = true
                section = .radio
            case .library:
                libraryExpanded = true
                section = .recent
            case .videos:
                videosExpanded = true
                section = .videos
            case .subscriptions: section = .subscriptions
            case .watched:
                videosExpanded = true
                section = .watched
            case .videoSearch: section = .videos
                searchFocused = true
            case .search:
                // In a video place the toolbar's field already searches YouTube: just go to it.
                if !(section ?? .home).isVideo {
                    musicExpanded = true
                    section = .search
                }
                searchFocused = true
            }
        }
        .onChange(of: model.requestedMacSection) { _, requested in
            guard let requested else { return }
            model.requestedMacSection = nil
            switch requested {
            case .friends, .received:
                friendsExpanded = true
                // From a banner over Now Playing, or a page deeper in: lands on the place itself.
                closeNowPlaying()
                paths[requested] = []
            default: break
            }
            section = requested
        }
        // Friends left with their account, or a playlist that isn't shared here any more.
        .onChange(of: friends.access == .unavailable) { _, isGone in
            if isGone, section == .friends || section == .received { section = .home }
        }
        .onChange(of: friends.state.playlists.map(\.id)) { _, ids in
            if case .sharedPlaylist(let id) = section, !ids.contains(id) { section = friends.access == .unavailable ? .home : .friends }
        }
        // Pages opened in another profile (its playlists, its liked songs) aren't this one's.
        .onChange(of: model.roster.activeID) {
            closeNowPlaying()
            paths = [:]
            if case .userPlaylist = section { section = .home }
            if case .accountPlaylist = section { section = .home }
            if case .pinned = section { section = .home }
            if case .sharedPlaylist = section { section = .home }
        }
        // An account playlist deleted (here or on another device) leaves its row behind.
        .onChange(of: library.accountPlaylists.map(\.id)) { _, ids in
            if case .accountPlaylist(let playlist) = section, !ids.contains(playlist.id) { section = .playlists }
        }
        .sheet(isPresented: Binding(get: { model.isAddingProfile }, set: { model.isAddingProfile = $0 })) {
            AddProfileView().appEnvironment(model)
        }
        .sheet(item: Binding(get: { model.onboarding }, set: { model.onboarding = $0 })) { start in
            OnboardingView(start: start, music: model.music, library: model.library).appEnvironment(model)
        }
        // Also one asked for before the window was there, from a notification that opened Koda.
        .onChange(of: model.pendingRoute, initial: true) { _, route in
            guard let route else { return }
            model.pendingRoute = nil
            if path.wrappedValue.last != route { path.wrappedValue.append(route) }
        }
        .onOpenURL { url in
            if !model.open(url) { model.linkError = "Koda can open links to YouTube and YouTube Music (songs, videos, albums, playlists, artists and channels) and Spotify (songs, albums and playlists)." }
        }
    }

    private func nowPlayingLayer<V: View>(_ content: V) -> some View {
        content
        .onChange(of: model.isNowPlayingPresented) { _, shown in
            if shown { openNowPlaying() } else { closeNowPlaying() }
        }
        .onChange(of: showsNowPlaying) { _, shown in
            if model.isNowPlayingPresented != shown { model.isNowPlayingPresented = shown }
        }
        .task(id: player.current?.artwork) { await model.nowPlayingPalette.load(player.current?.artwork) }
        .playlistPicker(whenOnTop: !showsNowPlaying)
        .songSharer(whenOnTop: !showsNowPlaying)
        .speedAndPitch(whenOnTop: !showsNowPlaying)
        .videoDownloader(whenOnTop: !showsNowPlaying)
        .spotifyImporter(whenOnTop: !showsNowPlaying)
        // Settings is a window of its own on the Mac; one, brought forward if it's already open.
        .onChange(of: model.isProfilePresented) { _, asked in
            guard asked else { return }
            model.isProfilePresented = false
            #if os(macOS)
            openSettings()
            #endif
        }
        .onChange(of: model.isNamingPlaylist) { _, asked in
            guard asked else { return }
            model.isNamingPlaylist = false
            draftName = ""
            namingPlaylist = true
        }
    }

    /// Friends' banners, sheets and alerts, once here for the whole window: Now Playing is a page of it.
    private func friendsLayers<V: View>(_ content: V) -> some View {
        content
            .friendsLayer(whenOnTop: !model.videos.isFullScreen, isFree: isUncovered)
            .modifier(FriendsRoot())
    }

    /// No sheet or alert of the window is up, which a second one would wait behind unseen.
    private var isUncovered: Bool {
        model.onboarding == nil && !model.isAddingProfile && model.linkError == nil && model.sentOffer == nil && model.playlistTarget == nil
            && model.shareTarget == nil && !model.isAdjustingSpeed && model.videoDownloadTarget == nil && model.spotifyTarget == nil
            && !namingPlaylist && renaming == nil && deleting == nil
    }

    private func dialogs<V: View>(_ content: V) -> some View {
        content
        .modifier(SentOfferAlert())
        .alert("Couldn't Open Link", isPresented: Binding(get: { model.linkError != nil }, set: { if !$0 { model.linkError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(model.linkError ?? "")
        }
        .alert("New Playlist", isPresented: $namingPlaylist) {
            TextField("Name", text: $draftName)
            Button("Cancel", role: .cancel) {}
            Button("Create") { section = .userPlaylist(library.createPlaylist(named: draftName).id) }
        } message: {
            Text("Add songs to it from any song's menu.")
        }
        .alert("Rename Playlist", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $draftName)
            Button("Cancel", role: .cancel) {}
            Button("Save") { if let renaming { library.renamePlaylist(renaming.id, to: draftName) } }
        }
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Playlist", role: .destructive) {
                guard let deleting else { return }
                if section == .userPlaylist(deleting.id) { section = .home }
                library.deletePlaylist(deleting.id)
            }
        } message: {
            Text("The songs stay wherever else you saved them.")
        }
    }

    // MARK: Sidebar

    /// Music and videos in one sidebar, as the Mac's apps keep everything they hold: no mode to
    /// switch, you go where you want and the toolbar's search and the player bar follow. Each
    /// group folds away with the system's disclosure; Videos is there with Video mode on.
    private var sidebar: some View {
        sidebarList
        .listStyle(.sidebar)
        #if !os(macOS)
        .environment(\.defaultMinListRowHeight, 28)
        #endif
        // The channels under Subscriptions: one call (YouTube's sidebar), once there is a place for them.
        .task(id: "\(model.roster.activeID)|\(model.settings.videoModeEnabled)|\(model.subscribedChannels == nil)") {
            if model.settings.videoModeEnabled, model.subscribedChannels == nil { await model.loadSubscribedChannels() }
        }
        // A launch opens on the side last used.
        .onAppear {
            if model.settings.mode == .video, model.settings.videoModeEnabled, !(section ?? .home).isVideo { section = .videos }
        }
        // Remembered for the next launch (and the iPhone's tabs follow the same setting there).
        .onChange(of: section) { _, section in
            model.settings.mode = (section ?? .home).isVideo ? .video : .music
            // Search in the sidebar puts the cursor in the field, ready to type.
            if section == .search { searchFocused = true }
        }
        .onChange(of: model.settings.videoModeEnabled) { _, enabled in
            if !enabled, (section ?? .home).isVideo { section = .home }
        }
    }

    /// The Mac's own selectable sidebar natively: AppKit sizes its rows, text and symbols from
    /// System Settings → Appearance → Sidebar icon size, and draws the selection and the
    /// symbols in the accent colour. Catalyst drew it iPad-sized, so there the rows are Koda's.
    @ViewBuilder
    private var sidebarList: some View {
        #if os(macOS)
        List(selection: sidebarSelection) {
            musicSidebar
            if model.settings.videoModeEnabled { videoSidebar }
        }
        #else
        List {
            musicSidebar
            if model.settings.videoModeEnabled { videoSidebar }
        }
        #endif
    }

    #if os(macOS)
    /// A click in the sidebar always lands on its page, closing Now Playing if it's open.
    private var sidebarSelection: Binding<MacSection?> {
        Binding(get: { section }, set: { target in
            guard let target else { return }
            if showsNowPlaying { closeNowPlaying() }
            section = target
        })
    }
    #endif

    /// The list, with Up Next, today's listening and the profile under it. Below the list rather
    /// than over it (a `safeAreaBar`): Catalyst's sidebar list draws no scroll edge effect, so rows
    /// showed through the glance's translucent card; here the list ends above the foot and gives
    /// it room as it appears.
    private var sidebarColumn: some View {
        VStack(spacing: 6) {
            sidebar
            sidebarFoot
        }
        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { sidebarHeight = $0 }
    }

    /// YouTube's own sidebar, the Mac's way: the feeds and what's yours (signed in, Watch Later
    /// and Liked Videos too), the channels you follow, then topics anyone can browse.
    @ViewBuilder
    private var videoSidebar: some View {
        let signedIn = model.roster.active.isSignedIn && !model.roster.active.isExpired
        Section("Videos", isExpanded: $videosExpanded) {
            sidebarRow("Home", "play.rectangle", .videos)
            if signedIn {
                sidebarRow("Subscriptions", "person.2.crop.square.stack", .subscriptions)
            }
            if videoSearch.submitted != nil {
                sidebarRow("Search Results", "magnifyingglass", .videoSearch)
            }
            sidebarRow("Watch History", "clock.arrow.circlepath", .watched)
            sidebarRow("Downloads", "arrow.down.circle", .videoDownloads)
            if signedIn {
                sidebarRow("Watch Later", "clock", .videoPlaylist("WL"))
                sidebarRow("Liked Videos", "hand.thumbsup", .videoPlaylist("LL"))
            }
        }
        if signedIn, let channels = model.subscribedChannels, !channels.isEmpty {
            Section("Channels", isExpanded: $channelsExpanded) {
                // Those that posted lately, as YouTube's own sidebar shows them; All Channels is A to Z.
                ForEach((model.channelsByUpload.isEmpty ? channels : model.channelsByUpload).prefix(12), id: \.id) { channel in
                    if let id = channel.id {
                        sidebarRow(channel.name, "person.crop.circle", .channel(id), avatar: channel.avatar)
                    }
                }
                if channels.count > 12 {
                    sidebarRow("All Channels", "chevron.down.circle", .channels, count: channels.count)
                }
            }
        }
        Section("Explore", isExpanded: $exploreExpanded) {
            ForEach(ExploreTopic.allCases) { topic in
                sidebarRow(topic.title, topic.systemImage, .explore(topic))
            }
        }
    }

    /// What the listener pinned, as Music keeps pins at the top of its sidebar: a song plays,
    /// everything else opens its page.
    @ViewBuilder
    private var pinnedSidebar: some View {
        if !library.pins.isEmpty {
            Section("Pinned", isExpanded: $pinnedExpanded) {
                ForEach(library.pins) { pin in
                    pinnedRow(pin)
                        .contextMenu {
                            PinMenuItem(pin: pin)
                            Button("Move Up", systemImage: "arrow.up") { library.movePin(pin, by: -1) }
                                .disabled(library.pins.first == pin)
                            Button("Move Down", systemImage: "arrow.down") { library.movePin(pin, by: 1) }
                                .disabled(library.pins.last == pin)
                        }
                }
            }
        }
    }

    @ViewBuilder
    private func pinnedRow(_ pin: Pin) -> some View {
        switch pin {
        case .song(let song):
            sidebarAction(song.title, "music.note") { player.play([song]) }
        case .album(let album): sidebarRow(album.title, "square.stack", .pinned(pin))
        case .playlist(let playlist): sidebarRow(playlist.title, "music.note.list", .pinned(pin))
        case .artist(let artist): sidebarRow(artist.name, "music.mic", .pinned(pin))
        case .userPlaylist(let id):
            if let playlist = library.userPlaylist(id) { sidebarRow(playlist.name, "music.note", .userPlaylist(id)) }
        case .liked: sidebarRow("Liked Songs", "heart", .liked)
        }
    }

    @ViewBuilder
    private var musicSidebar: some View {
        pinnedSidebar
        // Search first, as Music's sidebar has it: one place that shows moods and genres to
        // browse until something is searched, then the results.
        Section("Music", isExpanded: $musicExpanded) {
            sidebarRow("Search", "magnifyingglass", .search)
            sidebarRow("Home", "house", .home)
            sidebarRow("Radio", "dot.radiowaves.left.and.right", .radio)
        }
        friendsSidebar
        Section("Library", isExpanded: $libraryExpanded) {
            sidebarRow("Recently Played", "clock", .recent)
            sidebarRow("History", "clock.arrow.circlepath", .history)
            sidebarRow("Liked Songs", "heart", .liked, count: library.liked.count)
            sidebarRow("Albums", "square.stack", .albums)
            sidebarRow("Playlists", "music.note.list", .playlists)
            sidebarRow("Artists", "music.mic", .artists)
            sidebarRow("Podcasts", "mic", .podcasts)
            sidebarRow("Downloads", "arrow.down.circle", .downloads, count: downloads.tracks.count)
            sidebarRow("Ready Offline", "airplane", .offline)
            sidebarRow("Listening Stats", "chart.bar", .stats)
            sidebarRow("Last.fm", "dot.radiowaves.left.and.right", .lastFM)
        }
        Section("Your Playlists", isExpanded: $playlistsExpanded) {
            ForEach(library.userPlaylists) { playlist in
                sidebarRow(playlist.name, "music.note", .userPlaylist(playlist.id))
                    .contextMenu {
                        Button("Play", systemImage: "play") { player.play(playlist.songs) }
                            .disabled(playlist.songs.isEmpty)
                        Button("Rename…", systemImage: "pencil") {
                            draftName = playlist.name
                            renaming = playlist
                        }
                        MakeSharedButton(playlist: playlist)
                        Divider()
                        Button("Delete Playlist…", systemImage: "trash", role: .destructive) { deleting = playlist }
                    }
            }
            ForEach(friends.state.playlists) { playlist in
                sidebarRow(playlist.name, "person.2", .sharedPlaylist(playlist.id))
                    .contextMenu {
                        let shared = model.friendsUI.playlist(playlist.id, friends)
                        Button("Play", systemImage: "play") { player.play(shared.songs) }.disabled(shared.songs.isEmpty)
                        if playlist.isMine {
                            Button("Invite Friends…", systemImage: "person.badge.plus") { model.friendsUI.present(.inviteToPlaylist(playlist.id)) }
                        }
                    }
            }
            ForEach(library.accountPlaylists) { playlist in
                sidebarRow(playlist.title, "music.note.list", .accountPlaylist(playlist))
                    .contextMenu { CollectionMenuItems(item: .playlist(playlist)) }
            }
            sidebarAction("New Playlist", "plus", dimmed: true) {
                draftName = ""
                namingPlaylist = true
            }
        }
    }

    /// Friends, in the music's half: what waits for an answer or wasn't seen yet is counted at the
    /// row's end, and the room this Mac is in has a row while it is in one. Someone without an
    /// account finds the invitation to make one on the page; a server without friends has no group.
    @ViewBuilder
    private var friendsSidebar: some View {
        if friends.access != .unavailable {
            let state = friends.state
            Section("Friends", isExpanded: $friendsExpanded) {
                sidebarRow("Friends", "person.2", .friends, count: state.waiting)
                if friends.access != .noAccount { sidebarRow("Sent to You", "tray.full", .received, count: state.unseen) }
                if let here = room.room ?? room.joining {
                    sidebarAction(here.title.isEmpty ? "Your Room" : here.title, "person.2.wave.2") { model.friendsUI.openRoom() }
                }
            }
        }
    }

    private var sidebarFoot: some View {
        VStack(spacing: 8) {
            // Up Next and today's listening; a short window leaves them out, where the glance
            // would cover most of the list.
            if sidebarHeight >= 640 {
                MacSidebarGlance(openQueue: { model.sidePanel = .queue }, openStats: { section = .stats })
            }
            profileButton
        }
    }

    /// A Mac sidebar row: 13-point text, the symbol in the accent colour, and when selected the
    /// soft rounded fill the Mac's own sidebars use, rather than Catalyst's iPad-sized row.
    /// Typing a search that isn't sent yet: its suggestions cover the page, under the field.
    private var showsSuggestions: Bool {
        let text = search.query.trimmingCharacters(in: .whitespaces)
        return !text.isEmpty && search.query != search.submitted && !(section ?? .home).isVideo
    }

    private func sidebarRow(_ title: String, _ systemImage: String, _ target: MacSection, count: Int = 0,
                            avatar: Artwork? = nil) -> some View {
        #if os(macOS)
        Label {
            Text(title)
        } icon: {
            if let avatar { ChannelAvatar(avatar: avatar, size: 16) } else { Image(systemName: systemImage) }
        }
        .badge(count)
        .padding(.leading, MacSidebarLabel.nativeIndent)
        // The symbol in Koda's colour, or in the one chosen in System Settings when it isn't
        // Multicolour, as the Mac's sidebars have them.
        .listItemTint(.preferred(.accentColor))
        .tag(target)
        #else
        Button {
            // A click in the sidebar always lands on its page, closing Now Playing if it's open;
            // clicking the section you're in goes back to its first page, as Music's sidebar does.
            if showsNowPlaying {
                closeNowPlaying()
                section = target
            } else if section == target {
                paths[target] = []
            } else {
                section = target
            }
        } label: {
            MacSidebarLabel(title: title, systemImage: systemImage, isSelected: section == target, count: count, avatar: avatar)
        }
        .buttonStyle(.plain)
        .listRowInsets(MacSidebarLabel.insets)
        .listRowBackground(Color.clear)
        .accessibilityAddTraits(section == target ? .isSelected : [])
        #endif
    }

    /// A sidebar row that does something rather than going somewhere (play a pinned song, make a
    /// playlist): never selected.
    private func sidebarAction(_ title: String, _ systemImage: String, dimmed: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            #if os(macOS)
            Label(title, systemImage: systemImage)
                .foregroundStyle(dimmed ? .secondary : .primary)
                .padding(.leading, MacSidebarLabel.nativeIndent)
            #else
            MacSidebarLabel(title: title, systemImage: systemImage, isSelected: false, dimmed: dimmed)
            #endif
        }
        .buttonStyle(.plain)
        #if !os(macOS)
        .listRowInsets(MacSidebarLabel.insets)
        .listRowBackground(Color.clear)
        #endif
    }

    /// The listener, at the foot of the sidebar: a menu of the profiles to switch between, as
    /// the Mac's own apps keep accounts, with the profile's page and Settings beside them.
    private var profileButton: some View {
        let active = model.roster.active
        return Menu {
            if let back = model.quickSwitchTarget {
                Button("Switch to \(back.displayName)", systemImage: "arrow.left.arrow.right") { model.switchProfile(to: back.id) }
            }
            Section("Profiles") {
                ForEach(model.roster.profiles) { profile in
                    Toggle(isOn: Binding(get: { profile.id == model.roster.activeID }, set: { if $0 { model.switchProfile(to: profile.id) } })) {
                        Text(profile.displayName)
                        Text(profile.subtitle)
                    }
                }
            }
            Button("Add Profile…", systemImage: "person.badge.plus") { model.isAddingProfile = true }
            Divider()
            Button("Edit Profile…", systemImage: "person.crop.circle") {
                model.requestedSettingsPane = .profile
                model.isProfilePresented = true
            }
            Button("Settings…", systemImage: "gearshape") { model.isProfilePresented = true }
        } label: {
            HStack(spacing: 10) {
                ProfileAvatar(profile: active, size: 28)
                VStack(alignment: .leading, spacing: 0) {
                    Text(active.displayName).font(.scaled(.callout).weight(.semibold)).lineLimit(1)
                    Text(active.subtitle).font(.scaled(.caption)).foregroundStyle(active.isExpired ? .red : .secondary).lineLimit(1)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up.chevron.down")
                    .font(.scaled(.caption).weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .padding(8)
            .contentShape(.rect)
        }
        .menuStyle(.button)
        .menuIndicator(.hidden)
        .buttonStyle(MacSidebarButtonStyle())
        .padding(.horizontal, 10)
        .padding(.bottom, 10)
        .help("Switch Profile")
        .accessibilityLabel("Profile, \(active.displayName)")
    }

    // MARK: Detail

    @ViewBuilder
    private var detail: some View {
        switch section ?? .home {
        case .home: MacHomeView(model: model.home).id(model.roster.activeID)
        case .radio: RadioView()
        case .search, .browse:
            if search.submitted == nil {
                MacBrowseView(search: search) { submit($0) }
            } else {
                MacSearchResultsView(model: search)
            }
        case .recent: SavedSongsView(title: "Recently Played", source: .recent)
        case .liked: SavedSongsView(title: "Liked Songs", source: .liked)
        case .downloads: SavedSongsView(title: "Downloads", source: .downloaded)
        case .offline: SavedSongsView(title: "Ready Offline", source: .offline)
        case .albums: MacLibraryGrid(kind: .albums)
        case .playlists: MacLibraryGrid(kind: .playlists)
        case .artists: MacLibraryGrid(kind: .artists)
        case .podcasts: PodcastsView().id(model.roster.activeID)
        case .stats: StatsView()
        case .history: HistoryView()
        case .lastFM: MacLastFMView()
        case .friends: FriendsView().id(model.roster.activeID)
        case .received: ReceivedView().id(model.roster.activeID)
        case .sharedPlaylist(let id): SharedPlaylistView(id: id).id(id)
        case .userPlaylist(let id): UserPlaylistView(id: id).id(id)
        case .accountPlaylist(let playlist): PlaylistView(summary: playlist).id(playlist.id)
        case .pinned(.album(let album)): AlbumView(summary: album).id(album.id)
        case .pinned(.playlist(let playlist)): PlaylistView(summary: playlist).id(playlist.id)
        case .pinned(.artist(let artist)): ArtistView(summary: artist).id(artist.id)
        // Songs play from the sidebar, and these two have sections of their own.
        case .pinned(.song), .pinned(.liked): MacHomeView(model: model.home).id(model.roster.activeID)
        case .pinned(.userPlaylist(let id)): UserPlaylistView(id: id).id(id)
        case .videos: VideoHomeView(feed: model.videoFeed(.home)).id(model.roster.activeID)
        case .subscriptions: VideoHomeView(feed: model.videoFeed(.subscriptions)).id(model.roster.activeID)
        case .watched: VideoLibraryView()
        case .videoDownloads: VideoDownloadsView()
        case .videoPlaylist(let id): VideoPlaylistView(playlistId: id, title: id == "WL" ? "Watch Later" : "Liked Videos").id(id)
        case .channel(let id):
            ChannelView(channelId: id, name: model.subscribedChannels?.first { $0.id == id }?.name ?? "").id(id)
        case .explore(let topic): ExploreView(topic: topic).id(topic)
        case .channels: SubscribedChannelsView()
        case .videoSearch:
            MacPage {
                MacPageTitle(title: videoSearch.submitted ?? "Search", subtitle: "YouTube")
                VideoSearchResultsView(model: videoSearch)
            }
            .navigationTitle("Search Results")
        }
    }

    /// Now Playing is open: it is the top page of the section's stack.
    private var showsNowPlaying: Bool { paths[section ?? .home]?.last == .nowPlaying }

    private func openNowPlaying() {
        guard player.current != nil, !showsNowPlaying else { return }
        paths[section ?? .home, default: []].append(.nowPlaying)
    }

    /// Takes Now Playing off every section's stack, so no section reopens on it later.
    private func closeNowPlaying() {
        for key in paths.keys where paths[key]?.contains(.nowPlaying) == true {
            paths[key]?.removeAll { $0 == .nowPlaying }
        }
    }

    private var path: Binding<[Route]> {
        let current = section ?? .home
        return Binding(get: { paths[current] ?? [] }, set: { paths[current] = $0 })
    }

    /// The toolbar's search, while Videos is open: YouTube's results in a page of their own.
    private func submitVideoSearch(_ text: String) {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        paths[.videoSearch] = []
        closeNowPlaying()
        section = .videoSearch
        Task { await videoSearch.search(text, music: model.music) }
    }

    private func submit(_ text: String) {
        if let link = YouTubeLink(text: text) {
            search.query = ""
            model.openLink(link)
            return
        }
        if let link = SpotifyLink(text: text) {
            search.query = ""
            model.openSpotify(link.url)
            return
        }
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        if model.settings.savesSearchHistory { library.recordSearch(text) }
        search.query = text
        paths[.search] = []
        closeNowPlaying()
        section = .search
        Task { await search.search(text, music: model.music) }
    }
}

/// A row of the sidebar's foot: lit under the pointer.
private struct MacSidebarButtonStyle: ButtonStyle {
    @State private var hovering = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(.primary.opacity(configuration.isPressed ? 0.12 : (hovering ? 0.06 : 0)))
            }
            .onHover { hovering = $0 }
    }
}

/// One sidebar row's look, drawn the Mac way.
struct MacSidebarLabel: View {
    let title: String
    let systemImage: String
    let isSelected: Bool
    var count = 0
    var dimmed = false
    /// A channel's picture in place of the symbol.
    var avatar: Artwork?
    @State private var hovering = false

    /// None of its own: the sidebar list already keeps rows off its edges, as the Mac's do.
    static let insets = EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0)
    /// The native sidebar's rows sit this far in from their highlight's edge, as Music's do
    /// (measured against it): the system's own rows start the symbol close to the edge.
    static let nativeIndent: CGFloat = 8

    var body: some View {
        HStack(spacing: 7) {
            if let avatar {
                ChannelAvatar(avatar: avatar, size: 18)
            } else {
                Image(systemName: systemImage)
                    .font(.scaledSystem(size: 14, weight: .regular))
                    .foregroundStyle(dimmed ? Color.secondary : Color.accentColor)
                    .frame(width: 18)
            }
            Text(title)
                .font(.scaledSystem(size: 13, weight: isSelected ? .semibold : .regular))
                .foregroundStyle(dimmed ? Color.secondary : Color.primary)
                .lineLimit(1)
            Spacer(minLength: 4)
            if count > 0 {
                Text("\(count)")
                    .font(.scaledSystem(size: 11, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 6)
        .frame(height: 28)
        .background {
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .fill(isSelected ? AnyShapeStyle(.fill.secondary) : AnyShapeStyle(.primary.opacity(hovering ? 0.05 : 0)))
        }
        .contentShape(.rect)
        .onHover { hovering = $0 }
    }
}

/// What the foot of the sidebar keeps in view, as the Mac's sidebars do: the next song in the
/// queue, a click away, and today's listening. One song keeps the foot short; Show All opens
/// the whole queue.
private struct MacSidebarGlance: View {
    let openQueue: () -> Void
    let openStats: () -> Void
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !player.upcoming.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text("Up Next")
                            .font(.scaledSystem(size: 11, weight: .semibold))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Button("Show All", action: openQueue)
                            .font(.scaledSystem(size: 11, weight: .medium))
                            .buttonStyle(.plain)
                            .foregroundStyle(Color.accentColor)
                    }
                    if let next = player.upcoming.first {
                        MacUpNextRow(item: next)
                            .id(next.id)
                            .transition(.opacity)
                    }
                }
            }
            Button(action: openStats) {
                HStack(spacing: 10) {
                    Image(systemName: "headphones")
                        .font(.scaledSystem(size: 13, weight: .semibold))
                        .foregroundStyle(Color.accentColor)
                        .frame(width: 28, height: 28)
                        .background(Color.accentColor.opacity(0.15), in: .rect(cornerRadius: 7, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text("\(library.listening(on: Date()).listeningText) today")
                            .font(.scaledSystem(size: 12, weight: .semibold))
                        let streak = library.streak()
                        Text(streak == 0 ? "Play something to start a streak" : streak == 1 ? "1-day streak" : "\(streak)-day streak")
                            .font(.scaledSystem(size: 11))
                            .foregroundStyle(.secondary)
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Listening Stats")
        }
        .padding(10)
        .background(.fill.quaternary, in: .rect(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 10)
        .animation(.smooth, value: player.upcoming.first?.id)
    }
}

/// A song waiting in the queue: a click plays it now.
private struct MacUpNextRow: View {
    let item: QueueItem
    @Environment(Player.self) private var player
    @State private var hovering = false

    var body: some View {
        Button { player.jump(to: item.id) } label: {
            HStack(spacing: 8) {
                ArtworkView(artwork: item.song.artwork, size: CGFloat(28).scaled, cornerRadius: 5)
                VStack(alignment: .leading, spacing: 0) {
                    Text(item.song.title).font(.scaledSystem(size: 12, weight: .medium))
                    Text(item.song.artistLine).font(.scaledSystem(size: 11)).foregroundStyle(.secondary)
                }
                .lineLimit(1)
                Spacer(minLength: 0)
                if hovering {
                    Image(systemName: "play.fill").font(.scaledSystem(size: 10, weight: .bold)).foregroundStyle(.secondary)
                }
            }
            .padding(4)
            .background(.primary.opacity(hovering ? 0.06 : 0), in: .rect(cornerRadius: 7, style: .continuous))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .contextMenu { SongMenuItems(song: item.song) }
        .help("Play Now")
    }
}
