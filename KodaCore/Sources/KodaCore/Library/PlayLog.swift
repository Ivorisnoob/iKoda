import Foundation

/// The listening history on disk: every play, one JSON line each, oldest first, never capped.
///
/// It used to be one JSON array of the newest 3,000 plays, rewritten whole after every play:
/// a heavy listener's history reached back two or three months, so no year could be told from
/// it, and each play cost more the longer the history grew. Now a play is one appended line
/// whatever the size, and the time heard is written into that same last line as the song goes
/// on (`amend`), as Koda for Android keeps its history. A line that doesn't read (a write cut
/// off when the app was ended) is skipped rather than costing the rest.
///
/// Writes run in the order asked on a queue of their own, so an amendment never overtakes the
/// play it amends and the main thread never waits on the disk. Whole reads are cached by the
/// file's size and date and kept up to date by this log's own writes.
public final class PlayLog: @unchecked Sendable {
    public let file: URL
    private let queue = DispatchQueue(label: "Koda.PlayLog", qos: .utility)
    /// The last whole read, oldest first. Only touched on `queue`.
    private var cache: (size: UInt64, modified: Date?, plays: [PlayEvent])?

    public init(file: URL) {
        self.file = file
    }

    public var exists: Bool { FileManager.default.fileExists(atPath: file.path) }

    // MARK: Writing

    public func append(_ play: PlayEvent) {
        queue.async { self.appendNow(play) }
    }

    /// The play's heard time, as far as it has got.
    public func amend(_ id: UUID, heard: TimeInterval) {
        queue.async {
            if self.amendLastLine(id, heard: heard) { return }
            // Not the last line (another play was recorded since, or the history was edited):
            // the whole file, once.
            var plays = self.readNow()
            guard let index = plays.lastIndex(where: { $0.id == id }) else { return }
            plays[index].heard = heard
            self.writeNow(plays)
        }
    }

    /// Replace everything with `plays`, oldest first.
    public func replace(with plays: [PlayEvent]) {
        queue.async { self.writeNow(plays) }
    }

    /// Add plays from elsewhere (an import), keeping time order and leaving out any already here.
    public func merge(_ plays: [PlayEvent]) {
        guard !plays.isEmpty else { return }
        queue.async {
            let current = self.readNow()
            var known = Set(current.map(\.syncKey))
            let fresh = plays.filter { known.insert($0.syncKey).inserted }
            guard !fresh.isEmpty else { return }
            self.writeNow((current + fresh).sorted { $0.date < $1.date })
        }
    }

    public func remove(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        queue.async {
            let current = self.readNow()
            let remaining = current.filter { !ids.contains($0.id) }
            if remaining.count != current.count { self.writeNow(remaining) }
        }
    }

    /// Every play from `from` to `to`, inclusive, or only `song`'s: a clear from another device.
    public func remove(from: Date, to: Date, song: String?) {
        queue.async {
            let current = self.readNow()
            let remaining = current.filter { !($0.date >= from && $0.date <= to && (song == nil || $0.song.id == song)) }
            if remaining.count != current.count { self.writeNow(remaining) }
        }
    }

    public func clear() {
        queue.async { self.writeNow([]) }
    }

    /// Wait for every write asked for so far: for when the app may be suspended next.
    public func flush() {
        queue.sync {}
    }

    // MARK: Reading

    /// Every play, oldest first, after every write asked for so far.
    public func all() async -> [PlayEvent] {
        await withCheckedContinuation { continuation in
            queue.async { continuation.resume(returning: self.readNow()) }
        }
    }

    /// Every play, oldest first, read on the caller's thread (backups, tests).
    public func allNow() -> [PlayEvent] {
        queue.sync { readNow() }
    }

    /// The newest `count` plays, newest first, read from the end of the file only: what the app
    /// keeps in memory at launch without parsing years of plays.
    public func newest(_ count: Int) -> [PlayEvent] {
        queue.sync {
            if let cache, cache.size == size() { return Array(cache.plays.suffix(count).reversed()) }
            guard let handle = try? FileHandle(forReadingFrom: file) else { return [] }
            defer { try? handle.close() }
            guard let length = try? handle.seekToEnd(), length > 0 else { return [] }
            // Lines are a few hundred bytes; read back until there are enough, or the whole file.
            var span = UInt64(max(count, 1) * 700)
            while true {
                let from = length > span ? length - span : 0
                try? handle.seek(toOffset: from)
                guard let data = try? handle.readToEnd() else { return [] }
                var lines = data.split(separator: 0x0A, omittingEmptySubsequences: true)
                // Started mid-line: the first piece isn't a whole play.
                if from > 0, !lines.isEmpty { lines.removeFirst() }
                if lines.count >= count || from == 0 {
                    return Self.decode(lines.suffix(count)).reversed()
                }
                span *= 2
            }
        }
    }

    // MARK: On the queue

    private func size() -> UInt64? {
        (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? NSNumber)?.uint64Value
    }

    private func modified() -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: file.path))?[.modificationDate] as? Date
    }

    private func readNow() -> [PlayEvent] {
        guard let size = size() else { return [] }
        let modified = modified()
        if let cache, cache.size == size, cache.modified == modified { return cache.plays }
        guard let data = try? Data(contentsOf: file) else { return [] }
        let plays = Self.decode(data.split(separator: 0x0A, omittingEmptySubsequences: true))
        remember(plays)
        return plays
    }

    private func remember(_ plays: [PlayEvent]) {
        guard let size = size() else {
            cache = nil
            return
        }
        cache = (size, modified(), plays)
    }

    private func appendNow(_ play: PlayEvent) {
        guard let line = Self.line(play) else { return }
        let manager = FileManager.default
        if !manager.fileExists(atPath: file.path) {
            try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard manager.createFile(atPath: file.path, contents: line) else { return }
            remember([play])
            return
        }
        let before = cachedPlays()
        guard let handle = try? FileHandle(forUpdating: file) else { return }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd() else { return }
        // A last line cut short (the app ended mid-write) must not swallow this one.
        if end > 0 {
            try? handle.seek(toOffset: end - 1)
            if let last = try? handle.read(upToCount: 1), last != Data([0x0A]) {
                try? handle.write(contentsOf: Data([0x0A]))
            }
        }
        try? handle.write(contentsOf: line)
        if let before { remember(before + [play]) } else { cache = nil }
    }

    /// The cached plays, if the cache still describes the file.
    private func cachedPlays() -> [PlayEvent]? {
        guard let cache, cache.size == size(), cache.modified == modified() else { return nil }
        return cache.plays
    }

    /// Rewrite the last line in place when it is the play `id`. False when it isn't, so the
    /// caller falls back to a rewrite.
    private func amendLastLine(_ id: UUID, heard: TimeInterval) -> Bool {
        let before = cachedPlays()
        guard let handle = try? FileHandle(forUpdating: file) else { return false }
        defer { try? handle.close() }
        guard let length = try? handle.seekToEnd(), length > 1 else { return false }
        // The file ends in a newline; the last line starts after the one before it.
        try? handle.seek(toOffset: length - 1)
        guard (try? handle.read(upToCount: 1)) == Data([0x0A]) else { return false }
        var start: UInt64 = 0
        var position = length - 1
        let chunk: UInt64 = 4096
        search: while position > 0 {
            let from = position > chunk ? position - chunk : 0
            try? handle.seek(toOffset: from)
            guard let data = try? handle.read(upToCount: Int(position - from)) else { return false }
            if let index = data.lastIndex(of: 0x0A) {
                start = from + UInt64(data.distance(from: data.startIndex, to: index)) + 1
                break search
            }
            position = from
        }
        try? handle.seek(toOffset: start)
        guard let lineData = try? handle.read(upToCount: Int(length - 1 - start)),
              var play = try? JSONDecoder().decode(PlayEvent.self, from: lineData),
              play.id == id else { return false }
        play.heard = heard
        guard let line = Self.line(play), (try? handle.truncate(atOffset: start)) != nil else { return false }
        try? handle.write(contentsOf: line)
        if var before, before.last?.id == id {
            before[before.count - 1] = play
            remember(before)
        } else {
            cache = nil
        }
        return true
    }

    /// Written beside the file and moved over it, so an app ended mid-write leaves the old
    /// history rather than half of the new one.
    private func writeNow(_ plays: [PlayEvent]) {
        let manager = FileManager.default
        guard !plays.isEmpty else {
            try? manager.removeItem(at: file)
            cache = nil
            return
        }
        var data = Data()
        data.reserveCapacity(plays.count * 400)
        for play in plays { if let line = Self.line(play) { data.append(line) } }
        try? manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? data.write(to: file, options: .atomic)) != nil else {
            cache = nil
            return
        }
        remember(plays)
    }

    // MARK: Lines

    private static func line(_ play: PlayEvent) -> Data? {
        guard var data = try? JSONEncoder().encode(play) else { return nil }
        data.append(0x0A)
        return data
    }

    /// Every line that reads as a play. The lines are decoded together as one array when they
    /// all read, which is many times faster than one at a time; a damaged line costs only itself.
    static func decode<Lines: Collection>(_ lines: Lines) -> [PlayEvent] where Lines.Element == Data.SubSequence {
        guard !lines.isEmpty else { return [] }
        var joined = Data([0x5B])
        joined.reserveCapacity(lines.reduce(0) { $0 + $1.count + 1 } + 2)
        for (index, line) in lines.enumerated() {
            if index > 0 { joined.append(0x2C) }
            joined.append(contentsOf: line)
        }
        joined.append(0x5D)
        let decoder = JSONDecoder()
        if let plays = try? decoder.decode([PlayEvent].self, from: joined) { return plays }
        return lines.compactMap { try? decoder.decode(PlayEvent.self, from: Data($0)) }
    }

    // MARK: History from before

    /// The plays of an older history (newest first, written as each song started, so a skip was
    /// a play too) as this log keeps them, oldest first: a play followed by another within
    /// `ListeningLedger.qualifies` seconds was a skip and is left out. How long the rest were
    /// heard wasn't measured, so it stays unknown.
    public static func fromOldHistory(_ newestFirst: [PlayEvent]) -> [PlayEvent] {
        var plays: [PlayEvent] = []
        plays.reserveCapacity(newestFirst.count)
        var next: Date?
        for event in newestFirst {
            defer { next = event.date }
            if let next, next.timeIntervalSince(event.date) < ListeningLedger.qualifies { continue }
            plays.append(event)
        }
        return plays.reversed()
    }
}
