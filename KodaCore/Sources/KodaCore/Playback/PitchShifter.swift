import Foundation

/// Moves music up or down in pitch without changing how long it lasts, as it plays: as many
/// frames come out as went in.
///
/// AVPlayer can change a song's speed and keep its pitch, but not its pitch alone, so the song's
/// mixer channel (`TransitionDSP`) does it here in two steps. A phase vocoder stretches the music
/// in time by the ratio its pitch should move: overlapping windows of some 90 ms are taken apart
/// into frequencies and laid back down further apart or closer together, each frequency turned to
/// where it would have got to by then. The result is then resampled to its old length, which moves
/// every frequency by that ratio. (Koda for Android's `MusicTimeStretcher`, which joins slices of
/// the waveform, was tried first: over an interval this large its joins put every note of a held
/// chord but the loudest out of phase, and it repeated or lost drum hits.)
///
/// What keeps it sounding like the song (Laroche and Dolson's phase locking): only the peaks of
/// the spectrum are followed, and everything around a peak turns with it, in both channels alike,
/// so notes stay whole and the stereo picture stays put. Where a drum hits, every frequency starts
/// over from its own phase, so the hit stays sharp.
///
/// It has to read `lookahead` frames past what is asked for. A caller that can read ahead gets
/// output lined up with its input.
///
/// Runs on the audio thread: everything it needs is allocated up front, and nothing after. Not
/// thread safe; one caller at a time.
final class PitchShifter {
    /// The ratio for a shift in semitones, equal-tempered.
    static func ratio(semitones: Int) -> Double { pow(2, Double(semitones) / 12) }

    /// How much every frequency is moved by, 0.5 to 2 (an octave either way). May change at any time.
    var ratio: Double = 1 {
        didSet { ratio = min(2, max(0.5, ratio)) }
    }

    /// Frames that must have been written past the ones taken, for `take` never to run short.
    let lookahead: Int
    /// One or two.
    let channels: Int
    /// The most frames that can be written at once.
    let maxWrite = 4096
    /// The most frames that can be taken at once.
    let maxTake: Int

    private typealias Samples = UnsafeMutablePointer<Float>

    /// Frames in one window, a power of two.
    private let size: Int
    /// The furthest a window moves on, in the input and in the stretched music alike: a quarter
    /// of it, past which a frequency can't be told from its phase alone.
    private let hop: Int

    private let input: Buffer
    private let stretched: Buffer
    private let output: Buffer
    private var hopFraction = 0.0
    /// The window being laid down over the ones before it, a run a channel.
    private let sum: Samples

    // The spectrum of both channels at once: the left as the real part of the signal, the right
    // as the imaginary one.
    private let re: Samples, im: Samples
    /// The window before's, to tell each peak's exact frequency by how far its phase moved.
    private let lastRe: Samples, lastIm: Samples
    /// The two channels' level at each frequency, and the window before's.
    private let level: Samples, lastLevel: Samples
    /// How far each frequency has been turned from its own phase.
    private let turn: Samples, nextTurn: Samples
    private let window: Samples
    private let cosines: Samples, sines: Samples
    private let reversed: UnsafeMutablePointer<Int32>
    private let peaks: UnsafeMutablePointer<Int32>
    /// How far this window is from the one before, in the input (nil for the first) and once stretched.
    private var sinceLast: Int?
    private var stretchedSinceLast = 0
    private var lastRise: Float = 0
    /// How much further in the input a drum heard coming in has to go to reach a window's middle.
    private var untilHit: Int?

    // Resampling: a windowed sinc, tabulated at `phases` positions between two samples.
    private static let taps = 32
    private static let phases = 128
    private let kaiser: Samples
    private let table: Samples
    private var tableRatio = 0.0
    /// Where in `stretched` the next sample is read, between two of its frames.
    private var readAt = 0.0
    private var hasStarted = false

    init(sampleRate: Double, channels: Int, maxTake: Int) {
        self.channels = min(2, max(1, channels))
        self.maxTake = max(1, maxTake)
        size = sampleRate > 64_000 ? 8192 : sampleRate > 0 && sampleRate < 30_000 ? 2048 : 4096
        hop = size / 4
        // A window is centred on what it is for, so half of one is read past it, and as many
        // windows as still lie over it: half a window more once stretched, twice that of the
        // input an octave down. The rest covers the resampler's reach and rounding.
        lookahead = size * 3 / 2 + hop * 2 + Self.taps * 2 + 64
        let count = self.channels
        input = Buffer(channels: count, capacity: (size + hop + maxWrite) * 2)
        stretched = Buffer(channels: count, capacity: size * 4)
        output = Buffer(channels: count, capacity: (self.maxTake + lookahead + maxWrite) * 2)
        func room(_ frames: Int) -> Samples {
            let samples = Samples.allocate(capacity: frames)
            samples.initialize(repeating: 0, count: frames)
            return samples
        }
        sum = room(size * count)
        re = room(size); im = room(size); lastRe = room(size); lastIm = room(size)
        let bins = size / 2 + 1
        level = room(bins); lastLevel = room(bins); turn = room(bins); nextTurn = room(bins)
        window = room(size)
        cosines = room(size / 2); sines = room(size / 2)
        reversed = .allocate(capacity: size)
        peaks = .allocate(capacity: bins)
        peaks.initialize(repeating: 0, count: bins)
        kaiser = room(Self.taps * Self.phases + 1)
        table = room(Self.taps * (Self.phases + 1))

        let bits = size.trailingZeroBitCount
        for i in 0..<size {
            window[i] = Float(0.5 - 0.5 * cos(2 * .pi * Double(i) / Double(size)))
            var from = i, to = 0
            for _ in 0..<bits { to = to << 1 | from & 1; from >>= 1 }
            (reversed + i).initialize(to: Int32(to))
        }
        for i in 0..<size / 2 {
            cosines[i] = Float(cos(2 * .pi * Double(i) / Double(size)))
            sines[i] = Float(sin(2 * .pi * Double(i) / Double(size)))
        }
        let span = Self.taps * Self.phases
        for i in 0...span {
            // Down some 60 dB outside the band.
            let x = 2 * Double(i) / Double(span) - 1
            kaiser[i] = Float(Self.bessel(6 * (1 - x * x).squareRoot()) / Self.bessel(6))
        }
        reset()
    }

    deinit {
        for samples in [sum, re, im, lastRe, lastIm, level, lastLevel, turn, nextTurn, window, cosines, sines, kaiser, table] {
            samples.deallocate()
        }
        reversed.deallocate()
        peaks.deallocate()
    }

    /// Forget everything written: the music jumped.
    func reset() {
        input.clear()
        stretched.clear()
        output.clear()
        sum.update(repeating: 0, count: size * channels)
        turn.update(repeating: 0, count: size / 2 + 1)
        lastLevel.update(repeating: 0, count: size / 2 + 1)
        hopFraction = 0
        sinceLast = nil
        lastRise = 0
        untilHit = nil
        hasStarted = false
        // Silence before the first sample, so it too lies under as many windows as any other.
        for c in 0..<channels { input.end(c).update(repeating: 0, count: size) }
        input.count = size
    }

    /// Frames ready to be taken.
    var available: Int { output.count }

    /// Write `frames` (at most `maxWrite`) frames of music. `samples` gives each channel's first
    /// sample and the distance to its next, or nil for silence.
    func write(_ frames: Int, _ samples: (Int) -> (start: UnsafePointer<Float>, step: Int)?) {
        let frames = min(frames, maxWrite)
        guard frames > 0 else { return }
        if !hasStarted {
            hasStarted = true
            // The first window is centred half of one before the music, which so starts half a
            // window's worth of stretched music past that centre.
            readAt = Double(size / 2) * (1 + ratio)
        }
        input.makeRoom(for: frames)
        for c in 0..<channels {
            let to = input.end(c)
            if let from = samples(c) {
                for i in 0..<frames { to[i] = from.start[i * from.step] }
            } else {
                to.update(repeating: 0, count: frames)
            }
        }
        input.count += frames
        while input.count >= size { layWindow() }
    }

    /// Take up to `frames` frames, writing each channel where `samples` says. The number taken.
    @discardableResult
    func take(_ frames: Int, _ samples: (Int) -> (start: UnsafeMutablePointer<Float>, step: Int)?) -> Int {
        let frames = min(frames, output.count)
        for c in 0..<channels {
            guard let to = samples(c) else { continue }
            let from = output.start(c)
            for i in 0..<frames { to.start[i * to.step] = from[i] }
        }
        output.drop(frames)
        return frames
    }

    // MARK: Stretching

    /// The next window of the input, turned and laid down, and what no later window will touch
    /// resampled.
    private func layWindow() {
        // Raising the pitch stretches the music, so the input moves on by less than the output
        // does; lowering it, the other way round. Neither ever moves by more than a quarter window.
        hopFraction += ratio >= 1 ? Double(hop) / ratio : Double(hop) * ratio
        let shorter = Int(hopFraction)
        hopFraction -= Double(shorter)
        let (inHop, outHop) = ratio >= 1 ? (shorter, hop) : (hop, shorter)

        let left = input.start(0)
        for i in 0..<size { re[i] = left[i] * window[i] }
        if channels > 1 {
            let right = input.start(1)
            for i in 0..<size { im[i] = right[i] * window[i] }
        } else {
            im.update(repeating: 0, count: size)
        }
        transform(re, im)
        turnSpectrum()
        // Swapped, the same transform runs backwards.
        transform(im, re)

        // The windows' squares, laid this far apart, add up to a constant this undoes.
        let gain = Float(outHop) / (Float(size) * Float(size) * 0.375)
        for c in 0..<channels {
            let from = c == 0 ? re : im
            let to = sum + c * size
            for i in 0..<size { to[i] += from[i] * window[i] * gain }
        }
        stretched.makeRoom(for: outHop)
        for c in 0..<channels {
            let from = sum + c * size
            stretched.end(c).update(from: from, count: outHop)
            from.update(from: from + outHop, count: size - outHop)
            (from + size - outHop).update(repeating: 0, count: outHop)
        }
        stretched.count += outHop
        stretchedSinceLast = outHop
        input.drop(inHop)
        sinceLast = inHop
        resample()
    }

    /// Turns every frequency from where this window finds it to where the stretched music has got.
    private func turnSpectrum() {
        let half = size / 2
        // Both channels' power at each frequency, out of the one spectrum they share.
        var rising = 0, heard = 0
        for k in 0...half {
            let m = (size - k) & (size - 1)
            let power = (re[k] * re[k] + im[k] * im[k] + re[m] * re[m] + im[m] * im[m]) / 2
            level[k] = power
            if power > 1e-4 {
                heard += 1
                // Twice the power is 3 dB up.
                if power > lastLevel[k] * 2 { rising += 1 }
            }
        }
        // Most frequencies up at once is a drum coming in at the window's end, or the music
        // starting. The window it has got to the middle of is the one that starts over: there a
        // hit stays where it is, however far the music around it is stretched.
        let rise = heard > 0 ? Float(rising) / Float(heard) : 0
        if rise > 0.45, lastRise <= 0.45 { untilHit = size * 3 / 8 }
        lastRise = rise
        var startsOver = sinceLast == nil
        if let left = untilHit, let sinceLast {
            startsOver = left <= sinceLast / 2
            untilHit = startsOver ? nil : left - sinceLast
        }

        if startsOver {
            nextTurn.update(repeating: 0, count: half + 1)
        } else {
            followPeaks(moved: sinceLast ?? 0)
        }
        // Kept before turning: frequencies are told from the music itself.
        lastRe.update(from: re, count: size)
        lastIm.update(from: im, count: size)
        lastLevel.update(from: level, count: half + 1)
        turn.update(from: nextTurn, count: half + 1)

        var angle: Float = 0, c: Float = 1, s: Float = 0
        for k in 0...half {
            if turn[k] != angle {
                angle = turn[k]
                c = cos(angle)
                s = sin(angle)
            }
            let r = re[k], i = im[k]
            re[k] = r * c - i * s
            im[k] = r * s + i * c
            // The mirrored half turns the other way, which keeps each channel's signal real.
            let m = (size - k) & (size - 1)
            if m != k {
                let r = re[m], i = im[m]
                re[m] = r * c + i * s
                im[m] = i * c - r * s
            }
        }
    }

    /// Finds the spectrum's peaks, tells each one's exact frequency by how far its phase moved
    /// since the last window, and turns it, with everything between it and its neighbours, by
    /// what that frequency gains or loses over the stretch.
    private func followPeaks(moved: Int) {
        let half = size / 2
        var count = 0
        for k in 2..<half - 1 where level[k] > level[k - 1] && level[k] > level[k - 2] && level[k] >= level[k + 1] && level[k] >= level[k + 2] {
            peaks[count] = Int32(k)
            count += 1
        }
        guard count > 0, moved > 0 else {
            nextTurn.update(from: turn, count: half + 1)
            return
        }
        let circle = 2 * Double.pi
        var from = 0
        for index in 0..<count {
            let k = Int(peaks[index])
            // Up to the quietest frequency before the next peak.
            var to = half
            if index + 1 < count {
                let next = Int(peaks[index + 1])
                to = k
                for j in k..<next where level[j] < level[to] { to = j }
            }
            // The louder channel's phase, now against the last window's.
            let m = size - k
            let leftNow = (re[k] + re[m], im[k] - im[m]), rightNow = (im[k] + im[m], re[m] - re[k])
            let useLeft = leftNow.0 * leftNow.0 + leftNow.1 * leftNow.1 >= rightNow.0 * rightNow.0 + rightNow.1 * rightNow.1
            let now = useLeft ? leftNow : rightNow
            let then = useLeft ? (lastRe[k] + lastRe[m], lastIm[k] - lastIm[m]) : (lastIm[k] + lastIm[m], lastRe[m] - lastRe[k])
            let phase = Double(atan2(now.1 * then.0 - now.0 * then.1, now.0 * then.0 + now.1 * then.1))
            let expected = circle * Double(k) * Double(moved) / Double(size)
            let off = phase - expected
            let frequency = (expected + off - circle * (off / circle).rounded()) / Double(moved)
            let turned = Double(turn[k]) + Double(stretchedSinceLast - moved) * frequency
            let angle = Float(turned - circle * (turned / circle).rounded())
            for j in from...to { nextTurn[j] = angle }
            from = to
        }
    }

    /// The Fourier transform in place, unscaled; with its arguments swapped, the inverse.
    private func transform(_ re: Samples, _ im: Samples) {
        for i in 0..<size {
            let j = Int(reversed[i])
            if i < j {
                (re[i], re[j]) = (re[j], re[i])
                (im[i], im[j]) = (im[j], im[i])
            }
        }
        var half = 1
        while half < size {
            let stride = size / (half * 2)
            var start = 0
            while start < size {
                for i in 0..<half {
                    let c = cosines[i * stride], s = -sines[i * stride]
                    let a = start + i, b = a + half
                    let r = re[b] * c - im[b] * s
                    let j = re[b] * s + im[b] * c
                    re[b] = re[a] - r
                    im[b] = im[a] - j
                    re[a] += r
                    im[a] += j
                }
                start += half * 2
            }
            half *= 2
        }
    }

    // MARK: Resampling

    /// Everything `stretched` holds enough of, read `ratio` samples at a time.
    private func resample() {
        if tableRatio != ratio { designTable() }
        let taps = Self.taps, before = taps / 2 - 1
        let last = Double(stretched.count - taps / 2 - 1)
        if readAt < last {
            let frames = Int((last - readAt) / ratio) + 1
            output.makeRoom(for: frames)
            var written = 0
            while readAt < last, written < frames {
                let whole = Int(readAt)
                let phase = (readAt - Double(whole)) * Double(Self.phases)
                let row = Int(phase), blend = Float(phase - Double(row))
                let a = table + row * taps, b = a + taps
                for c in 0..<channels {
                    let from = stretched.start(c) + (whole - before)
                    var low: Float = 0, high: Float = 0
                    for t in 0..<taps {
                        low += from[t] * a[t]
                        high += from[t] * b[t]
                    }
                    output.end(c)[written] = low + (high - low) * blend
                }
                written += 1
                readAt += ratio
            }
            output.count += written
        }
        let done = min(max(0, Int(readAt) - before), stretched.count)
        stretched.drop(done)
        readAt -= Double(done)
    }

    /// The filter's taps for each position between two samples. Raising the pitch cuts what
    /// would end up above the highest frequency there is, which would fold back down as noise.
    private func designTable() {
        tableRatio = ratio
        let taps = Self.taps, phases = Self.phases
        let cutoff = min(1, 1 / ratio)
        for row in 0...phases {
            let shift = Double(row) / Double(phases)
            var total: Float = 0
            for t in 0..<taps {
                let x = Double(t - (taps / 2 - 1)) - shift
                let sinc = x == 0 ? cutoff : sin(.pi * x * cutoff) / (.pi * x)
                // The window runs from half the taps before the position to half after it.
                let at = Int(((x + Double(taps / 2)) * Double(phases)).rounded())
                let value = Float(sinc) * kaiser[min(max(at, 0), taps * phases)]
                table[row * taps + t] = value
                total += value
            }
            // Every position passes the same level, or the difference would be heard as a buzz.
            for t in 0..<taps { table[row * taps + t] /= total }
        }
    }

    /// The modified Bessel function of the first kind, order zero.
    private static func bessel(_ x: Double) -> Double {
        var total = 1.0, term = 1.0, k = 1.0
        while term > 1e-10 * total {
            term *= (x / 2 / k) * (x / 2 / k)
            total += term
            k += 1
        }
        return total
    }

    // MARK: Storage

    /// Frames waiting, one run of samples a channel, in memory allocated once.
    private final class Buffer {
        private let storage: Samples
        private let channels: Int
        private let capacity: Int
        private var head = 0
        var count = 0

        init(channels: Int, capacity: Int) {
            self.channels = channels
            self.capacity = capacity
            storage = .allocate(capacity: channels * capacity)
            storage.initialize(repeating: 0, count: channels * capacity)
        }

        deinit { storage.deallocate() }

        func start(_ channel: Int) -> Samples { storage + channel * capacity + head }
        func end(_ channel: Int) -> Samples { start(channel) + count }

        func clear() {
            head = 0
            count = 0
        }

        func drop(_ frames: Int) {
            head += frames
            count -= frames
        }

        /// Slide what waits to the front when there isn't room behind it for `frames` more. More
        /// than fits even then loses the oldest: never reached, but never written past the end either.
        func makeRoom(for frames: Int) {
            guard head + count + frames > capacity else { return }
            let excess = count + frames - capacity
            if excess > 0 { drop(min(excess, count)) }
            for c in 0..<channels {
                let base = storage + c * capacity
                base.update(from: base + head, count: count)
            }
            head = 0
        }
    }
}
