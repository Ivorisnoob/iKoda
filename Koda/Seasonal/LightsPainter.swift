import KodaCore
import SwiftUI

/// How the holiday lights look: glass bulbs on a dark green wire, each with its socket, a
/// lit core, a highlight and a glow in its colour. Two arrangements: a garland in swags across
/// the top of Home, and a row standing along the top edge of the player bar, as lights along
/// a roof.
struct LightsPainter {
    var isDark: Bool
    var time: TimeInterval
    var pattern: LightShow.Pattern
    var colors: [Color]
    /// Bulb size: the garland on Home draws them a little larger than the bar's.
    var scale: CGFloat = 1

    static let wire = Color(red: 0.11, green: 0.24, blue: 0.15)
    static let socket = Color(red: 0.13, green: 0.3, blue: 0.18)
    static let bow = Color(red: 0.78, green: 0.12, blue: 0.16)

    /// The classic set: red, green, amber, blue and a warm white.
    static let classic: [Color] = [
        Color(red: 1, green: 0.22, blue: 0.2),
        Color(red: 0.25, green: 0.88, blue: 0.4),
        Color(red: 1, green: 0.72, blue: 0.18),
        Color(red: 0.3, green: 0.58, blue: 1),
        Color(red: 1, green: 0.9, blue: 0.7),
    ]

    // MARK: Garland

    /// Swags hung from hooks about every 120 points, a bow on each hook, four bulbs a swag.
    func drawGarland(in size: CGSize, context: inout GraphicsContext) {
        let spans = max(2, Int((size.width / 120).rounded()))
        let top: CGFloat = 5, sag: CGFloat = min(16, size.height * 0.36)
        let span = size.width / CGFloat(spans)
        var wire = Path()
        var bulbs: [(CGPoint, CGFloat)] = []
        for index in 0..<spans {
            let x0 = CGFloat(index) * span
            func point(_ u: CGFloat) -> CGPoint { CGPoint(x: x0 + u * span, y: top + sag * 4 * u * (1 - u)) }
            wire.move(to: point(0))
            for step in 1...24 { wire.addLine(to: point(CGFloat(step) / 24)) }
            for u in [0.17, 0.39, 0.61, 0.83] as [CGFloat] {
                let slope = sag * 4 * (1 - 2 * u) / span
                // Hanging, but pulled a little along the wire's lean.
                bulbs.append((point(u), atan(slope) * 0.6))
            }
        }
        drawWire(wire, in: &context)
        for (index, bulb) in bulbs.enumerated() {
            drawBulb(index, at: bulb.0, angle: bulb.1, in: &context)
        }
        for index in 1..<spans {
            drawBow(at: CGPoint(x: CGFloat(index) * span, y: top + 1), in: &context)
        }
    }

    // MARK: Roofline

    /// Bulbs standing along the top edge of a bar, inside its rounded ends.
    func drawRoofline(along frame: CGRect, inset: CGFloat, firstBulb: Int, in context: inout GraphicsContext) {
        let start = frame.minX + inset, end = frame.maxX - inset
        guard end - start > 40 else { return }
        let y = frame.minY + 0.5
        var wire = Path()
        wire.move(to: CGPoint(x: start - 6, y: y))
        wire.addLine(to: CGPoint(x: end + 6, y: y))
        drawWire(wire, in: &context)
        let count = max(2, Int((end - start) / 24))
        let gap = (end - start) / CGFloat(count - 1)
        for index in 0..<count {
            // Standing up, each leaning a little its own way, as clips on a gutter hold them.
            let lean = CGFloat(((index * 7) % 5) - 2) * 0.07
            drawBulb(firstBulb + index, at: CGPoint(x: start + CGFloat(index) * gap, y: y), angle: .pi + lean, in: &context)
        }
    }

    // MARK: Pieces

    private func drawWire(_ wire: Path, in context: inout GraphicsContext) {
        context.stroke(wire, with: .color(Self.wire), style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
        context.stroke(wire.offsetBy(dx: 0, dy: -0.45), with: .color(.white.opacity(isDark ? 0.14 : 0.22)),
                       style: StrokeStyle(lineWidth: 0.5, lineCap: .round, lineJoin: .round))
    }

    /// One bulb hanging from `point` along `angle` (0 hangs straight down).
    private func drawBulb(_ index: Int, at point: CGPoint, angle: CGFloat, in context: inout GraphicsContext) {
        let color = colors.isEmpty ? Self.classic[index % Self.classic.count] : colors[index % colors.count]
        let level = LightShow.brightness(of: index, at: time, pattern: pattern)
        let lit = CGFloat(level)
        // Where the glass is, for the glow, which doesn't turn with it.
        let centre = CGPoint(x: point.x - sin(angle) * 9 * scale, y: point.y + cos(angle) * 9 * scale)
        let glow = (6 + 13 * lit) * scale
        context.fill(Path(ellipseIn: CGRect(x: centre.x - glow, y: centre.y - glow, width: glow * 2, height: glow * 2)),
                     with: .radialGradient(Gradient(colors: [color.opacity((isDark ? 0.55 : 0.4) * level), color.opacity(0)]),
                                           center: centre, startRadius: 1, endRadius: glow))
        var bulb = context
        bulb.translateBy(x: point.x, y: point.y)
        bulb.rotate(by: .radians(angle))
        bulb.scaleBy(x: scale, y: scale)
        // The socket, then the glass below it: a rounded drop, its tip away from the wire.
        let socket = Path(roundedRect: CGRect(x: -2, y: 0.5, width: 4, height: 4.6), cornerRadius: 1.1)
        bulb.fill(socket, with: .color(Self.socket))
        bulb.fill(Path(CGRect(x: -2, y: 1.6, width: 4, height: 0.7)), with: .color(.white.opacity(0.18)))
        var glass = Path()
        glass.move(to: CGPoint(x: -2.2, y: 4.8))
        glass.addCurve(to: CGPoint(x: 0, y: 14.6), control1: CGPoint(x: -4.6, y: 7.4), control2: CGPoint(x: -3.6, y: 12.6))
        glass.addCurve(to: CGPoint(x: 2.2, y: 4.8), control1: CGPoint(x: 3.6, y: 12.6), control2: CGPoint(x: 4.6, y: 7.4))
        glass.closeSubpath()
        // Coloured glass, darker when the bulb is low, with white light at its heart.
        let dim = 0.42 + 0.58 * level
        bulb.fill(glass, with: .color(Color(white: 0.08)))
        bulb.fill(glass, with: .radialGradient(Gradient(colors: [color.opacity(dim), color.opacity(dim * 0.78)]),
                                               center: CGPoint(x: 0, y: 9.4), startRadius: 0.5, endRadius: 5.4))
        bulb.fill(Path(ellipseIn: CGRect(x: -2.6, y: 6.2, width: 5.2, height: 6.4)),
                  with: .radialGradient(Gradient(colors: [.white.opacity(0.8 * level), .white.opacity(0)]),
                                        center: CGPoint(x: 0, y: 9.6), startRadius: 0, endRadius: 3.2))
        bulb.fill(Path(ellipseIn: CGRect(x: -2.4, y: 6.4, width: 1.2, height: 3.2)), with: .color(.white.opacity(0.7)))
    }

    /// A small red bow where the garland is hooked up.
    private func drawBow(at point: CGPoint, in context: inout GraphicsContext) {
        var bow = context
        bow.translateBy(x: point.x, y: point.y)
        var loops = Path()
        loops.addEllipse(in: CGRect(x: -8.5, y: -3.6, width: 8, height: 6.4))
        loops.addEllipse(in: CGRect(x: 0.5, y: -3.6, width: 8, height: 6.4))
        var tails = Path()
        tails.move(to: CGPoint(x: -1, y: 1)); tails.addLine(to: CGPoint(x: -4.4, y: 9)); tails.addLine(to: CGPoint(x: -2.2, y: 8.2)); tails.addLine(to: CGPoint(x: -0.4, y: 9.4)); tails.closeSubpath()
        tails.move(to: CGPoint(x: 1, y: 1)); tails.addLine(to: CGPoint(x: 4.4, y: 9)); tails.addLine(to: CGPoint(x: 2.2, y: 8.2)); tails.addLine(to: CGPoint(x: 0.4, y: 9.4)); tails.closeSubpath()
        let deep = Color(red: 0.52, green: 0.05, blue: 0.1)
        bow.fill(tails, with: .color(deep))
        bow.fill(loops, with: .linearGradient(Gradient(colors: [Self.bow, deep]), startPoint: CGPoint(x: 0, y: -4), endPoint: CGPoint(x: 0, y: 3)))
        bow.fill(Path(ellipseIn: CGRect(x: -6.4, y: -2.2, width: 3.4, height: 1.6)), with: .color(.white.opacity(0.3)))
        bow.fill(Path(ellipseIn: CGRect(x: 2.8, y: -2.2, width: 3.4, height: 1.6)), with: .color(.white.opacity(0.3)))
        bow.fill(Path(roundedRect: CGRect(x: -2.2, y: -2.6, width: 4.4, height: 5), cornerRadius: 1.6), with: .color(Self.bow))
    }
}
