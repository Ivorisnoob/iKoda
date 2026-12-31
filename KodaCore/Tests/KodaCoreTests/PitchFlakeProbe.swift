import AVFoundation
import Foundation
import Testing
@testable import KodaCore

/// Temporary: catches the block that goes wrong now and then. Removed once known.
extension SpeedAndPitchTests {
@Suite struct PitchFlakeProbe {
    @MainActor private func read(_ file: URL, from: Int, to: Int) async throws -> [Float] {
        TransitionDSP.trace.withLock { $0 = [] }
        TransitionDSP.setPitch(semitones: from)
        let item = AVPlayerItem(url: file)
        _ = await TransitionDSP.attach(to: item, label: "trace")
        let track = try #require(try await item.asset.loadTracks(withMediaType: .audio).first)
        let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: [
            AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 44_100, AVNumberOfChannelsKey: 2,
            AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false,
        ])
        output.audioMix = item.audioMix
        let reader = try AVAssetReader(asset: item.asset)
        reader.add(output)
        reader.startReading()
        var left: [Float] = [], changed = false
        while let sample = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sample) {
            var samples = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: samples.count * 4, destination: &samples)
            left += stride(from: 0, to: samples.count, by: 2).map { samples[$0] }
            if left.count > 88_200, !changed { changed = true; TransitionDSP.setPitch(semitones: to) }
        }
        return left
    }

    @MainActor @Test func whatGoesWrong() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 352_800))
        buffer.frameLength = 352_800
        for c in 0..<2 { for n in 0..<352_800 { buffer.floatChannelData![c][n] = Float(0.5 * sin(2 * .pi * 440 * Double(n) / 44_100)) } }
        try AVAudioFile(forWriting: file, settings: format.settings).write(from: buffer)
        defer { try? FileManager.default.removeItem(at: file) }
        defer { TransitionDSP.setPitch(semitones: 0) }
        for (from, to) in Array(repeating: (0, -12), count: 14) + Array(repeating: (0, 0), count: 14) {
            let music = try await read(file, from: from, to: to)
            var gaps: [String] = [], at = 1000
            while at + 441 < min(music.count, 350_000) {
                if music[at..<at + 441].allSatisfy({ abs($0) < 0.01 }) { gaps.append("\(at)") }
                at += 441
            }
            let steps = (1..<min(music.count, 350_000)).filter { abs(music[$0] - music[$0 - 1]) > 0.1 }.prefix(6).map(String.init)
            let lines = ["\(from)->\(to) frames \(music.count) gaps \(gaps.count) \(gaps.prefix(8)) steps \(steps)"] + TransitionDSP.trace.withLock { $0 }.prefix(16)
            for line in lines { FileHandle.standardError.write(Data("PROBE \(line)\n".utf8)) }
        }
        Issue.record("the probe always stops the build")
    }
}
}
