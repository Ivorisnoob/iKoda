import KodaCore
import SwiftUI

extension View {
    /// Shows the video download sheet when `AppModel.videoDownloadTarget` is set and this screen is the one on top.
    func videoDownloader(whenOnTop isOnTop: Bool) -> some View {
        modifier(VideoDownloaderModifier(isOnTop: isOnTop))
    }
}

private struct VideoDownloaderModifier: ViewModifier {
    let isOnTop: Bool
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.sheet(item: Binding(
            get: { isOnTop ? app.videoDownloadTarget : nil },
            set: { if isOnTop { app.videoDownloadTarget = $0 } })) { video in
            VideoDownloadSheet(video: video)
                .appEnvironment(app)
        }
    }
}

/// Download a video: as a video, at a quality (each with its size) and in one of its soundtracks
/// when YouTube has dubs, or as Audio Only, which keeps the original soundtrack with the
/// downloaded songs. Opens on the Download Quality from Settings and the original soundtrack.
struct VideoDownloadSheet: View {
    let video: Video
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var options: VideoDownloadOptions?
    @State private var failure: String?
    @State private var kind = Kind.video
    @State private var itag: Int?
    @State private var trackId: String?

    enum Kind: Hashable {
        case video, audioOnly
    }

    var body: some View {
        NavigationStack {
            Group {
                if let failure {
                    ContentUnavailableView("Can't Download", systemImage: "arrow.down.circle", description: Text(failure))
                } else {
                    form
                }
            }
            .navigationTitle("Download")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", systemImage: "xmark") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Download") { start() }
                        .disabled(options == nil || (kind == .video && itag == nil))
                }
            }
        }
        .task { await load() }
        .presentationDetents([.medium, .large])
        #if os(macOS)
        .frame(minWidth: 420, idealWidth: 460, minHeight: 460, idealHeight: 560)
        #endif
    }

    private var form: some View {
        // While the qualities load, the form draws itself redacted from stand-ins so nothing moves.
        let shown = options ?? .placeholder(video.id)
        return Form {
            Section {
                header
            }
            Section {
                Picker("Download As", selection: $kind) {
                    Text("Video").tag(Kind.video)
                    Text("Audio Only").tag(Kind.audioOnly)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            } footer: {
                if kind == .audioOnly {
                    Text("Keeps the original soundtrack with your downloaded songs, to play in the music player.")
                }
            }
            if kind == .video {
                Section("Quality") {
                    Picker("Quality", selection: $itag) {
                        ForEach(shown.qualities) { quality in
                            Text("\(quality.label)  \(Text(size(of: quality, in: shown)).foregroundStyle(.secondary))")
                                .tag(Optional(quality.itag))
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                .modifier(Redacted(active: options == nil))
                if shown.audioTracks.count > 1 {
                    Section {
                        Picker("Audio", selection: $trackId) {
                            ForEach(shown.audioTracks) { track in
                                Text(Self.name(of: track)).tag(Optional(track.id))
                            }
                        }
                    } footer: {
                        Text("This video has soundtracks in other languages. Its download keeps the one picked here.")
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private var header: some View {
        HStack(spacing: 12) {
            VideoThumbnail(video: video, cornerRadius: 8, width: 120, showsProgress: false)
                .frame(width: CGFloat(96).scaled)
            VStack(alignment: .leading, spacing: 2) {
                Text(video.title).font(.scaled(.headline)).lineLimit(2)
                if let channel = video.channel?.name {
                    Text(channel).font(.scaled(.subheadline)).foregroundStyle(.secondary).lineLimit(1)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// The picture's size with the chosen soundtrack's, as the download will come to.
    private func size(of quality: VideoDownloadQuality, in options: VideoDownloadOptions) -> String {
        guard let track = options.track(trackId), let bytes = options.bytes(quality, track) else { return "" }
        return bytes.formatted(.byteCount(style: .file))
    }

    static func name(of track: VideoAudioTrack) -> String {
        switch track.kind {
        case .original: "\(track.name) (Original)"
        case .dubbed: "\(track.name) (Dubbed)"
        case .autoDubbed: "\(track.name) (Auto-dubbed)"
        case .descriptive: "\(track.name) (Audio Description)"
        case .other: track.name
        }
    }

    private func load() async {
        do {
            let options = try await app.music.videoDownloadOptions(video.id)
            itag = options.quality(atMost: app.videoDownloads.defaultLines)?.itag
            trackId = options.originalTrack?.id
            self.options = options
        } catch MusicError.unplayable(let reason) {
            failure = reason ?? "YouTube won't give this video."
        } catch {
            failure = "Koda couldn't reach YouTube. Check the connection and try again."
        }
    }

    private func start() {
        switch kind {
        case .video:
            guard let options, let quality = options.qualities.first(where: { $0.itag == itag }) else { return }
            let track = options.track(trackId)
            app.videoDownloads.download(video, lines: quality.lines, audioTrackId: track?.isDefault == true ? nil : track?.id)
        case .audioOnly:
            app.downloads.download([Song(video: video)])
        }
        dismiss()
    }
}

/// `.loadingPlaceholder()` while `active`, nothing after.
private struct Redacted: ViewModifier {
    let active: Bool

    func body(content: Content) -> some View {
        if active { content.loadingPlaceholder() } else { content }
    }
}

private extension VideoDownloadOptions {
    /// What the sheet draws, redacted, while the real qualities load.
    static func placeholder(_ videoId: String) -> VideoDownloadOptions {
        let url = URL(string: "https://www.youtube.com")!
        return VideoDownloadOptions(videoId: videoId, qualities: [1080, 720, 480, 360].map {
            VideoDownloadQuality(itag: $0, lines: $0, fps: 30, url: url, contentLength: Int64($0) * 200_000)
        }, audioTracks: [])
    }
}

extension Song {
    /// A video as a song, for Audio Only: its channel stands in for the artist.
    init(video: Video) {
        self.init(id: video.id, title: video.title, artistLine: video.channel?.name ?? "",
                  artists: video.channel.map { [ArtistRef(id: $0.id, name: $0.name)] } ?? [],
                  duration: video.duration, artwork: Artwork(url: video.thumbnailURL, width: 1280, height: 720), isVideo: true)
    }
}

/// Download…, or what the video's download is doing, in a video's menu.
struct VideoDownloadMenuItem: View {
    let video: Video
    @Environment(AppModel.self) private var app

    var body: some View {
        if !video.id.hasPrefix("placeholder"), !video.isLive {
            switch app.videoDownloads.state(of: video.id) {
            case .none:
                Button("Download…", systemImage: "arrow.down.circle") { app.videoDownloadTarget = video }
            case .downloaded:
                Button("Remove Download", systemImage: "trash", role: .destructive) { app.videoDownloads.remove([video.id]) }
            case .failed:
                Button("Try Download Again", systemImage: "arrow.clockwise") { app.videoDownloads.retry(video.id) }
            case .waiting, .downloading, .finishing:
                Button("Stop Download", systemImage: "stop.circle") { app.videoDownloads.remove([video.id]) }
            }
        }
    }
}

/// Videos downloaded to watch without a connection, and those on their way: Library → Downloads
/// on the iPhone, Videos → Downloads in the Mac's sidebar.
struct VideoDownloadsView: View {
    @Environment(AppModel.self) private var app
    @State private var confirmsRemoveAll = false
    @State private var savedToPhotos = 0
    @State private var photosRefused = false

    var body: some View {
        let downloads = app.videoDownloads
        Group {
            if Platform.isMac {
                MacPage {
                    MacPageTitle(title: "Downloads", subtitle: subtitle) {
                        if !downloads.videos.isEmpty {
                            Button("Remove All…") { confirmsRemoveAll = true }
                        }
                    }
                    if downloads.videos.isEmpty {
                        empty.frame(maxWidth: .infinity, minHeight: 320)
                    } else {
                        LazyVStack(spacing: 0) {
                            ForEach(downloads.videos) { entry in
                                NavigationLink(value: Route.video(entry.video)) {
                                    DownloadedVideoRow(entry: entry, state: downloads.state(of: entry.id))
                                        .padding(.vertical, 10)
                                }
                                .buttonStyle(.plain)
                                .contextMenu { menu(entry) }
                                Divider()
                            }
                        }
                        .padding(.horizontal, MacMetrics.gutter)
                    }
                }
            } else {
                List {
                    ForEach(downloads.videos) { entry in
                        NavigationLink(value: Route.video(entry.video)) {
                            DownloadedVideoRow(entry: entry, state: downloads.state(of: entry.id))
                        }
                        .contextMenu { menu(entry) }
                        .swipeActions {
                            Button("Remove", systemImage: "trash", role: .destructive) {
                                withAnimation { downloads.remove([entry.id]) }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .overlay { if downloads.videos.isEmpty { empty } }
                .toolbar {
                    if !downloads.videos.isEmpty {
                        Menu("More", systemImage: "ellipsis") {
                            Button("Remove All Downloads", systemImage: "trash", role: .destructive) { confirmsRemoveAll = true }
                        }
                    }
                }
            }
        }
        .navigationTitle("Downloads")
        .sensoryFeedback(.success, trigger: savedToPhotos)
        .alert("Couldn't Save to Photos", isPresented: $photosRefused) {
            Button("OK", role: .cancel) {}
        } message: {
            Text("Allow Koda to add to Photos in Settings → Privacy & Security → Photos.")
        }
        .confirmationDialog("Remove all downloaded videos?", isPresented: $confirmsRemoveAll, titleVisibility: .visible) {
            Button("Remove All Downloads", role: .destructive) { downloads.removeAll() }
        } message: {
            Text("They'll need a connection to play again.")
        }
    }

    @ViewBuilder
    private func menu(_ entry: DownloadedVideo) -> some View {
        if !Platform.isMac, let file = app.videoDownloads.fileURL(for: entry.id) {
            Button("Save to Photos", systemImage: "square.and.arrow.down") { saveToPhotos(file) }
        }
        if case .failed = app.videoDownloads.state(of: entry.id) {
            Button("Try Again", systemImage: "arrow.clockwise") { app.videoDownloads.retry(entry.id) }
        }
        Button("Remove Download", systemImage: "trash", role: .destructive) { app.videoDownloads.remove([entry.id]) }
    }

    private func saveToPhotos(_ file: URL) {
        Task {
            guard await PhotosSaver.requestAccess() else {
                photosRefused = true
                return
            }
            do {
                try await PhotosSaver.save(file)
                savedToPhotos += 1
            } catch {
                photosRefused = true
            }
        }
    }

    private var subtitle: String? {
        let downloads = app.videoDownloads
        guard !downloads.videos.isEmpty else { return nil }
        let count = downloads.videos.count == 1 ? "1 video" : "\(downloads.videos.count) videos"
        return "\(count) · \(downloads.bytes.formatted(.byteCount(style: .file)))"
    }

    private var empty: some View {
        ContentUnavailableView("No Downloads", systemImage: "arrow.down.circle",
                               description: Text("Download a video from its page or its menu to watch it without a connection."))
    }
}

/// A downloaded video: thumbnail, title, channel, then how far it has come, or what it came as.
private struct DownloadedVideoRow: View {
    let entry: DownloadedVideo
    let state: VideoDownloads.State

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VideoThumbnail(video: entry.video, cornerRadius: 9, width: 156)
                .frame(width: CGFloat(156).scaled)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.video.title)
                    .font(.scaled(.subheadline).weight(.medium))
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
                if let channel = entry.video.channel?.name {
                    Text(channel).font(.scaled(.caption)).foregroundStyle(.secondary).lineLimit(1)
                }
                status
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var status: some View {
        switch state {
        case .downloading(let share):
            VStack(alignment: .leading, spacing: 4) {
                ProgressView(value: share)
                Text(progressLine(share)).font(.scaled(.caption)).foregroundStyle(.secondary).monospacedDigit()
            }
        case .waiting:
            Text("Waiting").font(.scaled(.caption)).foregroundStyle(.secondary)
        case .finishing:
            Text("Finishing…").font(.scaled(.caption)).foregroundStyle(.secondary)
        case .failed(let reason):
            Text(reason).font(.scaled(.caption)).foregroundStyle(.red).lineLimit(2)
        case .downloaded, .none:
            Text(details).font(.scaled(.caption)).foregroundStyle(.secondary).lineLimit(1)
        }
    }

    private func progressLine(_ share: Double) -> String {
        let percent = share.formatted(.percent.precision(.fractionLength(0)))
        guard entry.bytes > 0 else { return percent }
        return "\(percent) of \(entry.bytes.formatted(.byteCount(style: .file)))"
    }

    /// "1080p · Spanish · 587 MB".
    private var details: String {
        [entry.quality, entry.audioName, entry.bytes > 0 ? entry.bytes.formatted(.byteCount(style: .file)) : nil]
            .compactMap { $0 }
            .joined(separator: " · ")
    }
}
