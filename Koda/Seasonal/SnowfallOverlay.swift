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
    @Environment(Player.self) private var player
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

    private var snows: Bool {
        model.settings.festiveSnow && isWanted && inSeason && !reduceMotion && !isStrained
    }

    /// The lights along the player bar stay with Reduce Motion, resting rather than twinkling,
    /// and on a hot phone or in Low Power Mode, resting and drawn a few times a second: only
    /// the snow steps aside then.
    private var isLit: Bool {
        model.settings.festiveLights && isWanted && inSeason
    }

    private var lightsRest: Bool { reduceMotion || isStrained }

    private var isOut: Bool { snows || isLit }

    private var isMoving: Bool {
        isOut && !isPaused && scenePhase == .active && !isCovered
    }

    var body: some View {
        ZStack {
            if isOut {
                SnowAnchor(engine: engine)
                TimelineView(.animation(minimumInterval: snows ? Self.frameInterval : (lightsRest ? 0.1 : Self.frameInterval), paused: !isMoving)) { timeline in
                    Canvas { context, size in
                        engine.advance(to: timeline.date, size: size, snows: snows)
                        if let field = engine.field {
                            SnowPainter(isDark: colorScheme == .dark).draw(field, in: &context)
                        }
                        guard isLit else { return }
                        let lights = FestiveLights.shared
                        let painter = LightsPainter(isDark: colorScheme == .dark,
                                                    time: lightsRest ? 0 : timeline.date.timeIntervalSinceReferenceDate,
                                                    pattern: lights.pattern(at: timeline.date, reduceMotion: lightsRest),
                                                    colors: lights.colors)
                        for (index, ledge) in engine.litLedges.enumerated() {
                            painter.drawRoofline(along: ledge.frame, inset: ledge.inset, firstBulb: index * 32, in: &context)
                        }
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
        // Tilt is read only for falling snow; the lights alone don't need it.
        .onChange(of: isMoving && snows, initial: true) { _, moving in engine.setMoving(moving) }
        .onChange(of: snows) { _, snows in if !snows { engine.reset() } }
        // The lights follow the playing song's colours and beat.
        .task(id: isLit ? player.current?.id ?? "" : nil) {
            guard isLit else { return }
            await FestiveLights.shared.follow(player)
        }
        // A cover presented over the whole window can take this view out of it and put it back,
        // which the changes above don't see.
        .onAppear {
            Snowfall.shared.setOn(isOut)
            engine.setMoving(isMoving && snows)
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
    /// The ledges with lights along them, as of the last frame.
    private(set) var litLedges: [SnowField.Ledge] = []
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

    func advance(to date: Date, size: CGSize, snows: Bool) {
        guard size.width > 0, size.height > 0 else { return }
        let ledges = anchor.map { Snowfall.shared.ledges(in: $0) } ?? []
        litLedges = Snowfall.shared.litLedges
        guard snows else {
            field = nil
            lastDate = nil
            return
        }
        if field == nil { field = SnowField(bounds: size) } else { field?.resize(to: size) }
        let elapsed = lastDate.map { date.timeIntervalSince($0) } ?? 0
        lastDate = date
        guard elapsed > 0, var field else { return }
        let interval = min(elapsed, 0.2)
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
