import KodaCore
import SwiftUI

// MARK: - The stage

/// What the story shares with the card showing: the card's own clock, and a finger scrubbing it.
/// Every drawing on a card is a function of the clock, which stops while the story is held, so a
/// held card holds still, a card shown again plays from its start, and any moment of it can be
/// drawn on its own (Koda for Android's story works the same way).
@MainActor
@Observable
final class RecapStage {
    /// Time the card showed before the last pause.
    var playedBefore: TimeInterval = 0
    /// When the card last started or resumed; nil while paused.
    var resumedAt: Date?
    /// Every card drawn as it ends: with Reduce Motion, and with VoiceOver, which reads a card
    /// rather than watching it.
    var isStill = false
    /// Where a finger is on the part of the card it can scrub, in the story's space.
    var scrub: CGPoint?
    /// The part of the showing card a finger can scrub, in the story's space.
    var scrubArea: CGRect?
    /// The top artist as Apple has them: their card and the regulars show the same face.
    var topApple: AppleArtist?
    /// The card the clock is running for.
    private(set) var card: RecapCard?
    /// The card going off and where its clock stopped: it fades out as it was, rather than
    /// drawing its start again on the way.
    private var leaving: (card: RecapCard, seconds: TimeInterval)?

    /// Whether the clock is moving, so drawings need a new frame.
    var isRunning: Bool { !isStill && resumedAt != nil }

    /// Seconds into `card` at `date`.
    func seconds(at date: Date, on card: RecapCard?) -> TimeInterval {
        if isStill { return 600 }
        if let card, card != self.card {
            if let leaving, leaving.card == card { return leaving.seconds }
            return 600
        }
        // A timeline paused a moment ago can still draw with a date from before the resume.
        return playedBefore + (resumedAt.map { max(0, date.timeIntervalSince($0)) } ?? 0)
    }

    /// Starts the clock of `card`, coming on.
    func restart(on card: RecapCard, paused: Bool) {
        if let current = self.card, current != card {
            leaving = (current, seconds(at: Date(), on: current))
        }
        self.card = card
        playedBefore = 0
        resumedAt = paused ? nil : Date()
        scrub = nil
        scrubArea = nil
    }

    func pause() {
        if let resumedAt { playedBefore += max(0, Date().timeIntervalSince(resumedAt)) }
        resumedAt = nil
    }

    func resume() {
        if resumedAt == nil { resumedAt = Date() }
    }
}

/// The story's coordinate space, which a scrub's finger and area are given in.
nonisolated enum RecapSpace {
    static let story = "recap.story"
}

// MARK: - Timing

/// What every card's choreography is made of, as functions of its clock.
nonisolated enum RecapTime {
    /// 0 before `start`, 1 from `start + duration`, easing out between.
    static func ease(_ t: Double, from start: Double, over duration: Double) -> Double {
        guard duration > 0 else { return t >= start ? 1 : 0 }
        let p = min(1, max(0, (t - start) / duration))
        return 1 - pow(1 - p, 3)
    }

    /// Straight from 0 to 1 between `start` and `start + duration`.
    static func linear(_ t: Double, from start: Double, over duration: Double) -> Double {
        guard duration > 0 else { return t >= start ? 1 : 0 }
        return min(1, max(0, (t - start) / duration))
    }

    /// 0 to 1, easing in and out: a flight that sets off and lands.
    static func smooth(_ t: Double, from start: Double, over duration: Double) -> Double {
        let p = linear(t, from: start, over: duration)
        return p * p * (3 - 2 * p)
    }

    /// A spring settling on 1 from `start`, overshooting a little: closed form, so any moment of it
    /// can be drawn without the ones before.
    static func spring(_ t: Double, from start: Double, response: Double = 0.45, damping: Double = 0.62) -> Double {
        let x = t - start
        guard x > 0 else { return 0 }
        let omega = 2 * Double.pi / response
        let decay = damping * omega
        let damped = omega * (1 - damping * damping).squareRoot()
        return 1 - exp(-decay * x) * (cos(damped * x) + decay / damped * sin(damped * x))
    }
}

// MARK: - The travelling cover

/// Where a card wants the story's one travelling cover, and how it should look there. The cover
/// goes from card to card instead of each card drawing its own: the top song's sleeve drops into
/// the chart's first row, rides the race's leading line, sits in the middle of the hours and ends
/// as the record's label.
nonisolated struct RecapSlot: Equatable, Sendable {
    var artwork: Artwork?
    /// 0 a cover's corners, 1 a circle.
    var roundness: Double = 0
    /// Degrees.
    var rotation: Double = 0
    /// Snapped to every frame (a line's head, a finger) rather than sprung to.
    var follows = false
    /// Turning every frame (a record's label): its angle isn't sprung to.
    var spins = false
    /// Loaded at a thumbnail's size: a cover that changes many times a second while it's small.
    var isSmall = false
    /// A record's label: a spindle hole in the middle, and no shadow of its own.
    var isLabel = false
    /// Apple's moving portrait, played over the still.
    var motion: MotionArtwork.Covers?
    /// How long a change of picture crossfades.
    var fade: Double = 0.35
}

nonisolated struct RecapPlacedSlot {
    let slot: RecapSlot
    let bounds: Anchor<CGRect>
}

/// Each card's slot, by card: while one card gives way to the next both are on screen, and the
/// cover goes where the one coming on wants it.
nonisolated struct RecapSlotKey: PreferenceKey {
    static var defaultValue: [RecapCard: RecapPlacedSlot] { [:] }

    static func reduce(value: inout [RecapCard: RecapPlacedSlot], nextValue: () -> [RecapCard: RecapPlacedSlot]) {
        value.merge(nextValue()) { $1 }
    }
}

extension EnvironmentValues {
    /// The card a view is drawn on, which its slot is filed under.
    @Entry var recapCard: RecapCard? = nil
}

extension View {
    /// Marks this view's frame as where the travelling cover should be on its card.
    func recapSlot(_ slot: RecapSlot) -> some View {
        modifier(RecapSlotMarker(slot: slot))
    }
}

private struct RecapSlotMarker: ViewModifier {
    let slot: RecapSlot
    @Environment(\.recapCard) private var card

    func body(content: Content) -> some View {
        let card = card
        let slot = slot
        content.anchorPreference(key: RecapSlotKey.self, value: .bounds) { anchor in
            guard let card else { return [:] }
            return [card: RecapPlacedSlot(slot: slot, bounds: anchor)]
        }
    }
}

/// The travelling cover, drawn over the cards wherever the showing card's slot is. It springs
/// from one card's place to the next, rounding into a circle or squaring into a sleeve on the
/// way; a slot that follows something moving is tracked frame by frame instead. With Reduce
/// Motion each card's cover fades in where it belongs instead of travelling.
struct RecapHero: View {
    let slot: RecapSlot?
    let frame: CGRect?
    let card: RecapCard?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        ZStack {
            if let slot, let frame {
                cover(slot, side: min(frame.width, frame.height))
                    .frame(width: frame.width, height: frame.height)
                    .rotationEffect(.degrees(slot.rotation))
                    .position(x: frame.midX, y: frame.midY)
                    .id(reduceMotion ? card : nil)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.3).combined(with: .opacity))
            }
        }
        .animation(.easeInOut(duration: slot?.fade ?? 0.35), value: slot?.artwork)
        .animation(.smooth(duration: 0.55), value: slot?.roundness)
        .animation(slot?.spins == true ? nil : travel, value: slot?.rotation)
        .animation(slot?.follows == true ? nil : travel, value: frame)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private var travel: Animation {
        reduceMotion ? .easeInOut(duration: 0.35) : .spring(duration: 0.7, bounce: 0.22)
    }

    private func cover(_ slot: RecapSlot, side: CGFloat) -> some View {
        let radius = side * (0.07 + 0.43 * slot.roundness)
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return ZStack {
            Color(white: 0.16)
            ZStack {
                // Each new picture crossfades in over the last, except while the cover rides
                // through many a second: then one view swaps them as they load, so none blinks
                // through its placeholder.
                ArtworkView(artwork: slot.artwork, size: slot.isSmall ? RecapStory.Size.heroSmall : RecapStory.Size.hero,
                            cornerRadius: 0, fillsFrame: true)
                    .id(slot.fade < 0.05 ? nil : slot.artwork)
                    .transition(.opacity)
            }
            if let motion = slot.motion {
                MotionLoop(covers: motion, shape: .square)
            }
            if slot.isLabel {
                // A pressing's label: the centre hole, and a ring where the paper meets the vinyl.
                Circle()
                    .strokeBorder(.black.opacity(0.35), lineWidth: max(1, side * 0.02))
                Circle()
                    .fill(Color(white: 0.06))
                    .frame(width: side * 0.09, height: side * 0.09)
                    .overlay(Circle().strokeBorder(.white.opacity(0.25), lineWidth: 0.5))
            }
        }
        .clipShape(shape)
        .shadow(color: .black.opacity(slot.isLabel ? 0 : 0.38), radius: side * 0.09, y: side * 0.045)
    }
}

// MARK: - Song colours

/// Each song's colour, from its cover: what the calendar, the hours, the record and the lines
/// are drawn in, so a picture of the period is made of its music. Read once a story, the most
/// visible songs first, from the same small covers the cards' palettes are read from.
@MainActor
@Observable
final class RecapSongColors {
    private(set) var colors: [String: Color] = [:]
    private var asked: Set<String> = []

    func color(_ song: Song?, fallback: Color = .white) -> Color {
        song.flatMap { colors[$0.id] } ?? fallback
    }

    func color(id: String) -> Color? { colors[id] }

    /// Reads the colours of `songs` it hasn't yet, a few covers at a time, in the order given.
    func load(_ songs: [Song]) async {
        var wanted: [Song] = []
        for song in songs where song.artwork != nil && asked.insert(song.id).inserted {
            wanted.append(song)
        }
        guard !wanted.isEmpty else { return }
        let lanes = 6
        await withTaskGroup(of: Void.self) { group in
            for lane in 0..<lanes {
                let share = stride(from: lane, to: wanted.count, by: lanes).map { wanted[$0] }
                group.addTask { await self.read(share) }
            }
        }
    }

    private func read(_ songs: [Song]) async {
        for song in songs {
            guard let artwork = song.artwork else { continue }
            let url = artwork.url(pixels: PaletteModel.pixels)
            guard let image = await ImagePipeline.shared.image(url, pixels: PaletteModel.pixels) else { continue }
            colors[song.id] = PaletteExtractor.palette(for: image).accent
        }
    }
}
