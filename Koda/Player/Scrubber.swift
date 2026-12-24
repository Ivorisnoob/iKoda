import AVKit
import KodaCore
import MediaPlayer
import SwiftUI

/// The progress bar: it thickens under the finger, and a drag from anywhere on it moves the
/// position by the distance dragged, as Music's does; a touch alone never jumps the song.
///
/// Position is read from the player's time anchor inside a TimelineView, so
/// only this bar redraws as the song plays, never the screen around it.
struct Scrubber: View {
    @Environment(Player.self) private var player
    @State private var dragFraction: Double?
    /// Where the bar was when the finger came down.
    @State private var dragStart: Double?

    var body: some View {
        // Four times a second is enough for a song's progress; through an AutoMix transition the
        // outgoing song's bar fades smoothly, so the timeline runs at frame rate then.
        TimelineView(.animation(minimumInterval: player.mixing == nil ? 0.25 : 1.0 / 30)) { context in
            let duration = max(player.duration, 1)
            let fraction = dragFraction ?? min(1, player.position(at: context.date) / duration)
            let mixing = player.mixing
            VStack(spacing: 6) {
                GeometryReader { geometry in
                    let width = geometry.size.width
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25))
                        // The old song's progress lingers and fades as the new one's grows from zero.
                        if let mixing, dragFraction == nil {
                            let progress = mixing.progress(at: context.date)
                            Capsule().fill(.white.opacity(0.45 * (1 - progress)))
                                .frame(width: max(0, width * mixing.outgoingFraction(at: context.date)))
                        }
                        Capsule().fill(.white.opacity(dragFraction == nil ? 0.85 : 1))
                            .frame(width: max(0, width * fraction))
                    }
                    // Light runs along the bar while the song loads or the network catches up.
                    .shimmer(player.isBuffering)
                    .clipShape(.capsule)
                    .frame(height: dragFraction == nil ? 6 : 12)
                    .frame(maxHeight: .infinity)
                    .contentShape(.rect)
                    .gesture(
                        DragGesture(minimumDistance: 0)
                            .onChanged { value in
                                let start = dragStart ?? (Platform.isMac
                                    ? min(1, max(0, value.startLocation.x / width))
                                    : min(1, player.position() / duration))
                                dragStart = start
                                dragFraction = min(1, max(0, start + value.translation.width / width))
                            }
                            .onEnded { _ in
                                if let dragFraction, let dragStart, Platform.isMac || abs(dragFraction - dragStart) * width >= 1 {
                                    player.seek(to: dragFraction * duration)
                                }
                                dragFraction = nil
                                dragStart = nil
                            })
                }
                .frame(height: 24)
                .animation(.spring(response: 0.3, dampingFraction: 0.75), value: dragFraction == nil)

                HStack {
                    Text(format(fraction * duration))
                    Spacer()
                    Text("-" + format(max(0, duration - fraction * duration)))
                }
                .font(.scaled(.caption).monospacedDigit().weight(.medium))
                .foregroundStyle(.white.opacity(0.6))
                // Where Music says it: under the bar, between the times.
                .overlay {
                    if let mixing {
                        MixingBadge(mixing: mixing, compact: true, glass: false)
                            .foregroundStyle(.white.opacity(0.85))
                            .transition(.opacity.combined(with: .scale(scale: 0.9)))
                    }
                }
                .animation(.smooth(duration: 0.4), value: mixing)
            }
            // Somebody else's to move, in a room they control.
            .allowsHitTesting(player.offersTransport)
            .accessibilityElement()
            .accessibilityLabel("Position")
            .accessibilityValue("\(format(fraction * duration)) of \(format(duration))")
            .accessibilityAdjustableAction { direction in
                let step: TimeInterval = direction == .increment ? 10 : -10
                player.seek(to: player.position() + step)
            }
        }
        .sensoryFeedback(.selection, trigger: dragFraction == nil)
        .disabled(player.phase != .ready)
    }

    private func format(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "0:00" }
        return Duration.seconds(seconds.rounded(.down)).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

/// The phone's media volume as a bar drawn like the progress bar, speaker symbols either
/// side and centred on it. It follows the hardware buttons, and while it is on screen
/// the system's volume overlay stays away, as in Music. Like the progress bar it moves by
/// the distance dragged, so brushing its loud end never jumps to full volume.
struct VolumeSlider: View {
    @Environment(Player.self) private var player
    #if os(iOS)
    @State private var volume = SystemVolume()
    #endif
    @State private var dragging = false
    /// The level when the finger came down.
    @State private var dragStart: Float?

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.scaled(.caption))
                .accessibilityHidden(true)
            GeometryReader { geometry in
                let width = geometry.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(.white.opacity(0.25))
                    Capsule().fill(.white.opacity(dragging ? 1 : 0.85))
                        .frame(width: max(0, width * CGFloat(level)))
                        // Changes from the volume buttons ease in with the system's smooth spring;
                        // under the finger the bar follows directly, with no lag.
                        .animation(dragging ? nil : .smooth, value: level)
                }
                .frame(height: dragging ? 12 : 6)
                .frame(maxHeight: .infinity)
                .contentShape(.rect)
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            dragging = true
                            let start = dragStart ?? (Platform.isMac ? Float(value.startLocation.x / width) : level)
                            dragStart = start
                            setLevel(start + Float(value.translation.width / width))
                        }
                        .onEnded { _ in
                            dragging = false
                            dragStart = nil
                        })
            }
            .frame(height: 24)
            .animation(.smooth, value: dragging)
            Image(systemName: "speaker.wave.3.fill")
                .font(.scaled(.caption))
                .accessibilityHidden(true)
        }
        .foregroundStyle(.white.opacity(0.6))
        #if os(iOS)
        .background {
            if !Platform.isMac { HiddenSystemVolumeView(volume: volume).frame(width: 1, height: 1) }
        }
        #endif
        .accessibilityElement()
        .accessibilityLabel("Volume")
        .accessibilityValue(Text(Double(level), format: .percent.precision(.fractionLength(0))))
        .accessibilityAdjustableAction { direction in
            setLevel(level + (direction == .increment ? 0.0625 : -0.0625))
        }
    }

    /// The phone's media volume; on the Mac, where no app can set the system's, Koda's own.
    private var level: Float {
        #if os(iOS)
        Platform.isMac ? player.volume : volume.level
        #else
        player.volume
        #endif
    }

    private func setLevel(_ value: Float) {
        let clamped = min(1, max(0, value))
        #if os(iOS)
        if Platform.isMac { player.volume = clamped } else { volume.set(clamped) }
        #else
        player.volume = clamped
        #endif
    }
}

#if os(iOS)

/// The phone's media volume: read from the audio session, set through the slider inside
/// an MPVolumeView, which is the one way an app can change it.
@MainActor
@Observable
final class SystemVolume {
    private(set) var level: Float
    @ObservationIgnored private var observation: NSKeyValueObservation?
    @ObservationIgnored weak var volumeView: MPVolumeView?
    @ObservationIgnored private var settle: Task<Void, Never>?

    init() {
        level = AVAudioSession.sharedInstance().outputVolume
        observation = Self.observe { [weak self] value in
            Task { @MainActor in self?.level = value }
        }
    }

    func set(_ value: Float) {
        // Found each time: a slider kept from earlier went stale with Bluetooth headphones (the
        // volume view seems to build a new one when the route changes) and moved nothing.
        guard let slider = volumeView.flatMap(Self.slider(in:)) else { return }
        level = value
        slider.value = value
        slider.sendActions(for: .valueChanged)
        // Shown at once under the finger, then held to what the system really did, so the bar
        // never claims a change the headphones didn't take.
        settle?.cancel()
        settle = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard !Task.isCancelled else { return }
            self?.level = AVAudioSession.sharedInstance().outputVolume
        }
    }

    /// The phone's media volume now, 0 to 1.
    nonisolated static var current: Float { AVAudioSession.sharedInstance().outputVolume }

    /// Sets the phone's media volume when no volume bar is on screen to do it: another of the
    /// profile's devices turned it (Koda Cloud). An MPVolumeView's slider is still the only way
    /// in, so a near-invisible one joins Koda's window for a moment, as the bar's own does.
    static func set(fromAnywhere value: Float) {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        guard let window = scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first else { return }
        let view = MPVolumeView(frame: CGRect(x: -10, y: -10, width: 1, height: 1))
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        window.addSubview(view)
        view.layoutIfNeeded()
        Task { @MainActor in
            // The view builds its slider when it lays out, which can be a moment after it joins.
            for _ in 0..<10 {
                if let slider = Self.slider(in: view) {
                    slider.value = min(1, max(0, value))
                    slider.sendActions(for: .valueChanged)
                    break
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
            // Kept a moment longer, so the change is taken before the view that sent it goes.
            try? await Task.sleep(for: .seconds(1))
            view.removeFromSuperview()
        }
    }

    private static func slider(in view: UIView) -> UISlider? {
        for subview in view.subviews {
            if let slider = subview as? UISlider { return slider }
            if let slider = slider(in: subview) { return slider }
        }
        return nil
    }

    /// The observer runs on whatever thread the audio session reports from, so it is built
    /// outside the main actor.
    nonisolated static func observe(_ change: @escaping @Sendable (Float) -> Void) -> NSKeyValueObservation {
        AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { session, _ in
            change(session.outputVolume)
        }
    }
}

/// An MPVolumeView kept on screen but invisible: its slider sets the volume, and its
/// presence keeps the system's volume overlay from covering the player.
private struct HiddenSystemVolumeView: UIViewRepresentable {
    let volume: SystemVolume

    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        // Not isHidden: a hidden volume view no longer keeps the overlay away.
        view.alpha = 0.01
        view.isUserInteractionEnabled = false
        return view
    }

    func updateUIView(_ view: MPVolumeView, context: Context) {
        volume.volumeView = view
    }
}

#endif

#if os(macOS)
struct AirPlayButton: NSViewRepresentable {
    func makeNSView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.isRoutePickerButtonBordered = false
        view.setRoutePickerButtonColor(.white, for: .normal)
        view.setRoutePickerButtonColor(NSColor(Color.accentColor), for: .active)
        return view
    }

    func updateNSView(_ view: AVRoutePickerView, context: Context) {}
}
#else
struct AirPlayButton: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let view = AVRoutePickerView()
        view.tintColor = .white
        view.activeTintColor = UIColor(Color.accentColor)
        view.prioritizesVideoDevices = false
        return view
    }

    func updateUIView(_ view: AVRoutePickerView, context: Context) {}
}
#endif
