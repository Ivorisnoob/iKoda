import KodaCore
import SwiftUI

/// "Your 2026 Recap is here": the once-a-season greeting (`RecapSplash`) that tells a listener
/// their year is ready, with a first look at it (the covers they kept coming back to, the top
/// song, the hours) and the way in. Drawn as Recap draws itself: the covers' own colours moving
/// behind, a fan of sleeves, the serif title. iPhone only, as Recap is.
struct RecapSplashView: View {
    let preview: RecapPreview
    /// See My Recap; the caller opens it once this sheet has gone.
    let open: () -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var colors = RecapColors()
    /// The fan and the lines come in once the sheet has risen.
    @State private var isShown = false
    @State private var hours = 0
    @ScaledMetric(relativeTo: .largeTitle) private var coverSize: CGFloat = 132

    private var covers: [Artwork] { preview.topSongs.compactMap(\.artwork) }
    private var year: String { String(Calendar.current.component(.year, from: preview.period.start)) }
    private var heardHours: Int { max(Int((preview.heard / 3600).rounded()), 1) }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            CoverFan(covers: Array(covers.prefix(3)), size: coverSize)
                .frame(width: coverSize * 1.7, height: coverSize * 1.5)
                .scaleEffect(isShown || reduceMotion ? 1 : 0.86)
                .offset(y: isShown || reduceMotion ? 0 : 30)
                .opacity(isShown ? 1 : 0)
            Spacer(minLength: 24)
            VStack(spacing: 10) {
                Text(preview.period.inProgress ? "Recap · So Far" : "Recap · New")
                    .font(.scaled(.caption).weight(.semibold))
                    .textCase(.uppercase)
                    .foregroundStyle(.white.opacity(0.7))
                Text("Your \(year) Recap is here")
                    .font(.scaledSystem(size: 38, weight: .bold, design: .serif))
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .minimumScaleFactor(0.7)
                    .accessibilityAddTraits(.isHeader)
            }
            .opacity(isShown ? 1 : 0)
            .offset(y: isShown || reduceMotion ? 0 : 12)
            peek
                .padding(.top, 22)
                .opacity(isShown ? 1 : 0)
            Spacer(minLength: 28)
            VStack(spacing: 6) {
                Button {
                    open()
                    dismiss()
                } label: {
                    Text("See My Recap")
                        .font(.scaled(.body).weight(.semibold))
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 4)
                }
                .buttonStyle(.glass)
                .controlSize(.large)
                Button("Later") { dismiss() }
                    .font(.scaled(.body))
                    .foregroundStyle(.white.opacity(0.8))
                    .buttonStyle(.plain)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity)
                    .contentShape(.rect)
            }
        }
        .padding(.horizontal, 28)
        .padding(.bottom, 8)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background { RecapMesh(colors: colors.mesh, speed: 0.5).ignoresSafeArea() }
        .environment(\.colorScheme, .dark)
        .presentationBackground(.black)
        .task(id: covers) { await colors.load(covers) }
        .task {
            // Let the sheet finish rising, then the record slides into view and the hours count up.
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 0 : 250))
            withAnimation(reduceMotion ? .easeOut(duration: 0.2) : .spring(duration: 0.7, bounce: 0.25)) { isShown = true }
            try? await Task.sleep(for: .milliseconds(reduceMotion ? 0 : 200))
            withAnimation(reduceMotion ? nil : .smooth(duration: 1.2)) { hours = heardHours }
        }
        .sensoryFeedback(.success, trigger: isShown) { _, shown in shown }
    }

    /// The first look: the song they kept returning to, and how long they listened.
    private var peek: some View {
        VStack(spacing: 14) {
            if let song = preview.topSongs.first {
                HStack(spacing: 12) {
                    ArtworkView(artwork: song.artwork, size: 46, cornerRadius: 8)
                        .background(Color(white: 0.2), in: .rect(cornerRadius: 8, style: .continuous))
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Your top song")
                            .font(.scaled(.caption))
                            .foregroundStyle(.white.opacity(0.65))
                        Text(song.title)
                            .font(.scaled(.headline))
                            .foregroundStyle(.white)
                        Text(song.artistLine)
                            .font(.scaled(.subheadline))
                            .foregroundStyle(.white.opacity(0.75))
                    }
                    .lineLimit(1)
                    Spacer(minLength: 0)
                }
                .padding(10)
                .padding(.trailing, 6)
                .glassEffect(.clear, in: .rect(cornerRadius: 18, style: .continuous))
                .accessibilityElement(children: .combine)
            }
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Text(hours.formatted())
                    .font(.scaledSystem(size: 30, weight: .bold, design: .serif).monospacedDigit())
                    .contentTransition(.numericText(value: Double(hours)))
                Text(heardHours == 1 ? "hour of listening" : "hours of listening")
                    .font(.scaled(.body))
                    .foregroundStyle(.white.opacity(0.75))
            }
            .foregroundStyle(.white)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(heardHours.counted("hour of listening", "hours of listening"))
        }
    }
}
