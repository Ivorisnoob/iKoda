import KodaCore
import SwiftUI

/// How snow looks. Three kinds of flake at three depths: far specks, soft near flakes with a
/// glow, and large six-armed crystals that turn and tumble. Drifts are rounded mounds, white
/// on top and cool in their shade, with a contact shadow on the card and the odd glint of
/// light. On a light page every piece gets a faint cool edge, or white on white would vanish.
///
/// Everything of a kind is gathered into one path per look and drawn once: a phone draws a
/// couple of hundred flakes thirty times a second.
struct SnowPainter {
    var isDark: Bool

    /// Snow's shaded side, and the edge that keeps it visible on white.
    static let shade = Color(red: 0.80, green: 0.86, blue: 0.95)
    static let edge = Color(red: 0.36, green: 0.45, blue: 0.62)

    func draw(_ field: SnowField, in context: inout GraphicsContext) {
        drawFar(field.flakes.filter { $0.depth < SnowField.settlingDepth && !$0.isClump }, in: &context)
        drawDrifts(field.drifts, time: field.time, in: &context)
        drawNear(field.flakes.filter { ($0.depth >= SnowField.settlingDepth || $0.isClump) && !$0.isCrystal }, in: &context)
        drawCrystals(field.flakes.filter(\.isCrystal), in: &context)
    }

    private static func addCircle(_ path: inout Path, _ center: CGPoint, _ radius: CGFloat) {
        path.addEllipse(in: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    // MARK: Flakes

    /// Far flakes, small and soft, in three brightnesses by depth.
    private func drawFar(_ flakes: [SnowField.Flake], in context: inout GraphicsContext) {
        var cores = [Path(), Path(), Path()]
        var halos = [Path(), Path(), Path()]
        for flake in flakes {
            let bucket = min(2, Int(flake.depth / SnowField.settlingDepth * 3))
            Self.addCircle(&cores[bucket], flake.position, flake.radius)
            // A glow on a dark page; on a light one a soft shadow just under it, as white on
            // white only shows by its shade.
            if isDark {
                Self.addCircle(&halos[bucket], flake.position, flake.radius + 1.4)
            } else {
                Self.addCircle(&halos[bucket], CGPoint(x: flake.position.x, y: flake.position.y + 0.7), flake.radius + 0.35)
            }
        }
        for bucket in 0..<3 {
            let opacity = 0.42 + 0.2 * Double(bucket)
            context.fill(halos[bucket], with: .color(isDark ? .white.opacity(opacity * 0.22) : Self.edge.opacity(opacity * 0.55)))
            context.fill(cores[bucket], with: .color(.white.opacity(opacity)))
        }
    }

    /// Near flakes and clumps: a soft glow, a bright core.
    private func drawNear(_ flakes: [SnowField.Flake], in context: inout GraphicsContext) {
        var outer = Path(), inner = Path(), halo = Path(), core = Path()
        for flake in flakes {
            let r = flake.radius
            if !flake.isClump {
                Self.addCircle(&outer, flake.position, r * 2.3)
                Self.addCircle(&inner, flake.position, r * 1.5)
            }
            if isDark {
                Self.addCircle(&halo, flake.position, r + 0.9)
            } else {
                Self.addCircle(&halo, CGPoint(x: flake.position.x, y: flake.position.y + 0.8), r + 0.4)
            }
            Self.addCircle(&core, flake.position, r)
        }
        context.fill(outer, with: .color(.white.opacity(isDark ? 0.07 : 0.05)))
        context.fill(inner, with: .color(.white.opacity(isDark ? 0.13 : 0.1)))
        context.fill(halo, with: .color(isDark ? .white.opacity(0.25) : Self.edge.opacity(0.42)))
        context.fill(core, with: .color(.white.opacity(0.96)))
    }

    /// The large flakes as crystals: six arms with side branches, foreshortened as they tumble.
    private func drawCrystals(_ flakes: [SnowField.Flake], in context: inout GraphicsContext) {
        guard !flakes.isEmpty else { return }
        var arms = Path(), hubs = Path(), glow = Path()
        var widths: CGFloat = 0
        for flake in flakes {
            Self.crystal(flake, into: &arms, hubs: &hubs)
            Self.addCircle(&glow, flake.position, flake.radius * 1.35)
            widths += max(0.9, flake.radius * 0.15)
        }
        let width = widths / CGFloat(flakes.count)
        context.fill(glow, with: .color(.white.opacity(isDark ? 0.09 : 0.06)))
        let round = StrokeStyle(lineWidth: width + (isDark ? 2.2 : 0.9), lineCap: .round, lineJoin: .round)
        var shadow = context
        if !isDark { shadow.translateBy(x: 0, y: 0.7) }
        shadow.stroke(arms, with: .color(isDark ? .white.opacity(0.2) : Self.edge.opacity(0.4)), style: round)
        context.stroke(arms, with: .color(.white.opacity(0.97)), style: StrokeStyle(lineWidth: width, lineCap: .round, lineJoin: .round))
        context.fill(hubs, with: .color(.white))
    }

    static func crystal(_ flake: SnowField.Flake, into arms: inout Path, hubs: inout Path) {
        let c = flake.position, r = flake.radius
        // Tumbling squashes the crystal along one axis, which turns with it.
        let squash: CGFloat = 0.3 + 0.7 * abs(cos(flake.tumble))
        let cosT: CGFloat = cos(flake.spin), sinT: CGFloat = sin(flake.spin)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let sy: CGFloat = y * squash
            let px: CGFloat = x * cosT - sy * sinT
            let py: CGFloat = x * sinT + sy * cosT
            return CGPoint(x: c.x + px, y: c.y + py)
        }
        // Branch places along an arm (share of its length) and their length, per shape.
        let branches: [(at: CGFloat, length: CGFloat)] = switch flake.variant {
        case 0: [(0.42, 0.34), (0.7, 0.22)]
        case 1: [(0.55, 0.3)]
        default: [(0.32, 0.26), (0.55, 0.24), (0.76, 0.16)]
        }
        for k in 0..<6 {
            let a = CGFloat(k) * .pi / 3
            let dx = cos(a), dy = sin(a)
            arms.move(to: point(0, 0))
            arms.addLine(to: point(dx * r, dy * r))
            for branch in branches {
                let bx = dx * r * branch.at, by = dy * r * branch.at
                for side in [-1.0, 1.0] as [CGFloat] {
                    let b = a + side * .pi / 3
                    arms.move(to: point(bx, by))
                    arms.addLine(to: point(bx + cos(b) * r * branch.length, by + sin(b) * r * branch.length))
                }
            }
        }
        if flake.variant == 1 {
            // A small hexagonal plate at the centre.
            let plate = r * 0.26
            for k in 0...6 {
                let a = CGFloat(k) * .pi / 3 + .pi / 6
                let p = point(cos(a) * plate, sin(a) * plate)
                if k == 0 { arms.move(to: p) } else { arms.addLine(to: p) }
            }
        }
        addCircle(&hubs, c, max(0.8, r * 0.12))
    }

    // MARK: Drifts

    private func drawDrifts(_ drifts: [SnowField.Drift], time: TimeInterval, in context: inout GraphicsContext) {
        for drift in drifts {
            guard let shape = Self.shape(for: drift) else { continue }
            var layer = context
            layer.opacity = Double(drift.presence)
            let base = drift.frame.minY
            let top = base - max(drift.deepest, 1)
            // A contact shadow where the snow sits on the card.
            layer.fill(shape.body.offsetBy(dx: 0, dy: 1.1), with: .color(Color(red: 0.05, green: 0.08, blue: 0.2).opacity(isDark ? 0.45 : 0.2)))
            layer.fill(shape.body, with: .linearGradient(Gradient(stops: [
                .init(color: .white, location: 0),
                .init(color: Color(white: 0.985), location: 0.35),
                .init(color: Self.shade, location: 1),
            ]), startPoint: CGPoint(x: 0, y: top), endPoint: CGPoint(x: 0, y: base + 0.5)))
            if !isDark {
                layer.stroke(shape.top, with: .color(Self.edge.opacity(0.38)), style: StrokeStyle(lineWidth: 0.7, lineCap: .round))
            }
            // The light catching the top of the snow.
            layer.stroke(shape.top.offsetBy(dx: 0, dy: 0.7), with: .color(.white), style: StrokeStyle(lineWidth: 1, lineCap: .round))
            drawGlints(on: drift, time: time, in: &layer)
        }
    }

    /// A few points on a deep enough drift catch the light now and then, as snow glitters.
    private func drawGlints(on drift: SnowField.Drift, time: TimeInterval, in context: inout GraphicsContext) {
        let surface = drift.surface
        guard surface.count > 4 else { return }
        var sparks = Path(), cores = Path()
        for index in stride(from: 2, to: surface.count - 2, by: 1) {
            // Fixed places per drift, so a glint comes back where it was.
            var hash = UInt64(truncatingIfNeeded: drift.id &* 7919 &+ index &* 104_729)
            hash = (hash ^ (hash >> 13)) &* 0x5bd1e995
            guard hash % (isDark ? 11 : 17) == 0 else { continue }
            let point = surface[index]
            let depth = drift.frame.minY - point.y
            guard depth > 2.5 else { continue }
            let rate = 0.7 + Double(hash % 7) * 0.13
            let phase = Double(hash % 97) / 97 * 2 * .pi
            let pulse = pow(max(0, sin(time * rate + phase)), 12)
            guard pulse > 0.05 else { continue }
            let at = CGPoint(x: point.x, y: point.y + 1.2)
            let arm = 1 + 2.6 * CGFloat(pulse)
            sparks.move(to: CGPoint(x: at.x - arm, y: at.y)); sparks.addLine(to: CGPoint(x: at.x + arm, y: at.y))
            sparks.move(to: CGPoint(x: at.x, y: at.y - arm)); sparks.addLine(to: CGPoint(x: at.x, y: at.y + arm))
            Self.addCircle(&cores, at, 0.6 + 0.5 * CGFloat(pulse))
        }
        guard !sparks.isEmpty else { return }
        let tint = isDark ? Color.white : Color(red: 0.55, green: 0.7, blue: 1)
        context.stroke(sparks, with: .color(tint.opacity(isDark ? 0.9 : 0.6)), style: StrokeStyle(lineWidth: 0.6, lineCap: .round))
        context.fill(cores, with: .color(.white))
    }

    private static func addSpline(through run: [CGPoint], to path: inout Path) {
        for i in 0..<(run.count - 1) {
            let p0 = run[max(i - 1, 0)], p1 = run[i], p2 = run[i + 1], p3 = run[min(i + 2, run.count - 1)]
            path.addCurve(to: p2,
                          control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                          control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6))
        }
    }

    /// The snow on one ledge as a closed shape and its top line alone, smoothed through its
    /// points (Catmull-Rom), only where it has built up, so a bare ledge draws nothing.
    static func shape(for drift: SnowField.Drift) -> (body: Path, top: Path)? {
        let points = drift.surface
        guard points.count > 2 else { return nil }
        let base = drift.frame.minY + 0.6
        let raised = points.map { drift.frame.minY - $0.y > 0.15 }
        var body = Path(), top = Path()
        var index = 0
        while index < points.count {
            guard raised[index] else { index += 1; continue }
            let first = max(index - 1, 0)
            var last = index
            while last + 1 < points.count, raised[last + 1] { last += 1 }
            last = min(last + 1, points.count - 1)
            let run = Array(points[first...last])
            top.move(to: run[0])
            addSpline(through: run, to: &top)
            body.move(to: CGPoint(x: run[0].x, y: base))
            body.addLine(to: run[0])
            addSpline(through: run, to: &body)
            body.addLine(to: CGPoint(x: run[run.count - 1].x, y: base))
            body.closeSubpath()
            index = last + 1
        }
        return body.isEmpty ? nil : (body, top)
    }
}
