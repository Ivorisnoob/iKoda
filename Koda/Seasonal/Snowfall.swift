import CoreGraphics
import KodaCore
import SwiftUI
#if os(iOS)
import CoreMotion
import UIKit
typealias SnowPlatformView = UIView
#else
import AppKit
typealias SnowPlatformView = NSView
#endif

/// The holidays' snow, app-wide: which surfaces it can settle on, whether it is falling at all,
/// and which way the phone leans. The snow itself (`SnowField`) belongs to each overlay.
@MainActor
@Observable
final class Snowfall {
    static let shared = Snowfall()

    /// Snow or lights are out (the season, the settings, nothing ruling them out), paused or
    /// not: the surfaces they use mark themselves only then, so the rest of the year they cost nothing.
    private(set) var isOn = false

    @ObservationIgnored private var ledges: [Int: WeakLedge] = [:]
    /// Of the ledges found last, the ones with a row of lights along them (the player bar).
    @ObservationIgnored private(set) var litLedges: [SnowField.Ledge] = []
    @ObservationIgnored private var nextID = 0
    /// Where each list holding a ledge was last frame, in the anchor's coordinates.
    @ObservationIgnored private var listOrigins: [ObjectIdentifier: CGPoint] = [:]
    #if os(iOS)
    private let motion = CMMotionManager()
    @ObservationIgnored private var tiltUsers = 0
    #endif

    func setOn(_ on: Bool) {
        if isOn != on { isOn = on }
    }

    // MARK: Ledges

    private struct WeakLedge {
        weak var view: SnowLedgeView?
    }

    func newLedgeID() -> Int {
        nextID += 1
        return nextID
    }

    fileprivate func register(_ view: SnowLedgeView) {
        ledges = ledges.filter { $0.value.view != nil }
        ledges[view.ledgeID] = WeakLedge(view: view)
    }

    /// The surfaces showing in the anchor's window this moment, in the anchor's own coordinates.
    func ledges(in anchor: SnowPlatformView) -> [SnowField.Ledge] {
        guard let window = anchor.window else { return [] }
        let bounds = anchor.bounds
        var found: [SnowField.Ledge] = []
        var lit: [SnowField.Ledge] = []
        var origins: [ObjectIdentifier: CGPoint] = [:]
        defer {
            listOrigins = origins
            litLedges = lit
        }
        for (id, ledge) in ledges {
            guard let view = ledge.view, view.window === window, Self.isShown(view) else { continue }
            let surface = view.surfaceView
            let frame = surface.convert(surface.bounds, to: anchor).standardized
            // Only what the lists around it show: a card under the bars (or behind them, when
            // they are see-through), or scrolled sideways under a sidebar, would otherwise hold
            // snow over them.
            let (visible, list) = Self.visibleArea(of: view, in: anchor)
            if let visible {
                guard frame.minY >= visible.minY, frame.minY <= visible.maxY,
                      frame.minX >= visible.minX - 1, frame.maxX <= visible.maxX + 1 else { continue }
            }
            // A page's list that moves as a whole is the page coming or going (a push, a zoom):
            // its snow fades with it rather than falling across the page that comes. Scrolling
            // moves the content, not the list, and still sheds.
            if let list {
                let key = ObjectIdentifier(list)
                let origin = list.convert(CGPoint.zero, to: anchor)
                origins[key] = origin
                if let last = listOrigins[key], hypot(origin.x - last.x, origin.y - last.y) > 0.5 { continue }
            }
            // Never up under the status bar or the Mac's toolbar.
            guard frame.width >= 24, frame.minY > anchor.safeAreaInsets.top, frame.minY < bounds.height,
                  frame.maxX > 0, frame.minX < bounds.width else { continue }
            let inset = view.isCapsule ? frame.height / 2 : view.cornerRadius * 0.8 + 2
            let ledge = SnowField.Ledge(id: id, frame: frame, inset: min(inset, frame.width / 2))
            found.append(ledge)
            if view.hasLights { lit.append(ledge) }
        }
        return found
    }

    private static func isShown(_ view: SnowPlatformView) -> Bool {
        var next: SnowPlatformView? = view
        while let current = next {
            #if os(iOS)
            if current.isHidden || current.alpha < 0.01 { return false }
            #else
            if current.isHidden || current.alphaValue < 0.01 { return false }
            #endif
            next = current.superview
        }
        return true
    }

    /// What the scroll views around a view show of their content, past their bars.
    /// Also the outermost of those scroll views, the page's own: a shelf's sideways list moves
    /// whenever the page scrolls, the page's only when the page itself comes or goes.
    private static func visibleArea(of view: SnowPlatformView, in anchor: SnowPlatformView) -> (CGRect?, SnowPlatformView?) {
        var area: CGRect?
        var outermost: SnowPlatformView?
        var next = view.superview
        while let current = next {
            #if os(iOS)
            if let scroll = current as? UIScrollView {
                let shown = scroll.bounds.inset(by: scroll.adjustedContentInset)
                let rect = scroll.convert(shown, to: anchor).standardized
                area = area.map { $0.intersection(rect) } ?? rect
                outermost = scroll
            }
            #else
            if let scroll = current as? NSScrollView {
                let insets = scroll.contentInsets
                var rect = scroll.convert(scroll.bounds, to: anchor).standardized
                rect.origin.y += insets.top
                rect.origin.x += insets.left
                rect.size.height -= insets.top + insets.bottom
                rect.size.width -= insets.left + insets.right
                area = area.map { $0.intersection(rect) } ?? rect
                outermost = scroll
            }
            #endif
            next = current.superview
        }
        return (area, outermost)
    }

    // MARK: Tilt

    #if os(iOS)
    /// Gravity's sideways pull while snow falls, read when asked: no handler, no queue.
    func startTilt() {
        tiltUsers += 1
        guard tiltUsers == 1, motion.isDeviceMotionAvailable else { return }
        motion.deviceMotionUpdateInterval = 1.0 / 30
        motion.startDeviceMotionUpdates()
    }

    func stopTilt() {
        tiltUsers = max(0, tiltUsers - 1)
        if tiltUsers == 0, motion.isDeviceMotionActive { motion.stopDeviceMotionUpdates() }
    }

    /// How far the screen leans to its right (-1 to 1), as the screen is turned. Lying flat it's 0.
    func tilt(for orientation: UIInterfaceOrientation) -> CGFloat {
        guard let gravity = motion.deviceMotion?.gravity else { return 0 }
        let lean: Double = switch orientation {
        case .landscapeRight: -gravity.y
        case .landscapeLeft: gravity.y
        case .portraitUpsideDown: -gravity.x
        default: gravity.x
        }
        return CGFloat(min(max(lean, -1), 1))
    }
    #endif
}

/// Something snow can settle on: the top edge of the view it's put behind.
final class SnowLedgeView: SnowPlatformView {
    let ledgeID = Snowfall.shared.newLedgeID()
    var cornerRadius: CGFloat = 0
    var isCapsule = false
    /// Settle on the container it sits in when that is only a little larger: the tab bar's
    /// accessory draws its glass a few points outside the mini player's own content.
    var fillsContainer = false
    /// A row of holiday lights stands along this edge.
    var hasLights = false

    init() {
        super.init(frame: .zero)
        #if os(iOS)
        isUserInteractionEnabled = false
        #endif
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    /// The view whose top edge holds the snow.
    var surfaceView: SnowPlatformView {
        guard fillsContainer else { return self }
        var surface: SnowPlatformView = self
        var next = superview
        while let current = next,
              current.bounds.height <= bounds.height + 24, current.bounds.width <= bounds.width + 48 {
            surface = current
            next = current.superview
        }
        return surface
    }

    #if os(iOS)
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { Snowfall.shared.register(self) }
    }
    #else
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil { Snowfall.shared.register(self) }
    }
    #endif
}

private struct SnowLedgeMarker {
    var cornerRadius: CGFloat
    var isCapsule: Bool
    var fillsContainer: Bool
    var hasLights: Bool

    func update(_ view: SnowLedgeView) {
        view.cornerRadius = cornerRadius
        view.isCapsule = isCapsule
        view.fillsContainer = fillsContainer
        view.hasLights = hasLights
    }
}

#if os(iOS)
extension SnowLedgeMarker: UIViewRepresentable {
    func makeUIView(context: Context) -> SnowLedgeView {
        let view = SnowLedgeView()
        update(view)
        return view
    }

    func updateUIView(_ view: SnowLedgeView, context: Context) { update(view) }
}
#else
extension SnowLedgeMarker: NSViewRepresentable {
    func makeNSView(context: Context) -> SnowLedgeView {
        let view = SnowLedgeView()
        update(view)
        return view
    }

    func updateNSView(_ view: SnowLedgeView, context: Context) { update(view) }
}
#endif

private struct SnowLedge: ViewModifier {
    var cornerRadius: CGFloat
    var isCapsule: Bool
    var fillsContainer: Bool
    var hasLights: Bool
    var isActive: Bool

    func body(content: Content) -> some View {
        // Behind the view rather than around it, so turning the snow on and off never changes
        // the view's own identity.
        content.background {
            if isActive, Snowfall.shared.isOn {
                SnowLedgeMarker(cornerRadius: cornerRadius, isCapsule: isCapsule, fillsContainer: fillsContainer, hasLights: hasLights)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
    }
}

extension View {
    /// Snow settles on this view's top edge in season, inside its rounded corners; with
    /// `lights`, a row of holiday lights stands along it too.
    func snowLedge(cornerRadius: CGFloat = 0, capsule: Bool = false, fillsContainer: Bool = false, lights: Bool = false,
                   when isActive: Bool = true) -> some View {
        modifier(SnowLedge(cornerRadius: cornerRadius, isCapsule: capsule, fillsContainer: fillsContainer, hasLights: lights, isActive: isActive))
    }
}

extension EnvironmentValues {
    /// Covers in this part of the app hold snow (Home's).
    @Entry var snowSettles = false
}
