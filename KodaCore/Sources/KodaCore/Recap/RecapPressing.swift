import Foundation

/// One play cut into a recap's record, as Koda for Android presses one: a ring for each day of
/// the period (the first at the centre), every play an arc along its day's ring from the minute
/// it started, as long as it was heard, midnight at the top.
public struct RecapGroove: Hashable, Sendable {
    /// Days since the period began: which ring.
    public var day: Int
    /// Minutes after midnight the play started: where round the ring it begins.
    public var minute: Double
    /// Minutes heard: how far round it runs.
    public var length: Double
    public var songID: String
}

extension Recap {
    /// Every play as a groove, in the order they were played.
    public func grooves(calendar: Calendar = .current) -> [RecapGroove] {
        let first = calendar.startOfDay(for: period.start)
        return events.reversed().compactMap { play in
            let start = calendar.startOfDay(for: play.date)
            guard let day = calendar.dateComponents([.day], from: first, to: start).day, day >= 0 else { return nil }
            // Unmeasured plays are drawn at the song's length, as their time is counted.
            let heard = play.heard ?? play.song.duration ?? 180
            return RecapGroove(day: day, minute: play.date.timeIntervalSince(start) / 60, length: heard / 60, songID: play.song.id)
        }
    }

    /// The record's catalogue number: FNV-1a over the period's plays, oldest first, so the same
    /// listening always gets the same number and any other listening almost surely doesn't.
    public var catalogNumber: String {
        var hash: UInt32 = 0x811C_9DC5
        for play in events.reversed() {
            let milliseconds = Int64((play.date.timeIntervalSince1970 * 1000).rounded())
            for unit in "\(milliseconds)\(play.song.id)".utf16 {
                hash ^= UInt32(unit)
                hash = hash &* 0x0100_0193
            }
        }
        return String(format: "%08X", hash)
    }
}

extension RecapArtist {
    /// The artist's day as a smoothed landscape, a quarter of an hour apart from midnight to
    /// midnight (97 samples), scaled to their own busiest time: the shape says when they were
    /// played, not how much. Hours wrap round, so late nights run on into the small hours.
    public var ridge: [Double] {
        let sigma = 1.1
        var samples = (0...96).map { k -> Double in
            let t = Double(k) / 96 * 24
            var value = 0.0
            for (hour, heard) in hours.enumerated() where heard > 0 {
                for wrap in [-24.0, 0, 24] {
                    let distance = t - (Double(hour) + 0.5 + wrap)
                    value += heard * exp(-(distance * distance) / (2 * sigma * sigma))
                }
            }
            return value
        }
        let most = samples.max() ?? 0
        if most > 0 { samples = samples.map { $0 / most } }
        return samples
    }
}
