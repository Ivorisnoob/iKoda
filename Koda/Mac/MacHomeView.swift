import KodaCore
import SwiftUI

/// Home on the Mac. The first screenful does the work: Your Mix beside Quick picks, so there
/// is something to play the moment the window opens, then what the listener goes back to,
/// then YouTube Music's shelves, each a row of covers that pages with its arrows.
struct MacHomeView: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    /// Owned by the window, so Home is still there after a visit to another section.
    let model: HomeModel
    @State private var width: CGFloat = 1000
    @State private var refreshing = false
    @State private var showsListening = false

    var body: some View {
        MacPage {
            header
            // In season, a garland of lights across the page under the greeting.
            FairyLightString()
                .padding(.horizontal, MacMetrics.gutter)
            switch model.state {
            case .loading:
                sections(.placeholder)
                    .loadingPlaceholder()
            case .failed(let message):
                ContentUnavailableView {
                    Label("Couldn't Load Home", systemImage: "wifi.exclamationmark")
                } description: {
                    Text(message)
                } actions: {
                    Button("Try Again") { Task { await load() } }
                        .buttonStyle(.glass)
                }
                .frame(maxWidth: .infinity, minHeight: 360)
            case .loaded(let content):
                sections(content)
                    .transition(.opacity)
            }
        }
        // Home's covers hold the season's snow.
        .environment(\.snowSettles, true)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .animation(.smooth, value: model.state.value == nil)
        .navigationTitle("Home")
        .modifier(ListeningShelfPresence(isShown: $showsListening))
        .task {
            // Loaded already: shown as it was. Last launch's snapshot, or a Home half an hour
            // old, refreshes quietly in place.
            if model.needsRefresh { await load() }
        }
        .task(id: christmasMixKey) {
            if christmasMixKey.map({ $0 >= 0 }) == true { await model.loadChristmasMix(library: library) }
        }
        // Turned back on: made now, since a Home without it never asked for it.
        .onChange(of: app.settings.showsMixOnHome) { _, shows in
            if shows, model.mix == nil { Task { await load() } }
        }
        .animation(.smooth, value: app.settings.showsMixOnHome)
    }

    /// The greeting, with Refresh beside it as Last.fm's page has Sync Now: the window's
    /// toolbar keeps search.
    private var header: some View {
        MacPageTitle(title: greeting, subtitle: Date.now.formatted(.dateTime.weekday(.wide).month(.wide).day())) {
            if refreshing { ProgressView().controlSize(.small) }
            Button("Refresh", systemImage: "arrow.clockwise") {
                Task {
                    refreshing = true
                    await app.music.clearPageCache()
                    await load()
                    refreshing = false
                }
            }
            .buttonStyle(.glass)
            .disabled(refreshing)
            .keyboardShortcut("r", modifiers: .command)
            .help("Refresh Home (⌘R)")
        }
    }

    @ViewBuilder
    private func sections(_ content: HomeModel.Content) -> some View {
        top(content)

        if showsPresent, !model.christmasMix.isEmpty {
            HolidayPresentCard(songs: model.christmasMix)
                .snowLedge(cornerRadius: HolidayPresentCard.cornerRadius)
                .frame(maxWidth: 720, alignment: .leading)
                .padding(.horizontal, MacMetrics.gutter)
        }
        if showsHoliday, let holiday = model.holiday {
            let songs = holiday.fromYourArtists
            if songs.count >= 3 {
                MacShelf(title: "Christmas from your artists", subtitle: "Their holiday songs") {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                        Button { player.play(songs, startAt: index) } label: {
                            MacCoverCard(artwork: song.artwork, title: song.title, subtitle: song.artistLine,
                                         onPlay: { player.play(songs, startAt: index) })
                        }
                        .buttonStyle(.plain)
                        .contextMenu { SongMenuItems(song: song) }
                    }
                }
            }
            if !holiday.playlists.isEmpty {
                MacShelf(title: "Christmas", subtitle: "Holiday playlists from YouTube Music") {
                    ForEach(holiday.playlists) { MacItemCard(item: .playlist($0)) }
                }
            }
        }

        if showsListening { ListeningShelf().transition(.opacity) }

        let jump = JumpBackIn.items(in: library)
        if jump.count >= 2 {
            MacShelf(title: "Jump back in") {
                ForEach(jump) { item in
                    NavigationLink(value: JumpBackIn.route(item)) {
                        MacCoverCard(title: JumpBackIn.title(item), subtitle: JumpBackIn.subtitle(item)) {
                            JumpBackIn.cover(item, size: MacMetrics.card)
                        }
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        if !library.recent.isEmpty {
            MacShelf(title: "Recently played", seeAll: .songs(title: "Recently Played", source: .recent)) {
                ForEach(Array(library.recent.prefix(16).enumerated()), id: \.element.id) { index, song in
                    Button { player.play(Array(library.recent.prefix(50)), startAt: index) } label: {
                        MacCoverCard(artwork: song.artwork, title: song.title, subtitle: song.artistLine,
                                     onPlay: { player.play(Array(library.recent.prefix(50)), startAt: index) })
                    }
                    .buttonStyle(.plain)
                    .contextMenu { SongMenuItems(song: song) }
                }
            }
        }
        // Signed in, the account's own shelves from YouTube Music's Home.
        ForEach(content.accountShelves ?? []) { MacItemShelf(shelf: $0) }
        if model.latestReleases.count >= 3 {
            MacItemShelf(shelf: HomeModel.latestShelf(model.latestReleases))
        }
        let yours = model.yourArtists
        if yours.count >= 3 {
            MacShelf(title: "Your top artists", subtitle: "Based on your listening") {
                ForEach(yours, id: \.name) { ref in
                    if let id = ref.id {
                        MacArtistCard(artist: ArtistSummary(id: id, name: ref.name, artwork: model.artistPhotos[id]))
                    }
                }
            }
        }
        ForEach(model.similar) { MacItemShelf(shelf: HomeModel.similarShelf($0)) }
        if model.forgotten.count >= 4 {
            MacShelf(title: "Forgotten favourites", subtitle: "Played often, not lately") {
                ForEach(Array(model.forgotten.enumerated()), id: \.element.id) { index, song in
                    Button { player.play(model.forgotten, startAt: index) } label: {
                        MacCoverCard(artwork: song.artwork, title: song.title, subtitle: song.artistLine,
                                     onPlay: { player.play(model.forgotten, startAt: index) })
                    }
                    .buttonStyle(.plain)
                    .contextMenu { SongMenuItems(song: song) }
                }
            }
        }
        if app.settings.showsChartsOnHome, !content.charts.isEmpty {
            MacShelf(title: "Charts", subtitle: "Global and near you") {
                ForEach(content.charts) { MacItemCard(item: .playlist($0)) }
            }
        }
        // Signed out since, the account's Home has nothing more to give.
        if let more = model.moreShelves, app.roster.active.isSignedIn { MoreShelves(list: more) }
    }

    /// Your Mix and Quick picks side by side; stacked when the window is too narrow for both.
    @ViewBuilder
    private func top(_ content: HomeModel.Content) -> some View {
        // Four rows, as tall as Your Mix beside them, in as many columns as the room allows.
        let showsMix = app.settings.showsMixOnHome
        let room = width > 900 && showsMix ? width - MacMetrics.gutter * 2 - 380 - 28 : width - MacMetrics.gutter * 2
        let columns = max(1, min(3, Int(room / 230)))
        let picks = Array(content.quickPicks.prefix(columns * 4))
        let layout = width > 900
            ? AnyLayout(HStackLayout(alignment: .top, spacing: 28))
            : AnyLayout(VStackLayout(alignment: .leading, spacing: 28))
        layout {
            if showsMix {
                mix
                    .frame(width: width > 900 ? 380 : nil)
                    .frame(maxWidth: width > 900 ? nil : 520, alignment: .leading)
            }
            if !picks.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    MacSectionTitle(title: content.quickPicksTitle, subtitle: content.quickPicks == content.trending ? "Trending now" : "Start with these")
                        .padding(.leading, 6)
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8, alignment: .top), count: columns), spacing: 2) {
                        ForEach(Array(picks.enumerated()), id: \.offset) { index, song in
                            MacSongTile(song: song) { player.play(content.quickPicks, startAt: index) }
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, MacMetrics.gutter)
    }

    @ViewBuilder
    private var mix: some View {
        if let mix = model.mix {
            MixHero(mix: mix)
                .snowLedge(cornerRadius: 26)
                .contextMenu { HideMixButton() }
                .transition(.scale(scale: 0.96).combined(with: .opacity))
        } else if model.mixPending {
            MixHero(mix: .placeholder)
                .loadingPlaceholder()
        }
    }

    private func load() async {
        await app.loadHome(model)
    }

    /// Christmas on Home: in season, unless turned off in Settings.
    private var showsHoliday: Bool {
        app.settings.festiveMusic && FestiveSeason.isSnowing(on: .now)
    }

    private var showsPresent: Bool { showsHoliday && FestiveSeason.showsPresent(on: .now) }

    /// Read again as plays arrive until there are enough for a mix; once there is one it stays.
    private var christmasMixKey: Int? {
        guard showsPresent else { return nil }
        return model.christmasMix.isEmpty ? library.playsVersion : -1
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
