import Foundation

/// How the holiday lights shine, bulb by bulb. On a measured beat they flash in time with the
/// music, alternate bulbs taking turns and all of them on the first beat of a bar; playing
/// without one they twinkle; with nothing playing they rest, glowing.
public enum LightShow {
    public enum Pattern: Equatable, Sendable {
        case resting
        case twinkling
        /// The beat's number (counted from the grid's anchor) and how far through it the music is (0 to 1).
        case onBeat(index: Int, progress: Double)
    }

    /// The bulb's brightness, 0 to 1.
    public static func brightness(of bulb: Int, at time: Double, pattern: Pattern) -> Double {
        let phase = Self.phase(bulb)
        switch pattern {
        case .resting:
            return 0.8 + 0.07 * sin(time * 0.5 + phase)
        case .twinkling:
            let rate = 0.7 + 1.0 * fraction(Double(bulb) * 0.618)
            let wave = sin(time * rate + phase)
            return min(1, max(0.2, 0.62 + 0.36 * wave))
        case .onBeat(let index, let progress):
            let flash = exp(-max(0, progress) * 4.5)
            let downbeat = mod(index, 4) == 0
            let turn = mod(bulb + index, 2) == 0
            let lift = downbeat || turn ? 0.62 : 0.1
            return min(1, 0.36 + lift * flash + 0.02 * sin(time * 3 + phase))
        }
    }

    /// Where the music is in its beat, from AutoMix's measurements: the grid measured nearest
    /// the time, and only within the music. A grid holds near where it was measured; further
    /// away only a steady tempo keeps it in time.
    public static func beat(in analysis: TrackAnalysis, at time: Double) -> (index: Int, progress: Double)? {
        guard time >= analysis.musicStart, time <= analysis.musicEnd,
              let grid = analysis.grid(near: time), grid.period > 0.25, grid.period < 1.5, grid.strength >= 1.3 else { return nil }
        if abs(time - grid.anchor) > 30, analysis.tempoConfidence < 0.5 { return nil }
        let last = grid.beat(atOrBefore: time)
        let index = Int(((last - grid.anchor) / grid.period).rounded())
        return (index, min(1, max(0, (time - last) / grid.period)))
    }

    private static func phase(_ bulb: Int) -> Double {
        fraction(sin(Double(bulb) * 12.9898) * 43_758.5453) * 2 * .pi
    }

    private static func fraction(_ value: Double) -> Double { value - value.rounded(.down) }

    private static func mod(_ value: Int, _ by: Int) -> Int { ((value % by) + by) % by }
}
