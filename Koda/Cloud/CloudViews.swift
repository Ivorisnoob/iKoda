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

/// The 8-letter pairing code, a letter to a cell, in two groups of four so it reads at a glance.
struct PairingCodeView: View {
    let code: String

    var body: some View {
        let letters = Array(code.uppercased())
        HStack(spacing: 14) {
            ForEach([0, 4], id: \.self) { start in
                HStack(spacing: 6) {
                    ForEach(start..<min(start + 4, letters.count), id: \.self) { i in
                        Text(String(letters[i]))
                            .font(.system(size: 26, weight: .semibold, design: .monospaced))
                            .frame(width: 34, height: 46)
                            .background(.fill.tertiary, in: .rect(cornerRadius: 9, style: .continuous))
                    }
                }
            }
        }
        .textSelection(.enabled)
        .accessibilityElement()
        .accessibilityLabel("Code \(letters.map(String.init).joined(separator: " "))")
    }
}

/// The six digits both screens show, as one number in two halves.
struct PairingDigits: View {
    let digits: String
    var dimmed = false

    var body: some View {
        Text(digits.prefix(3) + "\u{2009}" + digits.suffix(3))
            .font(.system(size: 60, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .tracking(2)
            .foregroundStyle(dimmed ? .secondary : .primary)
            .contentTransition(.numericText())
            .accessibilityLabel(digits.map(String.init).joined(separator: " "))
    }
}

/// A large symbol, a title and a line: the outcome of a step.
struct CloudOutcome: View {
    let symbol: String
    let tint: Color
    let title: String
    let message: String
    @State private var shown = false

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: symbol)
                .font(.system(size: 64, weight: .regular))
                .foregroundStyle(.white, tint)
                .symbolRenderingMode(.palette)
                .symbolEffect(.bounce, value: shown)
            Text(title).font(.title2.bold())
            Text(message)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear { shown = true }
        .accessibilityElement(children: .combine)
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
