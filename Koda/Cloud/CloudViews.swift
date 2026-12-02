import SwiftUI

// The pieces Koda Cloud's screens are drawn from. They take plain values and know nothing of
// the app, so they read the same in Settings, in the pairing sheet and in previews.

/// What the account is doing, as the header shows it.
enum CloudStatus: Equatable {
    case off, upToDate, syncing, attention

    var badge: String? {
        switch self {
        case .off: nil
        case .upToDate: "checkmark"
        case .syncing: "arrow.triangle.2.circlepath"
        case .attention: "exclamationmark"
        }
    }

    var badgeTint: Color {
        switch self {
        case .attention: .orange
        default: .green
        }
    }
}

/// Koda Cloud's mark: a cloud on a cyan tile, as Settings draws its icons, with a small badge
/// for the account's state that changes in place.
struct CloudMark: View {
    var status: CloudStatus = .off
    var size: CGFloat = 64
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.27, style: .continuous)
            .fill(LinearGradient(colors: [Color(red: 0.36, green: 0.78, blue: 0.98), Color(red: 0.12, green: 0.52, blue: 0.95)],
                                 startPoint: .top, endPoint: .bottom))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: "cloud.fill")
                    .font(.system(size: size * 0.46, weight: .semibold))
                    .foregroundStyle(.white)
                    .offset(y: size * 0.02)
            }
            .overlay(alignment: .bottomTrailing) {
                if let badge = status.badge {
                    Image(systemName: badge)
                        .font(.system(size: size * 0.2, weight: .bold))
                        .foregroundStyle(.white)
                        .contentTransition(.symbolEffect(.replace))
                        .symbolEffect(.rotate, options: .repeat(.continuous), isActive: status == .syncing && !reduceMotion)
                        .frame(width: size * 0.38, height: size * 0.38)
                        .background(status.badgeTint, in: .circle)
                        .overlay(Circle().strokeBorder(.background, lineWidth: size * 0.045))
                        .offset(x: size * 0.1, y: size * 0.1)
                        .transition(.scale.combined(with: .opacity))
                }
            }
            .animation(reduceMotion ? nil : .spring(duration: 0.4, bounce: 0.3), value: status)
            .accessibilityHidden(true)
    }
}

/// The mark, a title and a line under it, centred: the top of a Koda Cloud screen.
struct CloudHero: View {
    var status: CloudStatus = .off
    let title: String
    let message: String

    var body: some View {
        VStack(spacing: 10) {
            CloudMark(status: status)
                .padding(.bottom, 4)
            Text(title)
                .font(.title2.bold())
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .contentTransition(.opacity)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }
}

/// The 8-letter pairing code, in two groups of four so it reads at a glance. Each cell is a
/// split-flap: it riffles through a few letters and lands on its own, one cell after another.
struct PairingCodeView: View {
    let code: String

    var body: some View {
        let letters = Array(code.uppercased())
        HStack(spacing: 14) {
            ForEach([0, 4], id: \.self) { start in
                HStack(spacing: 6) {
                    ForEach(start..<min(start + 4, letters.count), id: \.self) { i in
                        FlapCell(letter: letters[i], delay: 0.35 + Double(i) * 0.07, flips: 4 + i)
                    }
                }
            }
        }
        .accessibilityElement()
        .accessibilityLabel("Code \(letters.map(String.init).joined(separator: " "))")
    }
}

private struct FlapCell: View {
    let letter: Character
    let delay: Double
    let flips: Int
    @State private var shown: Character = " "
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private static let riffle = Array("ABCDEFGHJKLMNPQRSTUVWXYZ23456789")

    var body: some View {
        ZStack {
            Text(String(shown))
                .font(.system(size: 26, weight: .semibold, design: .monospaced))
                .id(shown)
                .transition(FlapTransition())
            // The split between a flap's halves.
            Rectangle()
                .fill(.background.opacity(0.7))
                .frame(height: 1)
        }
        .frame(width: 34, height: 46)
        .background(.fill.tertiary, in: .rect(cornerRadius: 9, style: .continuous))
        .clipShape(.rect(cornerRadius: 9, style: .continuous))
        .task(id: letter) {
            guard !reduceMotion else {
                shown = letter
                return
            }
            try? await Task.sleep(for: .seconds(delay))
            for _ in 0..<flips {
                withAnimation(.easeIn(duration: 0.06)) { shown = Self.riffle.randomElement() ?? letter }
                try? await Task.sleep(for: .milliseconds(62))
            }
            withAnimation(.spring(duration: 0.32, bounce: 0.35)) { shown = letter }
        }
    }
}

/// A flap falling over its hinge: the new letter comes down from the top, the old one goes under.
private struct FlapTransition: Transition {
    func body(content: Content, phase: TransitionPhase) -> some View {
        content
            .rotation3DEffect(.degrees(phase == .willAppear ? -90 : phase == .didDisappear ? 90 : 0),
                              axis: (x: 1, y: 0, z: 0), perspective: 0.6)
            .opacity(phase.isIdentity ? 1 : 0)
    }
}

/// Three small squares rising in turn: something is on its way. Still with Reduce Motion.
struct WaitingSquares: View {
    var tint: Color = .secondary
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 4) {
                ForEach(0..<3, id: \.self) { k in
                    let wave = reduceMotion ? 0 : max(0, sin(t * 5 - Double(k) * 0.9))
                    RoundedRectangle(cornerRadius: 1.6, style: .continuous)
                        .fill(tint)
                        .frame(width: 6, height: 6)
                        .offset(y: -4 * wave)
                        .opacity(0.45 + 0.55 * wave)
                }
            }
        }
        .frame(height: 12)
        .accessibilityHidden(true)
    }
}

/// The air behind pairing: a slow mesh of Koda Cloud's blues that turns lime when it works and
/// cools to grey when it doesn't. Faint, so text over it reads as it would on the sheet.
struct PairingBackdrop: View {
    enum Mood { case blue, lime, gray }
    let mood: Mood
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: reduceMotion)) { timeline in
            let t = reduceMotion ? 0 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 3600)
            MeshGradient(width: 3, height: 3, points: Self.points(at: t), colors: colors)
        }
        .opacity(colorScheme == .dark ? 0.42 : 0.3)
        .animation(.smooth(duration: 1.2), value: mood)
        .accessibilityHidden(true)
    }

    /// The edges stay put; the middle row wanders slowly.
    private static func points(at t: Double) -> [SIMD2<Float>] {
        let left = Float(0.5 + 0.12 * sin(t * 0.31))
        let right = Float(0.5 + 0.12 * cos(t * 0.27))
        let middle = SIMD2<Float>(Float(0.5 + 0.16 * sin(t * 0.23)), Float(0.48 + 0.14 * cos(t * 0.19)))
        return [SIMD2(0, 0), SIMD2(0.5, 0), SIMD2(1, 0),
                SIMD2(0, left), middle, SIMD2(1, right),
                SIMD2(0, 1), SIMD2(0.5, 1), SIMD2(1, 1)]
    }

    private var colors: [Color] {
        let (a, b, c): (Color, Color, Color) = switch mood {
        case .blue: (Color(red: 0.36, green: 0.78, blue: 0.98), Color(red: 0.12, green: 0.52, blue: 0.95), Color(red: 0.24, green: 0.2, blue: 0.74))
        case .lime: (Color(red: 0.61, green: 0.91, blue: 0.25), Color(red: 0.3, green: 0.8, blue: 0.5), Color(red: 0.2, green: 0.62, blue: 0.85))
        case .gray: (Color(white: 0.6), Color(white: 0.45), Color(red: 0.9, green: 0.55, blue: 0.25))
        }
        let clear = b.opacity(0)
        return [a, clear, b,
                clear, clear, clear,
                c, clear, a]
    }
}

/// The 24 recovery words, numbered, in two columns; hidden under a blur until asked for, so
/// they aren't shown to whoever is looking over a shoulder.
struct RecoveryWordsGrid: View {
    let words: [String]
    var revealed: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let half = (words.count + 1) / 2
        HStack(alignment: .top, spacing: 24) {
            ForEach([0, half], id: \.self) { start in
                VStack(alignment: .leading, spacing: 9) {
                    ForEach(start..<min(start + half, words.count), id: \.self) { i in
                        HStack(spacing: 10) {
                            Text("\(i + 1)")
                                .font(.footnote.monospacedDigit())
                                .foregroundStyle(.tertiary)
                                .frame(width: 20, alignment: .trailing)
                            Text(words[i])
                                .font(.body.monospaced())
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(18)
        .blur(radius: revealed ? 0 : 9)
        .overlay {
            if !revealed {
                Label("Tap to Show", systemImage: "eye.fill")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 10)
                    .glassEffect(.regular, in: .capsule)
                    .transition(.opacity)
            }
        }
        .background(.fill.quaternary, in: .rect(cornerRadius: 18, style: .continuous))
        .animation(reduceMotion ? nil : .smooth(duration: 0.35), value: revealed)
        .accessibilityElement(children: revealed ? .combine : .ignore)
        .accessibilityLabel(revealed ? "" : "Recovery words, hidden")
    }
}
