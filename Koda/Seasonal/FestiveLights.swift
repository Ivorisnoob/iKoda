import KodaCore
import SwiftUI

/// The holiday lights' state, app-wide: the playing song's cover colours and, once they can be
/// had without a download, its beats. Every string of lights reads it as it draws; nothing
/// here is observed, since the lights redraw on their own clock.
@MainActor
final class FestiveLights {
    static let shared = FestiveLights()

    /// The bulbs' colours, from the playing song's cover; the classic set when it has too few.
    private(set) var colors: [Color] = []
    private var beats: (id: String, analysis: TrackAnalysis)?
    private weak var player: Player?

    /// Follows the playing song: its colours at once, its beats when AutoMix has measured it
    /// or its audio is held whole (asked again every 15 seconds for a while, as streaming
    /// finishes keeping it).
    func follow(_ player: Player) async {
        self.player = player
        guard let song = player.current else {
            beats = nil
            colors = []
            return
        }
        if beats?.id != song.id { beats = nil }
        colors = await Self.colors(for: song.artwork)
        for attempt in 0..<10 {
            if Task.isCancelled || player.current?.id != song.id { return }
            // Decoding a song for its beat is real work; a hot phone or Low Power Mode waits.
            if !SnowEngine.isStrained, let found = await player.measuredBeats(), player.current?.id == song.id {
                beats = (song.id, found)
                return
            }
            try? await Task.sleep(for: .seconds(attempt == 0 ? 3 : 15))
        }
    }

    /// How the bulbs shine at `date`: in time with the beat when it's known, twinkling while
    /// music plays without one, resting otherwise and always with Reduce Motion.
    func pattern(at date: Date, reduceMotion: Bool) -> LightShow.Pattern {
        guard !reduceMotion, let player, let current = player.current, player.timeAnchor.rate > 0 else { return .resting }
        if let beats, beats.id == current.id,
           let beat = LightShow.beat(in: beats.analysis, at: player.soundPosition(at: date)) {
            return .onBeat(index: beat.index, progress: beat.progress)
        }
        return .twinkling
    }

    /// Up to five bright colours of a cover, each a hue of its own. A cover with fewer than
    /// three is joined by the classic set, so the string never goes all one colour.
    private static func colors(for artwork: Artwork?) async -> [Color] {
        guard let url = artwork?.url(pixels: PaletteModel.pixels),
              let image = await ImagePipeline.shared.image(url, pixels: PaletteModel.pixels) else { return [] }
        let palette = PaletteExtractor.palette(for: image)
        var hues: [(hue: Double, saturation: Double)] = []
        for color in palette.mesh {
            let (hue, saturation) = hueAndSaturation(color.resolve(in: EnvironmentValues()))
            guard saturation > 0.22, !hues.contains(where: { distance($0.hue, hue) < 0.07 }) else { continue }
            hues.append((hue, saturation))
        }
        let own = hues.prefix(5).map { Color(hue: $0.hue, saturation: max($0.saturation, 0.62), brightness: 1) }
        guard own.count < 3 else { return own }
        var mixed: [Color] = []
        for index in 0..<5 {
            if index % 2 == 0, index / 2 < own.count { mixed.append(own[index / 2]) } else { mixed.append(LightsPainter.classic[index]) }
        }
        return mixed
    }

    private static func distance(_ a: Double, _ b: Double) -> Double {
        let d = abs(a - b)
        return min(d, 1 - d)
    }

    private static func hueAndSaturation(_ color: Color.Resolved) -> (Double, Double) {
        let r = Double(color.red), g = Double(color.green), b = Double(color.blue)
        let high = max(r, g, b), low = min(r, g, b), range = high - low
        guard high > 0, range > 0 else { return (0, 0) }
        var hue: Double
        if high == r { hue = (g - b) / range } else if high == g { hue = 2 + (b - r) / range } else { hue = 4 + (r - g) / range }
        hue /= 6
        if hue < 0 { hue += 1 }
        return (hue, range / high)
    }
}

/// A garland of lights in swags across the top of Home, in season. It draws only while on
/// screen and never takes a touch.
struct FairyLightString: View {
    @Environment(AppModel.self) private var model
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var onScreen = true
    @State private var inSeason = FestiveSeason.isSnowing(on: .now)
    @State private var isStrained = SnowEngine.isStrained

    /// Resting, as with Reduce Motion, on a hot phone or in Low Power Mode, the same as the
    /// player's lights.
    private var rests: Bool { reduceMotion || isStrained }

    var body: some View {
        if model.settings.festiveLights, inSeason {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !onScreen || scenePhase != .active || rests)) { timeline in
                Canvas { context, size in
                    let lights = FestiveLights.shared
                    LightsPainter(isDark: colorScheme == .dark,
                                  time: rests ? 0 : timeline.date.timeIntervalSinceReferenceDate,
                                  pattern: lights.pattern(at: timeline.date, reduceMotion: rests),
                                  colors: lights.colors, scale: 1.12)
                        .drawGarland(in: size, context: &context)
                }
            }
            .frame(height: 44)
            .onScrollVisibilityChange(threshold: 0.05) { onScreen = $0 }
            .task {
                while !Task.isCancelled {
                    let strained = SnowEngine.isStrained
                    if strained != isStrained { isStrained = strained }
                    try? await Task.sleep(for: .seconds(2))
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
            .transition(.opacity)
        }
    }
}
