import KodaCore
import SwiftUI

/// The present's Christmas Mix as a page of its own, laid out as a playlist's: its cover (the
/// mix's covers fanned on pine-green paper), the title, Play and Shuffle, then the songs. The
/// title moves up into the bar once the header scrolls away, as on every collection page.
struct ChristmasMixView: View {
    let songs: [Song]
    @Environment(Player.self) private var player
    @Environment(Library.self) private var library

    static let title = "Christmas Mix"
    private var year: Int { FestiveSeason.christmasYear(of: .now) }
    private var about: String {
        "Your present from Koda: December's favourites, songs you came back to, and the best of your \(String(year))."
    }

    var body: some View {
        if Platform.isMac { macBody } else { phoneBody }
    }

    private var phoneBody: some View {
        ScrollView {
            VStack(spacing: 24) {
                VStack(spacing: 0) {
                    ChristmasMixCover(songs: songs, size: 248)
                        .shadow(color: .black.opacity(0.25), radius: 24, y: 12)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                    CollectionHeader(artwork: nil, title: Self.title, byline: "A present from Koda",
                                     detail: songListDetail(songs), description: about, accent: .red,
                                     showsArtwork: false,
                                     play: { player.play(songs) }, shuffle: { shuffle() })
                }
                LazyVStack(spacing: 0) {
                    ForEach(Array(songs.enumerated()), id: \.element.id) { index, song in
                        SongRow(song: song) { player.play(songs, startAt: index) }
                    }
                }
                .padding(.horizontal, 20)
            }
            .padding(.bottom, 32)
        }
        .background { ChristmasGlow() }
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .revealsTitle(Self.title, after: 320)
        .toolbar {
            Menu("More", systemImage: "ellipsis") { moreItems }
        }
    }

    private var macBody: some View {
        MacPage(spacing: 28) {
            MacCollectionHeader(kind: "Your Present", title: Self.title, byline: "A present from Koda",
                                detail: songListDetail(songs), description: about,
                                canPlay: !songs.isEmpty,
                                play: { player.play(songs) }, shuffle: { shuffle() }) { side in
                ChristmasMixCover(songs: songs, size: side, cornerRadius: 12)
            } actions: {
                MacMoreMenu { moreItems }
            }
            MacTrackList(songs: songs) { player.play(songs, startAt: $0) }
        }
        .navigationTitle(Self.title)
    }

    @ViewBuilder
    private var moreItems: some View {
        Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { player.addToQueue(songs) }
        AddToPlaylistMenu(songs: songs)
        Button("Save as Playlist", systemImage: "text.badge.plus") {
            _ = library.createPlaylist(named: "\(Self.title) \(String(year))", songs: songs)
        }
    }

    private func shuffle() {
        player.play(songs, startAt: Int.random(in: 0..<max(songs.count, 1)), shuffled: true)
    }
}

/// The mix's cover: three of its covers fanned like a hand of cards on pine-green wrapping
/// paper, the year in gold under them.
struct ChristmasMixCover: View {
    let songs: [Song]
    let size: CGFloat
    var cornerRadius: CGFloat = 14

    private var covers: [Artwork] {
        var seen = Set<URL?>()
        return Array(songs.compactMap(\.artwork).filter { seen.insert($0.url(pixels: 120)).inserted }.prefix(3))
    }

    var body: some View {
        let covers = covers
        let side = size * 0.4
        ZStack {
            WrappingPaper(colors: PresentDrawing.pine)
            ZStack {
                ForEach(Array(covers.enumerated()), id: \.offset) { index, cover in
                    let turn = covers.count == 1 ? 0 : (Double(index) - Double(covers.count - 1) / 2) * 12
                    ArtworkView(artwork: cover, size: side, cornerRadius: side * 0.08)
                        .background(Color(white: 0.2), in: .rect(cornerRadius: side * 0.08))
                        .shadow(color: .black.opacity(0.35), radius: side * 0.08, y: side * 0.04)
                        .rotationEffect(.degrees(turn), anchor: .bottom)
                        .offset(x: CGFloat(turn) * side * 0.022)
                        .zIndex(index == covers.count / 2 ? 10 : Double(index))
                }
            }
            .offset(y: -size * 0.06)
            Text("Christmas \(String(FestiveSeason.christmasYear(of: .now)))")
                .font(.system(size: size * 0.065, weight: .semibold, design: .serif).italic())
                .foregroundStyle(PresentDrawing.gold)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, size * 0.08)
        }
        .frame(width: size, height: size)
        .clipShape(.rect(cornerRadius: cornerRadius, style: .continuous))
        .accessibilityHidden(true)
    }
}

/// Pine green and a touch of red behind the top of the page, fading into the background.
private struct ChristmasGlow: View {
    var body: some View {
        LinearGradient(colors: [PresentDrawing.pine[0].opacity(0.5), PresentDrawing.paper[0].opacity(0.12), .clear],
                       startPoint: .top, endPoint: .bottom)
            .frame(height: 520)
            .frame(maxHeight: .infinity, alignment: .top)
            .ignoresSafeArea()
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}
