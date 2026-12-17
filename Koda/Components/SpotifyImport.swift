import SwiftUI
import KodaCore

/// A Spotify link shared into Koda (or pasted into search), found on YouTube Music
/// (`SpotifyResolver`): a song plays and an album opens as soon as they're found; a playlist,
/// or an album YouTube Music doesn't have, lists its songs to add as a playlist of the
/// listener's; a song Koda can't be sure of offers YouTube Music's nearest results.
@Observable
final class SpotifyImportModel {
    enum Phase {
        case finding
        case unsure(SpotifyTrack, nearest: [Song])
        case collection(SpotifyCollection)
        case failed(String)
    }

    /// One song of a playlist or album, and what Koda found for it.
    struct Row: Identifiable {
        let id: Int
        let track: SpotifyTrack
        var song: Song?
        var match: SpotifyMatch?
        var isIncluded = true
        /// Searched by name, and asked about by link where it has one.
        var triedName = false
        var triedLink = false

        var isLooking: Bool { song == nil && !(triedName && triedLink) }
    }

    let url: URL
    private(set) var phase: Phase = .finding
    /// The next song to search for by name.
    @ObservationIgnored private var nextByName = 0
    var rows: [Row] = []

    init(url: URL) {
        self.url = url
    }

    var found: [Song] { rows.filter(\.isIncluded).compactMap(\.song) }
    var foundCount: Int { rows.count(where: { $0.song != nil }) }
    var isMatching: Bool { rows.contains(where: \.isLooking) }

    /// Finds the link; a song or album found opens at once and closes the sheet.
    func find(app: AppModel) async {
        do {
            switch try await app.spotify.resolve(url) {
            case .song(let videoId):
                app.spotifyTarget = nil
                app.openLink(.song(videoId: videoId))
            case .album(let browseId):
                app.spotifyTarget = nil
                app.openLink(.album(browseId: browseId))
            case .unsure(let track, let nearest):
                phase = .unsure(track, nearest: nearest)
            case .collection(let collection):
                rows = collection.tracks.enumerated().map { Row(id: $0.offset, track: $0.element, triedLink: $0.element.id == nil) }
                phase = .collection(collection)
                await match(app: app)
            }
        } catch SpotifyError.notSpotify {
            phase = .failed("Koda can open Spotify links to songs, albums and playlists.")
        } catch {
            phase = .failed("Spotify's page for this link didn't load. Check the connection and try again.")
        }
    }

    /// Every song by name, quickly, and by its own link through MusicBrainz alongside, which
    /// takes about a second a song; a song found by its link replaces one found by name.
    private func match(app: AppModel) async {
        await withTaskGroup(of: Void.self) { group in
            group.addTask { await self.matchByName(app: app) }
            group.addTask { await self.matchByLink(app: app) }
        }
    }

    /// Three searches at a time, so a playlist of hundreds doesn't take many minutes.
    private func matchByName(app: AppModel) async {
        nextByName = 0
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<3 {
                group.addTask { await self.searchNames(app: app) }
            }
        }
    }

    private func searchNames(app: AppModel) async {
        while nextByName < rows.count {
            let index = nextByName
            nextByName += 1
            if rows[index].song == nil {
                guard await searchName(index, app: app) else {
                    // YouTube keeps asking Koda to slow down: what's left is for the links to find.
                    nextByName = rows.count
                    guard !Task.isCancelled else { return }
                    for rest in rows.indices { rows[rest].triedName = true }
                    return
                }
                // A little apart, as Koda for Android does.
                try? await Task.sleep(for: .milliseconds(250))
            }
            guard !Task.isCancelled else { return }
            rows[index].triedName = true
        }
    }

    /// Searches for one song. Told to slow down, it waits and asks again; false when that didn't
    /// help, or the sheet closed. A search that fails otherwise (a dropped connection) is asked
    /// twice more, or the song would be missing for no reason of its own.
    private func searchName(_ index: Int, app: AppModel) async -> Bool {
        for (wait, pause) in [(15, 2), (45, 5), (0, 0)] {
            do {
                if let song = try await app.spotify.songByName(rows[index].track), rows[index].match != .link {
                    rows[index].song = song
                    rows[index].match = .name
                }
                return true
            } catch MusicError.rateLimited {
                guard wait > 0 else { return false }
                try? await Task.sleep(for: .seconds(wait))
            } catch {
                guard pause > 0 else { return !Task.isCancelled }
                try? await Task.sleep(for: .seconds(pause))
            }
            guard !Task.isCancelled else { return false }
        }
        return false
    }

    private func matchByLink(app: AppModel) async {
        while let index = nextByLink {
            guard !Task.isCancelled else { return }
            if let videoId = await app.spotify.songByLink(rows[index].track),
               let song = try? await app.music.songs([videoId]).first {
                rows[index].song = song
                rows[index].match = .link
            }
            rows[index].triedLink = true
        }
    }

    /// The next song to ask about by its link: those no search found come first, since a long
    /// playlist's links take many minutes.
    private var nextByLink: Int? {
        rows.firstIndex { !$0.triedLink && $0.triedName && $0.song == nil } ?? rows.firstIndex { !$0.triedLink }
    }
}

extension View {
    /// Shows the Spotify sheet when `AppModel.spotifyTarget` is set and this screen is the one on top.
    func spotifyImporter(whenOnTop isOnTop: Bool) -> some View {
        modifier(SpotifyImporterModifier(isOnTop: isOnTop))
    }
}

private struct SpotifyImporterModifier: ViewModifier {
    let isOnTop: Bool
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.sheet(item: Binding(
            get: { isOnTop ? app.spotifyTarget : nil },
            set: { if isOnTop { app.spotifyTarget = $0 } })) { target in
            SpotifyImportSheet(url: target.url)
                .appEnvironment(app)
        }
    }
}

struct SpotifyImportSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: SpotifyImportModel

    init(url: URL) {
        _model = State(initialValue: SpotifyImportModel(url: url))
    }

    var body: some View {
        NavigationStack {
            content
                .navigationTitle(title)
                #if os(iOS)
                .navigationBarTitleDisplayMode(.inline)
                #endif
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", systemImage: "xmark") { dismiss() }
                    }
                    if case .collection(let collection) = model.phase {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Add") { add(collection) }
                                .disabled(model.found.isEmpty)
                        }
                    }
                }
        }
        .task { await model.find(app: app) }
        .presentationDetents([.medium, .large])
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 480, minHeight: 480, idealHeight: 600)
        #endif
    }

    private var title: String {
        guard case .collection(let collection) = model.phase else { return "Spotify Link" }
        if case .album = collection.link { return "Spotify Album" }
        return "Spotify Playlist"
    }

    @ViewBuilder
    private var content: some View {
        switch model.phase {
        case .finding:
            VStack(spacing: 12) {
                ProgressView()
                Text("Finding it on YouTube Music")
                    .font(.scaled(.subheadline))
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .accessibilityElement(children: .combine)
        case .failed(let message):
            ContentUnavailableView("Couldn't Open Link", systemImage: "link", description: Text(message))
        case .unsure(let track, let nearest):
            unsure(track, nearest)
        case .collection(let collection):
            list(collection)
        }
    }

    // MARK: A song Koda isn't sure of

    private func unsure(_ track: SpotifyTrack, _ nearest: [Song]) -> some View {
        List {
            Section {
                spotifyHeader(title: track.title, subtitle: track.artistLine, artwork: nil)
            } footer: {
                Text(nearest.isEmpty
                     ? "Koda couldn't find this song on YouTube Music."
                     : "Koda couldn't find this exact recording on YouTube Music. These are the nearest results.")
            }
            if !nearest.isEmpty {
                Section("On YouTube Music") {
                    ForEach(nearest) { song in
                        SongRow(song: song) {
                            dismiss()
                            app.openLink(.song(videoId: song.id))
                        }
                    }
                }
            }
        }
    }

    // MARK: A playlist or album

    private func list(_ collection: SpotifyCollection) -> some View {
        List {
            Section {
                spotifyHeader(title: collection.name, subtitle: collection.byline, artwork: collection.artwork)
            } footer: {
                Text(footer)
            }
            if collection.mayBeCut {
                Section {
                    CutPlaylistNotice(shown: collection.tracks.count, total: collection.total)
                }
            }
            Section {
                ForEach($model.rows) { $row in
                    TrackRow(row: $row)
                }
            }
        }
        .animation(reduceMotion ? nil : .smooth, value: model.foundCount)
    }

    private var footer: String {
        var lines: [String] = []
        if model.isMatching {
            lines.append("Found \(model.foundCount) of \(model.rows.count) songs on YouTube Music so far: each by its Spotify link where MusicBrainz knows it, otherwise by title, artist and length.")
        } else {
            lines.append("Found \(model.foundCount) of \(model.rows.count) songs on YouTube Music.")
        }
        lines.append(model.isMatching
                     ? "Add makes a playlist of your own with the ticked songs found by then."
                     : "Add makes a playlist of your own with the songs that are ticked.")
        return lines.joined(separator: " ")
    }

    private func spotifyHeader(title: String, subtitle: String?, artwork: Artwork?) -> some View {
        HStack(spacing: 12) {
            if let artwork {
                ArtworkView(artwork: artwork, size: CGFloat(56).scaled)
                    .frame(width: CGFloat(56).scaled, height: CGFloat(56).scaled)
            } else {
                ServiceTile(service: .spotify)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.scaled(.headline)).lineLimit(2)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle).font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private func add(_ collection: SpotifyCollection) {
        let name = collection.name.isEmpty ? "From Spotify" : collection.name
        let playlist = app.library.createPlaylist(named: name, songs: model.found)
        dismiss()
        app.open(.userPlaylist(playlist.id))
    }
}

/// Said above the songs of a playlist that didn't come whole, so nobody adds it thinking it did:
/// Spotify's web player didn't give the rest, which leaves the embed page's 100 songs at most.
private struct CutPlaylistNotice: View {
    let shown: Int
    let total: Int?

    var body: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(total.map { "Only \(shown) of \($0) Songs" } ?? "Only the First \(shown) Songs")
                    .font(.scaled(.headline))
                Text("Spotify didn't give Koda the rest of this playlist, so those songs won't be added. Opening the link again later may help.")
                    .font(.scaled(.subheadline))
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill")
                .symbolRenderingMode(.multicolor)
                .font(.scaled(.title3))
        }
        .accessibilityElement(children: .combine)
    }
}

/// One song of the import: Spotify's title and artists, what was found and how, and a tick to
/// leave it out.
private struct TrackRow: View {
    @Binding var row: SpotifyImportModel.Row

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if let song = row.song {
                    ArtworkView(artwork: song.artwork, size: CGFloat(44).scaled)
                } else {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).fill(.quaternary)
                }
            }
            .frame(width: CGFloat(44).scaled, height: CGFloat(44).scaled)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.track.title).font(.scaled(.body)).lineLimit(1)
                Text(detail).font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 8)
            if row.song != nil {
                Toggle("Include", isOn: $row.isIncluded)
                    .labelsHidden()
                    .toggleStyle(.checkmarkCircle)
            } else if row.isLooking {
                ProgressView().controlSize(.small)
            }
        }
        .opacity(row.song == nil && !row.isLooking ? 0.5 : 1)
        .accessibilityElement(children: .combine)
        .accessibilityValue(accessibilityValue)
    }

    private var detail: String {
        guard let song = row.song else {
            return row.isLooking ? row.track.artistLine : "Not found on YouTube Music · \(row.track.artistLine)"
        }
        switch row.match {
        case .link: return "\(song.artistLine) · found by link"
        default: return "\(song.artistLine) · found by name"
        }
    }

    private var accessibilityValue: String {
        if row.song != nil { return row.isIncluded ? "Included" : "Left out" }
        return row.isLooking ? "Looking" : "Not found"
    }
}

/// A tick in a circle that fills when on, as Reminders and Music's selection draw it.
private struct CheckmarkCircleToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            Image(systemName: configuration.isOn ? "checkmark.circle.fill" : "circle")
                .font(.scaled(.title3))
                .foregroundStyle(configuration.isOn ? Color.accentColor : .secondary)
                .contentTransition(.symbolEffect(.replace))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(configuration.isOn ? "Included" : "Left out")
    }
}

private extension ToggleStyle where Self == CheckmarkCircleToggleStyle {
    static var checkmarkCircle: CheckmarkCircleToggleStyle { .init() }
}
