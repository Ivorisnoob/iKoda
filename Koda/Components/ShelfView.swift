import KodaCore
import SwiftUI

/// A titled, horizontally scrolling row of cards.
struct ShelfView<Content: View>: View {
    let title: String
    var strapline: String?
    var seeAll: Route?
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: title, strapline: strapline, seeAll: seeAll)
                .padding(.horizontal, 20)
            ScrollView(.horizontal) {
                LazyHStack(alignment: .top, spacing: 14) {
                    content()
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, 20, for: .scrollContent)
        }
    }
}

struct SectionHeader: View {
    let title: String
    var strapline: String?
    var seeAll: Route?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let strapline {
                Text(strapline)
                    .font(.scaled(.caption).weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
            }
            if let seeAll {
                NavigationLink(value: seeAll) {
                    HStack(spacing: 4) {
                        Text(title).font(.scaled(.title3).bold())
                        Image(systemName: "chevron.right")
                            .font(.scaled(.subheadline).weight(.bold))
                            .foregroundStyle(.secondary)
                    }
                    .foregroundStyle(.primary)
                }
                .buttonStyle(.plain)
            } else {
                Text(title).font(.scaled(.title3).bold())
            }
        }
        .accessibilityAddTraits(.isHeader)
    }
}

/// A shelf of any music items, from a browse response.
struct ItemShelf: View {
    let shelf: Shelf
    var onPlay: (Song) -> Void

    var body: some View {
        ShelfView(title: shelf.title, strapline: shelf.strapline, seeAll: Route.seeAll(shelf)) {
            ForEach(shelf.items) { item in
                ItemCard(item: item, onPlay: onPlay)
            }
        }
    }
}

/// The rest of the account's Home, after Koda's own rows: more of YouTube Music's shelves each
/// time the last of them comes into view, until there are none. Lazy on its own, since the
/// Mac's page is not: nothing is asked for until this is scrolled to.
struct MoreShelves: View {
    let list: PagedList<Shelf>
    @Environment(Player.self) private var player

    var body: some View {
        LazyVStack(alignment: .leading, spacing: Platform.isMac ? MacMetrics.sectionSpacing : 30) {
            ForEach(Array(list.items.enumerated()), id: \.element.id) { index, shelf in
                row(shelf)
                    .onAppear { if index >= list.items.count - 2 { loadMore() } }
            }
            PagedListFooter(list: list)
                // Not after a failure: its message appearing is no reason to ask again.
                .onAppear { if list.items.isEmpty, list.failure == nil { loadMore() } }
        }
        // Home loaded again is a new list: it starts over, and its foot asks again.
        .id(ObjectIdentifier(list))
    }

    @ViewBuilder
    private func row(_ shelf: Shelf) -> some View {
        if Platform.isMac {
            MacItemShelf(shelf: shelf)
        } else {
            ItemShelf(shelf: shelf) { player.startRadio(from: $0) }
        }
    }

    private func loadMore() {
        // Not the view's own task: scrolling past would cancel a page already on its way.
        Task { await list.loadMore() }
    }
}

/// Under a list still being read: a spinner while there is more, or what went wrong, with a way
/// to ask again. Nothing once the list is whole.
struct PagedListFooter<Item: Identifiable & Sendable>: View where Item.ID: Sendable {
    let list: PagedList<Item>

    var body: some View {
        if let failure = list.failure {
            VStack(spacing: 10) {
                Text("Couldn't Load More").font(.scaled(.headline))
                Text(failure.friendlyMessage)
                    .font(.scaled(.subheadline))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Try Again") { Task { await list.loadMore() } }
                    .buttonStyle(.glass)
            }
            .frame(maxWidth: .infinity)
            .padding(20)
        } else if !list.isComplete {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(20)
        }
    }
}

/// Songs in columns of four rows that page sideways, the way Quick picks are laid out.
struct SongColumnsShelf: View {
    let title: String
    var strapline: String?
    var seeAll: Route?
    let songs: [Song]
    var onPlay: (Int) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: title, strapline: strapline, seeAll: seeAll)
                .padding(.horizontal, 20)
            ScrollView(.horizontal) {
                LazyHGrid(rows: Array(repeating: GridItem(.fixed(60), spacing: 0), count: min(4, max(1, songs.count))), spacing: 20) {
                    ForEach(Array(songs.enumerated()), id: \.offset) { index, song in
                        SongRow(song: song) { onPlay(index) }
                            .containerRelativeFrame(.horizontal) { width, _ in width - 64 }
                    }
                }
                .scrollTargetLayout()
            }
            .scrollIndicators(.hidden)
            .scrollTargetBehavior(.viewAligned)
            .contentMargins(.horizontal, 20, for: .scrollContent)
        }
    }
}
