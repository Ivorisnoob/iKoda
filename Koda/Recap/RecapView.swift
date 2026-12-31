import KodaCore
import SwiftUI

/// Recap: the listener's own listening, week by week, month by month, by the year and over
/// everything, told from the plays kept on this device. A shelf of periods along the top, the
/// chosen one's story to play, then everything it holds: figures, top songs, artists and
/// albums, the hours and days, and the milestones passed.
struct RecapView: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(\.displayScale) private var scale
    @State private var kind: RecapPeriod.Kind
    @State private var selectedID: String?
    @State private var recap: Recap?
    @State private var proof: Proof?
    @State private var confirmReset = false
    @State private var addedPlaylist: String?
    @State private var story: RecapPeriod?

    init(start: RecapPeriod? = nil) {
        _kind = State(initialValue: start?.kind ?? .month)
        _selectedID = State(initialValue: start?.id)
    }

    /// The plays behind one figure.
    private struct Proof: Identifiable {
        let title: String
        let plays: [PlayEvent]
        var id: String { title }
    }

    private var model: RecapModel { app.recap }
    private var shelf: [RecapPreview] { model.previews[kind] ?? [] }
    private var selected: RecapPreview? { shelf.first { $0.id == selectedID } ?? shelf.first }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                if !model.isLoaded {
                    placeholder
                } else if shelf.isEmpty {
                    ContentUnavailableView("No Listening Yet", systemImage: "waveform",
                                           description: Text("Play music and your Recap fills in: your top songs, artists and albums, and the story of your listening."))
                        .frame(minHeight: 420)
                } else {
                    carousel
                    if let selected {
                        if let recap, recap.period.id == selected.id {
                            details(recap, preview: selected)
                                .transition(.opacity)
                        } else if let stand = Self.placeholderRecap(selected.period) {
                            details(stand, preview: selected)
                                .loadingPlaceholder()
                        }
                    }
                }
                footer
            }
            .padding(.vertical, 12)
            .animation(.smooth, value: recap?.period.id)
        }
        .scrollEdgeEffectStyle(.soft, for: .all)
        .safeAreaBar(edge: .top) {
            Picker("Period", selection: $kind) {
                ForEach(RecapPeriod.Kind.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 20)
            .padding(.bottom, 8)
        }
        .navigationTitle("Recap")
        .toolbar {
            if !library.songStats.isEmpty {
                Menu("More", systemImage: "ellipsis") {
                    Button("Reset Stats", systemImage: "arrow.counterclockwise", role: .destructive) { confirmReset = true }
                }
            }
        }
        .task { await model.refresh() }
        .task(id: selected?.id) { await load() }
        // `recap` stays: `load` replaces it, and one already built has arrived by the time this runs.
        .onChange(of: kind) { selectedID = nil }
        .recapStories($story)
        .sheet(item: $proof) { proof in
            RecapPlaysSheet(title: proof.title, plays: proof.plays).appEnvironment(app)
        }
        .confirmationDialog("Reset your listening stats?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Reset Stats", role: .destructive) { library.clearStats() }
        } message: {
            Text("Play counts and the minutes counted each day start over. Your history, and the Recap told from it, stay.")
        }
        .alert("Added to Your Playlists", isPresented: Binding(get: { addedPlaylist != nil }, set: { if !$0 { addedPlaylist = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(addedPlaylist ?? "")
        }
    }

    private func load() async {
        guard let selected else { return }
        if recap?.period.id != selected.id { recap = nil }
        let built = await model.recap(selected.period)
        guard selected.id == self.selected?.id else { return }
        recap = built
        guard let built else { return }
        await model.loadPhotos(for: Array(built.topArtists.prefix(10)), music: app.music, known: app.home.artistPhotos)
        // The story's pictures and first song, once the period has stayed chosen a moment:
        // swiping past periods on the shelf shouldn't fetch every one of them.
        guard built.hasStory else { return }
        try? await Task.sleep(for: .milliseconds(600))
        guard !Task.isCancelled else { return }
        let story = await Task.detached(priority: .utility) { RecapStory(built) }.value
        await RecapPreload.story(story, app: app, scale: scale)
    }

    // MARK: Shelf

    private var carousel: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 16) {
                ForEach(shelf) { preview in
                    Button {
                        if selected?.id == preview.id {
                            play(preview)
                        } else {
                            withAnimation(.smooth) { selectedID = preview.id }
                        }
                    } label: {
                        RecapSleeve(preview: preview)
                            .recapZoomSource(preview.period)
                    }
                    .buttonStyle(.plain)
                    .scrollTransition(axis: .horizontal) { content, phase in
                        content
                            .scaleEffect(phase.isIdentity ? 1 : 0.9)
                            .opacity(phase.isIdentity ? 1 : 0.6)
                    }
                    .accessibilityHint(selected?.id == preview.id ? "Plays the story." : "Shows this period.")
                }
            }
            .scrollTargetLayout()
        }
        .scrollIndicators(.hidden)
        .scrollTargetBehavior(.viewAligned)
        .scrollPosition(id: Binding(get: { selected?.id }, set: { id in
            if let id, id != selectedID { selectedID = id }
        }))
        .contentMargins(.horizontal, 20, for: .scrollContent)
        .sensoryFeedback(.selection, trigger: selected?.id)
    }

    // MARK: Details

    @ViewBuilder
    private func details(_ recap: Recap, preview: RecapPreview) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(recap.period.caption(historyStarts: recap.historyStarts))
                .font(.scaled(.subheadline))
                .foregroundStyle(.secondary)
            if recap.hasStory {
                Button {
                    play(preview)
                } label: {
                    Label("Play Your Recap", systemImage: "play.fill")
                        .font(.scaled(.body).weight(.semibold))
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
            } else {
                Text(recap.period.kind == .allTime
                     ? "A little more listening and your Recap has a story to play."
                     : "A little more listening and this \(recap.period.kind.label.lowercased()) has a story to play.")
                    .font(.scaled(.subheadline))
                    .foregroundStyle(.secondary)
            }
            LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                StatTile(title: "Minutes", value: recap.heard.recapMinutes.formatted(), systemImage: "headphones", tint: .accentColor)
                StatTile(title: "Plays", value: recap.plays.formatted(), systemImage: "play.fill", tint: .pink)
                StatTile(title: "Songs", value: recap.songCount.formatted(), systemImage: "music.note", tint: .orange)
                StatTile(title: "Artists", value: recap.artistCount.formatted(), systemImage: "music.microphone", tint: .purple)
                StatTile(title: "Days with music", value: "\(recap.activeDays) of \(recap.elapsedDays)", systemImage: "calendar", tint: .green)
                StatTile(title: "Longest run", value: recap.longestStreak.counted("day", "days"), systemImage: "flame.fill", tint: .red)
            }
        }
        .padding(.horizontal, 20)

        if !recap.topSongs.isEmpty { topSongs(recap) }
        if !recap.topArtists.isEmpty { topArtists(recap) }
        if !recap.topAlbums.isEmpty { topAlbums(recap) }
        if recap.elapsedDays >= 7 {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Your days")
                RecapCalendarGrid(days: recap.days, tint: .accentColor)
                    .frame(maxWidth: recap.days.count > 62 ? .infinity : 340)
                    .padding(16)
                    .frame(maxWidth: .infinity)
                    .background(.background.secondary, in: .rect(cornerRadius: 24, style: .continuous))
            }
            .padding(.horizontal, 20)
        }
        if recap.plays >= 10 {
            VStack(alignment: .leading, spacing: 12) {
                SectionHeader(title: "Your hours")
                VStack(spacing: 14) {
                    RecapHoursDial(hours: recap.hours, tint: .accentColor)
                        .frame(maxWidth: 290)
                    Text(Self.hoursLine(recap.hours))
                        .font(.scaled(.subheadline))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 22)
                .frame(maxWidth: .infinity)
                .background(.background.secondary, in: .rect(cornerRadius: 24, style: .continuous))
            }
            .padding(.horizontal, 20)
        }
        if !recap.milestones.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                SectionHeader(title: "Milestones")
                ForEach(recap.milestones) { milestone in
                    HStack(spacing: 14) {
                        Image(systemName: milestone.symbol)
                            .font(.scaled(.subheadline).weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 34, height: 34)
                            .background(Color.accentColor.gradient, in: .circle)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(milestone.text).font(.scaled(.body))
                            Text(milestone.reached.formatted(.dateTime.day().month(.wide).year()))
                                .font(.scaled(.subheadline))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(.horizontal, 20)
        }
    }

    private func topSongs(_ recap: Recap) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Top songs", seeAll: .recapSongs(recap.period))
            ForEach(Array(recap.topSongs.prefix(10).enumerated()), id: \.element.id) { index, entry in
                RecapSongRow(rank: index + 1, entry: entry) {
                    player.play(recap.topSongs.map(\.song), startAt: index)
                }
                .contextMenu {
                    Button("Show the Plays", systemImage: "list.bullet.rectangle") {
                        proof = Proof(title: entry.song.title, plays: recap.plays(of: entry.song.id))
                    }
                    SongMenuItems(song: entry.song)
                }
            }
            HStack(spacing: 12) {
                PlayShuffleButtons {
                    player.play(recap.topSongs.map(\.song))
                } shuffle: {
                    player.play(recap.topSongs.map(\.song), shuffled: true)
                }
                Button("Save as Playlist", systemImage: "text.badge.plus") { saveTopSongs(recap) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
            }
            .padding(.top, 6)
        }
        .padding(.horizontal, 20)
    }

    private func topArtists(_ recap: Recap) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionHeader(title: "Top artists")
                .padding(.horizontal, 20)
            ScrollView(.horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    ForEach(Array(recap.topArtists.enumerated()), id: \.element.id) { index, artist in
                        artistCard(artist, rank: index + 1, recap: recap)
                    }
                }
            }
            .scrollIndicators(.hidden)
            .contentMargins(.horizontal, 20, for: .scrollContent)
        }
    }

    private func artistCard(_ artist: RecapArtist, rank: Int, recap: Recap) -> some View {
        let summary = artist.ref?.id.map { ArtistSummary(id: $0, name: artist.name, artwork: model.photo(of: artist)) }
        return NavigationLink(value: summary.map(Route.artist)) {
            VStack(spacing: 8) {
                ArtworkView(artwork: model.photo(of: artist), size: 112, circle: true)
                    .overlay(alignment: .topLeading) {
                        Text("\(rank)")
                            .font(.scaled(.caption).weight(.bold).monospacedDigit())
                            .frame(width: 28, height: 28)
                            .glassEffect(.regular, in: .circle)
                    }
                    .zoomSource(summary.map(Route.artist), shape: RoundedRectangle(cornerRadius: 56, style: .continuous))
                VStack(spacing: 1) {
                    Text(artist.name).font(.scaled(.subheadline).weight(.medium)).lineLimit(1)
                    Text(artist.heard.recapMinutes.counted("minute", "minutes"))
                        .font(.scaled(.caption))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 118)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button("Show the Plays", systemImage: "list.bullet.rectangle") {
                proof = Proof(title: artist.name, plays: recap.plays(of: artist))
            }
        }
    }

    private func topAlbums(_ recap: Recap) -> some View {
        ShelfView(title: "Top albums") {
            ForEach(recap.topAlbums) { entry in
                let album = AlbumSummary(id: entry.album.id, title: entry.album.title, artistLine: entry.artistLine,
                                         artists: entry.artists, artwork: entry.artwork)
                NavigationLink(value: Route.album(album)) {
                    CoverCard(artwork: entry.artwork, title: entry.album.title,
                              subtitle: entry.plays.counted("play", "plays"), width: 150, zoom: .album(album))
                }
                .buttonStyle(.plain)
            }
        }
    }

    /// "You listened most from 7 PM to 9 PM, mostly to Radiohead."
    private static func hoursLine(_ hours: RecapHours) -> String {
        let from = RecapHoursDial.hourText(hours.bandStart)
        let to = RecapHoursDial.hourText((hours.bandStart + 2) % 24)
        return "You listened most from \(from) to \(to)\(hours.bandArtist.map { ", mostly to \($0)" } ?? "")."
    }

    // MARK: Footer

    private var footer: some View {
        Label {
            Text("Recap is made on this device from the plays it keeps. A play counts once a song has been heard for 15 seconds. Nothing is sent anywhere to make it.")
        } icon: {
            Image(systemName: "lock.fill")
        }
        .font(.scaled(.footnote))
        .foregroundStyle(.secondary)
        .padding(.horizontal, 20)
        .padding(.top, 8)
    }

    // MARK: Loading

    /// The page's own shape while the plays are read: a sleeve and the figures, redacted.
    private var placeholder: some View {
        let today = Date()
        let period = RecapPeriod.containing(.month, today, today: today, firstEver: today)
        let preview = RecapPreview(period: period, plays: 100, heard: 36_000, activeDays: 20, topSongs: Song.placeholders(4))
        return VStack(alignment: .leading, spacing: 30) {
            RecapSleeve(preview: preview)
                .padding(.horizontal, 20)
            if let stand = Self.placeholderRecap(period) {
                details(stand, preview: preview)
            }
        }
        .loadingPlaceholder()
    }

    /// A recap of stand-in songs, for drawing the page's shape redacted while the real one is built.
    private static func placeholderRecap(_ period: RecapPeriod) -> Recap? {
        let songs = Song.placeholders(6)
        // Plays from the period's first day on, so it always holds some.
        let plays = (0..<24).map { index in
            PlayEvent(song: songs[index % songs.count], date: period.start.addingTimeInterval(Double(index) * 3_600 * 5), heard: 200)
        }
        return RecapEngine.build(period, plays: plays, today: period.start.addingTimeInterval(86_400 * 6))
    }

    // MARK: Actions

    private func play(_ preview: RecapPreview) {
        guard preview.hasStory else { return }
        story = preview.period
    }

    /// The period's top songs as a playlist of the listener's own.
    private func saveTopSongs(_ recap: Recap) {
        let allTime = recap.period.kind == .allTime
        let name = "Top Songs · \(allTime ? "All Time" : recap.period.title)"
        let songs = recap.topSongs.prefix(100).map(\.song)
        let playlist = library.createPlaylist(named: name, songs: Array(songs))
        let when = recap.period.kind == .week
            ? "the week of \(recap.period.start.formatted(.dateTime.day().month(.wide)))"
            : recap.period.title
        library.setPlaylistSummary(playlist.id, to: allTime
                                   ? "The songs you've played most, from Koda Recap."
                                   : "The songs you played most in \(when), from Koda Recap.")
        addedPlaylist = "\(name) holds \(songs.count.counted("song", "songs")), most played first."
    }
}

/// Every top song of a period, up to a hundred.
struct RecapSongsView: View {
    let period: RecapPeriod
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @State private var recap: Recap?
    @State private var proof: RecapSong?

    var body: some View {
        List {
            if let recap {
                ForEach(Array(recap.topSongs.enumerated()), id: \.element.id) { index, entry in
                    RecapSongRow(rank: index + 1, entry: entry,
                                 detail: "\(entry.song.artistLine) · \(entry.plays.counted("play", "plays")) · \(entry.days.counted("day", "days"))") {
                        player.play(recap.topSongs.map(\.song), startAt: index)
                    }
                    .contextMenu {
                        Button("Show the Plays", systemImage: "list.bullet.rectangle") { proof = entry }
                        SongMenuItems(song: entry.song)
                    }
                }
            }
        }
        .listStyle(.plain)
        .navigationTitle("Top Songs · \(period.title)")
        .task { recap = await app.recap.recap(period) }
        .sheet(item: $proof) { entry in
            RecapPlaysSheet(title: entry.song.title, plays: recap?.plays(of: entry.song.id) ?? []).appEnvironment(app)
        }
    }
}

extension View {
    /// The sleeve a recap's story zooms out of (iPhone).
    func recapZoomSource(_ period: RecapPeriod) -> some View {
        modifier(RecapZoomSource(period: period))
    }
}

private struct RecapZoomSource: ViewModifier {
    let period: RecapPeriod
    @Environment(\.recapZoom) private var zoom

    func body(content: Content) -> some View {
        #if os(iOS)
        if let zoom {
            content.matchedTransitionSource(id: period.id, in: zoom) {
                $0.clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
            }
        } else {
            content
        }
        #else
        content
        #endif
    }
}

extension EnvironmentValues {
    /// The namespace recap sleeves mark themselves in, for the story to zoom out of.
    @Entry var recapZoom: Namespace.ID? = nil
}
