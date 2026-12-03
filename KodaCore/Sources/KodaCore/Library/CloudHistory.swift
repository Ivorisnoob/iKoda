import Foundation

/// Listening history as Koda Cloud syncs it (koda-cloud spec/v1/collections.md, "history"):
/// every play, keyed by its song and the millisecond it started, and clears of a range of
/// time, optionally of one song. Not a last-writer-wins register: plays only ever arrive, a
/// play's `heard_ms` only grows, and a clear hides what it covers for good, so every device
/// ends with the same history whatever order the changes reach it in.
///
/// This is everything this device knows of the account's history, so it can write a snapshot
/// of it (a new device restores from one); the library itself keeps only the newest plays
/// (`Library.historyLimit`). Plays the library drops stay here and in the account: dropping
/// old plays writes nothing.
public struct CloudHistory: Codable, Sendable, Equatable {
    /// One play, as the newest change to it left it.
    public struct Play: Codable, Sendable, Equatable {
        /// The song's JSON as that change wrote it, kept whole so fields another app adds
        /// travel on in this device's snapshots.
        public var song: String
        public var songId: String
        /// When it started, in milliseconds since 1970.
        public var at: Int64
        /// How long it was heard; nil when no device said.
        public var heardMs: Int64?
        public var version: CloudLibrary.Version
    }

    /// A clear of every play from `from` to `to`, inclusive, or only `song`'s.
    public struct Clear: Codable, Sendable, Equatable {
        public var from: Int64
        public var to: Int64
        public var song: String?
        public var version: CloudLibrary.Version

        public func covers(song id: String, at: Int64) -> Bool {
            from <= at && at <= to && (song == nil || song == id)
        }
    }

    /// What a change did here, for the library to follow.
    public enum Applied: Equatable, Sendable {
        /// Nothing the library shows changed.
        case nothing
        /// A play the library hasn't got, and no clear hides.
        case play(Play)
        /// A clear the library should apply.
        case clear(Clear)
    }

    public private(set) var plays: [String: Play] = [:]
    public private(set) var clears: [String: Clear] = [:]

    public init() {}

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        plays = (try? c.decodeIfPresent([String: Play].self, forKey: .plays)) ?? [:]
        clears = (try? c.decodeIfPresent([String: Clear].self, forKey: .clears)) ?? [:]
    }

    public var isEmpty: Bool { plays.isEmpty && clears.isEmpty }

    // MARK: Keys and items

    public static func playKey(song: String, at: Int64) -> String { "play:\(song):\(at)" }

    public static func clearKey(from: Int64, to: Int64, song: String?) -> String {
        song.map { "clear:\(from):\(to):\($0)" } ?? "clear:\(from):\(to)"
    }

    /// Milliseconds since 1970, as keys and items count time.
    public static func ms(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    public static func date(_ ms: Int64) -> Date { Date(timeIntervalSince1970: Double(ms) / 1000) }

    /// A play's item: `{"song": …, "at": …, "heard_ms": …}`.
    public static func playItem(song: Data, at: Int64, heardMs: Int64?) -> Data {
        var json = Data(#"{"at":\#(at),"#.utf8)
        if let heardMs { json.append(Data(#""heard_ms":\#(heardMs),"#.utf8)) }
        json.append(Data(#""song":"#.utf8))
        json.append(song)
        json.append(Data("}".utf8))
        return json
    }

    public static func clearItem(from: Int64, to: Int64, song: String?) -> Data {
        var object: [String: Any] = ["from": from, "to": to]
        if let song { object["song"] = song }
        return (try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys])) ?? Data()
    }

    /// The item of what this device knows of `key`, for a snapshot.
    func item(_ key: String) -> Data? {
        if let p = plays[key] { return Self.playItem(song: Data(p.song.utf8), at: p.at, heardMs: p.heardMs) }
        if let c = clears[key] { return Self.clearItem(from: c.from, to: c.to, song: c.song) }
        return nil
    }

    /// Every play and clear with the clock of its newest change: a snapshot's items.
    public func snapshotItems() -> [CloudLibrary.SnapshotItem] {
        (Array(plays.keys) + Array(clears.keys)).compactMap { key in
            guard let version = plays[key]?.version ?? clears[key]?.version, let item = item(key) else { return nil }
            return CloudLibrary.SnapshotItem(key: key, value: item, version: version)
        }
    }

    // MARK: Merging

    /// Whether a play is shown: no clear covers it.
    public func isShown(song id: String, at: Int64) -> Bool {
        !clears.values.contains { $0.covers(song: id, at: at) }
    }

    /// Takes one change, this device's own or another's. Nil when it can't be read: a key or
    /// item of a shape this version doesn't know, or an item that contradicts its key; it is
    /// then left alone, as collections.md asks.
    public mutating func apply(key: String, value: Data?, version: CloudLibrary.Version) -> Applied? {
        guard let value, let object = (try? JSONSerialization.jsonObject(with: value)) as? [String: Any] else { return nil }
        if key.hasPrefix("play:") {
            return applyPlay(key: key, object: object, version: version)
        }
        if key.hasPrefix("clear:") {
            return applyClear(key: key, object: object, version: version)
        }
        return nil
    }

    private mutating func applyPlay(key: String, object: [String: Any], version: CloudLibrary.Version) -> Applied? {
        let rest = key.dropFirst("play:".count)
        guard let colon = rest.lastIndex(of: ":"),
              let at = Self.decimal(rest[rest.index(after: colon)...]) else { return nil }
        let songId = String(rest[..<colon])
        guard !songId.isEmpty,
              let song = object["song"] as? [String: Any], song["id"] as? String == songId,
              Self.int(object["at"]) == at,
              let songData = try? JSONSerialization.data(withJSONObject: song, options: [.sortedKeys, .withoutEscapingSlashes]),
              let songText = String(data: songData, encoding: .utf8) else { return nil }
        var heard: Int64?
        if let h = object["heard_ms"], !(h is NSNull) {
            guard let value = Self.int(h), value >= 0 else { return nil }
            heard = value
        }
        if var kept = plays[key] {
            if let heard { kept.heardMs = max(kept.heardMs ?? 0, heard) }
            if version > kept.version {
                kept.song = songText
                kept.version = version
            }
            plays[key] = kept
            return .nothing
        }
        let play = Play(song: songText, songId: songId, at: at, heardMs: heard, version: version)
        plays[key] = play
        return isShown(song: songId, at: at) ? .play(play) : .nothing
    }

    private mutating func applyClear(key: String, object: [String: Any], version: CloudLibrary.Version) -> Applied? {
        let parts = key.dropFirst("clear:".count).split(separator: ":", maxSplits: 2, omittingEmptySubsequences: false)
        guard parts.count >= 2, let from = Self.decimal(parts[0]), let to = Self.decimal(parts[1]), from <= to,
              Self.int(object["from"]) == from, Self.int(object["to"]) == to else { return nil }
        let song = parts.count == 3 ? String(parts[2]) : nil
        if song?.isEmpty == true { return nil }
        guard (object["song"] as? String) == song, song != nil || object["song"] == nil || object["song"] is NSNull else { return nil }
        if var kept = clears[key] {
            if version > kept.version { kept.version = version }
            clears[key] = kept
            return .nothing
        }
        let clear = Clear(from: from, to: to, song: song, version: version)
        clears[key] = clear
        return .clear(clear)
    }

    /// A decimal without sign or leading zeros, as keys write numbers.
    static func decimal(_ text: Substring) -> Int64? {
        guard !text.isEmpty, text.allSatisfy(\.isASCII), text.allSatisfy(\.isNumber),
              text == "0" || !text.hasPrefix("0") else { return nil }
        return Int64(text)
    }

    /// A JSON number that is a whole number.
    static func int(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
        let double = number.doubleValue
        guard double.rounded() == double, abs(double) < 9.0e15 else { return nil }
        return number.int64Value
    }

    // MARK: This device's plays

    /// Plays in the library this device hasn't written yet, and plays heard for longer than
    /// it last wrote: the changes to write, as key and item. The newest play waits until
    /// another follows it or ten minutes pass, so it usually goes once, with all of it heard.
    @MainActor
    public func unsent(in library: Library, heard: [String: Int64], now: Date = Date()) -> [(key: String, value: Data)] {
        var out: [(key: String, value: Data)] = []
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        for (index, event) in library.history.enumerated() {
            let at = Self.ms(event.date)
            let key = Self.playKey(song: event.song.id, at: at)
            // The play's own time as the log had it at launch, or this run's, whichever is further.
            let heardMs = [heard[key], event.heard.map { Int64($0 * 1000) }].compactMap { $0 }.max()
            if let kept = plays[key] {
                // Written already; again only when noticeably more of it was heard since.
                guard let heardMs, heardMs > (kept.heardMs ?? 0) + 5000 else { continue }
            } else if index == 0, now.timeIntervalSince(event.date) < 600 {
                continue
            }
            guard let song = try? encoder.encode(event.song) else { continue }
            out.append((key, Self.playItem(song: song, at: at, heardMs: heardMs)))
        }
        return out
    }
}
