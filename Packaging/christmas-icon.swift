// Draws the layers of Koda/AppIconChristmas.icon (Santa hat, snow caps, holly, snowflakes) over the
// app icon's own shapes, as SVGs. Run: swiftc -O christmas-icon.swift -o /tmp/ci && /tmp/ci Koda/AppIconChristmas.icon
// (writes Assets/; icon.json is kept by hand).

import Foundation
import CoreGraphics

// Parses the M/C/L/Z paths the Koda icon's SVGs use.
func parse(_ d: String) -> CGPath {
    let p = CGMutablePath()
    var tokens: [String] = []
    var cur = ""
    for ch in d {
        if ch.isLetter { if !cur.isEmpty { tokens.append(cur); cur = "" }; tokens.append(String(ch)) }
        else if ch == " " || ch == "," { if !cur.isEmpty { tokens.append(cur); cur = "" } }
        else if ch == "-" && !cur.isEmpty && !cur.hasSuffix("e") { tokens.append(cur); cur = "-" }
        else { cur.append(ch) }
    }
    if !cur.isEmpty { tokens.append(cur) }
    var i = 0; var cmd = ""
    func n() -> CGFloat { defer { i += 1 }; return CGFloat(Double(tokens[i])!) }
    while i < tokens.count {
        if tokens[i].first!.isLetter { cmd = tokens[i]; i += 1 }
        switch cmd {
        case "M": p.move(to: CGPoint(x: n(), y: n())); cmd = "L"
        case "L": p.addLine(to: CGPoint(x: n(), y: n()))
        case "C": let a = CGPoint(x: n(), y: n()), b = CGPoint(x: n(), y: n()), c = CGPoint(x: n(), y: n()); p.addCurve(to: c, control1: a, control2: b)
        case "Z": p.closeSubpath()
        default: fatalError(cmd)
        }
    }
    return p
}

func svgD(_ path: CGPath) -> String {
    var s = ""
    func f(_ v: CGFloat) -> String { String(format: "%.2f", Double(v)) }
    path.applyWithBlock { e in
        let pts = e.pointee.points
        switch e.pointee.type {
        case .moveToPoint: s += "M\(f(pts[0].x)) \(f(pts[0].y))"
        case .addLineToPoint: s += "L\(f(pts[0].x)) \(f(pts[0].y))"
        case .addQuadCurveToPoint: s += "Q\(f(pts[0].x)) \(f(pts[0].y)) \(f(pts[1].x)) \(f(pts[1].y))"
        case .addCurveToPoint: s += "C\(f(pts[0].x)) \(f(pts[0].y)) \(f(pts[1].x)) \(f(pts[1].y)) \(f(pts[2].x)) \(f(pts[2].y))"
        case .closeSubpath: s += "Z"
        @unknown default: break
        }
    }
    return s
}

func svg(_ parts: [(CGPath, String)]) -> String {
    var s = "<svg width=\"570\" height=\"570\" viewBox=\"0 0 570 570\" fill=\"none\" xmlns=\"http://www.w3.org/2000/svg\">\n"
    for (p, c) in parts { s += "<path d=\"\(svgD(p))\" fill=\"\(c)\"/>\n" }
    return s + "</svg>\n"
}

let navy = parse("M422 154C417.5 115.5 395 107.5 353 121.5C304.968 137.51 292 137.016 224.5 145C178 150.5 85 160 94 210.5C103 261 145 286.5 160 337.5C175 388.5 168.5 419.368 209 462C266 522 289 499.5 311.5 481.5C334 463.5 340.5 448.321 414.5 440.5C476 434 490.5 385 427.5 311C385.426 261.58 426.5 192.5 422 154Z")
let indigo = parse("M343.559 124.542C357.026 129.265 371.265 135.595 419.585 138.972C420.552 139.204 479.373 143.428 496.104 199.887C514.447 261.79 461.031 273.013 479.648 366.72C481.858 377.844 499.581 430.953 454.744 467.922C416.47 499.482 367.726 478.804 329.106 472.395C291.546 467.805 277.784 470.673 231.983 483.285C211.896 487.881 160.059 504.465 111.158 467.907C36.7703 412.297 86.9926 316.965 93.0899 305.392C104.336 284.047 104.87 284.604 115.071 263.001C133.846 219.297 132.191 218.794 139.406 160.98C140.723 155.342 146.367 98.6584 202.98 78.9548C258.414 59.6624 291.269 103.647 343.559 124.542Z")

// The blob's top edge, sampled: for each x the first y inside it.
func topEdge(_ shape: CGPath, step: CGFloat = 1) -> [(CGFloat, CGFloat)] {
    let box = shape.boundingBoxOfPath
    var out: [(CGFloat, CGFloat)] = []
    var x = box.minX
    while x <= box.maxX {
        var y = box.minY
        while y < box.maxY, !shape.contains(CGPoint(x: x, y: y)) { y += 0.5 }
        if y < box.maxY { out.append((x, y)) }
        x += step
    }
    return out
}

// Snow lying on a blob: everything of the blob above its top edge lowered by a thickness with
// rounded drips hanging from it.
func cap(on shape: CGPath, thickness: CGFloat, drips: [(x: CGFloat, depth: CGFloat, width: CGFloat)]) -> CGPath {
    let edge = topEdge(shape)
    let box = shape.boundingBoxOfPath
    let cutter = CGMutablePath()
    cutter.move(to: CGPoint(x: box.minX - 20, y: box.minY - 40))
    // Smooth the edge a little so the lower line of snow is soft.
    for (i, (x, y)) in edge.enumerated() {
        let window = edge[max(0, i - 6)...min(edge.count - 1, i + 6)]
        let smooth = window.map(\.1).reduce(0, +) / CGFloat(window.count)
        var t = thickness
        for d in drips { let o = (x - d.x) / d.width; t += d.depth * exp(-o * o * o * o) }
        cutter.addLine(to: CGPoint(x: x, y: min(y, smooth) + t))
    }
    cutter.addLine(to: CGPoint(x: box.maxX + 20, y: box.minY - 40))
    cutter.closeSubpath()
    return shape.intersection(cutter)
}

let indigoSnow = cap(on: indigo, thickness: 30, drips: [(152, 16, 10), (205, 26, 13), (262, 14, 9), (318, 24, 12), (372, 12, 9), (440, 22, 12), (478, 12, 8)])
let navySnow = cap(on: navy, thickness: 20, drips: [(110, 12, 8), (160, 16, 10), (384, 12, 8)]).subtracting(indigo)

// Santa hat on the I: a fur band across its top, the red cone flopping to the right, a pompom.
let angle: CGFloat = -0.13
func rot(_ p: CGPoint, about c: CGPoint) -> CGPoint {
    let dx = p.x - c.x, dy = p.y - c.y
    return CGPoint(x: c.x + dx * cos(angle) - dy * sin(angle), y: c.y + dx * sin(angle) + dy * cos(angle))
}
let hatCentre = CGPoint(x: 238, y: 146)
var t = CGAffineTransform(translationX: hatCentre.x, y: hatCentre.y).rotated(by: angle).translatedBy(x: -hatCentre.x, y: -hatCentre.y)
let cone = CGMutablePath()
cone.move(to: CGPoint(x: 192, y: 140))
cone.addCurve(to: CGPoint(x: 262, y: 56), control1: CGPoint(x: 194, y: 96), control2: CGPoint(x: 220, y: 62))
cone.addCurve(to: CGPoint(x: 334, y: 108), control1: CGPoint(x: 298, y: 50), control2: CGPoint(x: 326, y: 76))
cone.addCurve(to: CGPoint(x: 316, y: 114), control1: CGPoint(x: 330, y: 114), control2: CGPoint(x: 322, y: 116))
cone.addCurve(to: CGPoint(x: 270, y: 88), control1: CGPoint(x: 306, y: 98), control2: CGPoint(x: 290, y: 88))
cone.addCurve(to: CGPoint(x: 286, y: 140), control1: CGPoint(x: 272, y: 104), control2: CGPoint(x: 280, y: 122))
cone.closeSubpath()
let coneT = cone.copy(using: &t)!
// The cone's shaded side, so it reads as a soft cone rather than a flat shape.
let shadeCut = CGMutablePath()
shadeCut.move(to: CGPoint(x: 250, y: 60)); shadeCut.addCurve(to: CGPoint(x: 290, y: 170), control1: CGPoint(x: 248, y: 100), control2: CGPoint(x: 262, y: 140))
shadeCut.addLine(to: CGPoint(x: 360, y: 170)); shadeCut.addLine(to: CGPoint(x: 360, y: 60)); shadeCut.closeSubpath()
let shade = coneT.intersection(shadeCut.copy(using: &t)!)
let band = CGPath(roundedRect: CGRect(x: 180, y: 128, width: 118, height: 40), cornerWidth: 20, cornerHeight: 20, transform: &t)
let pompomCentre = CGPoint(x: 328, y: 114).applying(t)
// A pompom with a soft, bumpy edge.
let pompom = CGMutablePath()
for i in 0...48 {
    let a = CGFloat(i) / 48 * 2 * .pi
    let r: CGFloat = 21 + 1.8 * sin(a * 7)
    let p = CGPoint(x: pompomCentre.x + r * cos(a), y: pompomCentre.y + r * sin(a))
    if i == 0 { pompom.move(to: p) } else { pompom.addLine(to: p) }
}
pompom.closeSubpath()
// Bumps along the fur band's lower edge.
let fur = CGMutablePath()
fur.addPath(band)
for i in 0..<7 {
    let c = CGPoint(x: 190 + CGFloat(i) * 16.3, y: 163).applying(t)
    fur.addEllipse(in: CGRect(x: c.x - 9, y: c.y - 8, width: 18, height: 16))
}
let furUnion = fur.union(CGPath(rect: .zero, transform: nil))
// The fur's lower half in a cool shade, so the band stands out from the cream bar under it.
let furShade = furUnion.intersection(CGPath(rect: CGRect(x: 150, y: 150, width: 200, height: 40), transform: &t))
let pompomShade = pompom.intersection(CGPath(ellipseIn: CGRect(x: pompomCentre.x - 14, y: pompomCentre.y - 4, width: 40, height: 40), transform: nil))

// Holly where the lime dot was: two lime leaves and three red berries.
func leaf(from a: CGPoint, to b: CGPoint, width w: CGFloat) -> CGPath {
    let len = hypot(b.x - a.x, b.y - a.y)
    let ang = atan2(b.y - a.y, b.x - a.x)
    let p = CGMutablePath()
    // A holly leaf: spiky scallops down each side.
    let spikes = 4
    p.move(to: .zero)
    for side in [1.0, -1.0] as [CGFloat] {
        let range = side > 0 ? Array(0...spikes) : Array((0...spikes).reversed())
        for k in range {
            let u = CGFloat(k) / CGFloat(spikes)
            let half = w * sin(.pi * u) * 0.5
            let x = u * len
            if k == range.first { continue }
            let prevU = side > 0 ? CGFloat(k - 1) / CGFloat(spikes) : CGFloat(k + 1) / CGFloat(spikes)
            let midX = (prevU + u) / 2 * len
            let midHalf = w * sin(.pi * (prevU + u) / 2) * 0.5 * 0.62
            p.addQuadCurve(to: CGPoint(x: x, y: side * (half + (k == 0 || k == spikes ? 0 : 3))), control: CGPoint(x: midX, y: side * midHalf))
        }
    }
    p.closeSubpath()
    var tr = CGAffineTransform(translationX: a.x, y: a.y).rotated(by: ang)
    return p.copy(using: &tr)!
}
let hollyCentre = CGPoint(x: 444, y: 424)
let leaves = leaf(from: hollyCentre, to: CGPoint(x: 498, y: 398), width: 40).union(leaf(from: hollyCentre, to: CGPoint(x: 470, y: 478), width: 40))
let veins = CGMutablePath()
veins.move(to: hollyCentre); veins.addLine(to: CGPoint(x: 490, y: 402))
veins.move(to: hollyCentre); veins.addLine(to: CGPoint(x: 466, y: 468))
let veinShape = veins.copy(strokingWithWidth: 2.4, lineCap: .round, lineJoin: .round, miterLimit: 2)
let berries = CGMutablePath()
for (c, r) in [(CGPoint(x: 438, y: 418), 15.0), (CGPoint(x: 460, y: 432), 13.0), (CGPoint(x: 436, y: 442), 12.0)] as [(CGPoint, CGFloat)] {
    berries.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
}
let shine = CGMutablePath()
for (c, r) in [(CGPoint(x: 433, y: 412), 4.0), (CGPoint(x: 456, y: 427), 3.4), (CGPoint(x: 432, y: 437), 3.0)] as [(CGPoint, CGFloat)] {
    shine.addEllipse(in: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
}

// Snowflakes round the blob, six arms with little branches.
func flake(at c: CGPoint, size s: CGFloat, turn: CGFloat) -> CGPath {
    let p = CGMutablePath()
    for k in 0..<6 {
        let a = turn + CGFloat(k) * .pi / 3
        let tip = CGPoint(x: c.x + s * cos(a), y: c.y + s * sin(a))
        p.move(to: c); p.addLine(to: tip)
        let bAt = CGPoint(x: c.x + s * 0.55 * cos(a), y: c.y + s * 0.55 * sin(a))
        for side in [-1.0, 1.0] as [CGFloat] {
            let ba = a + side * .pi / 4
            p.move(to: bAt); p.addLine(to: CGPoint(x: bAt.x + s * 0.32 * cos(ba), y: bAt.y + s * 0.32 * sin(ba)))
        }
    }
    return p.copy(strokingWithWidth: s * 0.16, lineCap: .round, lineJoin: .round, miterLimit: 2)
}
let flakes = CGMutablePath()
for (c, s, r) in [(CGPoint(x: 78, y: 112), 22.0, 0.2), (CGPoint(x: 500, y: 96), 17.0, 0.5), (CGPoint(x: 62, y: 380), 14.0, 0.1),
                  (CGPoint(x: 520, y: 300), 12.0, 0.3), (CGPoint(x: 140, y: 518), 12.0, 0.6), (CGPoint(x: 400, y: 52), 11.0, 0.0)] as [(CGPoint, CGFloat, CGFloat)] {
    flakes.addPath(flake(at: c, size: s, turn: r))
}

let out = CommandLine.arguments[1]
let assets = out + "/Assets"
try? FileManager.default.createDirectory(atPath: assets, withIntermediateDirectories: true)
func save(_ name: String, _ parts: [(CGPath, String)]) { try! svg(parts).write(toFile: assets + "/" + name, atomically: true, encoding: .utf8) }
save("navy.svg", [(navy, "#1F3263")])
save("navy-snow.svg", [(navySnow, "#EEF3FB")])
save("flakes.svg", [(flakes, "#FFFFFF")])
save("indigo.svg", [(indigo, "#372DA9")])
save("indigo-snow.svg", [(indigoSnow, "#F8FAFF")])
save("cream.svg", [(parse("M230.228 149.07C237.804 148.175 237.571 147.443 244.827 148.8C281.252 155.608 274.748 187.249 274.664 293.857C274.603 371.857 282.625 420.488 238.463 421.262C193.539 422.047 201.808 366.776 201.751 303.566C201.633 171.241 196.418 160.439 230.228 149.07Z"), "#DAD8CD"),
                   (parse("M317.794 237.053C322.61 237.672 398.651 269.826 403.646 292.226C408.828 315.476 382.443 324.788 339.011 350.809C283.255 384.215 292.635 314.687 292.584 269.56C292.563 250.718 297.063 239.232 317.794 237.053Z"), "#DAD8CC")])
save("hat.svg", [(coneT, "#D63C3C"), (shade, "#AE2630"), (furUnion, "#FFFFFF"), (furShade, "#DCE3F0"), (pompom, "#FFFFFF"), (pompomShade, "#DCE3F0")])
save("holly.svg", [(leaves, "#98EB41"), (veinShape, "#5FA82A"), (berries, "#E03A3E"), (shine, "#FFD7D2")])
print("ok")
