import CoreGraphics
import KodaCore
import SwiftUI
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// The snow over a window: falling, settling on the surfaces that mark themselves with
/// `snowLedge`, sliding off them when they move. It never takes a touch or a click, and
/// VoiceOver never hears it.
struct SnowfallOverlay: View {
    /// Whether the window is showing something snow belongs over (music, not video or Now Playing).
    var isWanted: Bool
    /// Something the caller knows covers the window (Now Playing, a Recap story): the snow
    /// holds still under it and keeps its drifts.
    var isPaused = false

    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var engine = SnowEngine()
    @State private var inSeason = FestiveSeason.isSnowing(on: .now)
    @State private var isStrained = SnowEngine.isStrained
    @State private var isCovered = false

    /// iPhone at 30 frames a second, which reads as smooth for something this slow and halves
    /// the battery it takes; the Mac at 60.
    private static let frameInterval: TimeInterval = Platform.isMac ? 1.0 / 60 : 1.0 / 30

    private var isOut: Bool {
        model.settings.festiveSnow && isWanted && inSeason && !reduceMotion && !isStrained
    }

    private var isMoving: Bool {
        isOut && !isPaused && scenePhase == .active && !isCovered
    }

    var body: some View {
        ZStack {
            if isOut {
                SnowAnchor(engine: engine)
                TimelineView(.animation(minimumInterval: Self.frameInterval, paused: !isMoving)) { timeline in
                    Canvas { context, size in
                        engine.advance(to: timeline.date, size: size)
                        guard let field = engine.field else { return }
                        SnowPainter(isDark: colorScheme == .dark).draw(field, in: &context)
                    }
                }
                .transition(.opacity)
            }
        }
        .animation(.smooth(duration: 0.6), value: isOut)
        .ignoresSafeArea()
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onChange(of: isOut, initial: true) { _, out in
            Snowfall.shared.setOn(out)
            if !out { engine.reset() }
        }
        .onChange(of: isMoving, initial: true) { _, moving in engine.setMoving(moving) }
        // A cover presented over the whole window can take this view out of it and put it back,
        // which the changes above don't see.
        .onAppear {
            Snowfall.shared.setOn(isOut)
            engine.setMoving(isMoving)
        }
        .onDisappear {
            engine.setMoving(false)
            Snowfall.shared.setOn(false)
        }
        .task {
            // Once a second is plenty for things that change this rarely, and needs no observers:
            // the season's edge at midnight, Low Power Mode, heat, a full-screen cover over us.
            while !Task.isCancelled {
                let season = FestiveSeason.isSnowing(on: .now)
                if season != inSeason { inSeason = season }
                let strained = SnowEngine.isStrained
                if strained != isStrained { isStrained = strained }
                let covered = engine.isCovered
                if covered != isCovered { isCovered = covered }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

/// The snow itself and what it reads each frame. Not observed: the canvas redraws on the
/// timeline's clock, and nothing else needs to know.
@MainActor
final class SnowEngine {
    private(set) var field: SnowField?
    weak var anchor: SnowPlatformView?
    private var lastDate: Date?
    private var isMoving = false
    private var tilt: CGFloat = 0
    #if os(macOS)
    private var lastPointer: CGPoint?
    private var pointerVelocity = CGVector.zero
    #endif

    /// Low Power Mode or a hot device: snow is a nicety, so it steps aside.
    static var isStrained: Bool {
        let info = ProcessInfo.processInfo
        return info.isLowPowerModeEnabled || info.thermalState == .serious || info.thermalState == .critical
    }

    func reset() {
        field = nil
        lastDate = nil
        tilt = 0
    }

    func setMoving(_ moving: Bool) {
        guard moving != isMoving else { return }
        isMoving = moving
        // A pause would otherwise come back as one long step.
        lastDate = nil
        #if os(iOS)
        if moving { Snowfall.shared.startTilt() } else { Snowfall.shared.stopTilt() }
        #else
        lastPointer = nil
        pointerVelocity = .zero
        #endif
    }

    func advance(to date: Date, size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        if field == nil { field = SnowField(bounds: size) } else { field?.resize(to: size) }
        let elapsed = lastDate.map { date.timeIntervalSince($0) } ?? 0
        lastDate = date
        guard elapsed > 0, var field else { return }
        let interval = min(elapsed, 0.2)
        let ledges = anchor.map { Snowfall.shared.ledges(in: $0) } ?? []
        let weather = weather(after: interval)
        // The field takes at most a twentieth of a second at a time; a slow frame takes two.
        let steps = Int((interval / (1.0 / 20)).rounded(.up))
        for _ in 0..<max(steps, 1) {
            field.step(interval / Double(max(steps, 1)), ledges: ledges, weather: weather)
        }
        self.field = field
    }

    private func weather(after interval: TimeInterval) -> SnowField.Weather {
        let ease = CGFloat(min(1, interval * 6))
        #if os(iOS)
        let orientation = anchor?.window?.windowScene?.effectiveGeometry.interfaceOrientation ?? .portrait
        tilt += (Snowfall.shared.tilt(for: orientation) - tilt) * ease
        return SnowField.Weather(tilt: tilt)
        #else
        // The Mac has no tilt: a quick sweep of the pointer stirs the air and brushes snow off
        // whatever it passes over.
        guard let anchor, let window = anchor.window else { return SnowField.Weather() }
        let inWindow = window.convertPoint(fromScreen: NSEvent.mouseLocation)
        let point = anchor.convert(inWindow, from: nil)
        guard anchor.bounds.contains(point), window.isKeyWindow else {
            lastPointer = nil
            pointerVelocity = .zero
            return SnowField.Weather()
        }
        if let last = lastPointer, interval > 0 {
            let raw = CGVector(dx: (point.x - last.x) / interval, dy: (point.y - last.y) / interval)
            let grip = CGFloat(min(1, interval * 12))
            pointerVelocity.dx += (raw.dx - pointerVelocity.dx) * grip
            pointerVelocity.dy += (raw.dy - pointerVelocity.dy) * grip
        }
        lastPointer = point
        return SnowField.Weather(pointer: point, pointerVelocity: pointerVelocity)
        #endif
    }

    /// Something covers the whole window (a full-screen cover such as a Recap story or a video),
    /// so there is nothing to draw snow for.
    var isCovered: Bool {
        #if os(iOS)
        guard let anchor else { return false }
        // A plain full-screen presentation takes the window's own content out of it.
        guard let window = anchor.window else { return true }
        var presented = window.rootViewController?.presentedViewController
        while let controller = presented {
            let style = controller.modalPresentationStyle
            if (style == .fullScreen || style == .overFullScreen), !controller.isBeingDismissed { return true }
            presented = controller.presentedViewController
        }
        return false
        #else
        return false
        #endif
    }
}

/// A plain view filling the overlay: ledges are measured in its coordinates, so they line up
/// with the canvas exactly, whatever safe areas or bars sit around it.
private struct SnowAnchor {
    let engine: SnowEngine
}

#if os(iOS)
extension SnowAnchor: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.isUserInteractionEnabled = false
        engine.anchor = view
        return view
    }

    func updateUIView(_ view: UIView, context: Context) { engine.anchor = view }
}
#else
private final class FlippedAnchorView: NSView {
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
}

extension SnowAnchor: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = FlippedAnchorView()
        engine.anchor = view
        return view
    }

    func updateNSView(_ view: NSView, context: Context) { engine.anchor = view }
}
#endif

/// How snow looks: soft near flakes with a glow, faint far ones, drifts that are white on top
/// and a little blue in their shade. On a light page each piece gets a faint grey edge, or
/// white on white would vanish.
private struct SnowPainter {
    var isDark: Bool

    private static let shade = Color(red: 0.86, green: 0.9, blue: 0.97)
    private static let edge = Color(white: 0.55, opacity: 0.22)

    func draw(_ field: SnowField, in context: inout GraphicsContext) {
        drawDrifts(field.drifts, in: &context)
        for flake in field.flakes where flake.depth < SnowField.settlingDepth && !flake.isClump {
            drawFar(flake, in: &context)
        }
        for flake in field.flakes where flake.depth >= SnowField.settlingDepth || flake.isClump {
            drawNear(flake, in: &context)
        }
    }

    private func circle(_ center: CGPoint, _ radius: CGFloat) -> Path {
        Path(ellipseIn: CGRect(x: center.x - radius, y: center.y - radius, width: radius * 2, height: radius * 2))
    }

    private func drawFar(_ flake: SnowField.Flake, in context: inout GraphicsContext) {
        let opacity = 0.35 + 0.55 * Double(flake.depth)
        if !isDark { context.fill(circle(flake.position, flake.radius + 0.6), with: .color(Self.edge.opacity(opacity))) }
        context.fill(circle(flake.position, flake.radius), with: .color(.white.opacity(opacity)))
    }

    private func drawNear(_ flake: SnowField.Flake, in context: inout GraphicsContext) {
        let r = flake.radius
        if !isDark { context.fill(circle(flake.position, r + 0.8), with: .color(Self.edge)) }
        if !flake.isClump {
            let glow = Gradient(colors: [.white.opacity(isDark ? 0.45 : 0.3), .white.opacity(0)])
            context.fill(circle(flake.position, r * 1.8),
                         with: .radialGradient(glow, center: flake.position, startRadius: r * 0.5, endRadius: r * 1.8))
        }
        context.fill(circle(flake.position, flake.isClump ? r : r * 0.75), with: .color(.white.opacity(0.95)))
    }

    private func drawDrifts(_ drifts: [SnowField.Drift], in context: inout GraphicsContext) {
        let shapes = drifts.compactMap { drift -> (Path, CGRect, CGFloat)? in
            guard let path = Self.path(for: drift) else { return nil }
            return (path, path.boundingRect, drift.presence)
        }
        guard !shapes.isEmpty else { return }
        context.drawLayer { layer in
            if !isDark {
                layer.addFilter(.shadow(color: .black.opacity(0.25 * 0.2), radius: 1.2, x: 0, y: 0.4))
            }
            for (path, rect, presence) in shapes {
                var copy = layer
                copy.opacity = Double(presence)
                copy.fill(path, with: .linearGradient(Gradient(colors: [.white, Self.shade]),
                                                      startPoint: CGPoint(x: rect.midX, y: rect.minY),
                                                      endPoint: CGPoint(x: rect.midX, y: rect.maxY)))
                if !isDark { copy.stroke(path, with: .color(Color(white: 0.6, opacity: 0.35)), lineWidth: 0.5) }
            }
        }
    }

    /// The snow on one ledge: only where it has built up, so a bare ledge draws no line, with
    /// the top smoothed through the midpoints between its points.
    static func path(for drift: SnowField.Drift) -> Path? {
        let points = drift.surface
        guard points.count > 2 else { return nil }
        let base = drift.frame.minY + 0.4
        let raised = points.map { drift.frame.minY - $0.y > 0.12 }
        var path = Path()
        var index = 0
        while index < points.count {
            guard raised[index] else { index += 1; continue }
            // A run of raised points, with the ledge-level neighbour on each side.
            let first = max(index - 1, 0)
            var last = index
            while last + 1 < points.count, raised[last + 1] { last += 1 }
            last = min(last + 1, points.count - 1)
            let run = Array(points[first...last])
            path.move(to: CGPoint(x: run[0].x, y: base))
            path.addLine(to: run[0])
            for i in 1..<run.count {
                let mid = CGPoint(x: (run[i - 1].x + run[i].x) / 2, y: (run[i - 1].y + run[i].y) / 2)
                path.addQuadCurve(to: mid, control: run[i - 1])
            }
            path.addLine(to: run[run.count - 1])
            path.addLine(to: CGPoint(x: run[run.count - 1].x, y: base))
            path.closeSubpath()
            index = last + 1
        }
        return path.isEmpty ? nil : path
    }
}
