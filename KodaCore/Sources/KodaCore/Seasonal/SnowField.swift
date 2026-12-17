#if canImport(CoreGraphics)
import CoreGraphics
#endif
import Foundation

/// The holidays' snow: flakes that fall with a little weight through a slow, changing wind and
/// settle on the top edges of chosen surfaces (ledges), where they build into small drifts that
/// melt away. A ledge that moves (a card scrolled, a bar that shrinks) loses its snow, which
/// slides off and falls. Tilting the phone pulls the falling snow and the drifts that way.
///
/// Pure and deterministic for a seed: the app hands it the ledges where they are this frame and
/// draws what it holds. Everything is in points, in the field's own coordinates, y down.
public struct SnowField: Sendable {
    public struct Flake: Sendable, Equatable {
        public var position: CGPoint
        public var velocity: CGVector
        public var radius: CGFloat
        /// 0 far away (small, slow, faint, never settles) to 1 close by.
        public var depth: CGFloat
        /// Snow knocked off a ledge: it falls once and isn't sent round again.
        public var isClump: Bool
        /// A large, near flake drawn as a six-armed crystal: the ones that make it read as snow
        /// rather than dots. It turns as it falls and tumbles, so its arms foreshorten.
        public var isCrystal = false
        /// The crystal's turn (radians) and tumble (0 face-on, π/2 edge-on).
        public var spin: CGFloat = 0
        public var tumble: CGFloat = 0
        /// Which of a few crystal shapes it is: branches long or short, a plate at the centre.
        public var variant: Int = 0
        var spinRate: CGFloat = 0
        var tumbleRate: CGFloat = 0
        var phase: CGFloat
        var swayRate: CGFloat
        var swayReach: CGFloat
        /// Seconds before it may settle, so a clump doesn't land back where it left.
        var settlesIn: TimeInterval
    }

    /// A surface snow can settle on, where it is this frame.
    public struct Ledge: Sendable, Equatable {
        public var id: Int
        public var frame: CGRect
        /// How far in from each end the flat top starts: snow doesn't stay on rounded corners.
        public var inset: CGFloat

        public init(id: Int, frame: CGRect, inset: CGFloat) {
            self.id = id
            self.frame = frame
            self.inset = inset
        }
    }

    /// The snow resting on one ledge: a height for each short stretch (bin) of its top edge.
    public struct Drift: Sendable, Equatable {
        public let id: Int
        public internal(set) var frame: CGRect
        public internal(set) var inset: CGFloat
        public internal(set) var heights: [CGFloat]
        /// 1, fading to 0 once its ledge has gone from the screen (a page pushed over it), so it
        /// doesn't vanish in a frame or fall over the page that came.
        public internal(set) var presence: CGFloat = 1
        var isGone = false
        /// How long the ledge has held still: snow only settles on still ones.
        var stillFor: TimeInterval = 0
        /// Snow pushed over each end by the tilt, falling once there is a clump's worth.
        var spill: (left: CGFloat, right: CGFloat) = (0, 0)

        init(ledge: Ledge) {
            id = ledge.id
            frame = ledge.frame
            inset = ledge.inset
            heights = Array(repeating: 0, count: Self.bins(for: ledge))
        }

        static func bins(for ledge: Ledge) -> Int {
            max(0, Int((ledge.frame.width - 2 * ledge.inset) / Tuning.binWidth))
        }

        /// Where the flat top starts.
        var start: CGFloat { frame.minX + inset }

        public var deepest: CGFloat { heights.max() ?? 0 }

        /// The snow's top edge from one end to the other, softened, for drawing: the first and
        /// last points sit on the ledge.
        public var surface: [CGPoint] {
            guard !heights.isEmpty else { return [] }
            let y = frame.minY
            var points = [CGPoint(x: start, y: y)]
            for index in heights.indices {
                let before = heights[max(index - 1, 0)], after = heights[min(index + 1, heights.count - 1)]
                let height = (before + 2 * heights[index] + after) / 4
                points.append(CGPoint(x: start + (CGFloat(index) + 0.5) * Tuning.binWidth, y: y - height))
            }
            points.append(CGPoint(x: start + CGFloat(heights.count) * Tuning.binWidth, y: y))
            return points
        }

        func bin(at x: CGFloat) -> Int? {
            let index = Int(((x - start) / Tuning.binWidth).rounded(.down))
            return heights.indices.contains(index) ? index : nil
        }

        public static func == (a: Drift, b: Drift) -> Bool {
            a.id == b.id && a.frame == b.frame && a.heights == b.heights && a.presence == b.presence
        }
    }

    /// What moves the air and the snow besides the wind.
    public struct Weather: Sendable, Equatable {
        /// Sideways pull of gravity, -1 (all the way left) to 1 (right): how the phone leans.
        public var tilt: CGFloat
        /// The pointer (Mac) and how fast it moves, in points a second: it stirs the air near it
        /// and brushes drifts off.
        public var pointer: CGPoint?
        public var pointerVelocity: CGVector

        public init(tilt: CGFloat = 0, pointer: CGPoint? = nil, pointerVelocity: CGVector = .zero) {
            self.tilt = tilt
            self.pointer = pointer
            self.pointerVelocity = pointerVelocity
        }
    }

    /// Numbers chosen by eye for snow that reads as light and calm on a phone.
    enum Tuning {
        /// One flake for this much screen, between the limits: about 125 on an iPhone.
        static let areaPerFlake: CGFloat = 2_800
        static let fewest = 30, most = 240
        /// Share of the near flakes drawn as crystals.
        static let crystalShare: CGFloat = 0.3
        /// Flakes deeper than this are close enough to settle.
        static let settlingDepth: CGFloat = 0.5
        /// Falling speed, far to near, in points a second: snow drifts down rather than drops.
        static let slowestFall: CGFloat = 18, fastestFall: CGFloat = 58
        /// How quickly a flake takes up the air's speed (per second): snow has little weight.
        static let airGrip: CGFloat = 1.6
        /// Sideways speed added at full tilt, near flakes, in points a second.
        static let tiltPull: CGFloat = 80
        static let binWidth: CGFloat = 2
        /// Snow a flake adds to a drift, per point of its radius squared (points²); a crystal
        /// counts as a flake of `depositRadius` at most, or one would bury a card.
        static let fluff: CGFloat = 3
        static let depositRadius: CGFloat = 3.2
        /// Drifts melt by half in this many seconds, plus a little all the time, so they never pile up.
        static let halfLife: TimeInterval = 150
        static let melt: CGFloat = 0.004
        /// Tallest a drift gets, and at most this share of its ledge's width.
        static let tallest: CGFloat = 16
        static let tallestShare: CGFloat = 0.12
        /// Steepest step between neighbouring bins before snow slumps sideways.
        static let steepest: CGFloat = 0.8
        /// How fast a drift's surface evens out, as a diffusion rate (points² a second): fresh
        /// snow rounds into a soft mound instead of standing as a heap of separate flakes.
        static let smoothing: CGFloat = 6
        /// Snow at each end of a ledge rounds off at about this slope (rise per point in from
        /// the end), from a lip this high: nothing holds snow past a card's corner.
        static let endSlope: CGFloat = 0.8
        static let endLip: CGFloat = 0.6
        /// A ledge that moved more than this in a frame sheds its snow.
        static let jolt: CGFloat = 0.6
        /// Snow settles only on a ledge still for this long.
        static let settleAfter: TimeInterval = 0.25
        /// Snow in one clump that falls when a drift is shed (points²).
        static let clumpVolume: CGFloat = 10
        static let clumpsPerShed = 48
        static let mostClumps = 200
        /// Tilt below this leaves drifts where they are: phones are never held quite level.
        static let tiltDeadZone: CGFloat = 0.12
        /// How fast a tilt slides drifts along, in bins a second at full tilt (15 points a second).
        static let slide: CGFloat = 5
        static let pointerReach: CGFloat = 110
        static let brushSpeed: CGFloat = 140
        static let brushReach: CGFloat = 18
        /// A drift fades for this long once its ledge has gone.
        static let fadeOut: TimeInterval = 0.35
        static let longestStep: TimeInterval = 1.0 / 20
    }

    /// Flakes this near or nearer can settle; the farther ones fall past everything.
    public static var settlingDepth: CGFloat { Tuning.settlingDepth }

    public private(set) var flakes: [Flake] = []
    public internal(set) var drifts: [Drift] = []
    public private(set) var bounds: CGSize
    /// Seconds of snow so far.
    public private(set) var time: TimeInterval = 0
    private var random: SplitMix

    public init(bounds: CGSize, seed: UInt64 = .random(in: .min ... .max)) {
        self.bounds = bounds
        random = SplitMix(seed: seed)
        let count = Self.flakeCount(for: bounds)
        flakes.reserveCapacity(count)
        // Already falling everywhere, rather than a curtain coming down from the top.
        for _ in 0..<count {
            var flake = makeFlake()
            flake.position = CGPoint(x: random.next(in: 0...max(bounds.width, 1)),
                                     y: random.next(in: -bounds.height * 0.1...max(bounds.height, 1)))
            flakes.append(flake)
        }
    }

    static func flakeCount(for size: CGSize) -> Int {
        min(max(Int(size.width * size.height / Tuning.areaPerFlake), Tuning.fewest), Tuning.most)
    }

    /// A new size (a window resized, a phone turned): flakes come and go to keep the same density.
    public mutating func resize(to size: CGSize) {
        guard size != bounds else { return }
        bounds = size
        let wanted = Self.flakeCount(for: size)
        let falling = flakes.filter { !$0.isClump }.count
        if falling > wanted {
            var extra = falling - wanted
            flakes.removeAll { flake in
                guard extra > 0, !flake.isClump else { return false }
                extra -= 1
                return true
            }
        } else if falling < wanted {
            for _ in 0..<(wanted - falling) { flakes.append(makeFlake()) }
        }
    }

    /// The air's own sideways drift, in points a second: a slow swell with the odd gust.
    public func wind(at time: TimeInterval) -> CGFloat {
        let t = CGFloat(time)
        let swell = 7 * sin(t * 0.07) + 4 * sin(t * 0.19 + 1.1)
        let gust = 6 * sin(t * 0.43 + 2) * max(0, sin(t * 0.05 - 0.6))
        return swell + gust
    }

    /// Move everything on by `interval` seconds, with the ledges where they are now.
    public mutating func step(_ interval: TimeInterval, ledges: [Ledge], weather: Weather = Weather()) {
        let dt = min(max(interval, 0), Tuning.longestStep)
        guard dt > 0 else { return }
        time += dt
        updateDrifts(to: ledges, dt: dt, weather: weather)
        moveFlakes(dt: dt, weather: weather)
        settleDrifts(dt: dt, weather: weather)
    }

    // MARK: Flakes

    private mutating func makeFlake() -> Flake {
        // A little more than half far away: depth comes from the small ones.
        let near = random.next(in: 0...1) < 0.48
        let depth = near ? random.next(in: Tuning.settlingDepth...1) : random.next(in: 0...0.45)
        let crystal = near && depth > 0.62 && random.next(in: 0...1) < Tuning.crystalShare / 0.76
        let radius: CGFloat
        if crystal {
            radius = 4.5 + 4 * (depth - 0.62) / 0.38 * random.next(in: 0.75...1)
        } else if near {
            radius = 2 + 2.2 * depth * random.next(in: 0.7...1)
        } else {
            radius = 0.9 + 1 * depth / 0.45
        }
        // Big crystals catch the air: they fall slower and swing wider.
        let fall = fallSpeed(depth) * (crystal ? 0.72 : 1)
        var flake = Flake(position: CGPoint(x: random.next(in: -60...bounds.width + 60), y: -radius - random.next(in: 0...40)),
                          velocity: CGVector(dx: 0, dy: fall * 0.7),
                          radius: radius, depth: depth, isClump: false,
                          phase: random.next(in: 0...(2 * .pi)),
                          swayRate: random.next(in: 0.6...1.4),
                          swayReach: (4 + 10 * depth) * random.next(in: 0.6...1) * (crystal ? 1.4 : 1),
                          settlesIn: 0)
        if crystal {
            flake.isCrystal = true
            flake.spin = random.next(in: 0...(.pi / 3))
            flake.spinRate = random.next(in: 0.25...0.9) * (random.next(in: 0...1) < 0.5 ? -1 : 1)
            flake.tumble = random.next(in: 0...(2 * .pi))
            flake.tumbleRate = random.next(in: 0.3...1.1)
            flake.variant = Int(random.next(in: 0...2.999))
        }
        return flake
    }

    private func fallSpeed(_ depth: CGFloat) -> CGFloat {
        Tuning.slowestFall + (Tuning.fastestFall - Tuning.slowestFall) * depth
    }

    private mutating func moveFlakes(dt: TimeInterval, weather: Weather) {
        let step = CGFloat(dt)
        let wind = wind(at: time)
        let grip = min(1, Tuning.airGrip * step)
        let t = CGFloat(time)
        let pointerSpeed = hypot(weather.pointerVelocity.dx, weather.pointerVelocity.dy)
        var index = 0
        while index < flakes.count {
            var flake = flakes[index]
            // Nearer flakes feel the air and the tilt more: parallax as much as physics.
            let reach = 0.4 + 0.6 * flake.depth
            let target = CGVector(dx: (wind + weather.tilt * Tuning.tiltPull) * reach,
                                  dy: fallSpeed(flake.depth) * (flake.isClump ? 2.2 : flake.isCrystal ? 0.72 : 1))
            flake.velocity.dx += (target.dx - flake.velocity.dx) * grip
            flake.velocity.dy += (target.dy - flake.velocity.dy) * grip
            if let pointer = weather.pointer, pointerSpeed > 20 {
                let distance = hypot(flake.position.x - pointer.x, flake.position.y - pointer.y)
                if distance < Tuning.pointerReach {
                    let strength = pow(1 - distance / Tuning.pointerReach, 2) * min(1, step * 8) * 0.6
                    let scale = min(1, 1_500 / pointerSpeed)
                    flake.velocity.dx += weather.pointerVelocity.dx * scale * strength
                    flake.velocity.dy += weather.pointerVelocity.dy * scale * strength
                }
            }
            let sway = flake.isClump ? 0 : flake.swayReach * flake.swayRate * cos(flake.phase + t * flake.swayRate)
            let before = flake.position
            flake.position.x += (flake.velocity.dx + sway) * step
            flake.position.y += flake.velocity.dy * step
            flake.settlesIn = max(0, flake.settlesIn - dt)
            if flake.isCrystal {
                flake.spin += flake.spinRate * step
                flake.tumble += flake.tumbleRate * step
            }

            if flake.depth >= Tuning.settlingDepth, flake.settlesIn == 0, settle(flake, from: before) {
                if flake.isClump { flakes.remove(at: index); continue }
                flake = makeFlake()
            } else if flake.position.y > bounds.height + 12 || flake.position.x < -80 || flake.position.x > bounds.width + 80 {
                if flake.isClump { flakes.remove(at: index); continue }
                flake = makeFlake()
                // Upwind, so a steady wind doesn't leave one side bare.
                if wind + weather.tilt * Tuning.tiltPull > 8 { flake.position.x = random.next(in: -60...bounds.width * 0.7) }
                if wind + weather.tilt * Tuning.tiltPull < -8 { flake.position.x = random.next(in: bounds.width * 0.3...bounds.width + 60) }
            }
            flakes[index] = flake
            index += 1
        }
    }

    /// Settle the flake on the first still ledge its fall crossed this frame, if any.
    private mutating func settle(_ flake: Flake, from before: CGPoint) -> Bool {
        let x = flake.position.x
        for index in drifts.indices {
            let drift = drifts[index]
            guard !drift.isGone, drift.stillFor >= Tuning.settleAfter,
                  drift.frame.minY > 0, drift.frame.minY < bounds.height,
                  let bin = drift.bin(at: x) else { continue }
            let top = drift.frame.minY - drift.heights[bin]
            guard before.y <= top, flake.position.y >= top else { continue }
            let size = min(flake.radius, Tuning.depositRadius)
            deposit(size * size * Tuning.fluff, at: x, spread: max(size * 2.2, 5), on: index)
            return true
        }
        return false
    }

    private mutating func deposit(_ volume: CGFloat, at x: CGFloat, spread sigma: CGFloat, on index: Int) {
        let drift = drifts[index]
        guard let centre = drift.bin(at: x) else { return }
        let reach = Int((2 * sigma / Tuning.binWidth).rounded(.up))
        var weights: [(Int, CGFloat)] = []
        var total: CGFloat = 0
        for bin in max(centre - reach, 0)...min(centre + reach, drift.heights.count - 1) {
            let offset = (CGFloat(bin) + 0.5) * Tuning.binWidth + drift.start - x
            let weight = exp(-(offset * offset) / (2 * sigma * sigma))
            weights.append((bin, weight))
            total += weight
        }
        guard total > 0 else { return }
        let ceiling = cap(for: drift)
        for (bin, weight) in weights {
            drifts[index].heights[bin] = min(ceiling, drifts[index].heights[bin] + volume * weight / total / Tuning.binWidth)
        }
    }

    private func cap(for drift: Drift) -> CGFloat {
        min(Tuning.tallest, drift.frame.width * Tuning.tallestShare)
    }

    // MARK: Drifts

    private mutating func updateDrifts(to ledges: [Ledge], dt: TimeInterval, weather: Weather) {
        var seen = Set<Int>()
        for ledge in ledges where seen.insert(ledge.id).inserted {
            guard let index = drifts.firstIndex(where: { $0.id == ledge.id && !$0.isGone }) else {
                drifts.append(Drift(ledge: ledge))
                continue
            }
            let old = drifts[index].frame
            let moved = CGVector(dx: ledge.frame.minX - old.minX, dy: ledge.frame.minY - old.minY)
            let resized = abs(ledge.frame.width - old.width) > 1
            if resized || hypot(moved.dx, moved.dy) > Tuning.jolt {
                // Snow doesn't hold on to something moving: it slides off and falls.
                let speed = CGVector(dx: moved.dx / CGFloat(dt), dy: moved.dy / CGFloat(dt))
                drifts[index].frame = ledge.frame
                shed(index, moving: speed)
                drifts[index].stillFor = 0
                if resized || ledge.inset != drifts[index].inset {
                    drifts[index].inset = ledge.inset
                    drifts[index].heights = Array(repeating: 0, count: Drift.bins(for: ledge))
                }
            } else {
                drifts[index].frame = ledge.frame
                drifts[index].stillFor += dt
            }
        }
        for index in drifts.indices where !seen.contains(drifts[index].id) {
            drifts[index].isGone = true
        }
        // The pointer brushes snow off as it sweeps across a drift.
        if let pointer = weather.pointer, hypot(weather.pointerVelocity.dx, weather.pointerVelocity.dy) > Tuning.brushSpeed {
            for index in drifts.indices where !drifts[index].isGone {
                let drift = drifts[index]
                guard pointer.y > drift.frame.minY - drift.deepest - 10, pointer.y < drift.frame.minY + 6,
                      pointer.x > drift.start - Tuning.brushReach,
                      pointer.x < drift.start + CGFloat(drift.heights.count) * Tuning.binWidth + Tuning.brushReach else { continue }
                shed(index, moving: CGVector(dx: weather.pointerVelocity.dx * 0.5, dy: min(weather.pointerVelocity.dy * 0.5, 0) - 30),
                     within: (pointer.x - Tuning.brushReach)...(pointer.x + Tuning.brushReach))
            }
        }
    }

    /// Turn the drift's snow (or the part of it within `span`) into clumps that fall from where
    /// it lay, carried along at `speed`.
    private mutating func shed(_ index: Int, moving speed: CGVector, within span: ClosedRange<CGFloat>? = nil) {
        let limit: CGFloat = 900
        let carried = CGVector(dx: min(max(speed.dx, -limit), limit) * 0.85, dy: min(max(speed.dy, -limit), limit) * 0.85)
        var gathered: CGFloat = 0
        var made = 0
        let room = Tuning.mostClumps - flakes.count(where: \.isClump)
        let drift = drifts[index]
        for bin in drift.heights.indices {
            let x = drift.start + (CGFloat(bin) + 0.5) * Tuning.binWidth
            if let span, !span.contains(x) { continue }
            let height = drift.heights[bin]
            drifts[index].heights[bin] = 0
            gathered += height * Tuning.binWidth
            guard gathered >= Tuning.clumpVolume, made < min(Tuning.clumpsPerShed, room) else { continue }
            gathered -= Tuning.clumpVolume
            made += 1
            let radius = random.next(in: 1.6...2.8)
            flakes.append(Flake(position: CGPoint(x: x + random.next(in: -1.5...1.5), y: drift.frame.minY - height / 2),
                                velocity: CGVector(dx: carried.dx + random.next(in: -18...18), dy: carried.dy + random.next(in: -30...6)),
                                radius: radius, depth: random.next(in: 0.6...1), isClump: true,
                                phase: 0, swayRate: 0, swayReach: 0, settlesIn: 0.5))
        }
    }

    private mutating func settleDrifts(dt: TimeInterval, weather: Weather) {
        let step = CGFloat(dt)
        let decay = CGFloat(log(2) / Tuning.halfLife)
        let lean = abs(weather.tilt) > Tuning.tiltDeadZone ? weather.tilt : 0
        var index = 0
        while index < drifts.count {
            if drifts[index].isGone {
                drifts[index].presence -= CGFloat(dt / Tuning.fadeOut)
                if drifts[index].presence <= 0 { drifts.remove(at: index); continue }
                index += 1
                continue
            }
            var heights = drifts[index].heights
            let count = heights.count
            guard count > 0 else { index += 1; continue }
            // Melting: faster the deeper it is, so drifts level off instead of growing for ever.
            for bin in 0..<count {
                heights[bin] = max(0, heights[bin] - (heights[bin] * decay + Tuning.melt) * step)
            }
            // Settling: fresh snow evens out into a soft, rounded surface. Diffusion moves snow
            // from bumps into hollows and keeps every bit of it.
            if count > 2 {
                let rate = min(0.24, Tuning.smoothing * step / (Tuning.binWidth * Tuning.binWidth))
                var previous = heights[0]
                for bin in 1..<(count - 1) {
                    let here = heights[bin]
                    heights[bin] = here + rate * (previous - 2 * here + heights[bin + 1])
                    previous = here
                }
            }
            // Slumping: a step steeper than snow holds slides half of what's over to its neighbour.
            for bin in 0..<(count - 1) {
                let difference = heights[bin] - heights[bin + 1]
                if abs(difference) > Tuning.steepest {
                    let moved = (abs(difference) - Tuning.steepest) / 2 * (difference > 0 ? 1 : -1)
                    heights[bin] -= moved
                    heights[bin + 1] += moved
                }
            }
            // Tilt: the snow creeps downhill and pours over the lower end.
            var spill = drifts[index].spill
            if lean != 0 {
                let share = min(0.5, abs(lean) * Tuning.slide * step)
                if lean > 0 {
                    for bin in stride(from: count - 1, through: 1, by: -1) {
                        let moved = heights[bin - 1] * share
                        heights[bin - 1] -= moved
                        heights[bin] += moved
                    }
                } else {
                    for bin in 0..<(count - 1) {
                        let moved = heights[bin + 1] * share
                        heights[bin + 1] -= moved
                        heights[bin] += moved
                    }
                }
            }
            // The ends round off at snow's own slope: nothing holds past a card's corner. What
            // runs over the lower end of a tilted ledge falls; the rest is too little to see.
            for offset in 0..<min(count, Int(Tuning.tallest / (Tuning.endSlope * Tuning.binWidth)) + 1) {
                let limit = Tuning.endLip + (CGFloat(offset) + 0.5) * Tuning.binWidth * Tuning.endSlope
                let left = offset, right = count - 1 - offset
                if heights[left] > limit {
                    if lean < 0 { spill.left += (heights[left] - limit) * Tuning.binWidth }
                    heights[left] = limit
                }
                if heights[right] > limit {
                    if lean > 0 { spill.right += (heights[right] - limit) * Tuning.binWidth }
                    heights[right] = limit
                }
            }
            drifts[index].heights = heights
            let frame = drifts[index].frame
            let ends = (left: frame.minX + drifts[index].inset, right: frame.minX + drifts[index].inset + CGFloat(count) * Tuning.binWidth)
            if spill.right >= Tuning.clumpVolume {
                spill.right -= Tuning.clumpVolume
                pour(from: CGPoint(x: ends.right, y: frame.minY - 1), towards: 1)
            }
            if spill.left >= Tuning.clumpVolume {
                spill.left -= Tuning.clumpVolume
                pour(from: CGPoint(x: ends.left, y: frame.minY - 1), towards: -1)
            }
            drifts[index].spill = spill
            index += 1
        }
    }

    private mutating func pour(from point: CGPoint, towards side: CGFloat) {
        guard flakes.count(where: \.isClump) < Tuning.mostClumps else { return }
        flakes.append(Flake(position: point, velocity: CGVector(dx: side * random.next(in: 14...30), dy: random.next(in: 0...10)),
                            radius: random.next(in: 1.3...2.1), depth: random.next(in: 0.6...1), isClump: true,
                            phase: 0, swayRate: 0, swayReach: 0, settlesIn: 0.5))
    }
}

/// A small, fast, seedable generator, so the same seed always snows the same.
struct SplitMix: RandomNumberGenerator, Sendable {
    private var state: UInt64

    init(seed: UInt64) { state = seed }

    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }

    mutating func next(in range: ClosedRange<CGFloat>) -> CGFloat {
        CGFloat.random(in: range, using: &self)
    }
}
