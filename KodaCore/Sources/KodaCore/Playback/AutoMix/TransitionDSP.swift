import AudioToolbox
import AVFoundation
import MediaToolbox
import ObjectiveC
import os

/// The mixer channel each song plays through with AutoMix, the equalizer or a pitch on: an
/// `MTAudioProcessingTap` on the item's audio that moves its pitch, applies the equalizer's
/// curve, then an `Automation` (gain, high-pass, low-pass) by the item's own time, sample by
/// sample, so fades never step and filter sweeps never zipper.
///
/// The render thread never waits: it takes the newest automation only when the lock is free
/// and otherwise keeps the one it has. Levels it measures are left for the player to read
/// the same way.
final class TransitionDSP: @unchecked Sendable {
    struct Meter: Sendable {
        /// The block's peak after processing, and the item time it was at.
        var peak: Float = 0
        var rms: Float = 0
        var time: Double = 0
        var gain: Float = 1
        var highPass: Float = Automation.highPassOff
        var lowPass: Float = 20_000
        /// Blocks rendered so far: none means the item's audio doesn't come through its channel.
        var blocks = 0
        /// How far the sound runs behind the item, in item seconds: 0 but for a shifted song.
        var delay: Double = 0
    }

    private struct Shared {
        var automation = Automation()
        var version = 0
        var meter = Meter()
    }

    private let shared = OSAllocatedUnfairLock(initialState: Shared())
    let label: String

    // Render-thread state, touched only by the tap's callbacks.
    private var automation = Automation()
    private var version = -1
    private var sampleRate: Double = 44_100
    private var isFloat = true
    private var highPassStages: [[Biquad]] = []
    private var lowPassStage: [Biquad] = []
    private var highPassOn = false
    private var lowPassOn = false
    private var lastHighPass: Float = 0
    private var lastLowPass: Float = 0
    private var formatNoted = false
    private var equalizerVersion = -1
    private var equalizer: Equalizer.Design?
    private var equalizerStages: [[Biquad]] = []
    private var blocks = 0
    private var pitchVersion = -1
    private var pitchRatio = 1.0
    /// Made as the channel is prepared, so turning a pitch on allocates nothing while rendering.
    private var shifter: PitchShifter?
    /// The song goes through the shifter. Once it does it stays there until it next jumps, back
    /// at its own pitch too: the shifter passes that through unchanged, and leaving it would skip.
    private var isShifting = false
    /// Frames written to the shifter and not taken yet, and how many of them are the song's
    /// rather than the silence after its end.
    private var waiting = 0
    private var waitingSong = 0
    private var hasEnded = false
    /// Shifted frames still to fade in over the song as it was, when it was already playing.
    private var fadeLeft = 0
    private static let fadeFrames = 1024
    /// The item time the audio read so far ends at, and how much of it one frame is.
    private var readTo = 0.0
    private var frameTime = 0.0
    /// The most frames a block holds, and room for one a channel: as it leaves the shifter, and
    /// to hand on when AVFoundation has no memory for it, after the song's end.
    private var blockFrames = 0
    private var shifted: UnsafeMutablePointer<Float>?
    private var block: UnsafeMutablePointer<Float>?

    init(label: String) {
        self.label = label
    }

    deinit {
        shifted?.deallocate()
        block?.deallocate()
    }

    func set(_ automation: Automation) {
        shared.withLock {
            $0.automation = automation
            $0.version += 1
        }
    }

    /// Ease back to an open channel at full gain from wherever the moves are at `time`, over
    /// `seconds`, so stopping a transition part-way never clicks.
    func release(at time: Double, over seconds: Double = 0.3) {
        shared.withLock {
            let current = $0.automation
            guard !current.isEmpty else { return }
            var open = Automation()
            open.gain = Automation.ramp(time, time + seconds, from: current.gain(at: time), to: 1)
            open.highPass = Automation.ramp(time, time + seconds, from: current.highPass(at: time), to: Automation.highPassOff)
            open.lowPass = Automation.ramp(time, time + seconds, from: current.lowPass(at: time), to: 20_000)
            $0.automation = open
            $0.version += 1
        }
    }

    func clear() { set(Automation()) }

    var meter: Meter { shared.withLock { $0.meter } }

    // MARK: Equalizer

    /// One curve for every channel: a change reaches the playing song at its next block.
    private static let equalizerGains = OSAllocatedUnfairLock(initialState: (gains: [Float](), version: 0))

    static func setEqualizer(_ gains: [Float]) {
        equalizerGains.withLock {
            $0.gains = gains
            $0.version += 1
        }
    }

    // MARK: Pitch

    /// Temporary: what each block was given, when out of the ordinary.
    static let trace = OSAllocatedUnfairLock(initialState: [String]())
    private var traced = 0
    private var expected = 0.0

    /// One pitch for every channel, as the ratio every frequency moves by.
    private static let pitch = OSAllocatedUnfairLock(initialState: (ratio: 1.0, version: 0))

    static func setPitch(semitones: Int) {
        pitch.withLock {
            $0.ratio = PitchShifter.ratio(semitones: semitones)
            $0.version += 1
        }
    }

    // MARK: Attaching

    /// The channel of `item`, if it has one.
    static func of(_ item: AVPlayerItem) -> TransitionDSP? {
        objc_getAssociatedObject(item, &dspKey) as? TransitionDSP
    }

    /// Give `item` a channel. Needs the asset's audio track, so it waits for the asset to
    /// load that; before the item plays, so attaching never interrupts sound.
    @MainActor
    static func attach(to item: AVPlayerItem, label: String) async -> TransitionDSP? {
        if let existing = of(item) { return existing }
        let asset = item.asset
        guard let track = try? await asset.loadTracks(withMediaType: .audio).first else {
            AutoMixLog.note("tap for \(label): no audio track")
            return nil
        }
        // Asked for again while the track loaded: one channel each.
        if let existing = of(item) { return existing }
        let dsp = TransitionDSP(label: label)
        guard let tap = makeTap(dsp) else {
            AutoMixLog.note("tap for \(label): MTAudioProcessingTapCreate failed")
            return nil
        }
        let parameters = AVMutableAudioMixInputParameters(track: track)
        parameters.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [parameters]
        item.audioMix = mix
        objc_setAssociatedObject(item, &dspKey, dsp, .OBJC_ASSOCIATION_RETAIN_NONATOMIC)
        return dsp
    }

    private static func makeTap(_ dsp: TransitionDSP) -> MTAudioProcessingTap? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0,
            clientInfo: Unmanaged.passRetained(dsp).toOpaque(),
            init: { _, clientInfo, storage in
                storage.pointee = clientInfo
            },
            finalize: { tap in
                Unmanaged<TransitionDSP>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).release()
            },
            prepare: { tap, maxFrames, format in
                Unmanaged<TransitionDSP>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                    .prepare(format.pointee, maxFrames: Int(maxFrames))
            },
            unprepare: nil,
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                Unmanaged<TransitionDSP>.fromOpaque(MTAudioProcessingTapGetStorage(tap)).takeUnretainedValue()
                    .render(tap, frames: frames, into: buffers, framesOut: framesOut, flagsOut: flagsOut)
            }
        )
        var tap: MTAudioProcessingTap?
        let status = MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PreEffects, &tap)
        guard status == noErr, let tap else {
            Unmanaged.passUnretained(dsp).release()
            return nil
        }
        return tap
    }

    // MARK: Rendering

    private func prepare(_ format: AudioStreamBasicDescription, maxFrames: Int) {
        sampleRate = format.mSampleRate > 0 ? format.mSampleRate : 44_100
        isFloat = format.mFormatID == kAudioFormatLinearPCM && format.mFormatFlags & kAudioFormatFlagIsFloat != 0
            && format.mBitsPerChannel == 32
        let channels = Int(format.mChannelsPerFrame)
        highPassStages = (0..<channels).map { _ in [Biquad(), Biquad()] }
        lowPassStage = (0..<channels).map { _ in Biquad() }
        highPassOn = false
        lowPassOn = false
        // Redesigned for this rate at the next block, and the new shifter told its pitch.
        equalizerVersion = -1
        pitchVersion = -1
        // Songs are mono or stereo; anything else keeps its pitch.
        let shifts = isFloat && (1...2).contains(channels)
        shifted?.deallocate()
        block?.deallocate()
        shifted = nil
        block = nil
        blockFrames = max(maxFrames, 1)
        if shifts {
            shifted = .allocate(capacity: blockFrames * channels)
            shifted?.initialize(repeating: 0, count: blockFrames * channels)
            block = .allocate(capacity: blockFrames * channels)
            block?.initialize(repeating: 0, count: blockFrames * channels)
        }
        shifter = shifts ? PitchShifter(sampleRate: sampleRate, channels: channels, maxTake: blockFrames) : nil
        isShifting = false
        if !formatNoted {
            formatNoted = true
            let interleaved = format.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
            let line = "tap \(label): \(Int(sampleRate)) Hz, \(channels) ch, float \(isFloat), interleaved \(interleaved)"
            DispatchQueue.global(qos: .utility).async { AutoMixLog.note(line) }
        }
    }

    /// Coefficients and per-sample interpolation are refreshed every this many frames.
    private static let chunk = 32

    /// One block: the song's audio as it is, or shifted, then the equalizer and the automation.
    private func render(_ tap: MTAudioProcessingTap, frames: CMItemCount, into list: UnsafeMutablePointer<AudioBufferList>,
                        framesOut: UnsafeMutablePointer<CMItemCount>, flagsOut: UnsafeMutablePointer<MTAudioProcessingTapFlags>) {
        if let fresh = Self.pitch.withLockIfAvailable({ $0.version == pitchVersion ? nil : $0 }), let fresh {
            pitchVersion = fresh.version
            pitchRatio = fresh.ratio
            shifter?.ratio = fresh.ratio
        }
        var range = CMTimeRange()
        // Once a block and no more: AVFoundation hands a second read in the same block the same
        // audio again, or fails and leaves the song silent. The player also never gives more
        // than the block it asked for, so nothing can be read ahead of what is played.
        let status = MTAudioProcessingTapGetSourceAudio(tap, frames, list, flagsOut, &range, framesOut)
        if label == "trace" {
            traced += 1
            let start = range.start.seconds * sampleRate
            if status != noErr || framesOut.pointee != frames || flagsOut.pointee != 0 || abs(start - expected) > 1 {
                let line = "#\(traced) frames \(frames) status \(status) got \(framesOut.pointee) flags \(flagsOut.pointee) at \(start)+\(range.duration.seconds * sampleRate) expected \(expected) shifting \(isShifting) waiting \(waiting)"
                Self.trace.withLock { if $0.count < 40 { $0.append(line) } }
            }
            expected = start + Double(framesOut.pointee)
        }
        if status != noErr {
            guard isShifting, hasEnded else { return }
            framesOut.pointee = 0
        }
        if flagsOut.pointee & MTAudioProcessingTapFlags(kMTAudioProcessingTapFlag_StartOfStream) != 0 {
            // The song starts, or jumped: nothing read before belongs with what comes now.
            isShifting = false
            if pitchRatio != 1 { startShifting(fading: false) }
        } else if !isShifting, pitchRatio != 1 {
            startShifting(fading: true)
        }
        if isShifting, let delayed = shift(list, frames: Int(frames), read: range, framesOut: framesOut, flagsOut: flagsOut) {
            range = delayed
        }
        process(list, frames: Int(framesOut.pointee), range: range)
    }

    private func startShifting(fading: Bool) {
        guard let shifter else { return }
        shifter.reset()
        isShifting = true
        hasEnded = false
        waiting = 0
        waitingSong = 0
        fadeLeft = fading ? Self.fadeFrames : 0
    }

    /// The block in `list`, just read, goes into the shifter, and shifted audio takes its place.
    /// The shifter has to hear `lookahead` frames past what it gives, and none can be had before
    /// they are played, so the sound runs that far behind the item from here on (`Meter.delay`):
    /// a song starts after that much silence, one already playing goes on as it was until the
    /// shifted one is there. Returns the item time of what is now in the block, which the
    /// automation goes by, so the moves stay with the music.
    private func shift(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int, read: CMTimeRange,
                       framesOut: UnsafeMutablePointer<CMItemCount>, flagsOut: UnsafeMutablePointer<MTAudioProcessingTapFlags>) -> CMTimeRange? {
        guard let shifter, let shifted, let block, frames > 0, frames <= blockFrames else { return nil }
        let end = MTAudioProcessingTapFlags(kMTAudioProcessingTapFlag_EndOfStream)
        let buffers = Self.buffers(of: list)
        let got = min(frames, max(0, Int(framesOut.pointee)))
        if flagsOut.pointee & end != 0 { hasEnded = true }
        if got > 0, read.start.isNumeric, read.duration.isNumeric, read.duration.seconds > 0 {
            frameTime = read.duration.seconds / Double(got)
            readTo = read.start.seconds + read.duration.seconds
        } else {
            readTo += Double(got) * frameTime
        }

        var written = 0
        while written < frames {
            // Past the end silence follows, which brings out the last of the song.
            let isSong = written < got
            let count = min(shifter.maxWrite, (isSong ? got : frames) - written)
            shifter.write(count) { c in
                isSong ? Self.channel(c, of: buffers).map { (UnsafePointer($0.start + written * $0.step), $0.step) } : nil
            }
            written += count
        }
        waiting += frames
        waitingSong += got

        let ready = min(frames, max(0, waiting - shifter.lookahead))
        let early = frames - ready
        let start = readTo - Double(waitingSong + early) * frameTime
        shifter.take(ready) { c in (shifted + c * blockFrames, 1) }
        if buffers.contains(where: { $0.mData == nil }) { Self.point(buffers, at: block, each: blockFrames, frames: frames) }
        let fades = fadeLeft > 0
        for c in 0..<shifter.channels {
            guard let to = Self.channel(c, of: buffers) else { continue }
            let from = shifted + c * blockFrames
            for i in 0..<frames {
                let before: Float = fades && i < got ? to.start[i * to.step] : 0
                guard i >= early else {
                    to.start[i * to.step] = before
                    continue
                }
                let left = Float(max(0, fadeLeft - (i - early))) / Float(Self.fadeFrames)
                to.start[i * to.step] = from[i - early] * (1 - left) + before * left
            }
        }
        fadeLeft = max(0, fadeLeft - ready)

        // Ended only once the last of the song has been handed on.
        let song = min(ready, waitingSong)
        waiting -= ready
        waitingSong -= song
        framesOut.pointee = CMItemCount(hasEnded ? early + song : frames)
        if hasEnded { flagsOut.pointee = waitingSong > 0 ? flagsOut.pointee & ~end : flagsOut.pointee | end }
        // Nothing shifted in it yet: the song as it was, still in time.
        guard ready > 0, frameTime > 0 else { return nil }
        return CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 1_000_000),
                           duration: CMTime(seconds: Double(framesOut.pointee) * frameTime, preferredTimescale: 1_000_000))
    }

    /// The list's buffers sit inline after its count; read them in place (the CoreAudio
    /// overlay's UnsafeMutableAudioBufferListPointer isn't in every SDK this builds with).
    private static func buffers(of list: UnsafeMutablePointer<AudioBufferList>) -> UnsafeMutableBufferPointer<AudioBuffer> {
        let offset = MemoryLayout<AudioBufferList>.offset(of: \AudioBufferList.mBuffers) ?? MemoryLayout<UInt32>.stride * 2
        let first = UnsafeMutableRawPointer(list).advanced(by: offset).assumingMemoryBound(to: AudioBuffer.self)
        return UnsafeMutableBufferPointer(start: first, count: Int(list.pointee.mNumberBuffers))
    }

    /// Makes `memory`, room for `each` frames a channel, what the buffers hold.
    private static func point(_ buffers: UnsafeMutableBufferPointer<AudioBuffer>, at memory: UnsafeMutablePointer<Float>, each: Int, frames: Int) {
        for i in buffers.indices {
            buffers[i].mData = UnsafeMutableRawPointer(memory + i * each)
            buffers[i].mDataByteSize = UInt32(frames * Int(buffers[i].mNumberChannels) * MemoryLayout<Float>.size)
        }
    }

    /// Where a channel's samples start and how far apart they are: a buffer of its own, or
    /// every so many samples of one that holds them all.
    private static func channel(_ c: Int, of buffers: UnsafeMutableBufferPointer<AudioBuffer>) -> (start: UnsafeMutablePointer<Float>, step: Int)? {
        guard !buffers.isEmpty else { return nil }
        let isShared = buffers.count == 1
        guard isShared || c < buffers.count, let data = buffers[isShared ? 0 : c].mData else { return nil }
        let step = max(1, Int(buffers[isShared ? 0 : c].mNumberChannels))
        guard !isShared || c < step else { return nil }
        return (data.assumingMemoryBound(to: Float.self) + (isShared ? c : 0), step)
    }

    private func process(_ list: UnsafeMutablePointer<AudioBufferList>, frames: Int, range: CMTimeRange) {
        if let fresh = shared.withLockIfAvailable({ $0.version == version ? nil : ($0.automation, $0.version) }), let fresh {
            automation = fresh.0
            version = fresh.1
        }
        guard isFloat, frames > 0, range.start.isValid else { return }
        let buffers = Self.buffers(of: list)
        applyEqualizer(buffers, frames: frames)
        let start = range.start.seconds
        // Item seconds per frame: faster than 1 / sampleRate while the song plays sped up.
        let step = range.duration.isValid && range.duration.seconds > 0 ? range.duration.seconds / Double(frames) : 1 / sampleRate
        var peak: Float = 0
        var sumSquares: Float = 0
        let active = !automation.isEmpty || highPassOn || lowPassOn

        if active {
            var frame = 0
            var gainFrom = automation.gain(at: start)
            while frame < frames {
                let count = min(Self.chunk, frames - frame)
                let t = start + Double(frame) * step
                let gainTo = automation.gain(at: t + Double(count) * step)
                updateFilters(highPass: automation.highPass(at: t), lowPass: automation.lowPass(at: t))
                for (c, buffer) in buffers.enumerated() {
                    guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                    // Interleaved buffers hold every channel; non-interleaved, one each.
                    let stride = Int(buffer.mNumberChannels)
                    for ch in 0..<stride {
                        let channel = buffers.count > 1 ? c : ch
                        guard channel < lowPassStage.count else { continue }
                        for i in 0..<count {
                            let index = (frame + i) * stride + ch
                            var x = data[index]
                            if highPassOn {
                                x = highPassStages[channel][0].run(x)
                                x = highPassStages[channel][1].run(x)
                            }
                            if lowPassOn { x = lowPassStage[channel].run(x) }
                            let g = gainFrom + (gainTo - gainFrom) * Float(i) / Float(count)
                            x *= g
                            data[index] = x
                            let m: Float = Swift.abs(x)
                            if m > peak { peak = m }
                            sumSquares += x * x
                        }
                    }
                }
                gainFrom = gainTo
                frame += count
            }
        } else {
            for buffer in buffers {
                guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
                let n = Int(buffer.mDataByteSize) / MemoryLayout<Float>.size
                for i in 0..<n {
                    let sample: Float = data[i]
                    let m: Float = Swift.abs(sample)
                    if m > peak { peak = m }
                    sumSquares += sample * sample
                }
            }
        }
        var samples = 0
        for buffer in buffers { samples += Int(buffer.mDataByteSize) / MemoryLayout<Float>.size }
        samples = max(1, samples)
        blocks += 1
        let meter = Meter(peak: peak, rms: (sumSquares / Float(samples)).squareRoot(), time: start,
                          gain: automation.gain(at: start), highPass: highPassOn ? lastHighPass : Automation.highPassOff,
                          lowPass: lowPassOn ? lastLowPass : 20_000, blocks: blocks,
                          delay: isShifting && fadeLeft == 0 ? Double(waiting) * frameTime : 0)
        _ = shared.withLockIfAvailable { $0.meter = meter }
    }

    /// Runs the equalizer's sections over the block in place. The curve is redesigned only when
    /// it or the sample rate changed; the filters keep their state across a change, so moving
    /// between presets mid-song doesn't click.
    private func applyEqualizer(_ buffers: UnsafeMutableBufferPointer<AudioBuffer>, frames: Int) {
        if let fresh = Self.equalizerGains.withLockIfAvailable({ $0.version == equalizerVersion ? nil : $0 }), let fresh {
            equalizerVersion = fresh.version
            equalizer = Equalizer.design(fresh.gains, sampleRate: sampleRate)
            let count = equalizer?.sections.count ?? 0
            let channels = lowPassStage.count
            if equalizerStages.count != channels || equalizerStages.first?.count != count {
                equalizerStages = (0..<channels).map { _ in Array(repeating: Biquad(), count: count) }
            }
            if let equalizer {
                for c in equalizerStages.indices {
                    for (i, coefficients) in equalizer.sections.enumerated() { equalizerStages[c][i].coefficients = coefficients }
                }
            }
        }
        guard let equalizer else { return }
        let preamp = equalizer.preamp
        let sections = equalizer.sections.count
        for (c, buffer) in buffers.enumerated() {
            guard let data = buffer.mData?.assumingMemoryBound(to: Float.self) else { continue }
            let stride = Int(buffer.mNumberChannels)
            for ch in 0..<stride {
                let channel = buffers.count > 1 ? c : ch
                guard channel < equalizerStages.count else { continue }
                for i in 0..<frames {
                    let index = i * stride + ch
                    var x = data[index]
                    for s in 0..<sections { x = equalizerStages[channel][s].run(x) }
                    data[index] = x * preamp
                }
            }
        }
    }

    private func updateFilters(highPass: Float, lowPass: Float) {
        let wantsHighPass = highPass > Automation.highPassOff
        if wantsHighPass, !highPassOn {
            // From a standstill; a few hertz above off this settles in well under a beat.
            for c in highPassStages.indices { highPassStages[c] = [Biquad(), Biquad()] }
        }
        highPassOn = wantsHighPass
        if wantsHighPass, highPass != lastHighPass {
            let coefficients = Biquad.Coefficients.highPass(highPass, sampleRate: sampleRate)
            for c in highPassStages.indices {
                highPassStages[c][0].coefficients = coefficients
                highPassStages[c][1].coefficients = coefficients
            }
            lastHighPass = highPass
        }
        let wantsLowPass = lowPass < Automation.lowPassOff
        if wantsLowPass, !lowPassOn {
            for c in lowPassStage.indices { lowPassStage[c] = Biquad(primed: true) }
        }
        lowPassOn = wantsLowPass
        if wantsLowPass, lowPass != lastLowPass {
            let coefficients = Biquad.Coefficients.lowPass(lowPass, sampleRate: sampleRate)
            for c in lowPassStage.indices { lowPassStage[c].coefficients = coefficients }
            lastLowPass = lowPass
        }
    }
}

nonisolated(unsafe) private var dspKey: UInt8 = 0

/// One second-order filter section (Butterworth, from the Audio EQ Cookbook), direct form I,
/// which stays quiet while its cutoff moves.
nonisolated struct Biquad {
    struct Coefficients {
        var b0: Float = 1, b1: Float = 0, b2: Float = 0, a1: Float = 0, a2: Float = 0

        static func highPass(_ frequency: Float, sampleRate: Double) -> Coefficients {
            let (cosw, alpha) = Self.terms(frequency, sampleRate)
            let a0 = 1 + alpha
            return Coefficients(b0: (1 + cosw) / 2 / a0, b1: -(1 + cosw) / a0, b2: (1 + cosw) / 2 / a0,
                                a1: -2 * cosw / a0, a2: (1 - alpha) / a0)
        }

        static func lowPass(_ frequency: Float, sampleRate: Double) -> Coefficients {
            let (cosw, alpha) = Self.terms(frequency, sampleRate)
            let a0 = 1 + alpha
            return Coefficients(b0: (1 - cosw) / 2 / a0, b1: (1 - cosw) / a0, b2: (1 - cosw) / 2 / a0,
                                a1: -2 * cosw / a0, a2: (1 - alpha) / a0)
        }

        private static func terms(_ frequency: Float, _ sampleRate: Double) -> (Float, Float) {
            let nyquist = Float(sampleRate / 2)
            let f = min(max(frequency, 5), nyquist * 0.95)
            let w = 2 * Float.pi * f / Float(sampleRate)
            return (cos(w), sin(w) / (2 * Float(0.7071)))
        }
    }

    var coefficients = Coefficients()
    private var x1: Float = 0, x2: Float = 0, y1: Float = 0, y2: Float = 0
    /// A low-pass switched on mid-song starts as if it had always been passing the signal,
    /// rather than ramping up from zero.
    private var primed = false

    init(primed: Bool = false) {
        self.primed = primed
    }

    mutating func run(_ x: Float) -> Float {
        if primed {
            primed = false
            x1 = x; x2 = x; y1 = x; y2 = x
        }
        let c = coefficients
        let y = c.b0 * x + c.b1 * x1 + c.b2 * x2 - c.a1 * y1 - c.a2 * y2
        x2 = x1; x1 = x
        y2 = y1; y1 = y
        return y
    }
}
