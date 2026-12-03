import KodaCore
import SwiftUI

/// A recap told card by card over the full screen, as stories are: each card for a few
/// seconds under a bar of its own, the card's song playing beneath and its covers' colours
/// moving behind. Tap the right of the screen for the next card and the left for the one
/// before, hold to pause, swipe down to close. With VoiceOver the cards wait to be moved
/// through (swipe up and down), and with Reduce Motion they change by fading.
struct RecapStoryView: View {
    let period: RecapPeriod
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityVoiceOverEnabled) private var voiceOver
    @Environment(\.displayScale) private var scale

    @State private var story: RecapStory?
    @State private var index = 0
    @State private var shown = false
    @State private var colors = RecapColors()
    @State private var sound: RecapSound?
    /// Time the card has shown before the last pause.
    @State private var playedBefore: TimeInterval = 0
    /// When the card last started or resumed; nil while paused.
    @State private var resumedAt: Date?
    @State private var isHeld = false
    @State private var holding: Task<Void, Never>?
    @State private var touching = false
    @State private var pull: CGFloat = 0
    @State private var sharing = false
    @State private var steps = 0

    private var card: RecapCard? { story.flatMap { $0.cards.indices.contains(index) ? $0.cards[index] : nil } }
    private var isPaused: Bool { isHeld || voiceOver || sharing || scenePhase != .active || story == nil }
    /// The music waits only for what stops the story itself; with VoiceOver the cards wait to be
    /// moved through, but their songs play on.
    private var holdsSound: Bool { isHeld || sharing || scenePhase != .active }

    var body: some View {
        GeometryReader { proxy in
            ZStack {
                RecapMesh(colors: colors.mesh)
                    .ignoresSafeArea()
                if let story, let card {
                    RecapCardView(card: card, story: story, shown: shown) { app.recap.photo(of: $0) }
                        .padding(.horizontal, 24)
                        .padding(.top, 96)
                        .padding(.bottom, 32)
                        .id(card)
                        .transition(cardTransition)
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(.isSummaryElement)
                        .accessibilityHint("Swipe up or down for the next or previous card.")
                        .accessibilityAdjustableAction { direction in
                            switch direction {
                            case .increment: next()
                            case .decrement: previous()
                            @unknown default: break
                            }
                        }
                } else {
                    ProgressView()
                        .controlSize(.large)
                        .tint(.white)
                }
                touchLayer(width: proxy.size.width)
                chrome
            }
            .offset(y: pull)
            .scaleEffect(1 - min(pull, 300) / 3000, anchor: .top)
        }
        .environment(\.colorScheme, .dark)
        #if os(iOS)
        .statusBarHidden()
        .persistentSystemOverlays(.hidden)
        #endif
        .sensoryFeedback(.selection, trigger: steps)
        .task { await begin() }
        .onDisappear { sound?.end() }
        .onChange(of: isPaused, initial: true) { _, paused in
            if paused {
                if let resumedAt { playedBefore += Date().timeIntervalSince(resumedAt) }
                resumedAt = nil
            } else if resumedAt == nil {
                resumedAt = Date()
            }
        }
        .onChange(of: holdsSound) { _, held in sound?.hold(held) }
        .task(id: Advance(index: index, paused: isPaused)) { await advanceWhenDone() }
        .sheet(isPresented: $sharing) {
            if let recap = story?.recap {
                RecapShareSheet(recap: recap).appEnvironment(app)
            }
        }
    }

    private struct Advance: Equatable {
        var index: Int
        var paused: Bool
    }

    private var cardTransition: AnyTransition {
        reduceMotion
            ? .opacity
            : .asymmetric(insertion: .opacity.combined(with: .scale(scale: 1.06)),
                          removal: .opacity.combined(with: .scale(scale: 0.94)))
    }

    // MARK: Chrome

    private var chrome: some View {
        VStack(spacing: 14) {
            if let story {
                ProgressBars(count: story.cards.count, index: index, progress: progress(at:))
                    .accessibilityHidden(true)
            }
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Koda Recap")
                        .font(.scaled(.caption).weight(.semibold))
                        .textCase(.uppercase)
                        .foregroundStyle(.white.opacity(0.7))
                    Text(period.title)
                        .font(.scaled(.subheadline).weight(.semibold))
                }
                .accessibilityElement(children: .combine)
                Spacer()
                GlassEffectContainer(spacing: 12) {
                    HStack(spacing: 12) {
                        Button(app.settings.recapSound ? "Mute" : "Unmute",
                               systemImage: app.settings.recapSound ? "speaker.wave.2.fill" : "speaker.slash.fill") {
                            app.settings.recapSound.toggle()
                            sound?.isMuted = !app.settings.recapSound
                        }
                        .contentTransition(.symbolEffect(.replace))
                        Button("Close", systemImage: "xmark") { dismiss() }
                    }
                    .labelStyle(.iconOnly)
                    .font(.scaled(.body).weight(.semibold))
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .controlSize(.large)
                }
            }
            Spacer()
            if card == .closing {
                GlassEffectContainer(spacing: 12) {
                    // Half the width wasn't enough for "Play Top Songs" on one line, so Share
                    // is a circle like the buttons at the top and Play takes the rest.
                    HStack(spacing: 12) {
                        Button {
                            playTopSongs()
                        } label: {
                            Label("Play Top Songs", systemImage: "play.fill")
                                .lineLimit(1)
                                .frame(maxWidth: .infinity)
                        }
                        Button("Share", systemImage: "square.and.arrow.up") { sharing = true }
                            .labelStyle(.iconOnly)
                            .buttonBorderShape(.circle)
                    }
                    .font(.scaled(.body).weight(.semibold))
                    .buttonStyle(.glass)
                    .controlSize(.large)
                }
                .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 12)
        // Out of the way while the listener holds the card to look at it.
        .opacity(isHeld ? 0 : 1)
        .animation(.easeInOut(duration: 0.2), value: isHeld)
        .animation(.smooth, value: card)
    }

    /// The current card's share of its time, as of `date`.
    private func progress(at date: Date) -> Double {
        guard let story, let card, let duration = story.duration(card) else { return card == .closing ? 1 : 0 }
        let played = playedBefore + (resumedAt.map { date.timeIntervalSince($0) } ?? 0)
        return min(1, max(0, played / duration))
    }

    // MARK: Touch

    /// Under the card and the chrome: a tap moves on or back, a hold pauses, a pull down closes.
    private func touchLayer(width: CGFloat) -> some View {
        Color.clear
            .contentShape(.rect)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        if !touching {
                            touching = true
                            holding = Task {
                                try? await Task.sleep(for: .milliseconds(220))
                                if !Task.isCancelled { isHeld = true }
                            }
                        }
                        // The card follows a pull down only, as a sheet would.
                        if value.translation.height > 12, abs(value.translation.height) > abs(value.translation.width) {
                            holding?.cancel()
                            pull = value.translation.height
                        }
                    }
                    .onEnded { value in
                        touching = false
                        holding?.cancel()
                        let wasHeld = isHeld
                        isHeld = false
                        if pull > 140 || (pull > 0 && value.predictedEndTranslation.height > 420) {
                            dismiss()
                            return
                        }
                        if pull > 0 { withAnimation(.smooth) { pull = 0 } }
                        let moved = value.translation
                        if abs(moved.width) > 50, abs(moved.width) > abs(moved.height) {
                            moved.width < 0 ? next() : previous()
                        } else if !wasHeld, abs(moved.width) < 12, abs(moved.height) < 12 {
                            value.location.x < width * 0.3 ? previous() : next()
                        }
                    }
            )
            .accessibilityHidden(true)
    }

    // MARK: Moving through

    private func begin() async {
        guard story == nil else { return }
        let clock = ContinuousClock()
        let deadline = clock.now + RecapPreload.openingLimit
        let sound = RecapSound(music: app.music, store: player.audioStore, isMuted: !app.settings.recapSound)
        self.sound = sound
        sound.begin(pausing: player)
        guard let recap = await app.recap.recap(period) else {
            dismiss()
            return
        }
        let story = RecapStory(recap)
        // Not waited for: the first cards need no faces, and the artists' cards take theirs as
        // they come (the model is observed).
        let model = app.recap, music = app.music, known = app.home.artistPhotos
        Task { await model.loadPhotos(for: Array(recap.topArtists.prefix(5)), music: music, known: known) }
        // The first card's song loads while its pictures do, and the story opens with both
        // when they come in time.
        sound.prepare(story.cards.prefix(3).map(story.song))
        // Usually fetched already, from Recap's page or Home's card.
        await RecapPreload.opening(of: story, app: app, scale: scale)
        await sound.waitForStaged(until: deadline)
        withAnimation(.smooth(duration: 0.6)) { self.story = story }
        await show(0)
    }

    private func show(_ next: Int) async {
        guard let story else { return }
        shown = false
        withAnimation(reduceMotion ? .easeInOut(duration: 0.35) : .smooth(duration: 0.55)) { index = next }
        playedBefore = 0
        resumedAt = isPaused ? nil : Date()
        let card = story.cards[next]
        sound?.play(story.song(card))
        let colors = colors
        let artworks = story.artworks(card)
        Task { await colors.load(artworks) }
        // The card after this one, while this one shows: its pictures and its song.
        let coming = story.cards.dropFirst(next + 1).prefix(2)
        sound?.prepare(coming.map(story.song))
        if let upcoming = coming.first {
            let app = app, scale = scale
            Task { await RecapPreload.card(upcoming, of: story, app: app, scale: scale) }
        }
        // A beat for the card to arrive before its lines rise.
        try? await Task.sleep(for: .milliseconds(120))
        if index == next { shown = true }
    }

    private func next() {
        guard let story, index + 1 < story.cards.count else { return }
        steps += 1
        Task { await show(index + 1) }
    }

    private func previous() {
        steps += 1
        if index == 0 {
            // The first card starts over.
            playedBefore = 0
            resumedAt = isPaused ? nil : Date()
            return
        }
        Task { await show(index - 1) }
    }

    private func advanceWhenDone() async {
        guard !isPaused, let story, let card, let duration = story.duration(card) else { return }
        let remaining = duration - playedBefore - (resumedAt.map { Date().timeIntervalSince($0) } ?? 0)
        try? await Task.sleep(for: .seconds(max(0, remaining)))
        guard !Task.isCancelled else { return }
        next()
    }

    private func playTopSongs() {
        guard let songs = story?.recap.topSongs.prefix(50).map(\.song), !songs.isEmpty else { return }
        sound?.end(resumingApp: false)
        sound = nil
        player.play(songs)
        dismiss()
    }
}

extension View {
    /// Presents a recap's story over everything when `period` is set, zooming out of the sleeve
    /// or card marked for it below (`recapZoomSource`), as Photos opens a memory.
    func recapStories(_ period: Binding<RecapPeriod?>) -> some View {
        modifier(RecapStoryPresenter(period: period))
    }
}

private struct RecapStoryPresenter: ViewModifier {
    @Binding var period: RecapPeriod?
    @Environment(AppModel.self) private var app
    @Namespace private var zoom

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .environment(\.recapZoom, zoom)
            .fullScreenCover(item: $period) { period in
                RecapStoryView(period: period)
                    .appEnvironment(app)
                    .navigationTransition(.zoom(sourceID: period.id, in: zoom))
            }
        #else
        content
            .sheet(item: $period) { period in
                RecapStoryView(period: period)
                    .appEnvironment(app)
                    .frame(minWidth: 420, minHeight: 720)
            }
        #endif
    }
}

/// One bar per card: full for those seen, filling for the one showing, as stories have them.
private struct ProgressBars: View {
    let count: Int
    let index: Int
    let progress: (Date) -> Double

    var body: some View {
        TimelineView(.animation) { context in
            HStack(spacing: 4) {
                ForEach(0..<count, id: \.self) { bar in
                    let fill = bar < index ? 1 : bar > index ? 0 : progress(context.date)
                    Capsule()
                        .fill(.white.opacity(0.3))
                        .overlay(alignment: .leading) {
                            GeometryReader { proxy in
                                Capsule().fill(.white).frame(width: proxy.size.width * fill)
                            }
                        }
                        .clipShape(.capsule)
                }
            }
            .frame(height: 3)
        }
    }
}
