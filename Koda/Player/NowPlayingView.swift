import KodaCore
import SwiftUI

/// The full-screen player.
struct NowPlayingView: View {
    enum Panel: Equatable {
        case artwork, lyrics, queue
    }

    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(CloudFriends.self) private var friends
    @Environment(CloudRoom.self) private var room
    @Environment(\.dismiss) private var dismiss
    @Environment(\.closeNowPlaying) private var closeNowPlaying
    @State private var panel: Panel = .artwork
    @Namespace private var artworkSpace
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// Room for the cover and the lyrics or queue side by side: a Mac window, an iPad in landscape.
    @State private var isWide = false
    /// The album's tall loop is ready to show.
    @State private var hasTallArt = false
    @State private var size: CGSize = .zero

    /// With a tall loop the album's art moves in place of the square cover, as Music shows it:
    /// across the top of the one-column player while its cover page is open, and down the whole
    /// cover column of the wide one, beside lyrics or Up Next too.
    private var showsMotionArt: Bool { hasTallArt && (isWide || panel == .artwork) }

    /// The wide player's controls sit over the art's middle while lyrics or Up Next are beside it.
    private var sideArtWidth: CGFloat { SideMotionArt.width(in: size, beside: panel != .artwork) }

    var body: some View {
        ZStack {
            MeshBackground(palette: app.nowPlayingPalette.palette, isAnimating: player.wantsToPlay && app.settings.animatesPlayerBackground)
            if isWide, player.current != nil {
                SideMotionArt(song: player.current, isPlaying: player.wantsToPlay, beside: panel != .artwork) { hasTallArt = $0 }
                    .opacity(showsMotionArt ? 1 : 0)
                    .animation(.smooth(duration: 0.6), value: showsMotionArt)
                    .animation(.smooth(duration: 0.45), value: panel)
            }
            if !isWide, player.current != nil {
                // Kept while lyrics or the queue are open, paused, so coming back doesn't load it again.
                FullScreenMotionArt(song: player.current, isPlaying: player.wantsToPlay && panel == .artwork) { hasTallArt = $0 }
                    .opacity(showsMotionArt ? 1 : 0)
                    .animation(.smooth(duration: 0.6), value: showsMotionArt)
            }
            if isWide { wideLayout } else { tallLayout }
            // What the room sends rises over the cover, whichever panel is open.
            if room.room != nil { FloatingReactions() }
        }
        // Escape closes the player, in either layout, as it closes a full view anywhere on the Mac.
        .background {
            Button("Close") { close() }
                .keyboardShortcut(.cancelAction)
                .hidden()
        }
        .onGeometryChange(for: Bool.self) { $0.size.width >= 900 && $0.size.height >= 560 } action: { isWide = $0 }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        .onChange(of: player.current == nil) { _, isEmpty in if isEmpty { close() } }
        // An episode has no lyrics: one starting while they show brings the cover back.
        .onChange(of: player.current?.isEpisode == true, initial: true) { _, isEpisode in
            if isEpisode, panel == .lyrics { setPanel(.artwork) }
        }
        .onChange(of: app.requestedPanel, initial: true) { _, requested in
            guard let requested else { return }
            app.requestedPanel = nil
            setPanel(requested == .lyrics && player.current?.isEpisode == true ? .artwork : requested)
        }
        .playlistPicker(whenOnTop: true)
        .songSharer(whenOnTop: true)
        .speedAndPitch(whenOnTop: true)
        .spotifyImporter(whenOnTop: true)
        // The Mac's is a page of the window, which has its own.
        .friendsLayer(whenOnTop: !Platform.isMac, isFree: app.playlistTarget == nil && app.shareTarget == nil && app.spotifyTarget == nil && !app.isAdjustingSpeed)
    }

    /// The phone's player: one column, the cover giving way to lyrics or the queue.
    private var tallLayout: some View {
            VStack(spacing: 0) {
                topBar
                switch panel {
                case .artwork:
                    Spacer(minLength: 12)
                    bigArtwork
                    Spacer(minLength: 12)
                    titleRow
                case .lyrics:
                    compactHeader
                    LyricsPanel()
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                case .queue:
                    compactHeader
                    QueuePanel()
                        .transition(.opacity.combined(with: .move(edge: .bottom)))
                }
                if case .failed(let message) = player.phase {
                    FailureBanner(message: message) { player.resume() }
                        .padding(.top, 12)
                }
                Scrubber()
                    .padding(.top, 20)
                TransportControls()
                    .padding(.vertical, 18)
                VolumeSlider()
                    .frame(height: 34)
                bottomBar
                    .padding(.top, 14)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
            .overlay {
                if player.current != nil { floatingArtwork }
            }
    }

    /// The wide player: the cover and controls hold the left, and lyrics or the queue open
    /// beside them instead of over the cover, as Music does on the Mac and iPad.
    private var wideLayout: some View {
        VStack(spacing: 0) {
            topBar
                .padding(.horizontal, 28)
                // Above the art, which reaches up behind it.
                .zIndex(1)
            HStack(spacing: 64) {
                VStack(spacing: 0) {
                    Spacer(minLength: 16)
                    bigArtwork
                    Spacer(minLength: 20)
                    titleRow
                    if case .failed(let message) = player.phase {
                        FailureBanner(message: message) { player.resume() }
                            .padding(.top, 12)
                    }
                    Scrubber()
                        .padding(.top, 16)
                    TransportControls()
                        .padding(.vertical, 12)
                    VolumeSlider()
                        .frame(height: 34)
                    bottomBar
                        .padding(.top, 10)
                    Spacer(minLength: 16)
                }
                .frame(maxWidth: 440)
                .overlay {
                    if player.current != nil { floatingArtwork }
                }
                // Over the art's middle: the art starts at the window's edge, the row 48 points in.
                .frame(width: showsMotionArt && panel != .artwork ? max(440, sideArtWidth - 48) : nil)
                if panel != .artwork {
                    Group {
                        if panel == .lyrics { LyricsPanel() } else { QueuePanel() }
                    }
                    .frame(maxWidth: 620, maxHeight: .infinity)
                    .padding(.vertical, 16)
                    .transition(.opacity.combined(with: .offset(x: 40)))
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 48)
            .padding(.bottom, 16)
        }
    }

    /// Presented, it dismisses; on the Mac, where it is a layer of the window, the window closes it.
    private func close() {
        // The room's sheet goes with the player it was over; the bar above the tabs has the room.
        if !Platform.isMac, app.friendsUI.sheet == .room { app.friendsUI.sheet = nil }
        if let closeNowPlaying { closeNowPlaying() } else { dismiss() }
    }

    /// The song was asked for and no sound has come yet.
    private var isLoadingSong: Bool { player.isBuffering && player.phase == .loading }

    private var topBar: some View {
        HStack {
            if Platform.isMac {
                // A page on the Mac: the toolbar's back button and Esc close it.
                Color.clear.frame(width: 44, height: 44)
            } else {
                // Bare symbols, as the transport's are: nothing behind them but a soft circle while held.
                Button { close() } label: {
                    Image(systemName: "chevron.down")
                        .font(.scaled(.title3).weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(TransportButtonStyle(diameter: 44))
                .accessibilityLabel("Close")
            }
            Spacer()
            if room.room != nil || room.joining != nil {
                HStack(spacing: 8) {
                    RoomPill(style: app.sleepTimer.isActive || player.isAltered ? .small : .capsule)
                    if app.sleepTimer.isActive { SleepTimerPill() }
                    if player.isAltered { SpeedPitchPill() }
                }
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            } else if app.sleepTimer.isActive || player.isAltered {
                HStack(spacing: 8) {
                    if app.sleepTimer.isActive { SleepTimerPill() }
                    if player.isAltered { SpeedPitchPill() }
                }
                .transition(.scale(scale: 0.8).combined(with: .opacity))
            } else {
                // The phone's grab handle; on the Mac the player closes with its button or Esc.
                if !Platform.isMac {
                    Capsule().fill(.white.opacity(0.4)).frame(width: 36, height: 5)
                }
            }
            Spacer()
            if let song = player.current {
                Menu {
                    SongMenuItems(song: song)
                    if friends.access == .open, room.room == nil {
                        Section { Button("Listen Together…", systemImage: "person.2.wave.2") { app.friendsUI.startRoom() } }
                    }
                    Section {
                        SpeedPitchMenuItem()
                        SleepTimerMenu()
                        if panel == .lyrics { LyricsTimingMenu(songId: song.id) }
                    }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.scaled(.title3).weight(.semibold))
                        .frame(width: 44, height: 44)
                }
                .buttonStyle(TransportButtonStyle(diameter: 44))
                .menuIndicator(.hidden)
                .accessibilityLabel("More")
            } else {
                Color.clear.frame(width: 44, height: 44)
            }
        }
        .padding(.top, 8)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: app.sleepTimer.isActive)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: player.isAltered)
        .animation(.spring(response: 0.4, dampingFraction: 0.8), value: room.room != nil || room.joining != nil)
    }

    /// Where the big cover goes. The cover itself is `floatingArtwork`, drawn once over
    /// the whole screen, so it moves and resizes between here and the compact header
    /// rather than fading out of one and into the other.
    private var bigArtwork: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            Color.clear
                .frame(width: side, height: side)
                .matchedGeometryEffect(id: "artwork", in: artworkSpace)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .aspectRatio(1, contentMode: .fit)
    }

    private var floatingArtwork: some View {
        let big = isWide || panel == .artwork
        let radius: CGFloat = big ? 18 : 8
        // The animated cover plays only at full size, as in Music, not in the lyrics and queue header.
        return MixingCovers(artwork: player.current?.artwork, mixing: player.mixing, cornerRadius: radius,
                            animated: big && !showsMotionArt ? player.current : nil, isPlaying: player.wantsToPlay)
            // While the song loads the cover waits a little small, then settles to full size
            // the moment sound starts. Nothing is drawn over the art itself.
            .clipShape(.rect(cornerRadius: radius, style: .continuous))
            .shadow(color: .black.opacity(big ? (isLoadingSong ? 0.2 : 0.35) : 0.25), radius: big ? 30 : 8, y: big ? 18 : 4)
            // The cover breathes back when paused, like a record lifted off.
            .scaleEffect(big ? (player.wantsToPlay ? (isLoadingSong ? 0.93 : 1) : 0.84) : 1)
            .animation(.spring(response: 0.5, dampingFraction: 0.7), value: player.wantsToPlay)
            // No bounce: sound arriving is not a gesture with momentum behind it.
            .animation(.smooth(duration: 0.45), value: isLoadingSong)
            .matchedGeometryEffect(id: "artwork", in: artworkSpace, isSource: false)
            // The full-screen loop takes the square cover's place.
            .opacity(showsMotionArt && (isWide || panel == .artwork) ? 0 : 1)
            .animation(.smooth(duration: 0.6), value: showsMotionArt)
            .onTapGesture { if !big { setPanel(.artwork) } }
            .accessibilityHidden(true)
    }

    private var titleRow: some View {
        songLines(title: .title3.bold(), byline: .title3)
    }

    /// The byline: one artist opens at a tap, several offer a choice, and an episode's opens its show.
    @ViewBuilder
    private func artistButton(font: Font) -> some View {
        if let show = player.current?.show {
            Button { app.open(.podcast(show)) } label: {
                MarqueeText(text: show.title, font: font).foregroundStyle(.white.opacity(0.7))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the podcast")
        } else {
            artistLinks(font: font)
        }
    }

    private func artistLinks(font: Font) -> some View {
        ArtistLinks(line: player.current?.artistLine ?? "", artists: player.current?.artists ?? [], open: { app.open(.artist($0)) }) {
            MarqueeText(text: player.current?.artistLine ?? "", font: font)
                .foregroundStyle(.white.opacity(0.7))
        }
    }

    /// Title, byline and like button. A new song's lines fade in over the last one's, and
    /// lines too long to fit scroll sideways, as in Music.
    private func songLines(title: Font, byline: Font) -> some View {
        ZStack {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    MarqueeText(text: player.current?.title ?? "", font: title)
                    artistButton(font: byline)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                if let song = player.current, !song.isEpisode {
                    LikeButton(song: song)
                }
            }
            .id(player.current?.id)
            .transition(.opacity)
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: player.current?.id)
    }

    /// The cover, title and like button in one row, above lyrics or the queue.
    private var compactHeader: some View {
        HStack(spacing: 14) {
            Color.clear
                .frame(width: 64, height: 64)
                .matchedGeometryEffect(id: "artwork", in: artworkSpace)
            songLines(title: .headline, byline: .subheadline)
        }
        .padding(.vertical, 16)
    }

    /// Lyrics, AirPlay and the queue, as plain symbols like the transport above them, each
    /// centred in the same third of the width as the control above it.
    private var bottomBar: some View {
        HStack(spacing: 0) {
            if player.current?.isEpisode != true {
                panelButton(.lyrics, systemImage: "quote.bubble", activeImage: "quote.bubble.fill", label: "Lyrics")
                    .frame(maxWidth: .infinity)
            }
            AirPlayButton()
                #if os(macOS)
                // AppKit's route button draws its symbol as large as its view, so the view is the
                // size of the symbols beside it.
                .frame(width: CGFloat(20).scaled, height: CGFloat(20).scaled)
                #endif
                .frame(width: 52, height: 40)
                .frame(maxWidth: .infinity)
            panelButton(.queue, systemImage: "list.bullet", activeImage: "list.bullet", label: "Queue")
                .frame(maxWidth: .infinity)
        }
    }

    /// `activeImage` is spelled out because not every symbol has a filled form; `list.bullet.fill` draws nothing.
    private func panelButton(_ target: Panel, systemImage: String, activeImage: String, label: String) -> some View {
        let active = panel == target
        return Button {
            setPanel(active ? .artwork : target)
        } label: {
            Image(systemName: active ? activeImage : systemImage)
                .font(.scaled(.body).weight(.semibold))
                .frame(width: 52, height: 40)
        }
        .buttonStyle(PlayerToggleStyle(isOn: active))
        .sensoryFeedback(.selection, trigger: active)
        .accessibilityLabel(label)
        .accessibilityAddTraits(active ? .isSelected : [])
    }

    /// With Reduce Motion the panel changes in place, without the cover travelling across the screen.
    private func setPanel(_ next: Panel) {
        withAnimation(reduceMotion ? nil : .spring(response: 0.45, dampingFraction: 0.85)) { panel = next }
    }
}

/// The cover's colours as a slowly moving mesh. It holds still while paused so it costs nothing then.
struct MeshBackground: View {
    let palette: Palette
    let isAnimating: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 15, paused: !isAnimating || reduceMotion)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            MeshGradient(width: 3, height: 3, points: points(t), colors: palette.mesh)
        }
        .overlay(Color.black.opacity(0.18))
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: palette)
    }

    private func points(_ t: TimeInterval) -> [SIMD2<Float>] {
        // Only the inner points drift; the corners and edges stay put so the mesh always fills the screen.
        let a = Float(sin(t * 0.35)) * 0.12, b = Float(cos(t * 0.27)) * 0.12
        return [
            [0, 0], [0.5 + a * 0.5, 0], [1, 0],
            [0, 0.5 + b * 0.5], [0.5 + a, 0.5 + b], [1, 0.5 - a * 0.5],
            [0, 1], [0.5 - b * 0.5, 1], [1, 1],
        ]
    }
}

struct LikeButton: View {
    let song: Song
    @Environment(Library.self) private var library

    var body: some View {
        let liked = library.isLiked(song)
        Button {
            library.toggleLike(song)
        } label: {
            Image(systemName: liked ? "heart.fill" : "heart")
                .font(.scaled(.title3).weight(.semibold))
                .foregroundStyle(liked ? Color.pink : .white)
                .contentTransition(.symbolEffect(.replace))
                .symbolEffect(.bounce, value: liked)
                // Drawn at the trailing edge of its tap area, so the heart lines up with the
                // end of the progress bar rather than sitting inside it.
                .frame(width: 44, height: 44, alignment: .trailing)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .sensoryFeedback(.impact(weight: .light), trigger: liked)
        .accessibilityLabel(liked ? "Unlike" : "Like")
    }
}

/// Previous, play/pause and next, each centred in a third of the width, the same thirds
/// the bottom bar uses, so the two rows line up. With skip buttons on (Settings), they sit
/// at either end, smaller, and the row is shared five ways. An episode has skip buttons in the
/// place of previous and next, as Podcasts does; what plays after it is in the queue.
struct TransportControls: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @State private var backs = 0
    @State private var forwards = 0
    @State private var rewinds = 0
    @State private var advances = 0

    var body: some View {
        let isEpisode = player.current?.isEpisode == true
        let skips = app.settings.skips(for: player.current)
        // Full size on their own, smaller at the ends of the row beside previous and next.
        let skipSize: CGFloat = isEpisode ? 32 : 24
        // In a room somebody else controls, only play and pause are this listener's.
        let offersTransport = player.offersTransport
        HStack(spacing: 0) {
            if let interval = skips?.back {
                skipButton(interval.backSymbol, label: "Back \(interval.rawValue) Seconds", size: skipSize, taps: rewinds) {
                    rewinds += 1
                    player.skip(by: -interval.seconds)
                }
                .frame(maxWidth: .infinity)
                .disabled(player.phase != .ready || !offersTransport)
            }
            if !isEpisode {
                skipButton("backward.fill", label: "Previous", taps: backs) {
                    backs += 1
                    player.previous()
                }
                .frame(maxWidth: .infinity)
                .disabled(!offersTransport)
            }
            PlayPauseButton(size: 44)
                .frame(maxWidth: .infinity)
            if !isEpisode {
                skipButton("forward.fill", label: "Next", taps: forwards) {
                    forwards += 1
                    player.next()
                }
                .frame(maxWidth: .infinity)
                .disabled(!offersTransport)
            }
            if let interval = skips?.ahead {
                skipButton(interval.forwardSymbol, label: "Ahead \(interval.rawValue) Seconds", size: skipSize, taps: advances) {
                    advances += 1
                    player.skip(by: interval.seconds)
                }
                .frame(maxWidth: .infinity)
                .disabled(player.phase != .ready || !offersTransport)
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: backs + forwards + rewinds + advances)
        .disabled(player.current == nil)
    }

    /// Only the pressed button answers: its own symbol bounces.
    private func skipButton(_ symbol: String, label: String, size: CGFloat = 32, taps: Int, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.scaledSystem(size: size))
                .symbolEffect(.bounce.down, value: taps)
                // Up to 72 wide: five to a row still fits the narrowest iPhone.
                .frame(maxWidth: 72, minHeight: 60)
        }
        .buttonStyle(TransportButtonStyle())
        .accessibilityLabel(label)
    }
}

/// A soft circle behind the symbol while it is held, as Music's transport buttons show.
private struct TransportButtonStyle: ButtonStyle {
    var diameter: CGFloat = 64
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .opacity(isEnabled ? 1 : 0.35)
            .background {
                Circle()
                    .fill(.white.opacity(configuration.isPressed ? 0.14 : 0))
                    .frame(width: diameter, height: diameter)
            }
            .contentShape(.rect)
            .scaleEffect(configuration.isPressed ? 0.9 : 1)
            .animation(.snappy(duration: 0.2), value: configuration.isPressed)
    }
}

/// Every toggle in Now Playing: white with a dark symbol while on, plain or faintly filled
/// while off. Drawn by Koda rather than with an interactive glass layer, which can take the
/// touch for itself so the button's action never runs.
struct PlayerToggleStyle: ButtonStyle {
    var isOn: Bool
    /// The fill behind the symbol while off: none for a lone symbol, faint for a row of toggles.
    var offFill: Double = 0

    func makeBody(configuration: Configuration) -> some View {
        ToggleBody(label: configuration.label, isOn: isOn, offFill: offFill, pressed: configuration.isPressed)
    }

    private struct ToggleBody: View {
        let label: Configuration.Label
        let isOn: Bool
        let offFill: Double
        let pressed: Bool
        @Environment(\.colorScheme) private var colorScheme

        var body: some View {
            // Plain colours from the colour scheme, never the `.background` or hierarchical `.primary`
            // styles: in the Mac's side panel those resolve to the inspector's translucent material,
            // and the symbols took on whatever was behind the window or faded into it. Now Playing
            // forces the dark scheme, so it still reads white with a dark symbol while on.
            let ink = colorScheme == .dark ? Color.white : Color.black
            let paper = colorScheme == .dark ? Color.black : Color.white
            label
                .foregroundStyle(isOn ? paper : ink)
                .background {
                    Capsule().fill(ink.opacity(isOn ? (pressed ? 0.85 : 1) : offFill + (pressed ? 0.12 : 0)))
                }
                .contentShape(.capsule)
                .scaleEffect(pressed ? 0.95 : 1)
                .animation(.snappy(duration: 0.2), value: pressed)
                .animation(.smooth(duration: 0.25), value: isOn)
        }
    }
}

private struct FailureBanner: View {
    let message: String
    let retry: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.yellow)
            Text(message).font(.scaled(.footnote)).frame(maxWidth: .infinity, alignment: .leading)
            Button("Retry", action: retry).font(.scaled(.footnote).weight(.semibold)).buttonStyle(.glass)
        }
        .padding(12)
        .glassEffect(.regular, in: .rect(cornerRadius: 16))
    }
}

/// Time left on the sleep timer, at the top of Now Playing; a tap changes or ends it.
private struct SleepTimerPill: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        Menu {
            SleepTimerMenu()
        } label: {
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Label(app.sleepTimer.label(at: context.date), systemImage: "moon.fill")
                    .font(.scaled(.footnote).weight(.semibold).monospacedDigit())
                    .padding(.horizontal, 12)
                    .frame(height: 30)
            }
            .glassEffect(.regular.interactive(), in: .capsule)
        }
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .accessibilityLabel("Sleep timer")
    }
}

/// Shift synced lyrics for the playing song, when they run ahead of or behind the singing.
private struct LyricsTimingMenu: View {
    let songId: String
    @Environment(Library.self) private var library

    var body: some View {
        let offset = library.lyricsOffset(for: songId)
        Menu {
            Button("Show Lyrics Earlier", systemImage: "backward") { library.setLyricsOffset(offset - 0.2, for: songId) }
            Button("Show Lyrics Later", systemImage: "forward") { library.setLyricsOffset(offset + 0.2, for: songId) }
            if offset != 0 {
                Button("Reset Timing", systemImage: "arrow.counterclockwise") { library.setLyricsOffset(0, for: songId) }
            }
        } label: {
            Label(offset == 0 ? "Lyrics Timing" : String(format: "Lyrics Timing (%+.1fs)", offset), systemImage: "timer")
        }
        // The menu stays open between steps, so the listener can nudge and watch the lyrics move.
        #if os(iOS)
        .menuActionDismissBehavior(.disabled)
        #endif
    }
}

extension EnvironmentValues {
    /// Closes Now Playing when it is shown as part of a window rather than presented.
    @Entry var closeNowPlaying: (() -> Void)? = nil
}
