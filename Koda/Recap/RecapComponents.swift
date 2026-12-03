import KodaCore
import SwiftUI

// MARK: - Colours

/// The colours of up to three covers woven into one 3×3 mesh, as Your Mix's card weaves them:
/// the first cover's to the top left, the second's down the right, the third's along the foot.
@MainActor
@Observable
final class RecapColors {
    private let palettes = [PaletteModel(), PaletteModel(), PaletteModel()]
    private(set) var count = 0

    func load(_ artworks: [Artwork]) async {
        var seen = Set<URL>()
        let distinct = artworks.filter { seen.insert($0.url(pixels: 120)).inserted }.prefix(3)
        count = distinct.count
        await withTaskGroup(of: Void.self) { group in
            for (index, artwork) in distinct.enumerated() {
                let palette = palettes[index]
                group.addTask { await palette.load(artwork) }
            }
        }
    }

    var mesh: [Color] {
        let count = max(count, 1)
        let a = palettes[0].palette.mesh, b = palettes[1 % count].palette.mesh, c = palettes[2 % count].palette.mesh
        return [
            a[0], a[1], b[2],
            a[3], c[4], b[5],
            c[6], c[7], b[8],
        ]
    }

    /// The most colourful of the covers' colours, for a line or a mark on the mesh.
    var accent: Color { palettes[0].palette.accent }
}

/// A mesh of cover colours turning slowly, so the colours move; still with Reduce Motion. Its
/// colours change with an animation, so one card's colours flow into the next's. The movement
/// turns the whole mesh rather than moving its points: a mesh's points and colours animate as
/// one value, so points set every frame would cut each colour change short.
struct RecapMesh: View {
    let colors: [Color]
    var speed: Double = 1
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let points: [SIMD2<Float>] = [
        [0, 0], [0.5, 0], [1, 0],
        [0, 0.5], [0.55, 0.45], [1, 0.5],
        [0, 1], [0.5, 1], [1, 1],
    ]

    var body: some View {
        let mesh = MeshGradient(width: 3, height: 3, points: Self.points,
                                colors: colors.count == 9 ? colors : Palette.fallback.mesh, smoothsColors: true)
            .animation(.smooth(duration: 1.2), value: colors)
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { context in
            let t = reduceMotion ? 0 : context.date.timeIntervalSinceReferenceDate * speed
            mesh
                .scaleEffect(1.7 + 0.08 * sin(t * 0.21))
                .rotationEffect(.degrees(reduceMotion ? 0 : 14 * sin(t * 0.13)))
                .offset(x: reduceMotion ? 0 : 18 * cos(t * 0.17), y: reduceMotion ? 0 : 14 * sin(t * 0.11))
        }
        .clipped()
        .overlay(Color.black.opacity(0.12))
        .accessibilityHidden(true)
    }
}

// MARK: - Motion

extension View {
    /// Rises into place from a little below, out of a blur, once `shown`; with Reduce Motion it
    /// only fades. `delay` staggers a card's lines so they arrive one after another.
    func recapRise(_ shown: Bool, delay: Double = 0) -> some View {
        modifier(RecapRise(shown: shown, delay: delay))
    }
}

private struct RecapRise: ViewModifier {
    let shown: Bool
    let delay: Double
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .opacity(shown ? 1 : 0)
            .offset(y: shown || reduceMotion ? 0 : 28)
            .blur(radius: shown || reduceMotion ? 0 : 10)
            .animation(reduceMotion ? .easeOut(duration: 0.3).delay(delay * 0.5) : .smooth(duration: 0.8).delay(delay), value: shown)
    }
}

/// A figure that counts up from zero as it appears, the digits rolling as the system's own do.
struct RecapCount: View {
    let value: Int
    let shown: Bool
    var delay: Double = 0.2
    @State private var current = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        Text(current, format: .number)
            .contentTransition(.numericText(value: Double(current)))
            .monospacedDigit()
            .onChange(of: shown, initial: true) { _, shown in
                guard shown else {
                    current = 0
                    return
                }
                if reduceMotion {
                    current = value
                } else {
                    withAnimation(.smooth(duration: 1.6).delay(delay)) { current = value }
                }
            }
            .accessibilityLabel(value.formatted())
    }
}

// MARK: - Sleeves

/// A period on Recap's shelf: its covers fanned over their own colours, the period set in the
/// serif Apple uses for its editorial pages, and the time listened. The story zooms out of it.
struct RecapSleeve: View {
    let preview: RecapPreview
    var width: CGFloat = 280
    @State private var colors = RecapColors()

    private var covers: [Artwork] { preview.topSongs.compactMap(\.artwork) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        ZStack(alignment: .bottomLeading) {
            RecapMesh(colors: colors.mesh, speed: 0.6)
            CoverFan(covers: Array(covers.prefix(4)), size: width * 0.36)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                .padding(.top, width * 0.13)
            LinearGradient(colors: [.clear, .black.opacity(0.35)], startPoint: .center, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(preview.period.kind == .allTime ? "Recap" : "\(preview.period.kind.label) Recap")
                    if preview.period.inProgress {
                        Text("So Far")
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.white.opacity(0.2), in: .capsule)
                    }
                }
                .font(.scaled(.caption).weight(.semibold))
                .textCase(.uppercase)
                .foregroundStyle(.white.opacity(0.8))
                Text(preview.period.title)
                    .font(.scaledSystem(size: 34, weight: .bold, design: .serif))
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                Text("\(preview.heard.recapMinutes.formatted()) minutes · \(preview.plays.counted("play", "plays"))")
                    .font(.scaled(.subheadline).weight(.medium))
                    .foregroundStyle(.white.opacity(0.8))
            }
            .foregroundStyle(.white)
            .padding(20)
        }
        .frame(width: width, height: width * 1.25)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.1), lineWidth: 0.5))
        .environment(\.colorScheme, .dark)
        .task(id: covers) { await colors.load(covers) }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(preview.period.title) Recap, \(preview.heard.recapMinutes) minutes, \(preview.plays) plays")
    }
}

/// Up to four covers fanned like records pulled from a crate, the first on top.
struct CoverFan: View {
    let covers: [Artwork]
    let size: CGFloat

    private static let angles: [Double] = [-4, 7, -11, 13]
    private static let offsets: [CGFloat] = [0, 0.42, -0.42, 0.78]

    var body: some View {
        ZStack {
            // Drawn last to first, so the first lies on top.
            ForEach(Array(Array(covers.enumerated()).reversed()), id: \.offset) { index, cover in
                ArtworkView(artwork: cover, size: size, cornerRadius: size * 0.08)
                    .background(Color(white: 0.2), in: .rect(cornerRadius: size * 0.08, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 12, y: 8)
                    .rotationEffect(.degrees(Self.angles[index % 4]))
                    .offset(x: size * Self.offsets[index % 4], y: CGFloat(index) * size * 0.05)
                    .scaleEffect(1 - CGFloat(index) * 0.06)
            }
        }
        .accessibilityHidden(true)
    }
}

// MARK: - Rows

/// One ranked song: its place, cover, title and how it was played.
struct RecapSongRow: View {
    let rank: Int
    let entry: RecapSong
    var detail: String? = nil
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Text("\(rank)")
                    .font(.scaled(.callout).weight(.semibold).monospacedDigit())
                    .foregroundStyle(.secondary)
                    .frame(minWidth: 22)
                ArtworkView(artwork: entry.song.artwork, size: 48, cornerRadius: 6)
                VStack(alignment: .leading, spacing: 2) {
                    Text(entry.song.title)
                        .font(.scaled(.body))
                        .lineLimit(1)
                    Text(detail ?? "\(entry.song.artistLine) · \(entry.plays.counted("play", "plays"))")
                        .font(.scaled(.subheadline))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 5)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Number \(rank), \(entry.song.title) by \(entry.song.artistLine), \(entry.plays) plays")
    }
}

// MARK: - The plays behind a figure

/// Every play behind a figure, newest first, with when it was and how long it was heard: a
/// recap never asks to be taken on trust.
struct RecapPlaysSheet: View {
    let title: String
    let plays: [PlayEvent]
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(plays) { play in
                        HStack(spacing: 12) {
                            ArtworkView(artwork: play.song.artwork, size: 40, cornerRadius: 5)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(play.song.title).font(.scaled(.body)).lineLimit(1)
                                Text(play.date.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).hour().minute()))
                                    .font(.scaled(.subheadline))
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if let heard = play.heard {
                                Text(Duration.seconds(heard), format: .time(pattern: .minuteSecond))
                                    .font(.scaled(.subheadline).monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                } footer: {
                    Text("Each play counted once heard for 15 seconds. Times beside a play are how long it was heard; plays from before Koda measured that show none.")
                }
            }
            .navigationTitle(title)
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
    }
}
