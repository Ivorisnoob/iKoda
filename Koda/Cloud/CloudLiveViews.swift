import KodaCore
import SwiftUI

// Playing on another device of the profile (CloudLive): the views that show what it plays,
// control it, and bring its music here.

/// "Playing on Ivor's Mac", in the tint, with the kind of device.
struct PlayingOnLabel: View {
    let peer: CloudLive.Peer

    var body: some View {
        Label {
            Text("Playing on \(peer.name)")
        } icon: {
            Image(systemName: peer.symbol)
        }
        .labelStyle(.titleAndIcon)
        .foregroundStyle(.tint)
        .lineLimit(1)
    }
}

/// Another device's place in its song: ticks while it plays; a click or drag moves it there.
struct RemoteProgress: View {
    enum Style { case bar, large }

    let peer: CloudLive.Peer
    var style: Style = .bar
    @Environment(AppModel.self) private var app
    @State private var dragFraction: Double?
    @State private var hovering = false

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { context in
            let duration = max(peer.presence?.song?.duration ?? 0, 1)
            // A seek asked and not yet answered holds where it asked for, not where it was.
            let asked = app.live.pending[peer.id].flatMap { $0.action == "seek" ? Double($0.positionMs) / 1000 : nil }
            let fraction = dragFraction ?? min(1, (asked ?? app.live.position(of: peer, at: context.date)) / duration)
            switch style {
            case .bar:
                HStack(spacing: 8) {
                    Text(Self.format(fraction * duration)).frame(width: 36, alignment: .trailing)
                    track(fraction: fraction, duration: duration, height: hovering || dragFraction != nil ? 6 : 4)
                        .frame(height: 12)
                    Text(Self.format(duration)).frame(width: 36, alignment: .leading)
                }
                .font(.scaled(.caption2).monospacedDigit())
                .foregroundStyle(.secondary)
            case .large:
                VStack(spacing: 6) {
                    track(fraction: fraction, duration: duration, height: dragFraction != nil ? 10 : 6)
                        .frame(height: 22)
                    HStack {
                        Text(Self.format(fraction * duration))
                        Spacer()
                        Text("-" + Self.format(max(0, duration - fraction * duration)))
                    }
                    .font(.scaled(.caption).monospacedDigit())
                    .foregroundStyle(.secondary)
                }
            }
        }
        .animation(.snappy(duration: 0.15), value: hovering)
        .animation(.snappy(duration: 0.15), value: dragFraction != nil)
        .accessibilityElement()
        .accessibilityLabel("Position on \(peer.name)")
    }

    private func track(fraction: Double, duration: TimeInterval, height: CGFloat) -> some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.15))
                Capsule().fill(.primary.opacity(0.7))
                    .frame(width: max(0, width * fraction))
            }
            .clipShape(.capsule)
            .frame(height: height)
            .frame(maxHeight: .infinity)
            .contentShape(.rect)
            .onHover { hovering = $0 }
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { dragFraction = min(1, max(0, $0.location.x / width)) }
                    .onEnded { _ in
                        if let dragFraction {
                            app.live.command("seek", to: peer, positionMs: Int64(dragFraction * duration * 1000))
                        }
                        dragFraction = nil
                    })
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        guard seconds.isFinite else { return "0:00" }
        return Duration.seconds(seconds.rounded(.down)).formatted(.time(pattern: seconds >= 3600 ? .hourMinuteSecond : .minuteSecond))
    }
}

/// Play or pause on another device.
struct RemotePlayPauseButton: View {
    let peer: CloudLive.Peer
    var size: CGFloat
    @Environment(AppModel.self) private var app
    @State private var taps = 0

    /// Play, pause or a skip sent and not yet answered: the device still says how it was, so
    /// the button waits rather than show it done.
    private var isWaiting: Bool {
        ["play", "pause", "next", "previous"].contains(app.live.pending[peer.id]?.action ?? "")
    }

    var body: some View {
        Button {
            taps += 1
            app.live.command(peer.isPlaying ? "pause" : "play", to: peer)
        } label: {
            Image(systemName: peer.isPlaying ? "pause.fill" : "play.fill")
                .font(.scaledSystem(size: size))
                .contentTransition(.symbolEffect(.replace.downUp))
                .opacity(isWaiting ? 0 : 1)
                .overlay {
                    if isWaiting { ProgressView().controlSize(size > 30 ? .regular : .small) }
                }
                .frame(width: size * 1.8, height: size * 1.8)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .animation(.smooth(duration: 0.2), value: isWaiting)
        .sensoryFeedback(.impact(weight: .medium), trigger: taps)
        .accessibilityLabel(peer.isPlaying ? "Pause on \(peer.name)" : "Play on \(peer.name)")
    }
}

/// The button that brings another device's music here: its queue, from the same moment.
struct PlayHereButton: View {
    let peer: CloudLive.Peer
    @Environment(AppModel.self) private var app

    private var isMoving: Bool { app.live.takingFrom == peer.id }
    /// "Play Here" in a list, where the row already names the device.
    var isShort = false
    private var title: String { isShort ? "Play Here" : Platform.isMac ? "Play on This Mac" : "Play on This iPhone" }

    var body: some View {
        Button {
            app.live.playHere(from: peer)
        } label: {
            Label(isMoving ? "Moving…" : title, systemImage: Platform.isMac ? "laptopcomputer" : "iphone")
                .contentTransition(.opacity)
        }
        .disabled(isMoving)
        .animation(.smooth(duration: 0.2), value: isMoving)
        .help("Carry on with \(peer.name)'s queue here, from where it is")
    }
}

/// The profile's devices that are on now and what each plays, as the route picker lists
/// speakers: a device that plays can be brought here.
struct LiveDevicesList: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        if app.live.peers.isEmpty {
            ContentUnavailableView("No Other Devices On", systemImage: "laptopcomputer.and.iphone",
                                   description: Text("Your other devices show here while Koda is open on them."))
        } else {
            ForEach(app.live.peers) { peer in
                HStack(spacing: 12) {
                    Image(systemName: peer.symbol)
                        .font(.title3)
                        .foregroundStyle(peer.isPlaying ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                        .frame(width: 28)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(peer.name).font(.headline)
                        Group {
                            if let song = peer.presence?.song {
                                Text(peer.isPlaying ? "\(song.title), \(song.artistLine)" : "Paused: \(song.title)")
                            } else {
                                Text("Not playing")
                            }
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    if peer.presence?.song != nil {
                        PlayHereButton(peer: peer, isShort: true)
                            .labelStyle(.titleOnly)
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .controlSize(.small)
                    }
                }
                .padding(.vertical, 2)
            }
        }
    }
}

/// The Mac bar's button for the profile's other devices: a popover listing them, as the
/// AirPlay button lists speakers.
struct LiveDevicesButton: View {
    @Environment(AppModel.self) private var app
    @State private var shows = false

    var body: some View {
        Button { shows.toggle() } label: {
            Image(systemName: "laptopcomputer.and.iphone")
                .font(.scaledSystem(size: 14, weight: .semibold))
                .foregroundStyle(app.live.peers.contains(where: \.isPlaying) ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
                .frame(width: 28, height: 28)
        }
        .buttonStyle(BarButtonStyle())
        .help("Your Devices")
        .accessibilityLabel("Your Devices")
        .popover(isPresented: $shows, arrowEdge: .top) {
            VStack(alignment: .leading, spacing: 12) {
                Text("Your Devices").font(.headline)
                LiveDevicesList()
            }
            .padding(16)
            .frame(width: 340)
        }
    }
}

/// Why a Play Here failed, shown once.
struct HandoffFailureAlert: ViewModifier {
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.alert("Couldn't Play Here",
                      isPresented: Binding(get: { app.live.handoffFailure != nil }, set: { if !$0 { app.live.handoffFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.live.handoffFailure ?? "")
        }
    }
}

/// Why a command to another device didn't get there, shown once.
struct CommandFailureAlert: ViewModifier {
    /// False while something covers this view and shows it itself; it waits until then.
    var isEnabled = true
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.alert("Couldn't Reach Device",
                      isPresented: Binding(get: { isEnabled && app.live.commandFailure != nil }, set: { if !$0 { app.live.commandFailure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(app.live.commandFailure ?? "")
        }
    }
}

/// The mini player's layout while another device plays: its song, play/pause and skip there.
/// Kept apart from the tab bar accessory, so it renders anywhere.
struct RemoteMiniPlayerContent: View {
    let peer: CloudLive.Peer
    var isInline = false
    @Environment(AppModel.self) private var app

    var body: some View {
        HStack(spacing: 12) {
            ArtworkView(artwork: peer.presence?.song?.artwork, size: isInline ? 28 : 36, cornerRadius: isInline ? 8 : 10)
            VStack(alignment: .leading, spacing: 0) {
                Text(peer.presence?.song?.title ?? "")
                    .font(.scaled(.subheadline).weight(.semibold))
                    .lineLimit(1)
                if !isInline {
                    PlayingOnLabel(peer: peer)
                        .font(.scaled(.caption))
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentTransition(.opacity)
            RemotePlayPauseButton(peer: peer, size: 20)
            if !isInline {
                Button {
                    app.live.command("next", to: peer)
                } label: {
                    Image(systemName: "forward.fill")
                        .font(.scaledSystem(size: 18))
                        .frame(width: 36, height: 36)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Next on \(peer.name)")
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 8)
    }
}

/// Another device's song, full size: its progress, transport and volume, and Play Here.
struct RemotePlayerContent: View {
    let peer: CloudLive.Peer
    let song: Song
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 28) {
            Spacer(minLength: 0)
            ArtworkView(artwork: song.artwork, size: 280, cornerRadius: 18)
                .shadow(color: .black.opacity(0.18), radius: 24, y: 12)
                .scaleEffect(peer.isPlaying ? 1 : 0.92)
                .animation(.spring(response: 0.45, dampingFraction: 0.8), value: peer.isPlaying)
            VStack(spacing: 4) {
                Text(song.title)
                    .font(.title3.weight(.bold))
                Text(song.artistLine)
                    .font(.body)
                    .foregroundStyle(.secondary)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            RemoteProgress(peer: peer, style: .large)
            HStack(spacing: 44) {
                Button { app.live.command("previous", to: peer) } label: {
                    Image(systemName: "backward.fill").font(.scaledSystem(size: 28))
                }
                .accessibilityLabel("Previous on \(peer.name)")
                RemotePlayPauseButton(peer: peer, size: 38)
                Button { app.live.command("next", to: peer) } label: {
                    Image(systemName: "forward.fill").font(.scaledSystem(size: 28))
                }
                .accessibilityLabel("Next on \(peer.name)")
            }
            .buttonStyle(.plain)
            RemoteVolume(peer: peer)
            Spacer(minLength: 0)
            PlayHereButton(peer: peer)
                .font(.headline)
                .frame(maxWidth: .infinity)
                .buttonStyle(.glassProminent)
                .controlSize(.large)
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 12)
    }
}

#if os(iOS)
/// The mini player while another device plays and this one doesn't. A tap opens its controls.
struct RemoteMiniPlayer: View {
    let peer: CloudLive.Peer
    let open: () -> Void
    @Environment(\.tabViewBottomAccessoryPlacement) private var placement

    var body: some View {
        RemoteMiniPlayerContent(peer: peer, isInline: placement == .inline)
            .contentShape(.rect)
            .onTapGesture(perform: open)
            .accessibilityElement(children: .contain)
            .accessibilityAction(named: "Show Controls") { open() }
    }
}

/// Another device's controls as a sheet over the app.
struct RemotePlayerSheet: View {
    let peerID: String
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    private var peer: CloudLive.Peer? { app.live.peers.first { $0.id == peerID } }

    var body: some View {
        NavigationStack {
            Group {
                if let peer, let song = peer.presence?.song {
                    RemotePlayerContent(peer: peer, song: song)
                } else {
                    ContentUnavailableView("Nothing Playing There", systemImage: "hifispeaker",
                                           description: Text("The device stopped playing or went offline."))
                }
            }
            .toolbar {
                ToolbarItem(placement: .principal) {
                    if let peer { PlayingOnLabel(peer: peer).font(.headline) }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Done", systemImage: "xmark") { dismiss() }
                }
            }
            .navigationBarTitleDisplayMode(.inline)
        }
        .modifier(HandoffFailureAlert())
        .modifier(CommandFailureAlert())
        // Play Here worked: the music is this phone's own now, and the mini player shows it.
        .onChange(of: app.player.wantsToPlay) { _, playing in
            if playing { dismiss() }
        }
    }
}
#endif

/// Another device's volume: Koda's own there, as its slider sets it.
struct RemoteVolume: View {
    let peer: CloudLive.Peer
    @Environment(AppModel.self) private var app
    @State private var editing: Double?

    var body: some View {
        // A level asked and not yet answered holds there.
        let asked = app.live.pending[peer.id].flatMap { $0.action == "set_volume" ? Double($0.volumePercent) : nil }
        let value = editing ?? asked ?? Double(peer.presence?.volumePercent ?? 100)
        HStack(spacing: 10) {
            Image(systemName: "speaker.fill").foregroundStyle(.secondary)
            Slider(value: Binding(get: { value }, set: { editing = $0 }), in: 0...100) { started in
                guard !started, let editing else { return }
                app.live.command("set_volume", to: peer, volumePercent: Int(editing.rounded()))
                self.editing = nil
            }
            Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
        }
        .font(.caption)
        .accessibilityLabel("Volume on \(peer.name)")
    }
}
