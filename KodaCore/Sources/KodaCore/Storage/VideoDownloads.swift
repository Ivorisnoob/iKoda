import AVFoundation
import Foundation
import Observation

/// A video kept on the device, or on its way: what was asked for and what it came as.
public struct DownloadedVideo: Codable, Sendable, Identifiable, Hashable {
    public var video: Video
    /// The tallest picture asked for (0: the best there is), and the soundtrack (nil: the original).
    public var lines: Int
    public var audioTrackId: String?
    /// "1080p", once the download knows which it is fetching.
    public var quality: String?
    /// The soundtrack's language when it isn't the original ("Spanish").
    public var audioName: String?
    /// The itags its part files hold, so a resumed download whose choice changed starts over.
    public var videoItag: Int?
    public var audioItag: Int?
    /// Its size on disk once finished, else what it is expected to come to.
    public var bytes: Int64
    public var added: Date
    public var isComplete: Bool

    public var id: String { video.id }

    public init(video: Video, lines: Int, audioTrackId: String?, added: Date = Date()) {
        self.video = video
        self.lines = lines
        self.audioTrackId = audioTrackId
        bytes = 0
        self.added = added
        isComplete = false
    }

    private enum CodingKeys: String, CodingKey {
        case video, lines, audioTrackId, quality, audioName, videoItag, audioItag, bytes, added, isComplete
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        video = try c.decode(Video.self, forKey: .video)
        lines = try c.decodeIfPresent(Int.self, forKey: .lines) ?? 0
        audioTrackId = try c.decodeIfPresent(String.self, forKey: .audioTrackId)
        quality = try c.decodeIfPresent(String.self, forKey: .quality)
        audioName = try c.decodeIfPresent(String.self, forKey: .audioName)
        videoItag = try c.decodeIfPresent(Int.self, forKey: .videoItag)
        audioItag = try c.decodeIfPresent(Int.self, forKey: .audioItag)
        bytes = try c.decodeIfPresent(Int64.self, forKey: .bytes) ?? 0
        added = try c.decodeIfPresent(Date.self, forKey: .added) ?? Date()
        isComplete = try c.decodeIfPresent(Bool.self, forKey: .isComplete) ?? false
    }
}

/// Videos the listener downloaded to watch without a connection: the picture and the chosen
/// soundtrack fetched as two files in ranges (resumed where they stopped, at the next launch
/// too), then put together into one MP4 with AVFoundation, nothing re-encoded. Two at a time;
/// each is hundreds of megabytes. Kept in `<Koda>/Videos`, out of iCloud backups.
@MainActor
@Observable
public final class VideoDownloads {
    public enum State: Equatable, Sendable {
        case none
        /// Asked for: waiting its turn, or for a connection it may use.
        case waiting
        /// How much of it is here, 0 to 1.
        case downloading(Double)
        /// Both files are here and are being put together.
        case finishing
        case downloaded
        /// YouTube won't give it; says why.
        case failed(String)
    }

    /// Downloaded videos and those on their way, most recently added first.
    public private(set) var videos: [DownloadedVideo] = []
    public private(set) var states: [String: State] = [:]
    /// Space the finished ones take.
    public var bytes: Int64 { videos.filter(\.isComplete).reduce(0) { $0 + $1.bytes } }

    /// The tallest picture a download takes unless another is picked (0: the best there is).
    public var defaultLines: Int {
        didSet { UserDefaults.standard.set(defaultLines, forKey: Keys.quality) }
    }

    public static let qualityChoices = [0, 1080, 720, 480, 360]

    /// Told of each video as it finishes, with its file (the app adds it to Photos when asked to).
    @ObservationIgnored public var onFinished: ((DownloadedVideo, URL) -> Void)?

    @ObservationIgnored private let directory: URL
    @ObservationIgnored private let music: YouTubeMusic
    @ObservationIgnored private let session: URLSession
    @ObservationIgnored private var queue: [String] = []
    @ObservationIgnored private var running: [String: Task<Void, Never>] = [:]

    private static let parallel = 2
    /// Bytes per request: large enough that a 1080p video is a few hundred requests, small
    /// enough that googlevideo serves each without slowing it.
    nonisolated private static let chunk: Int64 = 4 << 20
    private enum Keys {
        static let quality = "koda.video.downloadQuality"
        /// Shared with the songs' downloads: off, downloads wait for Wi-Fi.
        static let cellular = "koda.downloads.cellular"
    }

    public init(directory: URL, music: YouTubeMusic) {
        self.directory = directory
        self.music = music
        defaultLines = UserDefaults.standard.object(forKey: Keys.quality) as? Int ?? 1080
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = true
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 30
        session = URLSession(configuration: configuration)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: indexURL),
           let saved = try? JSONDecoder().decode([DownloadedVideo].self, from: data) {
            // A finished one whose file went (cleared by hand) is forgotten.
            videos = saved.filter { !$0.isComplete || FileManager.default.fileExists(atPath: file(for: $0.id).path) }
        }
        for entry in videos {
            states[entry.id] = entry.isComplete ? .downloaded : .waiting
            if !entry.isComplete { queue.append(entry.id) }
        }
        pump()
    }

    // MARK: Reading

    public func state(of id: String) -> State { states[id] ?? .none }

    public func entry(_ id: String) -> DownloadedVideo? { videos.first { $0.id == id } }

    /// The finished file to play instead of the stream.
    public func fileURL(for id: String) -> URL? {
        guard states[id] == .downloaded else { return nil }
        return file(for: id)
    }

    // MARK: Changing

    /// Download `video` at the tallest picture up to `lines` with `audioTrackId`'s soundtrack
    /// (nil: the original). One already here or on its way is left as it is.
    public func download(_ video: Video, lines: Int, audioTrackId: String?) {
        if let state = states[video.id], state != .none {
            guard case .failed = state else { return }
            remove([video.id])
        }
        videos.insert(DownloadedVideo(video: video, lines: lines, audioTrackId: audioTrackId), at: 0)
        states[video.id] = .waiting
        queue.append(video.id)
        save()
        pump()
    }

    public func remove(_ ids: [String]) {
        let ids = Set(ids)
        for id in ids {
            running[id]?.cancel()
            running[id] = nil
            states[id] = nil
            for url in [file(for: id), part(id, "video"), part(id, "audio"), directory.appending(path: "\(id).partial.mp4")] {
                try? FileManager.default.removeItem(at: url)
            }
        }
        queue.removeAll { ids.contains($0) }
        videos.removeAll { ids.contains($0.id) }
        save()
        pump()
    }

    public func removeAll() {
        remove(videos.map(\.id))
    }

    /// A failed one, asked for again.
    public func retry(_ id: String) {
        guard case .failed = states[id], let entry = entry(id) else { return }
        remove([id])
        download(entry.video, lines: entry.lines, audioTrackId: entry.audioTrackId)
    }

    // MARK: Fetching

    private func pump() {
        while running.count < Self.parallel, !queue.isEmpty {
            let id = queue.removeFirst()
            guard entry(id) != nil else { continue }
            running[id] = Task { [weak self] in
                await self?.fetch(id)
                self?.running[id] = nil
                self?.pump()
            }
        }
    }

    private func fetch(_ id: String) async {
        var refreshed = false
        var delay: Duration = .seconds(10)
        while !Task.isCancelled {
            guard var entry = entry(id) else { return }
            do {
                let options = try await music.videoDownloadOptions(id)
                guard let quality = options.quality(atMost: entry.lines), let track = options.track(entry.audioTrackId) else {
                    throw MusicError.unplayable("YouTube offers no download of this video.")
                }
                let videoPart = part(id, "video"), audioPart = part(id, "audio")
                // Parts of another picture or soundtrack (the choice changed under it) start again.
                if entry.videoItag != quality.itag { try? FileManager.default.removeItem(at: videoPart) }
                if entry.audioItag != track.itag || entry.audioTrackId != (track.isDefault ? nil : track.id) {
                    try? FileManager.default.removeItem(at: audioPart)
                }
                entry.quality = quality.label
                entry.audioName = track.isDefault ? nil : track.name
                entry.videoItag = quality.itag
                entry.audioItag = track.itag
                entry.bytes = options.bytes(quality, track) ?? 0
                update(entry)
                let total = Double(max(entry.bytes, 1))
                let report: @MainActor @Sendable (Int64) -> Void = { [weak self] here in
                    guard let self, self.states[id] != nil else { return }
                    self.states[id] = .downloading(min(1, Double(here) / total))
                }
                let allowsCellular = UserDefaults.standard.object(forKey: Keys.cellular) as? Bool ?? true
                states[id] = .downloading(0)
                try await Self.fill(videoPart, from: quality.url, length: quality.contentLength, cellular: allowsCellular,
                                    session: session) { here in await report(here) }
                let pictureBytes = Self.size(of: videoPart)
                try await Self.fill(audioPart, from: track.url, length: track.contentLength, cellular: allowsCellular,
                                    session: session) { here in await report(pictureBytes + here) }
                try Task.checkCancellation()
                states[id] = .finishing
                let output = file(for: id)
                do {
                    try await Self.combine(video: videoPart, audio: audioPart, into: output, language: track.language,
                                           title: entry.video.title, channel: entry.video.channel?.name)
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    // A file AVFoundation won't read won't read on the next try either: it fails
                    // (Try Again starts over) rather than waiting forever.
                    throw VideoDownloadError.export(String(describing: error))
                }
                try? FileManager.default.removeItem(at: videoPart)
                try? FileManager.default.removeItem(at: audioPart)
                guard !Task.isCancelled, states[id] != nil, var done = self.entry(id) else {
                    try? FileManager.default.removeItem(at: output)
                    return
                }
                done.isComplete = true
                done.bytes = Self.size(of: output)
                update(done)
                states[id] = .downloaded
                onFinished?(done, output)
                return
            } catch is CancellationError {
                return
            } catch MusicError.unplayable(let reason) {
                states[id] = .failed(reason ?? "YouTube won't give this video.")
                return
            } catch {
                if Task.isCancelled { return }
                if !refreshed, (error as? URLError)?.code == .badServerResponse {
                    // googlevideo refused the URLs: a fresh identity and fresh URLs, at once.
                    refreshed = true
                    await music.streamFailed(id)
                    continue
                }
                if error is VideoDownloadError {
                    states[id] = .failed("The picture and sound couldn't be put together.")
                    return
                }
                // Offline or refused: its turn again a little later, longer each time.
                states[id] = .waiting
                try? await Task.sleep(for: delay)
                delay = min(delay * 2, .seconds(300))
            }
        }
    }

    private func update(_ entry: DownloadedVideo) {
        guard let index = videos.firstIndex(where: { $0.id == entry.id }) else { return }
        videos[index] = entry
        save()
    }

    /// Appends what `url` has past what `part` already holds, a chunk at a time, off the main thread.
    nonisolated private static func fill(_ part: URL, from url: URL, length: Int64?, cellular: Bool, session: URLSession,
                                         progressed: @Sendable (Int64) async -> Void) async throws {
        if !FileManager.default.fileExists(atPath: part.path) {
            FileManager.default.createFile(atPath: part.path, contents: nil)
        }
        let handle = try FileHandle(forWritingTo: part)
        defer { try? handle.close() }
        var offset = Int64(try handle.seekToEnd())
        await progressed(offset)
        while length.map({ offset < $0 }) ?? true {
            try Task.checkCancellation()
            let end = length.map { min($0, offset + chunk) } ?? offset + chunk
            var request = URLRequest(url: url)
            request.allowsCellularAccess = cellular
            request.setValue("bytes=\(offset)-\(end - 1)", forHTTPHeaderField: "Range")
            request.setValue(Clients.VisionOS.userAgent, forHTTPHeaderField: "User-Agent")
            let (data, response) = try await session.data(for: request)
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            // Past the end of a file whose length wasn't given.
            if status == 416, length == nil { break }
            guard status == 206 || (status == 200 && offset == 0), !data.isEmpty else { throw URLError(.badServerResponse) }
            try handle.write(contentsOf: data)
            offset += Int64(data.count)
            await progressed(offset)
            if status == 200 || (length == nil && Int64(data.count) < chunk) { break }
        }
    }

    /// The picture and the soundtrack as one MP4, copied as they are (no re-encoding), with the
    /// title and channel as its metadata so it reads properly anywhere it's shared to.
    nonisolated static func combine(video: URL, audio: URL, into output: URL, language: String?,
                                    title: String, channel: String?) async throws {
        let picture = AVURLAsset(url: video), sound = AVURLAsset(url: audio)
        guard let pictureTrack = try await picture.loadTracks(withMediaType: .video).first,
              let soundTrack = try await sound.loadTracks(withMediaType: .audio).first else { throw VideoDownloadError.unreadable }
        let pictureRange = try await pictureTrack.load(.timeRange)
        let soundRange = try await soundTrack.load(.timeRange)
        let composition = AVMutableComposition()
        guard let pictureOut = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid),
              let soundOut = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid)
        else { throw VideoDownloadError.unreadable }
        try pictureOut.insertTimeRange(pictureRange, of: pictureTrack, at: .zero)
        pictureOut.preferredTransform = try await pictureTrack.load(.preferredTransform)
        let soundLength = CMTimeMinimum(soundRange.duration, pictureRange.duration)
        try soundOut.insertTimeRange(CMTimeRange(start: soundRange.start, duration: soundLength), of: soundTrack, at: .zero)
        if let language { soundOut.extendedLanguageTag = language }

        guard let export = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough) else {
            throw VideoDownloadError.unreadable
        }
        export.metadata = [Self.metadata(.commonIdentifierTitle, title), channel.map { Self.metadata(.commonIdentifierArtist, $0) }]
            .compactMap { $0 }
        let temporary = output.deletingLastPathComponent().appending(path: output.deletingPathExtension().lastPathComponent + ".partial.mp4")
        try? FileManager.default.removeItem(at: temporary)
        do {
            try await export.export(to: temporary, as: .mp4)
        } catch {
            try? FileManager.default.removeItem(at: temporary)
            throw VideoDownloadError.export(String(describing: error))
        }
        try? FileManager.default.removeItem(at: output)
        try FileManager.default.moveItem(at: temporary, to: output)
    }

    nonisolated private static func metadata(_ identifier: AVMetadataIdentifier, _ value: String) -> AVMetadataItem {
        let item = AVMutableMetadataItem()
        item.identifier = identifier
        item.value = value as NSString
        item.extendedLanguageTag = "und"
        return item
    }

    nonisolated private static func size(of url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? 0
    }

    // MARK: Files

    private var indexURL: URL { directory.appending(path: "videos.json") }

    private func file(for id: String) -> URL { directory.appending(path: "\(id).mp4") }

    /// AVFoundation tells a file's format by its extension (a `.part` file "cannot be opened"),
    /// so the parts end in what they are.
    private func part(_ id: String, _ kind: String) -> URL {
        let url = directory.appending(path: "\(id).\(kind).part.\(kind == "video" ? "mp4" : "m4a")")
        // The first build named them `<id>.<kind>.part`: what was fetched under that name is kept.
        let old = directory.appending(path: "\(id).\(kind).part")
        if FileManager.default.fileExists(atPath: old.path), !FileManager.default.fileExists(atPath: url.path) {
            try? FileManager.default.moveItem(at: old, to: url)
        }
        return url
    }

    private func save() {
        guard let data = try? JSONEncoder().encode(videos) else { return }
        let url = indexURL
        Task.detached(priority: .utility) { try? data.write(to: url, options: .atomic) }
    }
}

public enum VideoDownloadError: Error, Sendable {
    case unreadable
    case export(String)
}
