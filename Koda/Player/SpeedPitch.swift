import KodaCore
import SwiftUI

extension Player {
    /// Songs aren't playing as recorded: something to show, and to have a way back from.
    var isAltered: Bool { restingRate != 1 || pitch != 0 }

    /// "1.25×", "+2" or both, for what is heard now.
    var alteredLabel: String {
        [restingRate == 1 ? nil : Self.name(speed: restingRate), pitch == 0 ? nil : Self.name(pitch: pitch)]
            .compactMap { $0 }.joined(separator: " · ")
    }

    static func name(speed: Double) -> String {
        speed.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }

    static func name(pitch: Int) -> String {
        pitch > 0 ? "+\(pitch)" : pitch < 0 ? "−\(-pitch)" : "Normal"
    }

    /// The same for VoiceOver.
    var alteredDescription: String {
        [restingRate == 1 ? nil : "Speed \(restingRate.formatted(.number.precision(.fractionLength(0...2)))) times",
         pitch == 0 ? nil : "pitch \(Self.spoken(pitch: pitch))"].compactMap { $0 }.joined(separator: ", ")
    }

    static func spoken(pitch: Int) -> String {
        guard pitch != 0 else { return "Normal" }
        return "\(abs(pitch)) \(abs(pitch) == 1 ? "semitone" : "semitones") \(pitch > 0 ? "up" : "down")"
    }
}

/// Opens the speed and pitch sheet from a song's menu, saying under it what is set.
struct SpeedPitchMenuItem: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player

    var body: some View {
        Button { app.isAdjustingSpeed = true } label: {
            Label("Speed and Pitch…", systemImage: "gauge.with.dots.needle.67percent")
            if player.isAltered { Text(player.alteredLabel) }
        }
    }
}

/// At the top of Now Playing while songs aren't playing as recorded; a tap opens the sheet.
struct SpeedPitchPill: View {
    @Environment(AppModel.self) private var app
    @Environment(Player.self) private var player

    var body: some View {
        Button { app.isAdjustingSpeed = true } label: {
            Text(player.alteredLabel)
                .font(.scaled(.footnote).weight(.semibold).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
                .contentTransition(.numericText())
                .padding(.horizontal, 12)
                .frame(height: 30)
                .glassEffect(.regular.interactive(), in: .capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(player.alteredDescription)
        .accessibilityHint("Changes speed and pitch")
    }
}

extension View {
    /// Shows the speed and pitch sheet when `AppModel.isAdjustingSpeed` is set and this screen is the one on top.
    func speedAndPitch(whenOnTop isOnTop: Bool) -> some View {
        modifier(SpeedPitchModifier(isOnTop: isOnTop))
    }
}

private struct SpeedPitchModifier: ViewModifier {
    let isOnTop: Bool
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.sheet(isPresented: Binding(
            get: { isOnTop && app.isAdjustingSpeed },
            set: { if isOnTop { app.isAdjustingSpeed = $0 } })) {
            SpeedPitchSheet().appEnvironment(app)
        }
    }
}

/// Two sliders, one for how fast songs play and one for how high, each heard as it is moved,
/// with the way back in the corner.
struct SpeedPitchSheet: View {
    @Environment(Player.self) private var player
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                SpeedSection()
                PitchSection()
            }
            .formStyle(.grouped)
            .navigationTitle("Speed and Pitch")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Reset") {
                        player.setSpeed(1)
                        player.setPitch(0)
                    }
                    .disabled(player.speed == 1 && player.pitch == 0)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        #if os(macOS)
        .frame(width: CGFloat(420).scaled, height: CGFloat(400).scaled)
        #endif
    }
}

private struct SpeedSection: View {
    @Environment(Player.self) private var player
    /// Where the slider is. The player follows once it rests: on the iPhone the song stops for
    /// an instant at each change, which every step of a drag would make a stutter of.
    @State private var asked = 1.0
    @State private var isEditing = false

    private static let step = 0.05

    var body: some View {
        let inRoom = player.room != nil
        Section {
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("Speed") {
                    Text(Player.name(speed: inRoom ? 1 : asked))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: asked))
                }
                .accessibilityHidden(true)
                Slider(value: position, in: Self.position(Player.speeds.lowerBound)...Self.position(Player.speeds.upperBound)) {
                    Text("Speed")
                } minimumValueLabel: {
                    Image(systemName: "tortoise.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                } maximumValueLabel: {
                    Image(systemName: "hare.fill").foregroundStyle(.secondary).accessibilityHidden(true)
                } onEditingChanged: { editing in
                    isEditing = editing
                    if !editing { player.setSpeed(asked) }
                }
                .labelsHidden()
                .accessibilityValue(asked == 1 ? "Normal" : "\(asked.formatted(.number.precision(.fractionLength(0...2)))) times")
                .accessibilityAdjustableAction { direction in
                    asked = Self.snapped(asked + (direction == .increment ? Self.step : -Self.step))
                    player.setSpeed(asked)
                }
            }
            .animation(.snappy(duration: 0.2), value: asked)
            .disabled(inRoom)
        } footer: {
            Text(inRoom ? "Everyone in a room hears the same moment, so songs play at normal speed until you leave it."
                        : "Songs keep their pitch at any speed.")
        }
        .sensoryFeedback(trigger: asked) { old, new in
            guard isEditing, old != new else { return nil }
            return new == 1 ? .impact(weight: .medium) : .selection
        }
        .task(id: asked) {
            // A step from the keyboard doesn't say it is editing.
            guard asked != player.speed else { return }
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled { player.setSpeed(asked) }
        }
        // Set elsewhere: Reset, or the Mac's menu bar.
        .onChange(of: player.speed, initial: true) { _, speed in
            if !isEditing { asked = speed }
        }
    }

    /// Halving and doubling are the same distance either side of normal, in the middle.
    private var position: Binding<Double> {
        Binding(get: { Self.position(asked) }, set: { asked = Self.snapped(pow(2, $0)) })
    }

    private static func position(_ speed: Double) -> Double { log2(speed) }

    private static func snapped(_ speed: Double) -> Double {
        Player.bounded(speed: (speed / step).rounded() * step)
    }
}

private struct PitchSection: View {
    @Environment(Player.self) private var player
    @State private var isEditing = false

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 8) {
                LabeledContent("Pitch") {
                    Text(Player.name(pitch: player.pitch))
                        .monospacedDigit()
                        .contentTransition(.numericText(value: Double(player.pitch)))
                }
                .accessibilityHidden(true)
                Slider(value: Binding(get: { Double(player.pitch) }, set: { player.setPitch(Int($0.rounded())) }),
                       in: Double(Player.pitches.lowerBound)...Double(Player.pitches.upperBound)) {
                    Text("Pitch")
                } minimumValueLabel: {
                    Image(systemName: "arrow.down").foregroundStyle(.secondary).accessibilityHidden(true)
                } maximumValueLabel: {
                    Image(systemName: "arrow.up").foregroundStyle(.secondary).accessibilityHidden(true)
                } onEditingChanged: { isEditing = $0 }
                .labelsHidden()
                .accessibilityValue(Player.spoken(pitch: player.pitch))
                .accessibilityAdjustableAction { player.setPitch(player.pitch + ($0 == .increment ? 1 : -1)) }
            }
            .animation(.snappy(duration: 0.2), value: player.pitch)
        } footer: {
            VStack(alignment: .leading, spacing: 8) {
                if player.isPitchUnavailable {
                    Label("This song's pitch can't be changed here, so it plays as recorded.", systemImage: "exclamationmark.triangle")
                }
                Text("In semitones, up to an octave either way, without changing the speed. Both stay as you set them for every song until you reset them.")
            }
        }
        .sensoryFeedback(trigger: player.pitch) { old, new in
            guard isEditing, old != new else { return nil }
            return new == 0 ? .impact(weight: .medium) : .selection
        }
    }
}
