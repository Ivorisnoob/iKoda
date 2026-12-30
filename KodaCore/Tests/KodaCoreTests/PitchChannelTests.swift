import AVFoundation
import Foundation
import Testing
@testable import KodaCore

/// Speed and pitch tests run one after another: a pitch is every channel's at once.
@Suite(.serialized) enum SpeedAndPitchTests {}

extension SpeedAndPitchTests {
/// A song read through its mixer channel as AVFoundation plays one, only without waiting: a
/// pitch reaches the audio, a steady moment late, the song keeps its length, and without one it is untouched.
@Suite struct PitchChannelTests {
    private static let rate = 44_100
    /// How far a shifted song sounds behind its item.
    private static let late = PitchShifter(sampleRate: Double(rate), channels: 2, maxTake: 1).lookahead

    /// Silence for half a second, then a note, as a stereo file.
    private func song(seconds: Double, note: Double = 440) throws -> URL {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: Double(Self.rate), channels: 2))
        let frames = Int(seconds * Double(Self.rate))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        let channels = try #require(buffer.floatChannelData)
        for n in 0..<frames {
            let sample = n < Self.rate / 2 ? 0 : Float(0.5 * sin(2 * .pi * note * Double(n) / Double(Self.rate)))
            channels[0][n] = sample
            channels[1][n] = sample * 0.5
        }
        try AVAudioFile(forWriting: file, settings: format.settings).write(from: buffer)
        return file
    }

    /// The left channel of `file` as it comes out of its channel.
    @MainActor private func read(_ file: URL, automation: Automation? = nil, midway: (() -> Void)? = nil) async throws -> [Float] {
        let item = AVPlayerItem(url: file)
        let channel = try #require(await TransitionDSP.attach(to: item, label: "test"))
        automation.map(channel.set)
        let track = try #require(try await item.asset.loadTracks(withMediaType: .audio).first)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: Self.rate, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        output.audioMix = item.audioMix
        let reader = try AVAssetReader(asset: item.asset)
        reader.add(output)
        #expect(reader.startReading())
        var left: [Float] = []
        var midway = midway
        while let sample = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sample) {
            var samples = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: samples.count * 4, destination: &samples)
            left += stride(from: 0, to: samples.count, by: 2).map { samples[$0] }
            if left.count > Self.rate * 2, let change = midway {
                change()
                midway = nil
            }
        }
        #expect(reader.status == .completed, "\(String(describing: reader.error))")
        return left
    }

    private func crossings(_ music: ArraySlice<Float>) -> Double {
        let rises = zip(music, music.dropFirst()).filter { $0 < 0 && $1 >= 0 }.count
        return Double(rises) / (Double(music.count) / Double(Self.rate))
    }

    @MainActor @Test func aPitchMovesTheNoteAndNothingElse() async throws {
        let file = try song(seconds: 4)
        defer { try? FileManager.default.removeItem(at: file) }
        TransitionDSP.setPitch(semitones: 12)
        defer { TransitionDSP.setPitch(semitones: 0) }

        let shifted = try await read(file)

        // The last of it comes out after the end, where there is still time for it.
        #expect((Self.rate * 4 - 4096...Self.rate * 4 + Self.late + 4096).contains(shifted.count), "\(shifted.count) frames")
        #expect(abs(crossings(shifted[Self.rate..<Self.rate * 3]) - 880) < 5)
        let starts = shifted.firstIndex { abs($0) > 0.25 } ?? 0
        #expect(abs(starts - Self.rate / 2 - Self.late) < Self.rate / 100, "the note starts at \(starts)")
        #expect(shifted[(Self.rate * 7 / 2)..<(Self.rate * 39 / 10)].contains { abs($0) > 0.3 }, "the end was cut")
    }

    /// AutoMix's fades and filters are placed in the song, so they are as late as the song is.
    @MainActor @Test func transitionsStayWithTheMusic() async throws {
        let file = try song(seconds: 4)
        defer { try? FileManager.default.removeItem(at: file) }
        TransitionDSP.setPitch(semitones: 3)
        defer { TransitionDSP.setPitch(semitones: 0) }
        var cut = Automation()
        cut.gain = Automation.ramp(2, 2.001, from: 1, to: 0)
        let music = try await read(file, automation: cut)
        let last = music.lastIndex { abs($0) > 0.1 } ?? 0
        #expect(abs(last - Self.rate * 2 - Self.late) < Self.rate / 100, "the cut comes at \(last)")
    }

    @MainActor @Test func withoutAPitchTheSongIsUntouched() async throws {
        let file = try song(seconds: 2)
        defer { try? FileManager.default.removeItem(at: file) }
        TransitionDSP.setPitch(semitones: 0)
        let music = try await read(file)
        #expect(abs(music.count - Self.rate * 2) < 4096)
        #expect(abs(crossings(music[Self.rate..<Self.rate * 3 / 2]) - 440) < 5)
        let worst = (0..<min(music.count, Self.rate * 2)).map { n in
            abs(music[n] - (n < Self.rate / 2 ? 0 : Float(0.5 * sin(2 * .pi * 440 * Double(n) / Double(Self.rate)))))
        }.max()
        #expect((worst ?? 1) < 0.001)
    }

    @MainActor @Test func aPitchChangedMidSongIsHeardFromThere() async throws {
        let file = try song(seconds: 8)
        defer { try? FileManager.default.removeItem(at: file) }
        TransitionDSP.setPitch(semitones: 0)
        defer { TransitionDSP.setPitch(semitones: 0) }
        let music = try await read(file) { TransitionDSP.setPitch(semitones: -12) }
        #expect((Self.rate * 8 - 4096...Self.rate * 8 + Self.late + 4096).contains(music.count), "\(music.count) frames")
        #expect(abs(crossings(music[Self.rate..<Self.rate * 3 / 2]) - 440) < 5)
        #expect(abs(crossings(music[(Self.rate * 6)..<(Self.rate * 7)]) - 220) < 5)
        // No click where it changed: never a steeper step than the note's own, with room for a blend.
        let steepest = zip(music[Self.rate...], music[(Self.rate + 1)...]).map { abs($0 - $1) }.max() ?? 1
        #expect(steepest < 0.08, "a step of \(steepest)")
        // Nor a gap: the song goes on as it was until the shifted one is there.
        let quietest = stride(from: Self.rate, to: Self.rate * 7, by: 441).map { at in music[at..<at + 441].map { abs($0) }.max() ?? 0 }.min() ?? 0
        #expect(quietest > 0.2, "a gap down to \(quietest)")
    }
}
}
