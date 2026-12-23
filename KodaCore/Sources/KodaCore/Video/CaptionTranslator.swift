import Foundation

/// YouTube's machine translation of captions, by the two ways it answers.
///
/// Both run on YouTube's servers. Its player's own Auto-translate asks the caption address again
/// with `tlang=<language>` and gets the finished track. Since 2025 YouTube answers that with HTTP
/// 429 unless the caller is signed in, and often even then, so signed out it isn't worth a
/// request. The other way is the service behind "Translate to…" under a comment, which takes any
/// text from anyone: the original track is fetched and its sentences are sent through it.
/// [shapes read from youtubei.js 18.3 and yt-dlp #13831, December 2026; not yet probed live]
extension YouTubeMusic {
    /// Translated cues of `track`, delivered as they come: the whole track when YouTube translates
    /// it itself, else more of it as playback gets near. Returns once the track is done and throws
    /// when YouTube won't translate it.
    public func translateCaptions(
        _ track: CaptionTrack, into language: String,
        position: @escaping @MainActor @Sendable () -> TimeInterval,
        deliver: @escaping @MainActor @Sendable ([CaptionCue]) -> Void
    ) async throws {
        if let whole = try await translatedTrack(track, into: language) { return await deliver(whole) }
        guard let url = track.subRip() else { throw MusicError.badResponse(0) }
        let plan = CaptionTranslationPlan(CaptionCue.subRip(try await api.text(at: url)))
        try await CaptionTranslator.follow(plan, language: language, position: position, deliver: deliver, translate: { [api] text in
            try await CaptionTranslator.translate(text, into: language, api: api)
        })
    }

    /// The track as YouTube itself translates it, or nil when it won't: signed out, refused, or
    /// refused lately.
    private func translatedTrack(_ track: CaptionTrack, into language: String) async throws -> [CaptionCue]? {
        guard await accounts.ticket()?.cookies.sapisid != nil, await CaptionTranslator.refusal.isOver,
              let url = track.subRip(translatedTo: language) else { return nil }
        do {
            let data = try await api.signedData(url, referer: "https://www.youtube.com/", origin: InnerTube.Site.web.origin)
            let cues = CaptionCue.oneAtATime(CaptionCue.subRip(String(decoding: data, as: UTF8.self)))
            return cues.isEmpty ? nil : cues
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            switch error as? MusicError {
            // Rate limiting can also be a redirect to a page on google.com.
            case .rateLimited, .badResponse(300..<400): await CaptionTranslator.refusal.hold()
            default: break
            }
            return nil
        }
    }
}

enum CaptionTranslator {
    /// A minute: one passage in hand while the one before is being said.
    static let lookAhead: TimeInterval = 60
    private static let maxFailures = 3

    /// How long YouTube's own translation is left alone after it refused.
    actor Refusal {
        private var until = Date.distantPast
        var isOver: Bool { Date() >= until }
        func hold() { until = Date().addingTimeInterval(30 * 60) }
    }

    static let refusal = Refusal()

    /// Translate `plan` passage by passage, just ahead of the listener: most of a video that is
    /// opened is never watched, and a long talk is more than a hundred passages.
    static func follow(
        _ plan: CaptionTranslationPlan, language: String,
        position: @MainActor @Sendable () -> TimeInterval,
        deliver: @MainActor @Sendable ([CaptionCue]) -> Void,
        translate: @Sendable (String) async throws -> String,
        pause: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
    ) async throws {
        var plan = plan
        guard !plan.isEmpty else { throw MusicError.badResponse(200) }
        var failures = 0
        var hasStarted = false
        while !plan.isComplete {
            try Task.checkCancellation()
            guard let passage = plan.nextPassage(at: await position(), ahead: lookAhead) else {
                // Nothing is said for the next minute: an answer too, not work still going on.
                if !hasStarted { await deliver([]) }
                hasStarted = true
                try await pause(.milliseconds(500))
                continue
            }
            do {
                let translation = try await translate(plan.text(of: passage))
                plan.fill(passage, with: translation, language: language)
                failures = 0
                hasStarted = true
                await deliver(plan.cues)
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                failures += 1
                // One passage YouTube refuses isn't the end of the video. If the one after it goes
                // through, the first stays as it was said.
                if hasStarted, failures >= maxFailures, error as? MusicError != .rateLimited, let after = plan.passage(after: passage) {
                    let next = try? await translate(plan.text(of: after))
                    try Task.checkCancellation()
                    if let next {
                        plan.keepOriginal(passage)
                        plan.fill(after, with: next, language: language)
                        failures = 0
                        await deliver(plan.cues)
                        continue
                    }
                }
                // A dropped connection isn't the end while the words being said are still covered.
                let hasRunDry = if hasStarted { plan.nextPassage(at: await position(), ahead: 0) != nil } else { true }
                if failures >= maxFailures, hasRunDry { throw error }
                try await pause(.milliseconds(min(1_500 * failures, 10_000)))
            }
        }
    }

    /// `text` in `language`, line for line where it can be. Always signed out: it is a comment
    /// action, and nothing about watching with captions is done in the account's name.
    static func translate(_ text: String, into language: String, api: InnerTube) async throws -> String {
        do {
            return try await request(text, into: language, api: api)
        } catch MusicError.badResponse(_) {
            // The service refuses emoji and some symbols.
            let plain = withoutSymbols(text)
            guard plain != text, !plain.allSatisfy(\.isWhitespace) else { throw MusicError.badResponse(400) }
            return try await request(plain, into: language, api: api)
        }
    }

    private static func request(_ text: String, into language: String, api: InnerTube) async throws -> String {
        let root = try await api.web("comment/perform_comment_action", ["actions": [action(text, language: language)]], signing: .anonymous)
        guard let translated = translatedText(root) else { throw MusicError.badResponse(200) }
        return translated
    }

    /// The translation comes back as the content of a comment.
    static func translatedText(_ root: JSON) -> String? {
        root["frameworkUpdates"].first("translatedContent")["content"].nonEmpty
    }

    /// The action YouTube's web client sends to translate a comment: type 22, blank ids (there is
    /// no comment), and the text and language in field 31.
    static func action(_ text: String, language: String) -> String {
        var content = ProtoWriter()
        content.string(1, text)
        var comment = ProtoWriter()
        comment.bytes(1, content.data)
        var translation = ProtoWriter()
        translation.bytes(3, comment.data)
        translation.string(2, " ")
        translation.string(4, language)
        var action = ProtoWriter()
        action.number(1, 22)
        action.string(3, " ")
        action.string(5, " ")
        action.number(2, 2)
        action.string(23, " ")
        action.bytes(31, translation.data)
        return action.data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "%2B")
            .replacingOccurrences(of: "/", with: "%2F")
            .replacingOccurrences(of: "=", with: "%3D")
    }

    /// Letters, marks, digits, punctuation and spaces; line breaks are kept.
    static func withoutSymbols(_ text: String) -> String {
        text.replacing(/[^\p{L}\p{M}\p{N}\p{P}\p{Z}\n]/.matchingSemantics(.unicodeScalar), with: "")
    }
}

/// Just enough protocol buffers to write one message (`ProtoFields` reads them).
struct ProtoWriter {
    private(set) var data = Data()

    mutating func number(_ field: UInt64, _ value: UInt64) {
        varint(field << 3)
        varint(value)
    }

    mutating func string(_ field: UInt64, _ value: String) { bytes(field, Data(value.utf8)) }

    mutating func bytes(_ field: UInt64, _ value: Data) {
        varint(field << 3 | 2)
        varint(UInt64(value.count))
        data.append(value)
    }

    private mutating func varint(_ value: UInt64) {
        var left = value
        while left > 127 {
            data.append(UInt8(left & 127) | 128)
            left >>= 7
        }
        data.append(UInt8(left))
    }
}
