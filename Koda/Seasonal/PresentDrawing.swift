import SwiftUI

/// The present's drawings, plain values only so they render anywhere: red wrapping paper with
/// a print of snowflakes and stars, a gold satin ribbon tied in a bow, a gift tag, and the
/// confetti that flies when it's opened.
enum PresentDrawing {
    static let paper = [Color(red: 0.78, green: 0.13, blue: 0.17), Color(red: 0.55, green: 0.06, blue: 0.11)]
    static let pine = [Color(red: 0.07, green: 0.3, blue: 0.2), Color(red: 0.03, green: 0.17, blue: 0.12)]
    static let satin = [
        Color(red: 0.86, green: 0.62, blue: 0.22), Color(red: 0.99, green: 0.87, blue: 0.55),
        Color(red: 0.88, green: 0.66, blue: 0.27), Color(red: 0.96, green: 0.8, blue: 0.45),
        Color(red: 0.8, green: 0.55, blue: 0.18),
    ]
    static let satinEdge = Color(red: 0.62, green: 0.4, blue: 0.1)
    static let gold = Color(red: 1, green: 0.84, blue: 0.47)
}

/// Wrapping paper: a deep gradient printed with small snowflakes, stars and dots in rows.
struct WrappingPaper: View {
    var colors: [Color] = PresentDrawing.paper
    var print: Color = .white

    var body: some View {
        Canvas { context, size in
            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .linearGradient(Gradient(colors: colors), startPoint: .zero, endPoint: CGPoint(x: size.width, y: size.height)))
            let step: CGFloat = 30
            var flakes = Path(), stars = Path(), dots = Path()
            var row = 0
            var y: CGFloat = 12
            while y < size.height + step {
                var x: CGFloat = row.isMultiple(of: 2) ? 10 : 10 + step / 2
                var column = 0
                while x < size.width + step {
                    switch (row + column) % 3 {
                    case 0: Self.flake(at: CGPoint(x: x, y: y), radius: 5, into: &flakes)
                    case 1: Self.star(at: CGPoint(x: x, y: y), radius: 3.6, into: &stars)
                    default: dots.addEllipse(in: CGRect(x: x - 1.4, y: y - 1.4, width: 2.8, height: 2.8))
                    }
                    x += step
                    column += 1
                }
                y += step * 0.82
                row += 1
            }
            context.stroke(flakes, with: .color(print.opacity(0.22)), style: StrokeStyle(lineWidth: 1.1, lineCap: .round))
            context.fill(stars, with: .color(PresentDrawing.gold.opacity(0.38)))
            context.fill(dots, with: .color(print.opacity(0.18)))
        }
    }

    static func flake(at c: CGPoint, radius r: CGFloat, into path: inout Path) {
        for k in 0..<6 {
            let a = CGFloat(k) * .pi / 3
            let tip = CGPoint(x: c.x + cos(a) * r, y: c.y + sin(a) * r)
            path.move(to: c)
            path.addLine(to: tip)
            let mid = CGPoint(x: c.x + cos(a) * r * 0.55, y: c.y + sin(a) * r * 0.55)
            for side in [-1.0, 1.0] as [CGFloat] {
                let b = a + side * .pi / 4
                path.move(to: mid)
                path.addLine(to: CGPoint(x: mid.x + cos(b) * r * 0.32, y: mid.y + sin(b) * r * 0.32))
            }
        }
    }

    static func star(at c: CGPoint, radius r: CGFloat, into path: inout Path) {
        for k in 0..<10 {
            let a = CGFloat(k) * .pi / 5 - .pi / 2
            let reach = k.isMultiple(of: 2) ? r : r * 0.45
            let p = CGPoint(x: c.x + cos(a) * reach, y: c.y + sin(a) * reach)
            if k == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        path.closeSubpath()
    }
}

/// A band of gold satin, its sheen running along it.
struct SatinRibbon: View {
    var vertical: Bool

    var body: some View {
        let start: UnitPoint = vertical ? .leading : .top, end: UnitPoint = vertical ? .trailing : .bottom
        Rectangle()
            .fill(LinearGradient(colors: PresentDrawing.satin, startPoint: start, endPoint: end))
            .overlay {
                // The stitched edges.
                if vertical {
                    HStack { edge; Spacer(); edge }
                } else {
                    VStack { edge; Spacer(); edge }
                }
            }
            .shadow(color: .black.opacity(0.25), radius: 3, x: vertical ? 1.5 : 0, y: vertical ? 0 : 1.5)
    }

    private var edge: some View {
        Rectangle().fill(PresentDrawing.satinEdge.opacity(0.7)).frame(width: vertical ? 1.2 : nil, height: vertical ? nil : 1.2)
    }
}

/// The bow: two satin loops, their shaded insides, two tails cut in a V, and the knot.
struct PresentBow: View {
    var body: some View {
        Canvas { context, size in
            let c = CGPoint(x: size.width / 2, y: size.height * 0.46)
            let s = min(size.width / 96, size.height / 70)
            func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: c.x + x * s, y: c.y + y * s) }
            let satin = Gradient(colors: [PresentDrawing.satin[1], PresentDrawing.satin[0], PresentDrawing.satin[3]])
            let shade = PresentDrawing.satinEdge.opacity(0.55)
            // Tails first, under the loops.
            for side in [-1.0, 1.0] as [CGFloat] {
                var tail = Path()
                tail.move(to: p(side * 4, 2))
                tail.addCurve(to: p(side * 26, 34), control1: p(side * 10, 12), control2: p(side * 18, 24))
                tail.addLine(to: p(side * 18, 31))
                tail.addLine(to: p(side * 14, 38))
                tail.addCurve(to: p(-side * 2, 4), control1: p(side * 8, 26), control2: p(side * 2, 14))
                tail.closeSubpath()
                context.fill(tail, with: .linearGradient(satin, startPoint: p(side * 2, 0), endPoint: p(side * 24, 36)))
                context.stroke(tail, with: .color(shade), lineWidth: 0.6)
            }
            for side in [-1.0, 1.0] as [CGFloat] {
                var loop = Path()
                loop.move(to: p(0, 0))
                loop.addCurve(to: p(side * 44, -14), control1: p(side * 10, -30), control2: p(side * 40, -34))
                loop.addCurve(to: p(0, 0), control1: p(side * 48, 4), control2: p(side * 16, 10))
                context.fill(loop, with: .linearGradient(satin, startPoint: p(0, -24), endPoint: p(side * 40, 8)))
                context.stroke(loop, with: .color(shade), lineWidth: 0.7)
                var inside = Path()
                inside.move(to: p(side * 6, -2))
                inside.addCurve(to: p(side * 34, -12), control1: p(side * 12, -20), control2: p(side * 30, -22))
                inside.addCurve(to: p(side * 6, -2), control1: p(side * 34, -4), control2: p(side * 16, 2))
                context.fill(inside, with: .color(PresentDrawing.satinEdge.opacity(0.45)))
                // A highlight along the top of each loop.
                var sheen = Path()
                sheen.move(to: p(side * 8, -12))
                sheen.addCurve(to: p(side * 36, -22), control1: p(side * 14, -24), control2: p(side * 28, -28))
                context.stroke(sheen, with: .color(.white.opacity(0.55)), style: StrokeStyle(lineWidth: 1.6 * s, lineCap: .round))
            }
            let knot = Path(roundedRect: CGRect(x: c.x - 8 * s, y: c.y - 8 * s, width: 16 * s, height: 15 * s), cornerRadius: 5 * s)
            context.fill(knot, with: .linearGradient(satin, startPoint: p(0, -8), endPoint: p(0, 8)))
            context.stroke(knot, with: .color(shade), lineWidth: 0.7)
            context.fill(Path(ellipseIn: CGRect(x: c.x - 4.5 * s, y: c.y - 6 * s, width: 6 * s, height: 3 * s)), with: .color(.white.opacity(0.5)))
        }
        .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
    }
}

/// A cream gift tag on a string.
struct GiftTag: View {
    var to: String
    var from: String

    var body: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(to)
                .font(.system(.subheadline, design: .serif).italic().weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
            Text(from)
                .font(.system(.caption2, design: .serif).italic())
                .opacity(0.75)
        }
        .foregroundStyle(Color(red: 0.32, green: 0.1, blue: 0.1))
        .padding(.leading, 18)
        .padding(.trailing, 10)
        .padding(.vertical, 6)
        .background {
            TagShape()
                .fill(Color(red: 0.98, green: 0.95, blue: 0.87))
                .overlay(alignment: .leading) {
                    Circle().fill(Color(red: 0.78, green: 0.7, blue: 0.55)).frame(width: 5, height: 5).padding(.leading, 6)
                }
                .shadow(color: .black.opacity(0.28), radius: 3, y: 2)
        }
        .frame(maxWidth: 140)
    }
}

/// A luggage-tag shape: square on the right, its left corners cut.
nonisolated struct TagShape: Shape {
    func path(in rect: CGRect) -> Path {
        let cut = min(rect.height * 0.32, 10)
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + cut, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - 3, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + 3), control: CGPoint(x: rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - 3))
        path.addQuadCurve(to: CGPoint(x: rect.maxX - 3, y: rect.maxY), control: CGPoint(x: rect.maxX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX + cut, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY - cut))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + cut))
        path.closeSubpath()
        return path
    }
}

/// One half of the paper as it tears open: a jagged edge down the middle.
nonisolated struct TornHalf: Shape {
    var isLeft: Bool
    /// Where the tear runs, as a share of the width.
    var at: CGFloat = 0.5

    func path(in rect: CGRect) -> Path {
        let x0 = rect.minX + rect.width * at
        var path = Path()
        path.move(to: CGPoint(x: isLeft ? rect.minX : rect.maxX, y: rect.minY))
        path.addLine(to: CGPoint(x: x0 + (isLeft ? 1 : 0), y: rect.minY))
        let teeth = 14
        for index in 1...teeth {
            let y = rect.minY + rect.height * CGFloat(index) / CGFloat(teeth)
            let jag: CGFloat = index.isMultiple(of: 2) ? 0 : (index % 4 == 1 ? 7 : -6)
            // The left half reaches a point past the tear, so the closed paper shows no seam.
            path.addLine(to: CGPoint(x: x0 + jag + (isLeft ? 1 : 0), y: y))
        }
        path.addLine(to: CGPoint(x: isLeft ? rect.minX : rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

/// Paper and ribbon confetti bursting up from a point and falling, drawn over `duration`.
struct ConfettiBurst: View {
    var start: Date
    var origin: UnitPoint
    var duration: TimeInterval = 2

    private struct Piece {
        var angle: CGFloat, speed: CGFloat, spin: CGFloat, size: CGSize, color: Color, round: Bool
    }

    private static let pieces: [Piece] = {
        var random = SystemRandomNumberGenerator()
        let colors: [Color] = [Color(red: 0.95, green: 0.2, blue: 0.22), Color(red: 0.2, green: 0.75, blue: 0.4),
                               PresentDrawing.gold, .white, Color(red: 0.6, green: 0.9, blue: 0.3)]
        return (0..<72).map { index in
            Piece(angle: -.pi / 2 + CGFloat.random(in: -1.15...1.15, using: &random),
                  speed: CGFloat.random(in: 200...460, using: &random),
                  spin: CGFloat.random(in: -9...9, using: &random),
                  size: CGSize(width: CGFloat.random(in: 3.5...6, using: &random), height: CGFloat.random(in: 6...10, using: &random)),
                  color: colors[index % colors.count],
                  round: index % 5 == 0)
        }
    }()

    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let t = CGFloat(timeline.date.timeIntervalSince(start))
                guard t >= 0, t < duration else { return }
                let o = CGPoint(x: size.width * origin.x, y: size.height * origin.y)
                let fade = Double(max(0, min(1, (CGFloat(duration) - t) / 0.6)))
                for piece in Self.pieces {
                    // Thrown up, slowed by the air, then falling.
                    let drag = (1 - exp(-t * 2.4)) / 2.4
                    let x = o.x + cos(piece.angle) * piece.speed * drag
                    let y = o.y + sin(piece.angle) * piece.speed * drag + 260 * t * t
                    var bit = context
                    bit.opacity = fade
                    bit.translateBy(x: x, y: y)
                    bit.rotate(by: .radians(Double(piece.spin * t)))
                    // Flipping as it falls.
                    bit.scaleBy(x: abs(cos(piece.spin * t * 0.7)) * 0.8 + 0.2, y: 1)
                    let rect = CGRect(x: -piece.size.width / 2, y: -piece.size.height / 2, width: piece.size.width, height: piece.size.height)
                    bit.fill(piece.round ? Path(ellipseIn: rect.insetBy(dx: 0, dy: 1.5)) : Path(rect), with: .color(piece.color))
                }
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The wrapped present as a card: the paper (which tears in two as it opens), the ribbon
/// crossing it, the bow where they cross, the tag hanging below, and the words on the paper.
/// Each part leaves on its own flag, so the opening can take them away one after another.
struct PresentFace: View {
    var title: String
    var caption: String
    var tagTo: String
    var tagFrom = "From Koda"
    var bowGone = false
    var ribbonsGone = false
    var paperOpen = false

    /// Where the ribbons cross, as a share of the card.
    static let knot = UnitPoint(x: 0.76, y: 0.3)

    var body: some View {
        GeometryReader { geometry in
            let w = geometry.size.width, h = geometry.size.height
            let knot = CGPoint(x: w * Self.knot.x, y: h * Self.knot.y)
            ZStack(alignment: .topLeading) {
                half(left: true, width: w, height: h)
                half(left: false, width: w, height: h)
                words(width: w, height: h)
                SatinRibbon(vertical: true)
                    .frame(width: 24, height: h)
                    .offset(x: knot.x - 12, y: ribbonsGone ? -h - 30 : 0)
                    .opacity(ribbonsGone ? 0 : 1)
                SatinRibbon(vertical: false)
                    .frame(width: w, height: 22)
                    .offset(x: ribbonsGone ? w + 30 : 0, y: knot.y - 11)
                    .opacity(ribbonsGone ? 0 : 1)
                GiftTag(to: tagTo, from: tagFrom)
                    .rotationEffect(.degrees(-7), anchor: .leading)
                    .fixedSize()
                    .offset(x: knot.x - 34, y: knot.y + 40)
                    .opacity(ribbonsGone ? 0 : 1)
                    .offset(y: ribbonsGone ? 40 : 0)
                PresentBow()
                    .frame(width: 108, height: 78)
                    .position(x: knot.x, y: knot.y)
                    .scaleEffect(bowGone ? 1.5 : 1, anchor: Self.knot)
                    .opacity(bowGone ? 0 : 1)
            }
        }
    }

    private func half(left: Bool, width w: CGFloat, height h: CGFloat) -> some View {
        WrappingPaper()
            .frame(width: w, height: h)
            .clipShape(TornHalf(isLeft: left, at: 0.5))
            .modifier(Tearing(left: left, open: paperOpen, width: w))
    }

    /// The words, carried off with the left half of the paper.
    private func words(width w: CGFloat, height h: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title)
                .font(.scaled(.title2).bold())
                .foregroundStyle(.white)
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            Text(caption)
                .font(.scaled(.subheadline))
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(2)
                .minimumScaleFactor(0.85)
        }
        .shadow(color: .black.opacity(0.3), radius: 2, y: 1)
        .frame(width: w * Self.knot.x - 44, alignment: .leading)
        .padding(20)
        .frame(width: w, height: h, alignment: .bottomLeading)
        .modifier(Tearing(left: true, open: paperOpen, width: w))
    }
}

/// A half of the paper pulled away to its side as the present opens.
private struct Tearing: ViewModifier {
    var left: Bool
    var open: Bool
    var width: CGFloat

    func body(content: Content) -> some View {
        content
            .rotationEffect(.degrees(open ? (left ? -10 : 10) : 0), anchor: left ? .bottomLeading : .bottomTrailing)
            .offset(x: open ? (left ? -width * 0.7 : width * 0.7) : 0, y: open ? 24 : 0)
            .opacity(open ? 0 : 1)
    }
}
