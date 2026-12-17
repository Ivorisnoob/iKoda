import KodaCore
import SwiftUI

/// The Christmas present on Home: from 17 December a wrapped present sits there, counting the
/// days; from Christmas Eve a tap unwraps it (the bow pops, the ribbon slides off, the paper
/// tears in two and confetti flies) to a mix made from the listener's own year. It stays open
/// once opened. Before Christmas Eve a tap only shakes it, as presents are shaken; its menu
/// can open it early.
struct HolidayPresentCard: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let songs: [Song]
    @State private var stage = Stage.wrapped
    @State private var bowGone = false
    @State private var ribbonsGone = false
    @State private var paperOpen = false
    @State private var burst: Date?
    @State private var shakes = 0
    @State private var hops = 0
    @State private var peeked = false
    @State private var asksToOpenEarly = false
    @State private var width: CGFloat = 360
    @ScaledMetric(relativeTo: .title) private var height: CGFloat = 212

    private enum Stage { case wrapped, opening, open }

    static let cornerRadius: CGFloat = 26
    private var year: Int { FestiveSeason.christmasYear(of: .now) }
    private var opens: Bool { FestiveSeason.presentOpens(on: .now) }

    var body: some View {
        card
            .transition(.scale(scale: 0.96).combined(with: .opacity))
            .onAppear {
                if app.settings.presentOpenedYear == year { stage = .open }
            }
    }

    private var card: some View {
        let shape = RoundedRectangle(cornerRadius: Self.cornerRadius, style: .continuous)
        return ZStack {
            if stage != .wrapped {
                OpenedPresent(songs: songs, year: year)
                    .scaleEffect(paperOpen || stage == .open ? 1 : 0.94)
            }
            if stage != .open {
                PresentFace(title: opens ? "Your present is here" : "A present for you",
                            caption: caption,
                            tagTo: "For \(app.roster.active.name)",
                            bowGone: bowGone, ribbonsGone: ribbonsGone, paperOpen: paperOpen)
                    .contentShape(shape)
                    .onTapGesture { tapped() }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(opens ? "Your present. Opens your Christmas Mix." : "A present for you. \(caption)")
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { tapped() }
            }
        }
        .frame(height: height)
        .clipShape(shape)
        .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
        .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
        .overlay {
            if let burst {
                ConfettiBurst(start: burst, origin: PresentFace.knot)
                    .padding(-60)
                    .task {
                        try? await Task.sleep(for: .seconds(2.2))
                        self.burst = nil
                    }
            }
        }
        // Shaken when tapped too soon, as a present is; on Christmas it hops now and then,
        // asking to be opened.
        .keyframeAnimator(initialValue: 0.0, trigger: shakes) { content, angle in
            content.rotationEffect(.degrees(angle))
        } keyframes: { _ in
            KeyframeTrack {
                SpringKeyframe(-4, duration: 0.09)
                SpringKeyframe(4, duration: 0.11)
                SpringKeyframe(-3, duration: 0.11)
                SpringKeyframe(2, duration: 0.1)
                SpringKeyframe(0, duration: 0.14)
            }
        }
        .keyframeAnimator(initialValue: 0.0, trigger: hops) { content, lift in
            content.offset(y: lift)
        } keyframes: { _ in
            KeyframeTrack {
                SpringKeyframe(-7, duration: 0.16)
                SpringKeyframe(0, duration: 0.3, spring: .bouncy)
                SpringKeyframe(-3, duration: 0.12)
                SpringKeyframe(0, duration: 0.24, spring: .bouncy)
            }
        }
        .task(id: stage == .wrapped && opens && !reduceMotion) {
            guard stage == .wrapped, opens, !reduceMotion else { return }
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                if stage == .wrapped { hops += 1 }
            }
        }
        .sensoryFeedback(.impact(weight: .light), trigger: shakes)
        .sensoryFeedback(.success, trigger: stage == .opening)
        .contextMenuPreviewShape(shape)
        .contextMenu { menu } preview: {
            PresentPreview(songs: songs, year: year, isOpen: stage == .open,
                           title: opens ? "Your present is here" : "A present for you", caption: caption,
                           tagTo: "For \(app.roster.active.name)")
                .frame(width: width, height: height)
                .clipShape(shape)
        }
        .confirmationDialog("Open your present early?", isPresented: $asksToOpenEarly, titleVisibility: .visible) {
            Button("Open It") { unwrap() }
            Button("Wait for Christmas Eve", role: .cancel) {}
        } message: {
            Text("It's meant for Christmas Eve, but nobody's watching.")
        }
    }

    private var caption: String {
        if opens { return "Tap to unwrap it" }
        if peeked { return "No peeking. It opens on Christmas Eve" }
        let days = FestiveSeason.daysUntilChristmasEve(from: .now)
        return days == 1 ? "Opens tomorrow, on Christmas Eve" : "Opens on Christmas Eve · \(days) days to go"
    }

    @ViewBuilder
    private var menu: some View {
        if stage == .open {
            Button("Play", systemImage: "play.fill") { player.play(songs) }
            Button("Shuffle", systemImage: "shuffle") { player.play(songs.shuffled()) }
            Button("Save as Playlist", systemImage: "text.badge.plus") {
                _ = library.createPlaylist(named: "Christmas Mix \(String(year))", songs: songs)
            }
        } else if opens {
            Button("Open Present", systemImage: "gift") { unwrap() }
        } else {
            Button("Open It Early…", systemImage: "gift") { asksToOpenEarly = true }
        }
    }

    private func tapped() {
        guard stage == .wrapped else { return }
        if opens {
            unwrap()
        } else {
            shakes += 1
            withAnimation(.smooth) { peeked = true }
        }
    }

    /// The bow pops, the ribbon slides off, the paper tears in two, and the mix is underneath.
    private func unwrap() {
        guard stage == .wrapped else { return }
        app.settings.presentOpenedYear = year
        stage = .opening
        guard !reduceMotion else {
            withAnimation(.easeInOut(duration: 0.4)) { stage = .open }
            return
        }
        Task {
            withAnimation(.spring(response: 0.32, dampingFraction: 0.55)) { bowGone = true }
            burst = .now
            try? await Task.sleep(for: .milliseconds(160))
            withAnimation(.easeIn(duration: 0.38)) { ribbonsGone = true }
            try? await Task.sleep(for: .milliseconds(280))
            withAnimation(.spring(response: 0.62, dampingFraction: 0.82)) { paperOpen = true }
            try? await Task.sleep(for: .milliseconds(750))
            stage = .open
        }
    }
}

/// Inside the present: the mix on pine-green paper, its covers fanned like a hand of cards.
private struct OpenedPresent: View {
    let songs: [Song]
    let year: Int
    @Environment(Player.self) private var player
    @State private var taps = 0

    var body: some View {
        NavigationLink(value: Route.christmasMix(songs)) {
            OpenedPresentArt(songs: songs, year: year)
        }
        .buttonStyle(.plain)
        .overlay(alignment: .bottomTrailing) {
            Button {
                taps += 1
                player.play(songs)
            } label: {
                PlayDisc(glass: true)
            }
            .buttonStyle(.plain)
            .padding(16)
            .accessibilityLabel("Play Christmas Mix")
            .sensoryFeedback(.impact(weight: .medium), trigger: taps)
        }
        .environment(\.colorScheme, .dark)
    }
}

/// The play button's face. The glass is given its circle itself, so it never shows square
/// (the glass button style drew a square for a moment as a long press took over).
private struct PlayDisc: View {
    var glass: Bool
    @ScaledMetric(relativeTo: .title3) private var side: CGFloat = 52

    var body: some View {
        let icon = Image(systemName: "play.fill")
            .font(.scaled(.title3).weight(.semibold))
            .foregroundStyle(.white)
            .frame(width: side, height: side)
            .contentShape(.circle)
        if glass {
            icon.glassEffect(.regular.interactive(), in: .circle)
        } else {
            icon.background(.white.opacity(0.2), in: .circle)
        }
    }
}

/// The opened present's face, without its link or buttons: drawn in the card and in the
/// long press's preview.
private struct OpenedPresentArt: View {
    let songs: [Song]
    let year: Int
    @ScaledMetric(relativeTo: .title) private var coverSize: CGFloat = 92

    private var covers: [Artwork] {
        var seen = Set<URL?>()
        return Array(songs.compactMap(\.artwork).filter { seen.insert($0.url(pixels: 120)).inserted }.prefix(3))
    }

    private var subtitle: String {
        "\(songs.count) songs from your \(String(year)): December's favourites, old friends and the best of the year"
    }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            WrappingPaper(colors: PresentDrawing.pine)
            fan
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                .padding(.top, 22)
                .padding(.trailing, 26)
            VStack(alignment: .leading, spacing: 2) {
                Text("Your present")
                    .font(.scaled(.caption).weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(PresentDrawing.gold)
                Text(ChristmasMixView.title)
                    .font(.scaled(.largeTitle).bold())
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Text(subtitle)
                    .font(.scaled(.subheadline))
                    .foregroundStyle(.white.opacity(0.8))
                    .lineLimit(2)
                    .padding(.trailing, 70)
            }
            .padding(20)
        }
    }

    private var fan: some View {
        let covers = covers
        return ZStack {
            ForEach(Array(covers.enumerated()), id: \.offset) { index, cover in
                let turn = covers.count == 1 ? 0 : (Double(index) - Double(covers.count - 1) / 2) * 11
                ArtworkView(artwork: cover, size: coverSize, cornerRadius: 10)
                    .background(Color(white: 0.2), in: .rect(cornerRadius: 10))
                    .shadow(color: .black.opacity(0.35), radius: 8, y: 4)
                    .rotationEffect(.degrees(turn), anchor: .bottom)
                    .offset(x: CGFloat(turn) * 2.2)
                    .zIndex(Double(index == covers.count / 2 ? 10 : index))
            }
        }
        .accessibilityHidden(true)
    }
}

/// What a long press lifts: the card as it looks, drawn without its link and glass, which the
/// system's lift otherwise hid (the paper vanished, leaving the play button).
private struct PresentPreview: View {
    let songs: [Song]
    let year: Int
    let isOpen: Bool
    let title: String
    let caption: String
    let tagTo: String

    var body: some View {
        Group {
            if isOpen {
                OpenedPresentArt(songs: songs, year: year)
                    .overlay(alignment: .bottomTrailing) { PlayDisc(glass: false).padding(16) }
            } else {
                PresentFace(title: title, caption: caption, tagTo: tagTo)
            }
        }
        .environment(\.colorScheme, .dark)
    }
}

private extension View {
    /// The long-press preview's outline. The Mac draws no lifted preview, so it has no such shape kind.
    @ViewBuilder func contextMenuPreviewShape(_ shape: some Shape) -> some View {
        #if os(iOS)
        contentShape(.contextMenuPreview, shape)
        #else
        self
        #endif
    }
}
