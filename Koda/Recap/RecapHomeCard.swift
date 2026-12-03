import KodaCore
import SwiftUI

/// Home's Recap card, there only when a recap is due (`RecapModel.homeMoment`): the period's
/// covers fanned over their colours, a tap for the whole Recap and a play button for its story.
struct RecapHomeCard: View {
    let preview: RecapPreview
    let play: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.displayScale) private var scale
    @State private var colors = RecapColors()
    @State private var taps = 0
    @ScaledMetric(relativeTo: .largeTitle) private var coverSize: CGFloat = 92

    private var covers: [Artwork] { preview.topSongs.compactMap(\.artwork) }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 26, style: .continuous)
        NavigationLink(value: Route.recap(preview.period)) {
            HStack(alignment: .bottom, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(preview.period.inProgress ? "Recap · So Far" : "Recap · New")
                        .font(.scaled(.caption).weight(.semibold))
                        .textCase(.uppercase)
                        .foregroundStyle(.white.opacity(0.75))
                    Text(preview.period.storyTitle)
                        .font(.scaledSystem(size: 30, weight: .bold, design: .serif))
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.75)
                    Text("\(preview.heard.recapMinutes.formatted()) minutes · your top songs, artists and more")
                        .font(.scaled(.subheadline))
                        .foregroundStyle(.white.opacity(0.8))
                        .lineLimit(2)
                    // Room for the play button, which sits over the card rather than inside the link.
                    Color.clear.frame(height: 52)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                CoverFan(covers: Array(covers.prefix(3)), size: coverSize)
                    .frame(width: coverSize * 1.5, height: coverSize * 1.5)
                    .padding(.bottom, 20)
            }
            .padding(20)
            .background { RecapMesh(colors: colors.mesh, speed: 0.6) }
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(0.08), lineWidth: 0.5))
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .recapZoomSource(preview.period)
        .overlay(alignment: .bottomLeading) {
            Button {
                taps += 1
                play()
            } label: {
                Label("Play", systemImage: "play.fill")
                    .font(.scaled(.body).weight(.semibold))
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .padding(20)
            .accessibilityLabel("Play \(preview.period.storyTitle)")
            .sensoryFeedback(.impact(weight: .medium), trigger: taps)
        }
        .environment(\.colorScheme, .dark)
        .task(id: covers) { await colors.load(covers) }
        // The story behind the card, fetched while it sits on Home, so Play opens it whole.
        .task(id: preview.id) {
            guard let recap = await app.recap.recap(preview.period), recap.hasStory else { return }
            await app.recap.loadPhotos(for: Array(recap.topArtists.prefix(5)), music: app.music, known: app.home.artistPhotos)
            let story = await Task.detached(priority: .utility) { RecapStory(recap) }.value
            await RecapPreload.story(story, app: app, scale: scale)
        }
        .accessibilityElement(children: .contain)
    }
}
