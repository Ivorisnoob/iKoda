import SwiftUI
import KodaCore

/// The song's link on each service a friend might use, found on the device as the sheet opens
/// (`SongLinkFinder`). Each row shares or copies one link; a service where Koda can't be sure
/// it has the same recording is left out rather than shown wrong.
@Observable
final class SongShareModel {
    let song: Song
    let services: [MusicService]
    private let country: String
    private(set) var links: [MusicService: ServiceLink] = [:]
    private(set) var missing: [MusicService] = []

    init(song: Song) {
        self.song = song
        country = Locale.current.region?.identifier ?? "US"
        services = SongLinkFinder.services(country: country)
    }

    /// The services still looking or found, in the sheet's order.
    var shown: [MusicService] { services.filter { !missing.contains($0) } }
    var isFinished: Bool { links.count + missing.count >= services.count }

    func find(with finder: SongLinkFinder) async {
        for await event in finder.links(for: song, country: country) {
            switch event {
            case .found(let link): links[link.service] = link
            case .missing(let service): if !missing.contains(service) { missing.append(service) }
            }
        }
        // A search cut short (the sheet closing) leaves nothing looking.
        for service in services where links[service] == nil && !missing.contains(service) { missing.append(service) }
    }

    /// Every link found, one service a line, for "Share All Links".
    var allLinks: String {
        let lines = services.compactMap { service in
            links[service].map { "\(service.name)\($0.isSearch ? " (search)" : ""): \($0.url.absoluteString)" }
        }
        return (["\(song.title) · \(song.artistLine)"] + lines).joined(separator: "\n")
    }
}

extension View {
    /// Shows the share sheet when `AppModel.shareTarget` is set and this screen is the one on top.
    func songSharer(whenOnTop isOnTop: Bool) -> some View {
        modifier(SongSharerModifier(isOnTop: isOnTop))
    }
}

private struct SongSharerModifier: ViewModifier {
    let isOnTop: Bool
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.sheet(item: Binding(
            get: { isOnTop ? app.shareTarget : nil },
            set: { if isOnTop { app.shareTarget = $0 } })) { target in
            SongShareSheet(song: target.song)
                .appEnvironment(app)
        }
    }
}

struct SongShareSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var model: SongShareModel
    @State private var copied = 0

    init(song: Song) {
        _model = State(initialValue: SongShareModel(song: song))
    }

    var body: some View {
        NavigationStack {
            List {
                Section { header }
                Section {
                    ForEach(model.shown, id: \.self) { service in
                        row(service, link: model.links[service])
                    }
                } footer: {
                    Text(footer)
                }
                if model.isFinished, model.links.count > 1 {
                    Section {
                        ShareLink(item: model.allLinks, subject: Text(model.song.title)) {
                            Label("Share All Links", systemImage: "square.and.arrow.up.on.square")
                        }
                    }
                }
            }
            .animation(reduceMotion ? nil : .smooth, value: model.links.count + model.missing.count)
            .navigationTitle("Share Song")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .task { await model.find(with: app.songLinks) }
        .sensoryFeedback(.success, trigger: copied)
        .presentationDetents([.medium, .large])
        #if os(macOS)
        .frame(minWidth: 400, idealWidth: 440, minHeight: 480, idealHeight: 560)
        #endif
    }

    private var header: some View {
        HStack(spacing: 12) {
            ArtworkView(artwork: model.song.artwork, size: CGFloat(56).scaled)
                .frame(width: CGFloat(56).scaled, height: CGFloat(56).scaled)
            VStack(alignment: .leading, spacing: 2) {
                Text(model.song.title).font(.scaled(.headline)).lineLimit(2)
                if !model.song.artistLine.isEmpty {
                    Text(model.song.artistLine).font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var footer: String {
        guard model.isFinished else { return "Looking for the song on each service. Pick the one your friend listens on." }
        let notFound = model.missing.map(\.name)
        if notFound.isEmpty { return "Pick the one your friend listens on." }
        return "Pick the one your friend listens on. Not on \(notFound.formatted(.list(type: .or))), or not surely the same recording."
    }

    // MARK: Rows

    @ViewBuilder
    private func row(_ service: MusicService, link: ServiceLink?) -> some View {
        if let link {
            if Platform.isMac {
                // As in Music's share menus on the Mac: the row names the place, its buttons act.
                HStack {
                    ServiceLabel(service: service, link: link)
                    Spacer(minLength: 8)
                    Button("Copy Link", systemImage: "doc.on.doc") { copy(link) }
                        .help("Copy the \(service.name) link")
                    ShareLink(item: link.url, subject: Text(model.song.title), message: Text(message)) {
                        Label("Share", systemImage: "square.and.arrow.up")
                    }
                    .help("Share the \(service.name) link")
                }
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .contextMenu { menu(service, link) }
            } else {
                ShareLink(item: link.url, subject: Text(model.song.title), message: Text(message)) {
                    ServiceLabel(service: service, link: link)
                }
                .foregroundStyle(.primary)
                .contextMenu { menu(service, link) }
            }
        } else {
            ServiceLabel(service: service, link: nil)
        }
    }

    @ViewBuilder
    private func menu(_ service: MusicService, _ link: ServiceLink) -> some View {
        Button("Copy Link", systemImage: "doc.on.doc") { copy(link) }
        Link(destination: link.url) {
            Label(link.isSearch ? "Search on \(service.name)" : "Open in \(service.name)", systemImage: "arrow.up.forward.app")
        }
    }

    private var message: String {
        model.song.artistLine.isEmpty ? model.song.title : "\(model.song.title) · \(model.song.artistLine)"
    }

    private func copy(_ link: ServiceLink) {
        PlatformImages.copy(link.url)
        copied += 1
    }
}

/// A service's name beside its tile, saying what the link is, or that it's still being looked for.
private struct ServiceLabel: View {
    let service: MusicService
    let link: ServiceLink?

    var body: some View {
        HStack(spacing: 12) {
            ServiceTile(service: service)
            VStack(alignment: .leading, spacing: 1) {
                Text(service.name).font(.scaled(.body))
                if let detail {
                    Text(detail).font(.scaled(.caption)).foregroundStyle(.secondary)
                }
            }
            if link == nil {
                Spacer(minLength: 8)
                ProgressView().controlSize(.small)
            }
        }
        .opacity(link == nil ? 0.55 : 1)
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityValue(link == nil ? "Looking" : "")
    }

    private var detail: String? {
        guard let link else { return nil }
        // Spotify can't be looked up without an account; this opens a search for the song there.
        return link.isSearch ? "Opens a search for the song" : nil
    }
}

/// A rounded square in the service's own colour, with a glyph that suggests it. Koda draws no
/// service's logo: these only help the eye find the row.
struct ServiceTile: View {
    let service: MusicService

    var body: some View {
        let side = CGFloat(32).scaled
        RoundedRectangle(cornerRadius: side * 0.24, style: .continuous)
            .fill(fill.gradient)
            .overlay {
                Image(systemName: symbol)
                    .font(.system(size: side * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .overlay {
                RoundedRectangle(cornerRadius: side * 0.24, style: .continuous).strokeBorder(.white.opacity(0.12), lineWidth: 0.5)
            }
            .frame(width: side, height: side)
            .accessibilityHidden(true)
    }

    private var fill: Color {
        switch service {
        case .spotify: Color(red: 0.12, green: 0.73, blue: 0.33)
        case .appleMusic: Color(red: 0.98, green: 0.24, blue: 0.33)
        case .youTubeMusic, .youTube: Color(red: 0.93, green: 0.11, blue: 0.14)
        case .deezer: Color(red: 0.63, green: 0.22, blue: 0.98)
        case .tidal, .qobuz: Color(white: 0.1)
        case .amazonMusic: Color(red: 0.14, green: 0.62, blue: 0.86)
        case .soundCloud: Color(red: 1, green: 0.38, blue: 0)
        case .jioSaavn: Color(red: 0.13, green: 0.7, blue: 0.62)
        }
    }

    private var symbol: String {
        switch service {
        case .spotify: "wave.3.right"
        case .appleMusic: "music.note"
        case .youTubeMusic: "play.circle"
        case .youTube: "play.rectangle.fill"
        case .deezer: "waveform"
        case .tidal: "diamond.fill"
        case .amazonMusic: "music.note.list"
        case .soundCloud: "cloud.fill"
        case .jioSaavn: "music.mic"
        case .qobuz: "opticaldisc"
        }
    }
}
