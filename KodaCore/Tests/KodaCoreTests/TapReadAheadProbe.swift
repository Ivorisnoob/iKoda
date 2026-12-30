@preconcurrency import AVFoundation
import Foundation
import os
import Testing
@testable import KodaCore

/// Temporary: what AVFoundation hands a tap that reads further than it plays. Removed once known.
extension SpeedAndPitchTests {
@Suite struct TapReadAheadProbe {
    enum Way: String, CaseIterable { case twiceOwn, twiceNil, twiceSame, bigOwn, bigNil, bigThenRest }

    final class Tap: @unchecked Sendable {
        let way: Way
        var calls = 0
        var most = 0
        let lines = OSAllocatedUnfairLock(initialState: [String]())
        var own: [UnsafeMutablePointer<Float>] = []
        static let ahead = 8320
        init(_ way: Way) {
            self.way = way
            own = (0..<2).map { _ in
                let p = UnsafeMutablePointer<Float>.allocate(capacity: 65_536)
                p.initialize(repeating: -1, count: 65_536)
                return p
            }
        }

        func render(_ tap: MTAudioProcessingTap, _ frames: Int, _ list: UnsafeMutablePointer<AudioBufferList>,
                    _ out: UnsafeMutablePointer<CMItemCount>, _ flagsOut: UnsafeMutablePointer<MTAudioProcessingTapFlags>) {
            let n = calls
            calls += 1
            let offset = MemoryLayout<AudioBufferList>.offset(of: \AudioBufferList.mBuffers) ?? 8
            let buffers = UnsafeMutableBufferPointer(start: UnsafeMutableRawPointer(list).advanced(by: offset).assumingMemoryBound(to: AudioBuffer.self),
                                                     count: Int(list.pointee.mNumberBuffers))
            let kept = Array(buffers)
            func read(_ count: Int, _ memory: String) -> String {
                for i in buffers.indices {
                    switch memory {
                    case "own": buffers[i].mData = UnsafeMutableRawPointer(own[i])
                    case "nil": buffers[i].mData = nil
                    default: buffers[i].mData = kept[i].mData
                    }
                    buffers[i].mDataByteSize = memory == "nil" ? 0 : UInt32(count * 4 * Int(buffers[i].mNumberChannels))
                }
                var flags = MTAudioProcessingTapFlags(0), range = CMTimeRange(), got = CMItemCount()
                let status = MTAudioProcessingTapGetSourceAudio(tap, count, list, &flags, &range, &got)
                var heard = "none"
                if got > 0, let data = buffers[0].mData?.assumingMemoryBound(to: Float.self) {
                    let step = Int(buffers[0].mNumberChannels)
                    heard = "\(Int(data[0] * 1_048_576))...\(Int(data[(Int(got) - 1) * step] * 1_048_576))"
                }
                return "[\(memory) \(count): status \(status) got \(got) flags \(flags) bytes \(buffers[0].mDataByteSize) samples \(heard) at \(Int(range.start.seconds * 44_100))+\(Int(range.duration.seconds * 44_100))]"
            }
            var line = "\(way.rawValue) call \(n) frames \(frames) max \(most) buffers \(buffers.count)x\(kept.first?.mNumberChannels ?? 0): "
            let isAhead = n == 0 || n == 5
            switch way {
            case _ where !isAhead: line += read(frames, "sys")
            case .twiceOwn: line += read(frames, "sys") + read(frames, "own")
            case .twiceNil: line += read(frames, "sys") + read(frames, "nil")
            case .twiceSame: line += read(frames, "sys") + read(frames, "sys")
            case .bigOwn: line += read(frames + Self.ahead, "own")
            case .bigNil: line += read(frames + Self.ahead, "nil")
            case .bigThenRest: line += read(min(frames, 256), "own") + read(1024, "own") + read(1024, "own")
            }
            for i in buffers.indices {
                buffers[i] = kept[i]
                if let data = kept[i].mData { memset(data, 0, Int(kept[i].mDataByteSize)) }
            }
            out.pointee = frames
            if n < 8 { lines.withLock { [line] in $0.append(line) } }
        }
    }

    @MainActor private func item(_ file: URL, _ tap: Tap) async throws -> AVPlayerItem {
        let item = AVPlayerItem(url: file)
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: Unmanaged.passRetained(tap).toOpaque(),
            init: { _, info, storage in storage.pointee = info }, finalize: nil,
            prepare: { tap, most, _ in
                Unmanaged<Tap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().most = Int(most)
            }, unprepare: nil,
            process: { tap, frames, _, list, out, flags in
                Unmanaged<Tap>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue().render(tap, Int(frames), list, out, flags)
            })
        var made: MTAudioProcessingTap?
        MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &made)
        let track = try #require(try await item.asset.loadTracks(withMediaType: .audio).first)
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = made
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        item.audioMix = mix
        return item
    }

    @MainActor @Test func whatATapIsGiven() async throws {
        let file = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).wav")
        let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 2))
        let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 441_000))
        buffer.frameLength = 441_000
        for c in 0..<2 { for n in 0..<441_000 { buffer.floatChannelData![c][n] = Float(n) / 1_048_576 } }
        try AVAudioFile(forWriting: file, settings: format.settings).write(from: buffer)
        defer { try? FileManager.default.removeItem(at: file) }

        var report: [String] = []
        for way in Way.allCases {
            let tap = Tap(way)
            let item = try await item(file, tap)
            let track = try #require(try await item.asset.loadTracks(withMediaType: .audio).first)
            let output = AVAssetReaderAudioMixOutput(audioTracks: [track], audioSettings: nil)
            output.audioMix = item.audioMix
            let reader = try AVAssetReader(asset: item.asset)
            reader.add(output)
            reader.startReading()
            var frames = 0
            while let sample = output.copyNextSampleBuffer() { frames += CMSampleBufferGetNumSamples(sample) }
            report += ["READER \(way.rawValue): \(frames) frames, status \(reader.status.rawValue) \(String(describing: reader.error))"] + tap.lines.withLock { $0 }
        }
        for way in Way.allCases {
            for rate in [Float(1), 1.5] {
                let tap = Tap(way)
                let item = try await item(file, tap)
                item.audioTimePitchAlgorithm = .spectral
                let player = AVPlayer(playerItem: item)
                player.volume = 0
                player.defaultRate = rate
                player.play()
                try await Task.sleep(for: .seconds(3))
                report += ["PLAYER \(way.rawValue) at \(rate): \(player.timeControlStatus.rawValue) time \(item.currentTime().seconds) \(String(describing: item.error))"] + tap.lines.withLock { $0 }
                player.pause()
            }
        }
        for line in report { print("PROBE", line) }
        Issue.record("the probe always stops the build")
    }
}
}
