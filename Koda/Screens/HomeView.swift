import KodaCore
import SwiftUI

@MainActor
@Observable
final class HomeModel {
    nonisolated struct Content: Codable, Sendable {
        var quickPicks: [Song] = []
        var quickPicksTitle = "Quick picks"
        var shelves: [Shelf] = []
        /// YouTube Music's chart playlists: global, the listener's region, then its genres or languages.
        /// The one row on Home that isn't built from the listener's own listening.
        var charts: [PlaylistSummary] = []
        var trending: [Song] = []
        /// Signed in, the account's own shelves from YouTube Music's Home (Listen again, mixes,
        /// albums for you), Quick picks aside. Optional so a snapshot from before still loads.
        var accountShelves: [Shelf]?

        /// The shape of a loaded Home, for drawing it redacted while the real one loads.
        static let placeholder: Content = {
            var content = Content()
            content.quickPicks = Song.placeholders(8)
            content.charts = (0..<6).map { PlaylistSummary(id: "placeholder-\($0)", title: "Top 100 Chart") }
            return content
        }()
    }

    /// Artists fans of one of the listener's top artists also like.
    nonisolated struct SimilarArtists: Codable, Sendable, Identifiable {
        var artist: String
        var artists: [ArtistSummary]
        var id: String { artist }
    }

    /// One of the listener's top artists whose moving portrait Apple has, for the Spotlight card.
    nonisolated struct Spotlight: Equatable, Codable, Sendable {
        var artist: ArtistSummary
        var apple: AppleArtist
    }

    /// Songs woven from the radios of what the listener plays most.
    nonisolated struct Mix: Equatable, Codable, Sendable {
        var artists: [String]
        var songs: [Song]
        /// Built from listening; otherwise trending songs for someone new.
        var isPersonal: Bool

        static let placeholder = Mix(artists: ["Artist name", "Artist"], songs: Song.placeholders(3), isPersonal: true)
    }

    private(set) var state: LoadState<Content> = .loading
    private(set) var mix: Mix?
    /// Your Mix is still to come: its card keeps its place, redacted, until it does.
    private(set) var mixPending = true
    /// Portraits for the listener's top artists, by channel id; fetched after the page shows.
    private(set) var artistPhotos: [String: Artwork] = [:]
    /// The listener's most-played artists, as of the last load.
    private(set) var yourArtists: [ArtistRef] = []
    /// This year's and last year's releases by those artists.
    private(set) var latestReleases: [AlbumSummary] = []
    /// Artists like the top two.
    private(set) var similar: [SimilarArtists] = []
    /// Songs played often, but not for a month.
    private(set) var forgotten: [Song] = []
    private(set) var spotlight: Spotlight?
    /// In season, YouTube Music's Christmas playlists and the top artists' Christmas songs.
    private(set) var holiday: HolidayMusic.Picks?
    /// Signed in, the rest of the account's Home, read as the end of Koda's comes into view. Not in
    /// the snapshot: its tokens don't outlast the page they came with.
    private(set) var moreShelves: PagedList<Shelf>?
    /// The present's Christmas Mix, from the listener's plays this year; empty until read, or
    /// when there aren't enough plays to make one.
    private(set) var christmasMix: [Song] = []

    /// Reads every play off the main thread and makes the present's mix.
    func loadChristmasMix(library: Library) async {
        let plays = await library.allPlays()
        let hidden = library.notInterested
        let year = FestiveSeason.christmasYear(of: .now)
        let songs = await Task.detached(priority: .utility) {
            HolidayGift.songs(from: plays, year: year, hidden: hidden)
        }.value
        withAnimation(.smooth) { christmasMix = songs }
    }
    /// When Home last loaded, so a window coming back to it after a long while can refresh it.
    private(set) var loadedAt: Date?
    /// What's shown came from the last launch's snapshot and hasn't been refreshed yet.
    private(set) var isFromSnapshot = false

    /// Home as it was last shown, saved to disk so a cold launch opens on it.
    nonisolated private struct Saved: Codable, Sendable {
        var content: Content
        var mix: Mix?
        var artistPhotos: [String: Artwork]
        var loadedAt: Date
        var latestReleases: [AlbumSummary]?
        var similar: [SimilarArtists]?
        var spotlight: Spotlight?
        var holiday: HolidayMusic.Picks?
    }

    /// Whose Home this is: each profile's is its own, and so is its snapshot.
    let profile: UUID
    private var snapshotName: String { "home-\(profile.uuidString)" }

    init(profile: UUID) {
        self.profile = profile
        guard let saved = Snapshot.load(Saved.self, "home-\(profile.uuidString)") else { return }
        state = .loaded(saved.content)
        mix = saved.mix
        mixPending = saved.mix == nil
        artistPhotos = saved.artistPhotos
        loadedAt = saved.loadedAt
        latestReleases = saved.latestReleases ?? []
        similar = saved.similar ?? []
        spotlight = saved.spotlight
        holiday = saved.holiday
        isFromSnapshot = true
    }

    /// Nothing shown yet, only last launch's Home, or a Home half an hour old: load it again,
    /// in place, over what's on screen.
    var needsRefresh: Bool {
        state.value == nil || isFromSnapshot || loadedAt.map { Date().timeIntervalSince($0) > 1800 } == true
    }

    /// `signedIn`: the profile has a YouTube Music account, whose own Home then gives Quick picks.
    /// `includesMix`: off when the listener turned Your Mix off, which then isn't made at all.
    /// `motion`: Apple's catalogue, for the Spotlight card; nil with Animated Art off.
    /// `festive`: in season with Christmas on Home turned on, so the holiday rows are found too.
    func load(music: YouTubeMusic, library: Library, signedIn: Bool, includesMix: Bool = true, festive: Bool = false,
              motion: MotionArtwork? = nil) async {
        // Worked out here, not in the view's body: the body is drawn again every few seconds
        // while music plays, as listening time is added, and this ranks every song ever played.
        yourArtists = topArtists(library)
        if state.value == nil { state = .loading }
        if mix == nil, includesMix { mixPending = true }
        let recent = library.recent
        let taste = Taste(library: library)
        // What the listener asked not to be offered stays out of everything Home suggests.
        let hidden = library.notInterested
        forgotten = HomePicks.forgottenFavourites(library.songStats.values, hidden: hidden)
        // Liked first, then what was kept in taste setup: Quick picks' seed when nothing's been played.
        let liked = library.liked + library.taste.songs
        let pickedArtists = library.taste.artists
        // Home is the listener's own: Your Mix, Quick picks, what they go back to and play. From
        // YouTube it takes the charts, as one row, trending songs for someone new, and signed in,
        // the account's own Quick picks.
        async let explore = music.explore()
        async let charts = try? music.chartPlaylists()
        async let picks = quickPicks(music: music, recent: recent, liked: liked, signedIn: signedIn)
        do {
            var content = Content()
            let explorePage = try await explore
            content.trending = trending(explorePage).filter { !hidden.hides($0) }
            content.charts = await charts ?? []
            let (title, songs, accountHome) = await picks
            content.quickPicksTitle = title
            let offered = songs.filter { !hidden.hides($0) }
            content.quickPicks = offered.isEmpty ? content.trending : offered
            content.accountShelves = Self.offered(accountHome?.shelvesBesideQuickPicks ?? [], hidden: hidden)
            state = .loaded(content)
            if let accountHome, let continuation = accountHome.continuation {
                // Both as YouTube sent them and as shown: a shelf goes by its first item, which may be hidden.
                let shown = accountHome.shelves.map(\.id) + (content.accountShelves ?? []).map(\.id)
                moreShelves = PagedList(leavingOut: shown, from: continuation) { token in
                    var page = try await music.homeMore(token ?? continuation)
                    page.items = HomeModel.offered(page.items, hidden: hidden)
                    return page
                }
            } else {
                moreShelves = nil
            }
            loadedAt = Date()
            if includesMix, mix == nil, taste.isEmpty, !content.trending.isEmpty {
                mix = Mix(artists: Array(Set(content.trending.map(Taste.leadArtist))).sorted().prefix(3).map { $0 },
                          songs: content.trending, isPersonal: false)
            }
        } catch {
            if state.value == nil { state = .failed(error.friendlyMessage) }
        }
        await withTaskGroup(of: Void.self) { group in
            if includesMix {
                group.addTask { await self.buildMix(music: music, taste: taste, picks: pickedArtists, recent: recent, hidden: hidden) }
            }
            group.addTask { await self.loadArtists(music: music, picks: pickedArtists, library: library, hidden: hidden, motion: motion) }
            if festive {
                group.addTask { await self.loadHoliday(music: music, hidden: hidden) }
            }
        }
        if !festive { holiday = nil }
        // Radios that all failed still leave a card: trending songs, as for someone new.
        if includesMix, mix == nil, let trending = state.value?.trending, !trending.isEmpty {
            mix = Mix(artists: Array(Set(trending.map(Taste.leadArtist))).sorted().prefix(3).map { $0 }, songs: trending, isPersonal: false)
        }
        withAnimation(.smooth) { mixPending = false }
        if let content = state.value, let loadedAt {
            isFromSnapshot = false
            Snapshot.save(Saved(content: content, mix: mix, artistPhotos: artistPhotos, loadedAt: loadedAt,
                                latestReleases: latestReleases, similar: similar, spotlight: spotlight, holiday: holiday), snapshotName)
        }
    }

    /// The account's shelves without what the listener asked not to be offered, and without those
    /// that leaves next to nothing in.
    nonisolated private static func offered(_ shelves: [Shelf], hidden: NotInterested) -> [Shelf] {
        shelves.compactMap { shelf in
            var shelf = shelf
            shelf.items = shelf.items.filter { item in
                if case .song(let song) = item { return !hidden.hides(song) }
                return true
            }
            return shelf.items.count >= 3 ? shelf : nil
        }
    }

    /// The season's rows, asked once a day: Home loads every half hour, and these don't change.
    private func loadHoliday(music: YouTubeMusic, hidden: NotInterested) async {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        let day = String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
        if let holiday, holiday.day == day, !holiday.isEmpty { return }
        let picks = await HolidayMusic.load(music: music, artists: yourArtists, hidden: hidden, day: day)
        // A failed search keeps yesterday's rows rather than emptying them.
        guard !picks.isEmpty || holiday == nil else { return }
        withAnimation(.smooth) { holiday = picks }
    }

    /// Your Mix: a radio from each top artist's favourite song, woven together.
    private func buildMix(music: YouTubeMusic, taste: Taste, picks: [ArtistSummary], recent: [Song], hidden: NotInterested) async {
        var taste = taste
        if taste.isEmpty, !picks.isEmpty {
            // Nothing played, liked or kept yet: start from the artists picked in taste setup.
            let chosen = Array(picks.filter { $0.id.hasPrefix("UC") }.prefix(4))
            let tops = await withTaskGroup(of: (Int, Song?).self) { group in
                for (index, artist) in chosen.enumerated() {
                    group.addTask { (index, try? await music.artist(artist.id).topSongs.first(where: { !hidden.hides($0) })) }
                }
                var byIndex: [Int: Song] = [:]
                for await (index, song) in group { if let song { byIndex[index] = song } }
                return chosen.indices.compactMap { byIndex[$0] }
            }
            taste = Taste(artists: chosen.map(\.name), seeds: tops)
        }
        guard !taste.isEmpty else { return }
        let radios = await withTaskGroup(of: (Int, [Song]).self) { group in
            for (index, seed) in taste.seeds.enumerated() {
                group.addTask { (index, (try? await music.radio(for: seed.id).songs) ?? []) }
            }
            var byIndex: [Int: [Song]] = [:]
            for await (index, songs) in group { byIndex[index] = songs }
            return taste.seeds.indices.map { byIndex[$0] ?? [] }
        }
        // The seeds and the last few songs played are left out, so the mix is something to go on to.
        let skip = Set(taste.seeds.map(\.id) + recent.prefix(10).map(\.id))
        let songs = Taste.weave(radios.map { $0.filter { !hidden.hides($0) } }, excluding: skip)
        guard !songs.isEmpty else { return }
        withAnimation(.smooth) { mix = Mix(artists: Array(taste.artists.prefix(3)), songs: songs, isPersonal: true) }
    }

    /// The top artists' pages: their portraits, and from the first few, their latest releases
    /// and the artists like them. Pages come through the page cache, and only the first
    /// `pagesForPicks` are asked every load; further portraits only while missing.
    private func loadArtists(music: YouTubeMusic, picks: [ArtistSummary], library: Library, hidden: NotInterested,
                             motion: MotionArtwork?) async {
        let played = yourArtists.compactMap(\.id)
        // With nothing played yet, the artists picked in taste setup stand in.
        let leading = Array((played.isEmpty ? picks.map(\.id).filter { $0.hasPrefix("UC") } : played).prefix(Self.pagesForPicks))
        let portraitsOnly = played.filter { !leading.contains($0) && artistPhotos[$0] == nil }
        let pages = await withTaskGroup(of: (String, ArtistPage?).self) { group in
            for id in leading + portraitsOnly {
                group.addTask { (id, try? await music.artist(id)) }
            }
            var found: [String: ArtistPage] = [:]
            for await (id, page) in group { if let page { found[id] = page } }
            return found
        }
        for (id, page) in pages {
            if let artwork = page.artist.artwork { artistPhotos[id] = artwork }
        }
        let ordered = leading.compactMap { pages[$0] }
        // A failed load keeps what was there rather than emptying the rows.
        guard !ordered.isEmpty else { return }
        let known = Set(played + library.artists.map(\.id) + picks.map(\.id))
        var likes: [SimilarArtists] = []
        for page in ordered where likes.count < 2 {
            let artists = HomePicks.similar(to: page, excluding: known.union(likes.flatMap { $0.artists.map(\.id) }), hidden: hidden)
            if artists.count >= 4 { likes.append(SimilarArtists(artist: page.artist.name, artists: Array(artists.prefix(12)))) }
        }
        withAnimation(.smooth) {
            latestReleases = HomePicks.latestReleases(ordered)
            similar = likes
        }
        if let motion {
            let found = await Self.spotlight(from: Array(ordered.prefix(4)), photos: artistPhotos, motion: motion)
            if found != spotlight { withAnimation(.smooth) { spotlight = found } }
        } else {
            spotlight = nil
        }
    }

    /// The first of the top artists whose Apple artist has a wide moving portrait. Their pages,
    /// already read, tell their Apple artist from others of the same name.
    private static func spotlight(from pages: [ArtistPage], photos: [String: Artwork], motion: MotionArtwork) async -> Spotlight? {
        let found = await withTaskGroup(of: (Int, AppleArtist?).self) { group in
            for (index, page) in pages.enumerated() {
                let id = page.artist.id, name = page.artist.name
                let titles = page.topSongs.map(\.title) + page.albums.map(\.title) + page.singles.map(\.title)
                group.addTask { (index, await motion.artist(id, name: name, allowsCellular: true) { titles }) }
            }
            var byIndex: [Int: AppleArtist] = [:]
            for await (index, artist) in group { if let artist { byIndex[index] = artist } }
            return byIndex
        }
        for (index, page) in pages.enumerated() {
            guard let apple = found[index], apple.motion?.masters[.wide] != nil else { continue }
            let artist = ArtistSummary(id: page.artist.id, name: page.artist.name, artwork: photos[page.artist.id] ?? page.artist.artwork)
            return Spotlight(artist: artist, apple: apple)
        }
        return nil
    }

    static func latestShelf(_ releases: [AlbumSummary]) -> Shelf {
        Shelf(title: "New from your artists", strapline: "Out this year and last", items: releases.map(MusicItem.album))
    }

    static func similarShelf(_ likes: SimilarArtists) -> Shelf {
        Shelf(title: "More like \(likes.artist)", strapline: "Fans also like", items: likes.artists.map(MusicItem.artist))
    }

    /// Artist pages asked for on every load, for New from your artists and the artists like them.
    private static let pagesForPicks = 6

    /// The listener's most-played artists that can be opened, strongest first.
    func topArtists(_ library: Library, limit: Int = 10) -> [ArtistRef] {
        let taste = Taste(library: library, maxSeeds: 0)
        var refs: [String: ArtistRef] = [:]
        for stats in library.songStats.values {
            if let ref = stats.song.artists.first, ref.id != nil { refs[ref.name] = ref }
        }
        return taste.artists.compactMap { refs[$0] }.prefix(limit).map { $0 }
    }

    /// Signed in, the account's Quick picks from YouTube Music's own Home, as Koda for Android
    /// takes them. Otherwise, or when that comes back short, songs like the last one played or,
    /// with nothing played yet, the newest liked; with neither, nothing (trending fills in).
    /// The account's Home comes back with them, for its other shelves.
    private func quickPicks(music: YouTubeMusic, recent: [Song], liked: [Song], signedIn: Bool) async -> (String, [Song], ShelfPage?) {
        var home: ShelfPage?
        if signedIn { home = try? await music.home() }
        if let songs = home?.quickPicks, songs.count >= 3 { return ("Quick picks", Array(songs.prefix(20)), home) }
        guard let seed = recent.first ?? liked.first, let radio = try? await music.radio(for: seed.id) else { return ("Quick picks", [], home) }
        let songs = Array(radio.songs.filter { $0.id != seed.id }.prefix(20))
        return ("Quick picks", songs, home)
    }

    private func trending(_ explore: ShelfPage?) -> [Song] {
        explore?.shelves.first { $0.title == "Trending" }?.items.compactMap {
            if case .song(let s) = $0 { return s }
            return nil
        } ?? []
    }
}

struct HomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(CloudFriends.self) private var friends
    @State private var recapStory: RecapPeriod?
    @State private var showsListening = false
    private var model: HomeModel { app.home }

    var body: some View {
        ScrollView {
            // In season, a garland of lights across the top.
            FairyLightString()
            Group {
                switch model.state {
                case .loading:
                    // Home's own sections from stand-in content, so loading has the page's shape.
                    LazyVStack(alignment: .leading, spacing: 30) {
                        sections(.placeholder)
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                    .loadingPlaceholder()
                case .failed(let message):
                    ContentUnavailableView {
                        Label("Couldn't Load", systemImage: "wifi.exclamationmark")
                    } description: {
                        Text(message)
                    } actions: {
                        Button("Try Again") { Task { await load() } }
                            .buttonStyle(.glass)
                    }
                    .frame(minHeight: 400)
                case .loaded(let content):
                    // Moods and genres live on Search, as tiles; Home leads with what is yours.
                    LazyVStack(alignment: .leading, spacing: 30) {
                        sections(content)
                    }
                    .padding(.top, 8)
                    .padding(.bottom, 28)
                    .transition(.opacity)
                }
            }
            .animation(.smooth, value: model.state.value == nil)
            // Home's covers hold the season's snow.
            .environment(\.snowSettles, true)
        }
        .navigationTitle(greeting)
        #if os(iOS)
        .toolbar {
            if app.settings.videoModeEnabled {
                ToolbarItem(placement: .topBarLeading) { ModeToggle() }
            }
            // Only for someone with an account to have friends on; Profile invites the others.
            if friends.access == .open || friends.access == .opening {
                ToolbarItem(placement: .topBarTrailing) { FriendsToolbarButton() }
                ToolbarSpacer(.fixed, placement: .topBarTrailing)
            }
            ToolbarItem(placement: .topBarTrailing) {
                ProfileToolbarButton { app.isProfilePresented = true }
            }
        }
        #endif
        .modifier(ListeningShelfPresence(isShown: $showsListening))
        .refreshable {
            friends.wake(.friends)
            await app.music.clearPageCache()
            await load()
        }
        // A snapshot from the last launch shows at once; the fresh Home replaces it in place.
        .task { if model.needsRefresh { await load() } }
        // Turned back on: made now, since a Home without it never asked for it.
        .onChange(of: app.settings.showsMixOnHome) { _, shows in
            if shows, model.mix == nil { Task { await load() } }
        }
        // Whether a recap is due for its card: the plays are read off the main thread as Home
        // appears, and only if they changed since. Not on every play: Home stays alive in its tab.
        .task {
            if app.settings.showsRecapOnHome, !Platform.isMac { await app.recap.refresh() }
        }
        .task(id: christmasMixKey) {
            if christmasMixKey.map({ $0 >= 0 }) == true { await model.loadChristmasMix(library: library) }
        }
        .recapStories($recapStory)
    }

    @ViewBuilder
    private func sections(_ content: HomeModel.Content) -> some View {
        if app.settings.showsMixOnHome {
            if let mix = model.mix {
                MixHero(mix: mix)
                    .snowLedge(cornerRadius: 26)
                    .padding(.horizontal, 20)
                    .contextMenu { HideMixButton() }
                    .transition(.scale(scale: 0.96).combined(with: .opacity))
            } else if model.mixPending {
                MixHero(mix: .placeholder)
                    .loadingPlaceholder()
                    .padding(.horizontal, 20)
            }
        }

        if showsPresent, !model.christmasMix.isEmpty {
            HolidayPresentCard(songs: model.christmasMix)
                .snowLedge(cornerRadius: HolidayPresentCard.cornerRadius)
                .padding(.horizontal, 20)
        }

        if app.settings.showsRecapOnHome, !Platform.isMac, let due = app.recap.homeMoment {
            RecapHomeCard(preview: due) { recapStory = due.period }
                .snowLedge(cornerRadius: 26)
                .padding(.horizontal, 20)
                .transition(.scale(scale: 0.96).combined(with: .opacity))
        }

        if showsListening { ListeningShelf().transition(.opacity) }

        JumpBackIn()

        if !content.quickPicks.isEmpty {
            SongColumnsShelf(title: content.quickPicksTitle, strapline: content.quickPicks == content.trending ? "Trending now" : "Start with these", songs: content.quickPicks) { index in
                player.play(content.quickPicks, startAt: index)
            }
        }
        if showsHoliday, let holiday = model.holiday {
            holidayShelves(holiday)
        }
        if !library.recent.isEmpty {
            ShelfView(title: "Recently played", seeAll: .songs(title: "Recently Played", source: .recent)) {
                ForEach(Array(library.recent.prefix(12).enumerated()), id: \.element.id) { index, song in
                    Button { player.play(Array(library.recent.prefix(50)), startAt: index) } label: {
                        CoverCard(artwork: song.artwork, title: song.title, subtitle: song.artistLine, width: 140)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { SongMenuItems(song: song) } preview: { SongPreview(song: song) }
                }
            }
        }
        if let spotlight = model.spotlight {
            ArtistSpotlight(spotlight: spotlight)
                .padding(.horizontal, 20)
                .transition(.opacity)
        }
        // Signed in, the account's own shelves from YouTube Music's Home.
        ForEach(content.accountShelves ?? []) { shelf in
            ItemShelf(shelf: shelf) { player.startRadio(from: $0) }
        }
        if model.latestReleases.count >= 3 {
            // News, so larger than the shelves around it.
            ShelfView(title: "New from your artists", strapline: "Out this year and last") {
                ForEach(model.latestReleases) { album in
                    ItemCard(item: .album(album), width: 184,
                             subtitle: [album.artistLine, album.year.map(String.init)].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")) { _ in }
                }
            }
        }
        let yours = model.yourArtists
        if yours.count >= 3 {
            ShelfView(title: "Your top artists", strapline: "Based on your listening") {
                ForEach(yours, id: \.name) { ref in
                    if let id = ref.id {
                        let artist = ArtistSummary(id: id, name: ref.name, artwork: model.artistPhotos[id])
                        NavigationLink(value: Route.artist(artist)) { ArtistCard(artist: artist, width: 112) }
                            .buttonStyle(.plain)
                    }
                }
            }
        }
        ForEach(model.similar) { likes in
            ItemShelf(shelf: HomeModel.similarShelf(likes)) { player.startRadio(from: $0) }
        }
        if model.forgotten.count >= 4 {
            ShelfView(title: "Forgotten favourites", strapline: "Played often, not lately") {
                ForEach(Array(model.forgotten.enumerated()), id: \.element.id) { index, song in
                    Button { player.play(model.forgotten, startAt: index) } label: {
                        CoverCard(artwork: song.artwork, title: song.title, subtitle: song.artistLine, width: 140)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { SongMenuItems(song: song) } preview: { SongPreview(song: song) }
                }
            }
        }
        if app.settings.showsChartsOnHome, !content.charts.isEmpty {
            ShelfView(title: "Charts", strapline: "Global and near you") {
                ForEach(content.charts) { chart in
                    ItemCard(item: .playlist(chart)) { _ in }
                }
            }
        }
        // Signed out since, the account's Home has nothing more to give.
        if let more = model.moreShelves, app.roster.active.isSignedIn { MoreShelves(list: more) }
    }

    private func play(_ song: Song) {
        player.startRadio(from: song)
    }

    /// Christmas on Home: in season, on the music side, unless turned off in Settings.
    private var showsHoliday: Bool {
        app.settings.festiveMusic && FestiveSeason.isSnowing(on: .now)
    }

    private var showsPresent: Bool { showsHoliday && FestiveSeason.showsPresent(on: .now) }

    /// Read again as plays arrive until there are enough for a mix; once there is one it stays.
    private var christmasMixKey: Int? {
        guard showsPresent else { return nil }
        return model.christmasMix.isEmpty ? library.playsVersion : -1
    }

    @ViewBuilder
    private func holidayShelves(_ holiday: HolidayMusic.Picks) -> some View {
        let songs = holiday.fromYourArtists
        if songs.count >= 3 {
            ShelfView(title: "Christmas from your artists", strapline: "Their holiday songs") {
                ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                    Button { player.play(songs, startAt: index) } label: {
                        CoverCard(artwork: song.artwork, title: song.title, subtitle: song.artistLine, width: 140)
                    }
                    .buttonStyle(.plain)
                    .contextMenu { SongMenuItems(song: song) } preview: { SongPreview(song: song) }
                }
            }
        }
        if !holiday.playlists.isEmpty {
            ShelfView(title: "Christmas", strapline: "Holiday playlists from YouTube Music") {
                ForEach(holiday.playlists) { playlist in
                    ItemCard(item: .playlist(playlist)) { _ in }
                }
            }
        }
    }

    private func load() async {
        await app.loadHome(model)
    }

    private var greeting: String {
        switch Calendar.current.component(.hour, from: Date()) {
        case 5..<12: "Good morning"
        case 12..<17: "Good afternoon"
        case 17..<22: "Good evening"
        default: "Up late"
        }
    }
}

// MARK: - Spotlight

/// One of the listener's top artists, large, in Apple's wide moving portrait of them: the still
/// frame at once, the loop over it once it's here and while the card is in sight. It opens their
/// page, zooming out of the card.
struct ArtistSpotlight: View {
    let spotlight: HomeModel.Spotlight
    @State private var onScreen = false

    var body: some View {
        let artist = spotlight.artist
        NavigationLink(value: Route.artist(artist)) {
            Color.clear
                .aspectRatio(4.0 / 3, contentMode: .fit)
                .overlay {
                    ZStack(alignment: .bottomLeading) {
                        ArtworkView(artwork: spotlight.apple.still(.wide, pixels: 1200) ?? artist.artwork,
                                    size: 400, cornerRadius: 0, fillsFrame: true)
                        MotionLoop(covers: spotlight.apple.motion, shape: .wide, isPlaying: onScreen)
                        LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Because you play")
                                .font(.scaled(.caption).weight(.semibold))
                                .textCase(.uppercase)
                                .opacity(0.8)
                            Text(artist.name)
                                .font(.scaledSystem(size: 30, weight: .bold))
                                .lineLimit(1)
                                .minimumScaleFactor(0.6)
                            if let line {
                                Text(line)
                                    .font(.scaled(.subheadline).weight(.medium))
                                    .opacity(0.85)
                                    .lineLimit(1)
                            }
                        }
                        .foregroundStyle(.white)
                        .padding(18)
                    }
                }
                .clipShape(.rect(cornerRadius: 22, style: .continuous))
                .snowLedge(cornerRadius: 22)
                .zoomSource(.artist(artist), shape: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .onScrollVisibilityChange(threshold: 0.5) { onScreen = $0 }
        .contextMenu { CollectionMenuItems(item: .artist(artist)) } preview: { CollectionPreview(item: .artist(artist)) }
        .accessibilityLabel("\(artist.name), because you play them")
    }

    /// Their newest release when it's new, else their genre.
    private var line: String? {
        if let latest = spotlight.apple.latest, let date = latest.date, date <= .now,
           Date.now.timeIntervalSince(date) < 60 * 86400 {
            return "New \(latest.isSingle ? "single" : "release"): \(latest.title)"
        }
        return spotlight.apple.genre
    }
}

// MARK: - Your Mix

/// Turns Your Mix off, from the card's own menu; Settings → Home turns it back on.
struct HideMixButton: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Button("Hide Your Mix", systemImage: "eye.slash") {
            withAnimation(.smooth) { app.settings.showsMixOnHome = false }
        }
    }
}

/// The first thing on Home: the listener's mix as a card in its covers' colours, three
/// of its covers along the top and a button that plays it.
struct MixHero: View {
    let mix: HomeModel.Mix
    @Environment(Player.self) private var player
    /// One palette per cover; the background weaves all three together.
    @State private var palettes = [PaletteModel(), PaletteModel(), PaletteModel()]
    @State private var taps = 0
    @State private var isPressed = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ScaledMetric(relativeTo: .largeTitle) private var coverSize: CGFloat = 100

    private static let cornerRadius: CGFloat = 26
    private static let padding: CGFloat = 20
    private static let playSize: CGFloat = 52

    private var covers: [Artwork] {
        var seen = Set<URL>()
        return mix.songs.compactMap(\.artwork).filter { seen.insert($0.url(pixels: 120)).inserted }.prefix(3).map { $0 }
    }

    private var title: String { mix.isPersonal ? "Your Mix" : "Start Here" }

    /// A 3×3 mesh from the three covers: the first cover's colours to the top left, the
    /// second's along the top right and right edge, the third's along the bottom and in
    /// the middle, so the card reads as all of them rather than one. Fewer covers repeat.
    private var meshColors: [Color] {
        let count = max(min(covers.count, 3), 1)
        let a = palettes[0].palette.mesh, b = palettes[1 % count].palette.mesh, c = palettes[2 % count].palette.mesh
        return [
            a[0], a[1], b[2],
            a[3], c[4], b[5],
            c[6], c[7], b[8],
        ]
    }
    private var caption: String {
        guard mix.isPersonal else { return "Trending songs to get Koda to know you" }
        switch mix.artists.count {
        case 0: return "Made from what you play"
        case 1: return "\(mix.artists[0]) and more"
        default: return "\(mix.artists.prefix(2).joined(separator: ", ")) and more"
        }
    }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        NavigationLink(value: Route.songList(title: title, subtitle: caption, songs: mix.songs)) {
            VStack(alignment: .leading, spacing: 0) {
                coverRow
                    .padding(.bottom, 24)
                Text(mix.isPersonal ? "Made for you" : "New here")
                    .font(.scaled(.caption).weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.white.opacity(0.7))
                Text(title)
                    .font(.scaled(.largeTitle).bold())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                HStack(spacing: 16) {
                    Text(caption)
                        .font(.scaled(.subheadline))
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    // Room for the play button, which sits over the card rather than inside the link.
                    Color.clear.frame(width: Self.playSize, height: Self.playSize)
                }
            }
            .padding(Self.padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background { MixBackground(colors: meshColors, isAnimating: !reduceMotion) }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
            .contentShape(shape)
        }
        .buttonStyle(PressReporting(isPressed: $isPressed))
        .overlay(alignment: .bottomTrailing) {
            Button {
                taps += 1
                player.play(mix.songs)
            } label: {
                Image(systemName: "play.fill")
                    .font(.scaled(.title3).weight(.semibold))
                    .frame(width: Self.playSize, height: Self.playSize)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .padding(Self.padding)
            .accessibilityLabel("Play \(title)")
            .sensoryFeedback(.impact(weight: .medium), trigger: taps)
        }
        // The card and its play button press down together, as one object.
        .scaleEffect(isPressed ? 0.97 : 1)
        .animation(reduceMotion ? nil : .spring(response: 0.3, dampingFraction: 0.7), value: isPressed)
        .environment(\.colorScheme, .dark)
        .task(id: covers) {
            // The covers are already loaded for the row, so these come from the cache.
            for (index, cover) in covers.enumerated() where index < palettes.count {
                await palettes[index].load(cover)
            }
        }
        .accessibilityElement(children: .contain)
    }

    /// Up to three covers overlapping left to right, the first on top; empty slots while
    /// there are none, so the card keeps its height.
    @ViewBuilder
    private var coverRow: some View {
        let covers = covers
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        HStack(spacing: -coverSize * 0.3) {
            if covers.isEmpty {
                // One flat shape, each slot cut out of the one behind it, so the overlaps
                // don't stack translucent grey and shadows into darker patches.
                ForEach(0..<3, id: \.self) { index in
                    shape.fill(.white)
                        .frame(width: coverSize, height: coverSize)
                        .background { shape.padding(-3).blendMode(.destinationOut) }
                        .zIndex(Double(-index))
                }
            } else {
                ForEach(covers.indices, id: \.self) { index in
                    // Opaque under the image, so a cover still loading hides the one behind it.
                    ArtworkView(artwork: covers[index], size: coverSize, cornerRadius: 12)
                        .background(Color(white: 0.22), in: shape)
                        .shadow(color: .black.opacity(0.3), radius: 10, y: 5)
                        .zIndex(Double(-index))
                }
            }
        }
        .compositingGroup()
        .opacity(covers.isEmpty ? 0.16 : 1)
        .accessibilityHidden(true)
    }
}

/// The mix card's colours, their inner points drifting slowly so the colours move.
private struct MixBackground: View {
    let colors: [Color]
    let isAnimating: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 20, paused: !isAnimating)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            let a = Float(sin(t * 0.3)) * 0.1, b = Float(cos(t * 0.23)) * 0.1
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5 + a * 0.6, 0], [1, 0],
                [0, 0.5 + b * 0.6], [0.55 + a, 0.45 + b], [1, 0.5 - a * 0.6],
                [0, 1], [0.5 - b * 0.6, 1], [1, 1],
            ], colors: colors)
        }
        .animation(.easeInOut(duration: 0.8), value: colors)
    }
}

/// Reports the press instead of drawing it, so a view around the button (the mix card
/// with its play button) can press down as a whole.
private struct PressReporting: ButtonStyle {
    @Binding var isPressed: Bool

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .onChange(of: configuration.isPressed) { _, pressed in isPressed = pressed }
    }
}

// MARK: - Jump back in

/// Up to eight things the listener keeps going back to, as a row of covers.
struct JumpBackIn: View {
    @Environment(Library.self) private var library

    private static let limit = 8
    private static let width: CGFloat = 156

    enum Item: Identifiable {
        case liked(count: Int, songs: [Song])
        case userPlaylist(UserPlaylist)
        case album(AlbumSummary)
        case playlist(PlaylistSummary)

        var id: String {
            switch self {
            case .liked: "liked"
            case .userPlaylist(let p): "user-\(p.id)"
            case .album(let a): "album-\(a.id)"
            case .playlist(let p): "playlist-\(p.id)"
            }
        }
    }

    private var items: [Item] { Self.items(in: library) }

    /// What the listener keeps going back to, for the phone's row and the Mac's shelf alike.
    static func items(in library: Library) -> [Item] {
        let limit = Self.limit
        var items: [Item] = []
        if !library.liked.isEmpty { items.append(.liked(count: library.liked.count, songs: library.liked)) }
        let playlists = library.userPlaylists.filter { !$0.songs.isEmpty }.sorted { $0.modified > $1.modified }
        items += playlists.prefix(2).map(Item.userPlaylist)
        // Albums of songs played lately, newest first, one each.
        var seenAlbums = Set<String>()
        for song in library.recent {
            guard let album = song.album, seenAlbums.insert(album.id).inserted else { continue }
            items.append(.album(AlbumSummary(id: album.id, title: album.title, artistLine: song.artistLine, artists: song.artists, artwork: song.artwork)))
            if items.count >= limit { break }
        }
        for album in library.albums where items.count < limit && seenAlbums.insert(album.id).inserted {
            items.append(.album(album))
        }
        items += library.playlists.prefix(max(0, limit - items.count)).map(Item.playlist)
        return Array(items.prefix(limit))
    }

    var body: some View {
        let items = items
        if items.count >= 2 {
            ShelfView(title: "Jump back in") {
                ForEach(items) { item in
                    NavigationLink(value: Self.route(item)) { card(item) }
                        .buttonStyle(.plain)
                }
            }
        }
    }

    static func route(_ item: Item) -> Route {
        switch item {
        case .liked: .songs(title: "Liked Songs", source: .liked)
        case .userPlaylist(let p): .userPlaylist(p.id)
        case .album(let a): .album(a)
        case .playlist(let p): .playlist(p)
        }
    }

    static func title(_ item: Item) -> String {
        switch item {
        case .liked: "Liked Songs"
        case .userPlaylist(let p): p.name
        case .album(let a): a.title
        case .playlist(let p): p.title
        }
    }

    static func subtitle(_ item: Item) -> String? {
        switch item {
        case .liked(let count, _): songCount(count)
        case .userPlaylist(let p): songCount(p.songs.count)
        case .album(let a): a.artistLine.isEmpty ? nil : a.artistLine
        case .playlist(let p): p.subtitle
        }
    }

    /// The item's cover alone, at `size`: liked songs and the listener's playlists as mosaics.
    @ViewBuilder
    static func cover(_ item: Item, size: CGFloat) -> some View {
        switch item {
        case .liked(_, let songs):
            PlaylistMosaic(songs: songs, size: size)
                .overlay(alignment: .bottomTrailing) {
                    Image(systemName: "heart.fill")
                        .font(.scaledSystem(size: 13, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 28, height: 28)
                        .background(.black.opacity(0.45), in: .circle)
                        .padding(8)
                }
        case .userPlaylist(let p):
            PlaylistCover(playlist: p, size: size)
        case .album(let a):
            ArtworkView(artwork: a.artwork, size: size, cornerRadius: 10)
        case .playlist(let p):
            ArtworkView(artwork: p.artwork, size: size, cornerRadius: 10)
        }
    }

    @ViewBuilder
    private func card(_ item: Item) -> some View {
        let width = Self.width
        switch item {
        case .liked(let count, let songs):
            // The listener's own liked covers, marked with a heart, rather than a stock colour.
            CoverCard(title: "Liked Songs", subtitle: Self.songCount(count), width: width) {
                PlaylistMosaic(songs: songs, size: width)
                    .overlay(alignment: .bottomTrailing) {
                        Image(systemName: "heart.fill")
                            .font(.scaledSystem(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 28, height: 28)
                            .background(.black.opacity(0.45), in: .circle)
                            .padding(8)
                    }
            }
        case .userPlaylist(let p):
            CoverCard(title: p.name, subtitle: Self.songCount(p.songs.count), width: width, zoom: .userPlaylist(p.id)) {
                PlaylistCover(playlist: p, size: width)
            }
        case .album(let a):
            CoverCard(artwork: a.artwork, title: a.title, subtitle: a.artistLine.isEmpty ? nil : a.artistLine, width: width, zoom: .album(a))
        case .playlist(let p):
            CoverCard(artwork: p.artwork, title: p.title, subtitle: p.subtitle, width: width, zoom: .playlist(p))
        }
    }

    private static func songCount(_ count: Int) -> String {
        count == 1 ? "1 song" : "\(count) songs"
    }
}
