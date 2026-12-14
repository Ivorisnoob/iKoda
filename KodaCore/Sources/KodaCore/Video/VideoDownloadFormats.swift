import Foundation

/// What a video can be downloaded as, read from the visionOS `/player` answer the player's own
/// stream comes from: YouTube's H.264 MP4 pictures and its AAC soundtracks, two separate files
/// that a download fetches and then puts together into one MP4, as Koda for Android does.
/// Pictures taller than 1080p are VP9 in WebM only, which AVFoundation can neither decode on
/// every device nor put in an MP4, so they aren't offered. [verified December 2026: avc1 itags
/// 160/133/134/135/136/137 (+ 298/299 at 60 fps) and AAC 139/140, plain URLs, no cipher; a dubbed
/// video lists 139/140 once per language with an `audioTrack`]
public struct VideoDownloadOptions: Sendable, Equatable {
    public var videoId: String
    /// Tallest first, then the higher frame rate.
    public var qualities: [VideoDownloadQuality]
    /// The original first, then the rest by name.
    public var audioTracks: [VideoAudioTrack]
    public var duration: TimeInterval?
    /// When googlevideo stops honouring the URLs.
    public var expiresAt: Date?

    public init(videoId: String, qualities: [VideoDownloadQuality], audioTracks: [VideoAudioTrack],
                duration: TimeInterval? = nil, expiresAt: Date? = nil) {
        self.videoId = videoId
        self.qualities = qualities
        self.audioTracks = audioTracks
        self.duration = duration
        self.expiresAt = expiresAt
    }

    /// The tallest picture no taller than `lines` (0: the tallest there is), else the shortest.
    public func quality(atMost lines: Int) -> VideoDownloadQuality? {
        guard lines > 0 else { return qualities.first }
        return qualities.first { $0.lines <= lines } ?? qualities.last
    }

    /// The soundtrack the video plays with by default.
    public var originalTrack: VideoAudioTrack? {
        audioTracks.first(where: \.isDefault) ?? audioTracks.first
    }

    /// `id`'s soundtrack, or the original when it isn't one of them (or nil).
    public func track(_ id: String?) -> VideoAudioTrack? {
        audioTracks.first { $0.id == id } ?? originalTrack
    }

    /// The bytes a download of these two would fetch, when both lengths are known.
    public func bytes(_ quality: VideoDownloadQuality, _ track: VideoAudioTrack) -> Int64? {
        guard let picture = quality.contentLength, let sound = track.contentLength else { return nil }
        return picture + sound
    }

    func isFresh(at now: Date = Date()) -> Bool {
        guard let expiresAt else { return true }
        return expiresAt.timeIntervalSince(now) > 30 * 60
    }
}

/// One picture a video can be downloaded at: an MP4 file of H.264 video alone.
public struct VideoDownloadQuality: Sendable, Hashable, Identifiable {
    public var itag: Int
    /// The picture's shorter side: 1080 for a 1920×1080 video and for a 1080×1920 one.
    public var lines: Int
    public var fps: Int
    public var url: URL
    public var contentLength: Int64?

    public var id: Int { itag }
    /// "1080p", or "1080p60" past 30 frames a second, as YouTube names them.
    public var label: String { fps > 30 ? "\(lines)p\(fps)" : "\(lines)p" }

    public init(itag: Int, lines: Int, fps: Int, url: URL, contentLength: Int64?) {
        self.itag = itag
        self.lines = lines
        self.fps = fps
        self.url = url
        self.contentLength = contentLength
    }
}

/// One of a video's soundtracks: the original, a dub in another language, or an audio description.
public struct VideoAudioTrack: Sendable, Hashable, Identifiable {
    public enum Kind: String, Sendable, Codable {
        case original, dubbed, autoDubbed, descriptive, other
    }

    /// YouTube's own id (`en-US.4`), or `default` for a video with one soundtrack.
    public var id: String
    /// The language as YouTube names it ("Spanish"), without the "original" it adds to one.
    public var name: String
    public var kind: Kind
    /// The one the video plays with.
    public var isDefault: Bool
    /// Its language (`en-US`), from the id; nil for a video with one soundtrack.
    public var language: String?
    public var itag: Int
    public var url: URL
    public var contentLength: Int64?

    public init(id: String, name: String, kind: Kind, isDefault: Bool, language: String?, itag: Int, url: URL, contentLength: Int64?) {
        self.id = id
        self.name = name
        self.kind = kind
        self.isDefault = isDefault
        self.language = language
        self.itag = itag
        self.url = url
        self.contentLength = contentLength
    }
}

extension VideoDownloadOptions {
    /// The MP4 pictures and AAC soundtracks of a `/player` answer; empty lists when it has none.
    init(player root: JSON, videoId: String) {
        let formats = root["streamingData"]["adaptiveFormats"].array.filter { $0["url"].nonEmpty != nil }
        let expires = root["streamingData"]["expiresInSeconds"].double.map { Date().addingTimeInterval($0) }
        let seconds = root["videoDetails"]["lengthSeconds"].double

        // One picture per size and frame rate: the larger file where YouTube lists two.
        var pictures: [String: VideoDownloadQuality] = [:]
        for format in formats {
            let mime = format["mimeType"].string ?? ""
            guard mime.hasPrefix("video/mp4"), mime.contains("avc1"),
                  let url = format["url"].string.flatMap(URL.init(string:)),
                  let width = format["width"].int, let height = format["height"].int else { continue }
            let quality = VideoDownloadQuality(itag: format["itag"].int ?? 0, lines: min(width, height), fps: format["fps"].int ?? 30,
                                               url: url, contentLength: Self.length(format))
            let key = quality.label
            if let kept = pictures[key], (kept.contentLength ?? 0) >= (quality.contentLength ?? 0) { continue }
            pictures[key] = quality
        }
        let qualities = pictures.values.sorted { ($0.lines, $0.fps) > ($1.lines, $1.fps) }

        // One soundtrack per language: AAC at 128 kbps (itag 140), else whatever AAC there is.
        var tracks: [String: VideoAudioTrack] = [:]
        for format in formats {
            let mime = format["mimeType"].string ?? ""
            guard mime.hasPrefix("audio/mp4"), let url = format["url"].string.flatMap(URL.init(string:)) else { continue }
            let itag = format["itag"].int ?? 0
            let info = format["audioTrack"]
            let id = info["id"].nonEmpty ?? "default"
            if let kept = tracks[id], kept.itag == 140 || itag != 140 { continue }
            let isDefault = info.exists ? info["audioIsDefault"].bool == true : true
            let kind = Self.kind(xtags: format["xtags"].string, isDefault: isDefault)
            tracks[id] = VideoAudioTrack(
                id: id, name: Self.name(info["displayName"].nonEmpty), kind: kind, isDefault: isDefault,
                language: info.exists ? id.split(separator: ".").first.map(String.init) : nil,
                itag: itag, url: url, contentLength: Self.length(format))
        }
        let audioTracks = tracks.values.sorted {
            if $0.isDefault != $1.isDefault { return $0.isDefault }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
        let duration = seconds ?? formats.first?["approxDurationMs"].double.map { $0 / 1000 }
        self.init(videoId: videoId, qualities: qualities, audioTracks: audioTracks, duration: duration, expiresAt: expires)
    }

    private static func length(_ format: JSON) -> Int64? {
        format["contentLength"].string.flatMap { Int64($0) }
    }

    /// "English (US) original" → "English (US)"; the kind says it's the original.
    static func name(_ displayName: String?) -> String {
        guard let displayName else { return "Original" }
        for suffix in [" original", " (original)"] where displayName.lowercased().hasSuffix(suffix) {
            return String(displayName.dropLast(suffix.count))
        }
        return displayName
    }

    /// `xtags` is a base64 protobuf of key/value pairs; `acont` says what the soundtrack is
    /// (`original`, `dubbed`, `dubbed-auto`, `descriptive`, `secondary`).
    static func kind(xtags: String?, isDefault: Bool) -> VideoAudioTrack.Kind {
        guard let xtags else { return isDefault ? .original : .other }
        var base64 = xtags.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        base64 += String(repeating: "=", count: (4 - base64.count % 4) % 4)
        guard let data = Data(base64Encoded: base64) else { return isDefault ? .original : .other }
        let text = String(decoding: data, as: UTF8.self)
        guard let range = text.range(of: "acont") else { return isDefault ? .original : .other }
        let rest = text[range.upperBound...]
        if rest.contains("dubbed-auto") { return .autoDubbed }
        if rest.contains("dubbed") { return .dubbed }
        if rest.contains("descriptive") { return .descriptive }
        if rest.contains("original") { return .original }
        return isDefault ? .original : .other
    }
}
