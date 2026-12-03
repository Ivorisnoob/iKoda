import KodaCore
import SwiftUI

/// A recap as a picture to share: tall for a story, or square for a post, the figures shown or
/// left off. The share sheet's own Save Image keeps it in Photos.
struct RecapShareSheet: View {
    let recap: Recap
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var layout: RecapShareCard.Layout = .story
    @State private var showsNumbers = true
    @State private var covers: [URL: PlatformImage] = [:]
    @State private var colors = RecapColors()
    @State private var rendered: Image?
    @State private var isReady = false

    private struct RenderKey: Equatable {
        var layout: RecapShareCard.Layout
        var showsNumbers: Bool
        var isReady: Bool
    }

    private var card: RecapShareCard {
        RecapShareCard(recap: recap, layout: layout, showsNumbers: showsNumbers, covers: covers,
                       artistPhoto: recap.topArtists.first.flatMap(app.recap.photo(of:)), mesh: colors.mesh)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                // The card as it will be shared, fitted to the sheet.
                card
                    .frame(width: layout.size.width, height: layout.size.height)
                    .scaleEffect(layout == .story ? 0.82 : 0.9)
                    .frame(width: layout.size.width * (layout == .story ? 0.82 : 0.9),
                           height: layout.size.height * (layout == .story ? 0.82 : 0.9))
                    .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
                    .frame(maxHeight: .infinity)
                    .animation(.smooth, value: layout)
                    .accessibilityLabel("Your \(recap.period.title) Recap, as it will be shared")

                Picker("Shape", selection: $layout) {
                    ForEach(RecapShareCard.Layout.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                Toggle("Show Numbers", isOn: $showsNumbers)

                if let rendered {
                    ShareLink(item: rendered, preview: SharePreview("My \(recap.period.title) on Koda", image: rendered)) {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .font(.scaled(.body).weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                } else {
                    Button {} label: {
                        Label("Share", systemImage: "square.and.arrow.up")
                            .font(.scaled(.body).weight(.semibold))
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.glass)
                    .controlSize(.large)
                    .disabled(true)
                }
            }
            .padding(20)
            .navigationTitle("Share Recap")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done", systemImage: "checkmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.large])
        .task { await prepare() }
        .task(id: RenderKey(layout: layout, showsNumbers: showsNumbers, isReady: isReady)) { render() }
    }

    /// Every picture the card shows, loaded before it is drawn: a renderer draws once and
    /// doesn't wait for images.
    private func prepare() async {
        var artworks = recap.topSongs.prefix(3).compactMap(\.song.artwork)
        if let artist = recap.topArtists.first,
           let face = app.recap.photo(of: artist) ?? artist.topSongs.first?.artwork {
            artworks.append(face)
        }
        await colors.load(Array(artworks.prefix(3)))
        var loaded: [URL: PlatformImage] = [:]
        for artwork in artworks {
            let url = artwork.url(pixels: RecapShareCard.pixels)
            if let image = await ImagePipeline.shared.image(url, pixels: RecapShareCard.pixels) { loaded[url] = image }
        }
        covers = loaded
        isReady = true
    }

    private func render() {
        guard isReady else { return }
        let renderer = ImageRenderer(content: card.environment(\.colorScheme, .dark))
        renderer.proposedSize = ProposedViewSize(layout.size)
        renderer.scale = 3
        rendered = renderer.cgImage.map { Image(decorative: $0, scale: 3) }
    }
}

/// The picture itself: the recap's colours, its name, the top song and artist, both top fives
/// and, if wanted, the figures. Its type is set at fixed sizes, not scaled: the picture is a
/// fixed size whatever the sharer's text size.
struct RecapShareCard: View {
    enum Layout: String, CaseIterable, Identifiable {
        case story, square
        var id: Self { self }
        var title: String { self == .story ? "Story" : "Square" }
        /// Points; drawn at three times this.
        var size: CGSize { self == .story ? CGSize(width: 360, height: 640) : CGSize(width: 360, height: 360) }
    }

    static let pixels = 600

    let recap: Recap
    let layout: Layout
    let showsNumbers: Bool
    let covers: [URL: PlatformImage]
    let artistPhoto: Artwork?
    let mesh: [Color]

    var body: some View {
        let square = layout == .square
        ZStack(alignment: .topLeading) {
            MeshGradient(width: 3, height: 3, points: [
                [0, 0], [0.5, 0], [1, 0],
                [0, 0.5], [0.55, 0.45], [1, 0.5],
                [0, 1], [0.5, 1], [1, 1],
            ], colors: mesh.count == 9 ? mesh : Palette.fallback.mesh, smoothsColors: true)
            Color.black.opacity(0.15)
            VStack(alignment: .leading, spacing: square ? 12 : 18) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Koda Recap")
                        .font(.system(size: 11, weight: .semibold))
                        .textCase(.uppercase)
                        .tracking(0.6)
                        .opacity(0.75)
                    Text(recap.period.storyTitle)
                        .font(.system(size: square ? 26 : 34, weight: .bold, design: .serif))
                        .lineLimit(2)
                        .minimumScaleFactor(0.7)
                }
                if !square { Spacer(minLength: 0) }
                // Each picture heads its own list, as on the story's last card.
                HStack(alignment: .top, spacing: 14) {
                    column("Top Songs", recap.topSongs.prefix(square ? 3 : 5).map(\.song.title), square: square) {
                        picture(recap.topSongs.first?.song.artwork, size: square ? 86 : 132, circle: false)
                    }
                    column("Top Artists", recap.topArtists.prefix(square ? 3 : 5).map(\.name), square: square) {
                        if let artist = recap.topArtists.first {
                            picture(artistPhoto ?? artist.topSongs.first?.artwork, size: square ? 86 : 132, circle: true)
                        } else {
                            Color.clear.frame(width: square ? 86 : 132, height: square ? 86 : 132)
                        }
                    }
                }
                if showsNumbers {
                    HStack(alignment: .top, spacing: 14) {
                        figure("Minutes", recap.heard.recapMinutes.formatted(), square: square)
                        figure("Plays", recap.plays.formatted(), square: square)
                    }
                }
                if !square { Spacer(minLength: 0) }
                HStack(spacing: 6) {
                    Image("KodaIcon")
                        .resizable()
                        .frame(width: 18, height: 18)
                        .clipShape(.rect(cornerRadius: 4.5, style: .continuous))
                    Text("Koda").font(.system(size: 13, weight: .semibold))
                }
                .opacity(0.9)
            }
            .foregroundStyle(.white)
            .padding(square ? 20 : 26)
        }
        .frame(width: layout.size.width, height: layout.size.height)
        .clipped()
    }

    private func picture(_ artwork: Artwork?, size: CGFloat, circle: Bool) -> some View {
        let shape = circle ? AnyShape(Circle()) : AnyShape(RoundedRectangle(cornerRadius: size * 0.07, style: .continuous))
        return Color.white.opacity(0.15)
            .frame(width: size, height: size)
            .overlay {
                if let url = artwork?.url(pixels: Self.pixels), let image = covers[url] {
                    Image(platformImage: image).resizable().scaledToFill()
                }
            }
            .clipShape(shape)
            .shadow(color: .black.opacity(0.3), radius: 10, y: 6)
    }

    private func column(_ title: String, _ names: [String], square: Bool, @ViewBuilder picture: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: square ? 12 : 18) {
            picture()
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.system(size: 10, weight: .semibold))
                    .textCase(.uppercase)
                    .opacity(0.7)
                ForEach(Array(names.enumerated()), id: \.offset) { index, name in
                    Text("\(index + 1)  \(name)")
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func figure(_ title: String, _ value: String, square: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title)
                .font(.system(size: 10, weight: .semibold))
                .textCase(.uppercase)
                .opacity(0.7)
            Text(value)
                .font(.system(size: square ? 24 : 32, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
