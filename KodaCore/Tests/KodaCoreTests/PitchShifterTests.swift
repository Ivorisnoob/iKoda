import Foundation
import Testing
@testable import KodaCore

/// Pitch moved on its own: the right notes, the same length, lined up with the music that went
/// in, and nothing torn where the joins and the changes are.
@Suite struct PitchShifterTests {
    static let rate = 44_100.0

    /// Notes held together, as (frequency, level).
    private func chord(_ notes: [(Double, Double)], seconds: Double) -> [Float] {
        (0..<Int(Self.rate * seconds)).map { n in
            Float(notes.reduce(0) { $0 + $1.1 * sin(2 * .pi * $1.0 * Double(n) / Self.rate) })
        }
    }

    /// Runs `music` through as the mixer channel does: reading ahead, taking `block` frames at a time.
    private func shift(_ music: [Float], block: Int = 1024, channels: Int = 1, ratio: (Int) -> Double) -> [Float] {
        let shifter = PitchShifter(sampleRate: Self.rate, channels: channels, maxTake: block)
        var output: [Float] = []
        var written = 0
        while output.count < music.count {
            shifter.ratio = ratio(output.count)
            while written < output.count + block + shifter.lookahead {
                let count = min(shifter.maxWrite, output.count + block + shifter.lookahead - written)
                let slice = (0..<count).map { written + $0 < music.count ? music[written + $0] : 0 }
                slice.withUnsafeBufferPointer { buffer in shifter.write(count) { _ in (buffer.baseAddress!, 1) } }
                written += count
            }
            var taken = [Float](repeating: 0, count: block * channels)
            let count = taken.withUnsafeMutableBufferPointer { buffer in
                shifter.take(block) { channel in (buffer.baseAddress! + channel, channels) }
            }
            #expect(count == block, "ran short after \(output.count) frames")
            if count < block { break }
            output += stride(from: 0, to: taken.count, by: channels).map { taken[$0] }
        }
        return output
    }

    /// How much of `music` is at `frequency`, as the level of a sine there.
    private func level(_ music: ArraySlice<Float>, at frequency: Double) -> Double {
        var re = 0.0, im = 0.0, total = 0.0
        for (n, sample) in music.enumerated() {
            let window = 0.5 - 0.5 * cos(2 * .pi * Double(n) / Double(music.count))
            let angle = 2 * .pi * frequency * Double(n) / Self.rate
            re += Double(sample) * window * cos(angle)
            im += Double(sample) * window * sin(angle)
            total += window
        }
        return 2 * (re * re + im * im).squareRoot() / total
    }

    @Test(arguments: [-12, -7, -3, -1, 1, 2, 5, 12]) func everyNoteMovesByTheSameInterval(semitones: Int) {
        let notes = [(110.0, 0.3), (277.18, 0.2), (659.26, 0.15), (1760.0, 0.08)]
        let ratio = PitchShifter.ratio(semitones: semitones)
        let output = shift(chord(notes, seconds: 3)) { _ in ratio }
        let steady = output[22_050..<110_250]
        for (frequency, wanted) in notes {
            let moved = level(steady, at: frequency * ratio)
            #expect(moved > wanted * 0.7, "\(frequency) Hz by \(semitones): \(moved) of \(wanted)")
        }
        // The old notes are gone, unless an octave's move lands one note on another.
        for (frequency, wanted) in notes where !notes.contains(where: { abs($0.0 * ratio / frequency - 1) < 0.02 }) {
            #expect(level(steady, at: frequency) < wanted * 0.15, "\(frequency) Hz still heard at \(semitones)")
        }
    }

    @Test func theMusicKeepsItsPlace() {
        // Clicks half a second apart come out where they went in.
        var music = [Float](repeating: 0, count: Int(Self.rate) * 4)
        for beat in 1..<8 { for i in 0..<200 { music[beat * 22_050 + i] = 0.8 * Float(1 - Double(i) / 200) * (i % 20 < 10 ? 1 : -1) } }
        for semitones in [-12, -4, 3, 12] {
            let output = shift(music) { _ in PitchShifter.ratio(semitones: semitones) }
            for beat in 1..<8 {
                let near = (beat * 22_050 - 6000)..<(beat * 22_050 + 6000)
                let loudest = near.max { abs(output[$0]) < abs(output[$1]) }!
                #expect(abs(loudest - beat * 22_050) < 2200, "beat \(beat) at \(semitones): \(loudest - beat * 22_050) frames off")
            }
        }
    }

    @Test func unshiftedMusicComesThroughUntouched() {
        let music = chord([(98, 0.3), (330, 0.3), (2500, 0.1)], seconds: 1)
        let output = shift(music) { _ in 1 }
        let worst = (0..<music.count - 1024).map { abs(output[$0] - music[$0]) }.max()!
        #expect(worst < 0.002)
    }

    @Test func movingThroughEveryPitchNeverRunsShortOrClicks() {
        let music = chord([(220, 0.5)], seconds: 6)
        let output = shift(music, block: 700) { at in PitchShifter.ratio(semitones: (at / 7000 * 5) % 25 - 12) }
        #expect(output.count >= music.count)
        // The steepest a 440 Hz sine of this level gets, with room for a join.
        let steepest = 0.5 * 2 * .pi * 440 / Self.rate
        let step = (1..<output.count).map { abs(output[$0] - output[$0 - 1]) }.max()!
        #expect(Double(step) < steepest * 2, "a step of \(step)")
    }

    @Test func blocksOfAnySizeAndStereo() {
        let music = chord([(440, 0.5)], seconds: 1)
        for block in [64, 471, 4096, 8192] {
            let output = shift(music, block: block, channels: 2) { _ in PitchShifter.ratio(semitones: 7) }
            #expect(level(output[8000..<40_000], at: 440 * PitchShifter.ratio(semitones: 7)) > 0.4)
        }
    }

    @Test func aHighNoteRaisedPastHearingDoesNotFoldBack() {
        let output = shift(chord([(16_000, 0.5)], seconds: 1)) { _ in 2 }
        let loudest = output[8000..<40_000].map { abs($0) }.max()!
        #expect(loudest < 0.05, "\(loudest) left of a note above the highest there is")
    }
}
