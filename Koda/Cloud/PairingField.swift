import CoreText
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

// Pairing's picture: one field of small squares that is every step of it. They gather while
// it connects, build the QR code from its centre out, swirl in and come out as the six digits,
// spin while the account is handed over, and end as a checkmark; a failure drops them. The
// squares are drawn by hand in a Canvas because each one moves on its own. This is the one
// place Koda leaves the system's look on purpose: the person asked for pairing to be a show.

/// What the field is showing.
nonisolated enum PairingFormation: Equatable, Sendable {
    /// Connecting: a slowly turning galaxy.
    case gathering
    /// The QR code, on its white card, every module one square.
    case code(PairingQR)
    /// The six digits as a dot matrix; `confirmed` lights them left to right and lets them breathe.
    case digits(String, confirmed: Bool)
    /// Handing the account over: a fast ring.
    case working
    /// The checkmark in its circle.
    case done
    case failed
}

/// Draws a `PairingFormation` and moves the squares between them. Every change starts from
/// wherever each square is at that moment, so a step that comes early never jumps.
struct PairingFieldView: View {
    let formation: PairingFormation
    @State private var field = PairingField()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let field = field
        let dark = colorScheme == .dark
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                field.draw(in: &context, size: size, at: timeline.date.timeIntervalSinceReferenceDate, dark: dark)
            }
        }
        // The squares fly past the field's edge when they burst or fall.
        .padding(-PairingField.bleed)
        .onAppear {
            field.reduceMotion = reduceMotion
            field.show(formation, at: Date.now.timeIntervalSinceReferenceDate)
        }
        .onChange(of: formation) { _, new in field.show(new, at: Date.now.timeIntervalSinceReferenceDate) }
        .onChange(of: reduceMotion) { _, new in field.reduceMotion = new }
        .accessibilityHidden(true)
    }
}

/// One square's state: where it is (points from the field's centre), how big, how it looks.
nonisolated struct PairingPose: Sendable {
    var x = 0.0, y = 0.0
    var size = 0.0
    var alpha = 0.0
    /// Corner radius as a share of the size: 0.5 is a dot.
    var roundness = 0.5
    var angle = 0.0
    /// Colour, from Koda Cloud's blue: towards lime (success), orange (a problem), grey (gone).
    var lime = 0.0, warm = 0.0, gray = 0.0

    func faded(_ amount: Double) -> PairingPose {
        var pose = self
        pose.alpha *= amount
        return pose
    }
}

nonisolated final class PairingField: @unchecked Sendable {
    static let bleed: CGFloat = 44

    var reduceMotion = false

    nonisolated private struct Seed {
        /// Distance from the centre in the galaxy, 0…1; seeds are kept nearest first, and so are
        /// every formation's places, so squares near the middle stay near the middle.
        var r: Double
        var a: Double
        var arm: Double
        var s: Double
        var u: Double
        var phase: Double
        var spin: Double
    }

    nonisolated struct TargetPoint {
        var point: SIMD2<Double>
        /// 0…1: how late in the step this place fills.
        var order: Double
        var kind = 0
    }

    nonisolated private struct Timing {
        var delay = 0.0
        var duration = 0.0
        /// Bends the flight sideways, as a share of its length.
        var swirl = 0.0
        /// Flies in towards this point (in points) before going out to its place.
        var via: SIMD2<Double>?
        /// Extra turns mid-flight.
        var tumble = 0.0
    }

    nonisolated private struct Plan {
        var formation: PairingFormation
        var start: Double
        var from: [PairingPose]
        var drift: [SIMD2<Double>]
        var targets: [TargetPoint]
        /// The same shape as before (the digits being confirmed): nothing flies.
        var settle = false
    }

    nonisolated private struct Layout {
        var width: Double
        var height: Double
        var module: Double
        var pitch: Double
        var radius: Double { min(width, height) * 0.42 }
        var card: Double { min(width, height) * 0.86 }
    }

    private var seeds: [Seed]
    private var plan: Plan
    private var shown = false
    private let epoch = Date.now.timeIntervalSinceReferenceDate
    private var size = CGSize(width: 320, height: 300)
    private var qrSide = 33
    private var digitHalf = SIMD2<Double>(50, 9)
    /// When the QR code's card last went away, for its fade.
    private var codeLeft: Double?

    init() {
        seeds = Self.makeSeeds(1000)
        plan = Plan(formation: .gathering, start: 0, from: Array(repeating: PairingPose(), count: 1000),
                    drift: Array(repeating: .zero, count: 1000), targets: [])
    }

    // MARK: Changing formation

    func show(_ formation: PairingFormation, at time: Double) {
        let t = time - epoch
        if shown, formation == plan.formation { return }
        let layout = layout(for: size)
        // Where every square is now, and how fast it's going, is where the next step starts.
        var from: [PairingPose] = []
        var drift: [SIMD2<Double>] = []
        from.reserveCapacity(seeds.count)
        drift.reserveCapacity(seeds.count)
        for i in seeds.indices {
            if !shown {
                from.append(PairingPose(size: 0, alpha: 0))
                drift.append(.zero)
                continue
            }
            let now = pose(i, t, layout).main
            let before = pose(i, t - 1.0 / 60, layout).main
            var velocity = SIMD2(now.x - before.x, now.y - before.y) * 60
            let speed = (velocity * velocity).sum().squareRoot()
            if speed > 320 { velocity *= 320 / speed }
            from.append(now)
            drift.append(velocity)
        }
        if case .code = plan.formation, shown { codeLeft = t }
        if case .code = formation { codeLeft = nil }

        var settle = false
        if case .digits(let old, _) = plan.formation, case .digits(let new, _) = formation, old == new { settle = true }

        let targets = makeTargets(for: formation)
        while seeds.count < targets.count {
            seeds.append(Self.seed(r: Double.random(in: 0.1...1)))
            from.append(PairingPose(size: 0, alpha: 0))
            drift.append(.zero)
        }
        plan = Plan(formation: formation, start: t, from: from, drift: drift, targets: targets, settle: settle)
        shown = true
    }

    private func makeTargets(for formation: PairingFormation) -> [TargetPoint] {
        var points: [TargetPoint]
        switch formation {
        case .gathering, .working:
            return []
        case .code(let qr):
            qrSide = qr.side
            let middle = Double(qr.side - 1) / 2
            points = []
            for row in 0..<qr.side {
                for column in 0..<qr.side where qr.isDark(column, row) && !qr.isFinder(column, row) {
                    points.append(TargetPoint(point: SIMD2(Double(column) - middle, Double(row) - middle), order: 0))
                }
            }
            Self.orderByDistance(&points)
        case .digits(let digits, _):
            let dots = PairingGlyphs.digits(digits)
            digitHalf = dots.half
            points = dots.points.map { TargetPoint(point: $0, order: 0) }
            Self.orderByDistance(&points)
        case .done:
            points = PairingGlyphs.checkmark()
        case .failed:
            points = PairingGlyphs.exclamation()
        }
        // Nearest the centre first, matching the seeds.
        points.sort { ($0.point * $0.point).sum() < ($1.point * $1.point).sum() }
        return points
    }

    /// Fills from the centre out.
    private static func orderByDistance(_ points: inout [TargetPoint]) {
        let far = points.map { ($0.point * $0.point).sum().squareRoot() }.max() ?? 1
        for i in points.indices {
            points[i].order = (points[i].point * points[i].point).sum().squareRoot() / max(far, 0.001)
        }
    }

    // MARK: Squares

    private static func seed(r: Double) -> Seed {
        Seed(r: r, a: .random(in: 0..<2 * .pi), arm: Double(Int.random(in: 0..<3)) * 2 * .pi / 3,
             s: .random(in: 0...1), u: .random(in: 0...1), phase: .random(in: 0..<2 * .pi),
             spin: Bool.random() ? 1 : -1)
    }

    private static func makeSeeds(_ count: Int) -> [Seed] {
        // Denser towards the middle, as a galaxy is.
        (0..<count).map { _ in 0.08 + 0.92 * pow(Double.random(in: 0...1), 0.8) }
            .sorted()
            .map { seed(r: $0) }
    }

    private func layout(for size: CGSize) -> Layout {
        let width = max(Double(size.width) - 2 * Double(Self.bleed), 60)
        let height = max(Double(size.height) - 2 * Double(Self.bleed), 60)
        let card = min(width, height) * 0.86
        let pitch = min(width * 0.94 / (2 * digitHalf.x + 1), height * 0.24 / (2 * digitHalf.y + 1), 4.6)
        return Layout(width: width, height: height, module: card / Double(qrSide + 6), pitch: pitch)
    }

    /// Square `i` at time `t` (seconds since the field was made). With Reduce Motion a change
    /// is a crossfade, so the square may also have a fading copy where it was.
    private func pose(_ i: Int, _ t: Double, _ layout: Layout) -> (main: PairingPose, ghost: PairingPose?) {
        let e = max(0, t - plan.start)
        let from = plan.from[i]
        let clock = reduceMotion ? plan.start : t
        let rest = self.rest(i, e: e, t: clock, from: from, layout)
        if reduceMotion {
            let p = Self.smooth(min(1, e / 0.35))
            return p < 1 ? (rest.faded(p), from.faded(1 - p)) : (rest, nil)
        }
        let timing = self.timing(i, layout)
        guard timing.duration > 0 else { return (rest, nil) }
        // Until it sets off, a square carries on the way it was going, slowing.
        let coast = 0.3 * (1 - exp(-e / 0.3))
        var start = from
        start.x += plan.drift[i].x * coast
        start.y += plan.drift[i].y * coast
        let x = (e - timing.delay) / timing.duration
        if x <= 0 { return (start, nil) }
        if x >= 1 { return (rest, nil) }
        return (Self.travel(from: start, to: rest, x: x, timing), nil)
    }

    private static func travel(from a: PairingPose, to b: PairingPose, x: Double, _ timing: Timing) -> PairingPose {
        let u = smooth(x)
        var p = PairingPose()
        if let via = timing.via {
            let w = 1 - u
            p.x = w * w * a.x + 2 * w * u * via.x + u * u * b.x
            p.y = w * w * a.y + 2 * w * u * via.y + u * u * b.y
        } else {
            let q = settle(x)
            p.x = a.x + (b.x - a.x) * q
            p.y = a.y + (b.y - a.y) * q
            if timing.swirl != 0 {
                let bend = timing.swirl * sin(.pi * u)
                p.x -= (b.y - a.y) * bend
                p.y += (b.x - a.x) * bend
            }
        }
        p.size = max(0, a.size + (b.size - a.size) * pop(x))
        p.alpha = a.alpha + (b.alpha - a.alpha) * u
        p.roundness = a.roundness + (b.roundness - a.roundness) * u
        // Squares look the same every quarter turn, so they take the shortest way round.
        p.angle = a.angle + (b.angle - a.angle).remainder(dividingBy: .pi / 2) * u + timing.tumble * sin(.pi * u)
        p.lime = a.lime + (b.lime - a.lime) * u
        p.warm = a.warm + (b.warm - a.warm) * u
        p.gray = a.gray + (b.gray - a.gray) * u
        return p
    }

    /// Where square `i` belongs in the current formation at this moment.
    private func rest(_ i: Int, e: Double, t: Double, from: PairingPose, _ layout: Layout) -> PairingPose {
        let seed = seeds[i]
        let targets = plan.targets
        let inShape = i < targets.count
        switch plan.formation {
        case .gathering:
            let theta = seed.arm + seed.r * 2.6 + (seed.s - 0.5) * 0.9 + t * 0.55 / (0.35 + seed.r)
            return PairingPose(x: cos(theta) * seed.r * layout.radius, y: sin(theta) * seed.r * layout.radius * 0.94,
                               size: 1.6 + 2.8 * (1 - seed.r),
                               alpha: (0.25 + 0.65 * (1 - seed.r)) * (0.8 + 0.2 * sin(seed.phase + t * 2.2)),
                               roundness: 0.5, angle: seed.phase + t * 0.8 * seed.spin)

        case .code:
            guard inShape else { return vanishing(from, layout) }
            let point = targets[i].point * layout.module
            return PairingPose(x: point.x, y: point.y, size: layout.module * 0.9, alpha: 1, roundness: 0.3)

        case .digits(_, let confirmed):
            if inShape {
                let point = targets[i].point * layout.pitch
                var pose = PairingPose(x: point.x, y: point.y, size: layout.pitch * 0.84, alpha: 1, roundness: 0.5)
                if confirmed {
                    // Lit left to right, then a slow wave runs through while the other device confirms.
                    let across = (targets[i].point.x / max(digitHalf.x, 1) + 1) / 2
                    pose.lime = Self.smooth(Self.clamp((e - 0.1 - across * 0.6) / 0.25))
                    pose.alpha = 0.8 + 0.2 * cos(t * 3.4 - across * 5)
                }
                return pose
            }
            // Some of the rest stay as dust around the number.
            guard i - targets.count < 150 else { return vanishing(from, layout) }
            let rx = min(layout.width / 2 - 6, digitHalf.x * layout.pitch + 22) * (1 + (seed.s - 0.5) * 0.14)
            let ry = (digitHalf.y * layout.pitch + 46) * (1 + (seed.s - 0.5) * 0.3)
            let angle = seed.a + t * (confirmed ? 0.65 : 0.22) * (0.7 + 0.6 * seed.u)
            return PairingPose(x: cos(angle) * rx, y: sin(angle) * ry, size: 1.6 + 1.8 * seed.u,
                               alpha: (0.2 + 0.32 * seed.u) * (0.6 + 0.4 * sin(seed.phase + t * 2.4)),
                               roundness: 0.5, angle: seed.phase + t * seed.spin, lime: confirmed ? 0.5 : 0)

        case .working:
            let angle = seed.a + t * (1.5 + 0.9 * seed.s)
            let radius = layout.radius * (0.42 + 0.2 * (seed.u - 0.5)) + 3 * sin(seed.phase + t * 3)
            return PairingPose(x: cos(angle) * radius, y: sin(angle) * radius, size: 1.8 + 2.4 * seed.u,
                               alpha: 0.3 + 0.55 * seed.u, roundness: 0.45, angle: seed.phase + t * 2 * seed.spin,
                               lime: 0.45)

        case .done:
            guard inShape else { return burst(from, e: e, seed) }
            let point = targets[i].point * layout.radius
            if targets[i].kind == 0 {
                return PairingPose(x: point.x, y: point.y, size: layout.radius * 0.05, alpha: 1, roundness: 0.35, lime: 1)
            }
            return PairingPose(x: point.x, y: point.y, size: layout.radius * 0.028,
                               alpha: 0.9 * (0.75 + 0.25 * sin(seed.phase + t * 2.5)), roundness: 0.5, lime: 1)

        case .failed:
            guard inShape else { return fall(from, e: e, seed) }
            let point = targets[i].point * layout.radius
            return PairingPose(x: point.x, y: point.y, size: layout.radius * 0.042, alpha: 1, roundness: 0.4, warm: 1)
        }
    }

    private func timing(_ i: Int, _ layout: Layout) -> Timing {
        if plan.settle { return Timing(duration: 0.45) }
        let seed = seeds[i]
        let target = i < plan.targets.count ? plan.targets[i] : nil
        switch plan.formation {
        case .gathering:
            return Timing(delay: seed.r * 0.45, duration: 1.1, swirl: 0.3, tumble: 1)
        case .code:
            guard let target else { return Timing(delay: seed.s * 0.2, duration: 0.7) }
            return Timing(delay: 0.05 + target.order * 0.55, duration: 0.95, swirl: 0.35, tumble: 1.5)
        case .digits:
            guard let target else { return Timing(delay: 0.25 + seed.s * 0.4, duration: 1.2, swirl: 0.4) }
            // In towards the middle, round it, and out to the number.
            let via = SIMD2(cos(seed.a), sin(seed.a)) * layout.radius * 0.16
            return Timing(delay: 0.05 + target.order * 0.35, duration: 1.15, via: via, tumble: 2)
        case .working:
            return Timing(delay: seed.r * 0.3, duration: 0.9, swirl: 0.45, tumble: 1)
        case .done:
            guard let target else { return Timing() }
            return target.kind == 0
                ? Timing(delay: 0.3 + target.order * 0.5, duration: 0.6, swirl: 0.2, tumble: 1)
                : Timing(delay: 0.05 + target.order * 0.55, duration: 0.85, swirl: 0.5)
        case .failed:
            guard let target else { return Timing() }
            return Timing(delay: 0.5 + target.order * 0.35, duration: 0.7, swirl: 0.15)
        }
    }

    /// Not needed in this shape: shrinks away, drifting out a little, but stays near the field.
    private func vanishing(_ from: PairingPose, _ layout: Layout) -> PairingPose {
        var pose = from
        let distance = (from.x * from.x + from.y * from.y).squareRoot()
        let grow = distance > 1 ? min(1.35, layout.radius * 1.15 / distance) : 1
        pose.x *= max(grow, 0.9)
        pose.y *= max(grow, 0.9)
        pose.size = 0
        pose.alpha = 0
        return pose
    }

    /// Thrown outwards as the checkmark forms, fading.
    private func burst(_ from: PairingPose, e: Double, _ seed: Seed) -> PairingPose {
        guard !reduceMotion else { return from.faded(0) }
        guard from.alpha > 0.01 else { return from }
        var pose = from
        let distance = (from.x * from.x + from.y * from.y).squareRoot()
        let direction = distance > 1 ? SIMD2(from.x, from.y) / distance : SIMD2(cos(seed.a), sin(seed.a))
        let reach = (70 + 130 * seed.s) * (1 - exp(-e * 3.5))
        pose.x += direction.x * reach
        pose.y += direction.y * reach
        pose.alpha = from.alpha * max(0, 1 - e / (0.5 + 0.8 * seed.s))
        pose.size = from.size * (1 + 0.4 * min(1, e * 2))
        pose.angle = from.angle + seed.spin * e * 5
        pose.lime = min(1, from.lime + e / 0.2)
        return pose
    }

    /// Losing its colour and dropping out of the field.
    private func fall(_ from: PairingPose, e: Double, _ seed: Seed) -> PairingPose {
        guard !reduceMotion else { return from.faded(0) }
        var pose = from
        let vx = (seed.s - 0.5) * 160
        let vy = -40 - 180 * seed.u
        pose.x += vx * e
        pose.y += vy * e + 0.5 * 1500 * e * e
        pose.alpha = from.alpha * Self.clamp(1 - (e - 0.3) / 0.6)
        pose.angle = from.angle + seed.spin * e * 4
        pose.gray = min(1, from.gray + e / 0.25)
        return pose
    }

    // MARK: Drawing

    func draw(in context: inout GraphicsContext, size: CGSize, at time: Double, dark: Bool) {
        self.size = size
        let t = time - epoch
        let layout = layout(for: size)
        let e = max(0, t - plan.start)
        var shake = 0.0
        if plan.formation == .failed, !reduceMotion { shake = sin(e * 38) * 9 * exp(-e * 6) }
        context.translateBy(x: size.width / 2 + shake, y: size.height / 2)

        if plan.formation == .done { drawBloom(in: &context, layout, e: e, dark: dark) }

        let card = cardPresence(t)
        let palette = PairingPalette(dark: dark, deep: card)
        if card > 0 {
            drawCard(in: &context, layout, presence: card, t: t, dark: dark)
            context.drawLayer { layer in
                drawSquares(in: &layer, layout, t: t, palette: palette)
                drawFinders(in: &layer, layout, presence: card, t: t, palette: palette)
                drawShimmer(in: &layer, layout, presence: card, t: t)
            }
        } else {
            drawSquares(in: &context, layout, t: t, palette: palette)
        }

        if plan.formation == .done, !reduceMotion { drawRingOfLight(in: &context, layout, e: e, palette: palette) }
    }

    /// The squares, gathered into one path per look so a thousand of them cost a few fills.
    private func drawSquares(in context: inout GraphicsContext, _ layout: Layout, t: Double, palette: PairingPalette) {
        var paths: [Int: Path] = [:]
        func add(_ pose: PairingPose) {
            guard pose.alpha > 0.01, pose.size > 0.3 else { return }
            let alpha = min(15, Int((pose.alpha * 15).rounded()))
            guard alpha > 0 else { return }
            let lime = Int((Self.clamp(pose.lime) * 4).rounded())
            let warm = Int((Self.clamp(pose.warm) * 4).rounded())
            let gray = Int((Self.clamp(pose.gray) * 4).rounded())
            let key = ((lime * 5 + warm) * 5 + gray) * 16 + alpha
            let side = pose.size
            let rect = CGRect(x: -side / 2, y: -side / 2, width: side, height: side)
            let corner = side * min(0.5, pose.roundness)
            let place = CGAffineTransform(translationX: pose.x, y: pose.y).rotated(by: pose.angle)
            paths[key, default: Path()].addRoundedRect(in: rect, cornerSize: CGSize(width: corner, height: corner),
                                                         style: .circular, transform: place)
        }
        for i in seeds.indices {
            let now = self.pose(i, t, layout)
            add(now.main)
            if let ghost = now.ghost { add(ghost) }
        }
        let corner = CGPoint(x: layout.width / 2, y: layout.height / 2)
        for (key, path) in paths {
            let alpha = Double(key % 16) / 15
            let look = key / 16
            let colors = palette.colors(lime: Double(look / 25) / 4, warm: Double(look / 5 % 5) / 4,
                                        gray: Double(look % 5) / 4)
            context.fill(path, with: .linearGradient(Gradient(colors: [colors.0.opacity(alpha), colors.1.opacity(alpha)]),
                                                     startPoint: CGPoint(x: -corner.x, y: -corner.y), endPoint: corner))
        }
    }

    private var isShowingCode: Bool {
        if case .code = plan.formation { true } else { false }
    }

    /// How much of the QR code's white card shows: in as the code builds, out as it leaves.
    private func cardPresence(_ t: Double) -> Double {
        if isShowingCode { return Self.smooth(min(1, (t - plan.start) / 0.4)) }
        guard let codeLeft else { return 0 }
        return Self.clamp(1 - (t - codeLeft) / 0.35)
    }

    private func drawCard(in context: inout GraphicsContext, _ layout: Layout, presence: Double, t: Double, dark: Bool) {
        let arriving = isShowingCode
        let grow: Double
        if reduceMotion {
            grow = 1
        } else if arriving {
            grow = 0.86 + 0.14 * Self.pop(min(1, (t - plan.start) / 0.7))
        } else {
            grow = 1 + 0.06 * (1 - presence)
        }
        let side = layout.card * grow
        let card = Path(roundedRect: CGRect(x: -side / 2, y: -side / 2, width: side, height: side),
                        cornerRadius: side * 0.1, style: .continuous)
        context.drawLayer { layer in
            layer.opacity = presence
            layer.addFilter(.shadow(color: .black.opacity(dark ? 0.45 : 0.14), radius: 22, y: 10))
            layer.fill(card, with: .color(.white))
        }
    }

    /// The code's three corner squares: each ring draws itself, then its centre lands.
    private func drawFinders(in context: inout GraphicsContext, _ layout: Layout, presence: Double, t: Double, palette: PairingPalette) {
        let m = layout.module
        let middle = Double(qrSide - 1) / 2
        let corners = [SIMD2(3.0, 3.0), SIMD2(Double(qrSide) - 4, 3), SIMD2(3, Double(qrSide) - 4)]
        let arriving = isShowingCode
        let e = t - plan.start
        let colors = palette.colors(lime: 0, warm: 0, gray: 0)
        let shading = GraphicsContext.Shading.linearGradient(
            Gradient(colors: [colors.0.opacity(presence), colors.1.opacity(presence)]),
            startPoint: CGPoint(x: -layout.width / 2, y: -layout.height / 2), endPoint: CGPoint(x: layout.width / 2, y: layout.height / 2))
        for (k, corner) in corners.enumerated() {
            var ring = 1.0, centre = 1.0, scale = 1.0
            if reduceMotion {
                ring = 1; centre = 1
            } else if arriving {
                ring = Self.smooth(Self.clamp((e - 0.5 - 0.12 * Double(k)) / 0.5))
                centre = Self.pop(Self.clamp((e - 0.85 - 0.12 * Double(k)) / 0.5))
            } else {
                scale = 1 + 0.12 * (1 - presence)
            }
            let c = (corner - middle) * m
            let outer = 6 * m * scale
            let ringPath = Path(roundedRect: CGRect(x: c.x - outer / 2, y: c.y - outer / 2, width: outer, height: outer),
                                cornerRadius: 1.4 * m * scale, style: .continuous)
            if ring > 0 {
                context.stroke(ring < 1 ? ringPath.trimmedPath(from: 0, to: ring) : ringPath, with: shading,
                               style: StrokeStyle(lineWidth: m * 0.98 * scale, lineCap: .round))
            }
            let inner = 3 * m * scale * max(0, centre)
            if inner > 0.3 {
                context.fill(Path(roundedRect: CGRect(x: c.x - inner / 2, y: c.y - inner / 2, width: inner, height: inner),
                                  cornerRadius: 0.8 * m * scale * max(0, centre), style: .continuous), with: shading)
            }
        }
    }

    /// Light passing across the code every few seconds, like over foil. Only on the squares,
    /// and faint, so the code always reads.
    private func drawShimmer(in context: inout GraphicsContext, _ layout: Layout, presence: Double, t: Double) {
        guard !reduceMotion, presence >= 1, case .code = plan.formation else { return }
        let e = t - plan.start - 1.8
        guard e > 0 else { return }
        let cycle = e.truncatingRemainder(dividingBy: 4.2) / 1.5
        guard cycle < 1 else { return }
        let half = layout.card / 2
        let along = -1.3 + 2.6 * Self.smooth(cycle)
        let band = half * 0.3
        context.blendMode = .sourceAtop
        context.fill(Path(CGRect(x: -half, y: -half, width: 2 * half, height: 2 * half)),
                     with: .linearGradient(Gradient(colors: [.white.opacity(0), .white.opacity(0.4), .white.opacity(0)]),
                                           startPoint: CGPoint(x: along * half - band, y: along * half - band),
                                           endPoint: CGPoint(x: along * half + band, y: along * half + band)))
    }

    /// Success colours the air once, then stays faintly lit.
    private func drawBloom(in context: inout GraphicsContext, _ layout: Layout, e: Double, dark: Bool) {
        let rise = e < 0.7 ? Self.smooth(e / 0.7) : exp(-(e - 0.7) * 1.5)
        let alpha = (dark ? 0.3 : 0.22) * rise + 0.08 * Self.smooth(min(1, e / 1.5))
        let reach = layout.radius * 1.7
        let lime = PairingPalette.lime(dark: dark).0
        context.fill(Path(ellipseIn: CGRect(x: -reach, y: -reach, width: 2 * reach, height: 2 * reach)),
                     with: .radialGradient(Gradient(colors: [lime.opacity(alpha), lime.opacity(0)]),
                                           center: .zero, startRadius: 0, endRadius: reach))
    }

    /// One ring of light leaving the circle as the checkmark lands.
    private func drawRingOfLight(in context: inout GraphicsContext, _ layout: Layout, e: Double, palette: PairingPalette) {
        let q = (e - 0.85) / 1.1
        guard q > 0, q < 1 else { return }
        let eased = 1 - pow(1 - q, 3)
        let radius = layout.radius * (0.95 + 0.75 * eased)
        let color = palette.colors(lime: 1, warm: 0, gray: 0).0
        context.stroke(Path(ellipseIn: CGRect(x: -radius, y: -radius, width: 2 * radius, height: 2 * radius)),
                       with: .color(color.opacity(0.7 * (1 - q))), lineWidth: 3 * (1 - q) + 0.5)
    }

    // MARK: Curves

    private static func clamp(_ x: Double) -> Double { min(1, max(0, x)) }
    private static func smooth(_ x: Double) -> Double { x * x * (3 - 2 * x) }
    /// Arrives with a small overshoot, starting from rest.
    private static func settle(_ x: Double) -> Double { 1 - exp(-7 * x) * (cos(7 * x) + sin(7 * x)) }
    /// Grows quickly past its size and back.
    private static func pop(_ x: Double) -> Double { 1 - exp(-6 * x) * cos(9 * x) }
}

/// Koda Cloud's colours for the squares: its blue, deeper on the QR code's white card (it must
/// read as dark to a camera), lime when it worked, orange for a problem, grey for what's lost.
nonisolated private struct PairingPalette {
    nonisolated struct RGB {
        var r, g, b: Double
        func mixed(_ other: RGB, _ t: Double) -> RGB {
            RGB(r: r + (other.r - r) * t, g: g + (other.g - g) * t, b: b + (other.b - b) * t)
        }
        var color: Color { Color(.sRGB, red: r, green: g, blue: b) }
    }

    let blue: (RGB, RGB)
    let lime: (RGB, RGB)

    static let deep = (RGB(r: 0.11, g: 0.42, b: 0.96), RGB(r: 0.24, g: 0.2, b: 0.74))
    static let bright = (RGB(r: 0.42, g: 0.82, b: 1), RGB(r: 0.3, g: 0.52, b: 1))
    static let warm = (RGB(r: 1, g: 0.66, b: 0.2), RGB(r: 0.97, g: 0.42, b: 0.22))
    static let gray = (RGB(r: 0.56, g: 0.56, b: 0.6), RGB(r: 0.46, g: 0.46, b: 0.5))

    static func limeRGB(dark: Bool) -> (RGB, RGB) {
        // Koda's lime (#9be83f) is too light to read on white, so light mode takes a deeper one.
        dark ? (RGB(r: 0.608, g: 0.91, b: 0.247), RGB(r: 0.4, g: 0.85, b: 0.36))
             : (RGB(r: 0.4, g: 0.72, b: 0.1), RGB(r: 0.18, g: 0.6, b: 0.28))
    }

    static func lime(dark: Bool) -> (Color, Color) {
        let pair = limeRGB(dark: dark)
        return (pair.0.color, pair.1.color)
    }

    init(dark: Bool, deep: Double) {
        let deepness = dark ? deep : 1
        blue = (Self.bright.0.mixed(Self.deep.0, deepness), Self.bright.1.mixed(Self.deep.1, deepness))
        lime = Self.limeRGB(dark: dark)
    }

    func colors(lime l: Double, warm w: Double, gray g: Double) -> (Color, Color) {
        func one(_ k: Int) -> Color {
            let b = k == 0 ? blue.0 : blue.1
            let c = b.mixed(k == 0 ? lime.0 : lime.1, l)
                .mixed(k == 0 ? Self.warm.0 : Self.warm.1, w)
                .mixed(k == 0 ? Self.gray.0 : Self.gray.1, g)
            return c.color
        }
        return (one(0), one(1))
    }
}

/// The shapes the squares make that aren't the QR code.
nonisolated enum PairingGlyphs {
    nonisolated struct Dots {
        /// Dot centres, one unit apart, centred on zero, y downwards.
        var points: [SIMD2<Double>]
        var half: SIMD2<Double>
    }

    /// The digits as a dot matrix sampled from SF Rounded, in two halves like the number is read.
    static func digits(_ text: String) -> Dots {
        let font = roundedFont(size: 24)
        let all = Array("0123456789".utf16)
        var allGlyphs = [CGGlyph](repeating: 0, count: all.count)
        _ = CTFontGetGlyphsForCharacters(font, all, &allGlyphs, all.count)
        var boxes = [CGRect](repeating: .zero, count: all.count)
        _ = CTFontGetBoundingRectsForGlyphs(font, .horizontal, allGlyphs, &boxes, all.count)
        let cell = Int((boxes.map(\.width).max() ?? 14).rounded(.up)) + 1
        let bottom = Int((boxes.map(\.minY).min() ?? 0).rounded(.down))
        let top = Int((boxes.map(\.maxY).max() ?? 17).rounded(.up))

        let characters = Array(text.utf16)
        var glyphs = [CGGlyph](repeating: 0, count: characters.count)
        _ = CTFontGetGlyphsForCharacters(font, characters, &glyphs, characters.count)

        var points: [SIMD2<Double>] = []
        var origin = 0
        let halfway = characters.count / 2
        for (index, glyph) in glyphs.enumerated() {
            if let path = CTFontCreatePathForGlyph(font, glyph, nil) {
                let box = path.boundingBoxOfPath
                // Centred in its cell, so every digit takes the same width.
                let shift = (Double(cell) - box.width) / 2 - box.minX
                for column in 0..<cell {
                    for row in bottom..<top {
                        let sample = CGPoint(x: Double(column) + 0.5 - shift, y: Double(row) + 0.5)
                        if path.contains(sample, using: .winding) {
                            points.append(SIMD2(Double(origin + column) + 0.5, -(Double(row) + 0.5)))
                        }
                    }
                }
            }
            origin += cell + (index == halfway - 1 ? 5 : 1)
        }
        guard !points.isEmpty else { return Dots(points: [], half: SIMD2(1, 1)) }
        let xs = points.map(\.x), ys = points.map(\.y)
        let low = SIMD2(xs.min()!, ys.min()!), high = SIMD2(xs.max()!, ys.max()!)
        let centre = (low + high) / 2
        return Dots(points: points.map { $0 - centre }, half: (high - low) / 2 + 0.5)
    }

    private static func roundedFont(size: CGFloat) -> CTFont {
        #if os(iOS)
        let base = UIFont.systemFont(ofSize: size, weight: .bold)
        let font = base.fontDescriptor.withDesign(.rounded).map { UIFont(descriptor: $0, size: size) } ?? base
        #else
        let base = NSFont.systemFont(ofSize: size, weight: .bold)
        let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
        #endif
        return font as CTFont
    }

    /// A checkmark drawn as one stroke, three squares wide, inside a circle of dots. In units
    /// of the field's radius; `order` runs along the stroke and round the circle from the top.
    fileprivate static func checkmark() -> [PairingField.TargetPoint] {
        var points: [PairingField.TargetPoint] = []
        let corners = [SIMD2(-0.36, 0.02), SIMD2(-0.1, 0.28), SIMD2(0.4, -0.26)]
        let lengths = zip(corners, corners.dropFirst()).map { a, b in ((b - a) * (b - a)).sum().squareRoot() }
        let total = lengths.reduce(0, +)
        var walked = 0.0
        for (k, length) in lengths.enumerated() {
            let a = corners[k], b = corners[k + 1]
            let along = (b - a) / length
            let normal = SIMD2(-along.y, along.x)
            let steps = Int(length / 0.022)
            for step in 0...steps {
                let d = Double(step) / Double(steps) * length
                for lane in [-0.032, 0, 0.032] {
                    points.append(.init(point: a + along * d + normal * lane, order: (walked + d) / total, kind: 0))
                }
            }
            walked += length
        }
        let count = 150
        for k in 0..<count {
            let angle = -Double.pi / 2 + 2 * .pi * Double(k) / Double(count)
            points.append(.init(point: SIMD2(cos(angle), sin(angle)) * 0.95, order: Double(k) / Double(count), kind: 1))
        }
        return points
    }

    /// An exclamation mark, top down.
    fileprivate static func exclamation() -> [PairingField.TargetPoint] {
        var points: [PairingField.TargetPoint] = []
        var y = -0.42
        while y <= 0.1 {
            for x in [-0.04, 0, 0.04] { points.append(.init(point: SIMD2(x, y), order: (y + 0.42) / 0.75, kind: 0)) }
            y += 0.03
        }
        for dx in [-0.04, 0, 0.04] {
            for dy in [-0.04, 0, 0.04] {
                points.append(.init(point: SIMD2(dx, 0.27 + dy), order: 0.95, kind: 0))
            }
        }
        return points
    }
}
