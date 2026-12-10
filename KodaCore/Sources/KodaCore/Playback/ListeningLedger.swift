import Foundation

/// When a play enters the listening history, and how long it was heard: Koda for Android's
/// rule, so a recap counts the same way on every device.
///
/// Fed a sample of the player whenever it ticks, starts or stops, it counts wall time while
/// playing (never the seek position, never buffering) per queue occurrence, so a song queued
/// twice is two plays and repeat one is a new play each time round (`restart`). A play is
/// recorded once heard for `qualifies` seconds: skips leave nothing behind. From then on its
/// heard time is brought up to date every `amendEvery` seconds of further listening, when
/// playback stops and when the occurrence changes, so an app ended mid-song loses at most that
/// much of one song's time and never the play itself.
///
/// Pure: the caller owns the clock (a monotonic one), the player and the writes.
public struct ListeningLedger: Sendable {
    public enum Action: Equatable, Sendable {
        /// Write a new play, `play` being its id, for the occurrence, heard `heard` so far.
        case record(play: UUID, occurrence: UUID, heard: TimeInterval)
        /// Bring the recorded play up to `heard`.
        case amend(play: UUID, heard: TimeInterval)
    }

    /// Heard for this long before it counts as a play.
    public static let qualifies: TimeInterval = 15
    /// How much further listening goes unwritten at most.
    public static let amendEvery: TimeInterval = 30
    /// The most one sample may add. The player ticks every five seconds; a longer gap is the
    /// app suspended, not listening.
    public static let maxTick: TimeInterval = 6

    private var occurrence: UUID?
    private var play = UUID()
    private var lastTick: TimeInterval = 0
    private var wasPlaying = false
    private var heard: TimeInterval = 0
    private var recorded = false
    private var amendedAt: TimeInterval = 0
    /// Time heard on another device of a play handed over to this one, for its occurrence.
    private var carried: (occurrence: UUID, heard: TimeInterval)?

    public init() {}

    /// The occurrence being counted and the time heard of it so far.
    public var current: (occurrence: UUID, heard: TimeInterval)? { occurrence.map { ($0, heard) } }

    /// One sample: `occurrence` is the queue occurrence playing now, or nil when there is none.
    /// Returns what to write, in order: whatever closes the previous occurrence comes first.
    public mutating func sample(occurrence: UUID?, playing: Bool, at now: TimeInterval) -> [Action] {
        var actions: [Action] = []
        if occurrence != self.occurrence {
            // Playing at the last sample and not stopped since (a stop is sampled), the time up to
            // now belonged to the song that was on.
            if wasPlaying { heard += Self.step(from: lastTick, to: now) }
            if let closing = finish() { actions.append(closing) }
            begin(occurrence, at: now)
        }
        guard occurrence != nil else { return actions }
        // A stop is sampled the moment it happens, so up to it the song was sounding.
        if wasPlaying { heard += Self.step(from: lastTick, to: now) }
        let stopped = wasPlaying && !playing
        lastTick = now
        wasPlaying = playing
        if let action = settle(stopped: stopped) { actions.append(action) }
        return actions
    }

    /// The same occurrence starts over (repeat one came round): the play that was counting is
    /// closed, and the next pass is a play of its own.
    public mutating func restart(at now: TimeInterval) -> Action? {
        if wasPlaying { heard += Self.step(from: lastTick, to: now) }
        let closing = finish()
        let playing = wasPlaying
        begin(occurrence, at: now)
        wasPlaying = playing
        return closing
    }

    /// The play of `occurrence` began on another device and was heard there for `heard`
    /// (Play Here): it counts on from there, so it is recorded as soon as all of it together
    /// qualifies, with all of it heard. For the occurrence being counted, or the next one
    /// to begin if it is that one.
    public mutating func carryOn(_ occurrence: UUID, heard prior: TimeInterval) {
        guard prior > 0 else { return }
        if self.occurrence == occurrence, !recorded {
            heard += prior
        } else {
            carried = (occurrence, prior)
        }
    }

    /// Write down how far the play has got without ending it: for when the app leaves the
    /// screen and may be ended without another word.
    public mutating func checkpoint(at now: TimeInterval) -> Action? {
        guard occurrence != nil else { return nil }
        if wasPlaying {
            heard += Self.step(from: lastTick, to: now)
            lastTick = now
        }
        return settle(stopped: true)
    }

    private mutating func settle(stopped: Bool) -> Action? {
        guard let occurrence else { return nil }
        if !recorded, heard >= Self.qualifies {
            recorded = true
            amendedAt = heard
            return .record(play: play, occurrence: occurrence, heard: heard)
        }
        if recorded, stopped || heard - amendedAt >= Self.amendEvery, heard != amendedAt {
            amendedAt = heard
            return .amend(play: play, heard: heard)
        }
        return nil
    }

    /// The last word on the play being counted, if it was recorded and grew since.
    private mutating func finish() -> Action? {
        if !recorded, heard >= Self.qualifies, let occurrence {
            // It reached the mark between samples: a play, all at once.
            recorded = true
            amendedAt = heard
            return .record(play: play, occurrence: occurrence, heard: heard)
        }
        guard recorded, heard != amendedAt else { return nil }
        amendedAt = heard
        return .amend(play: play, heard: heard)
    }

    private mutating func begin(_ occurrence: UUID?, at now: TimeInterval) {
        self.occurrence = occurrence
        play = UUID()
        heard = carried?.occurrence == occurrence && occurrence != nil ? carried!.heard : 0
        if occurrence != nil { carried = nil }
        recorded = false
        amendedAt = 0
        wasPlaying = false
        lastTick = now
    }

    private static func step(from last: TimeInterval, to now: TimeInterval) -> TimeInterval {
        min(max(0, now - last), maxTick)
    }
}
