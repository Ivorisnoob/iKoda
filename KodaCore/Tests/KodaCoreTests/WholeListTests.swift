import Foundation
import Testing
@testable import KodaCore

/// See All and the rest of Home: where a shelf's More leads, the lists behind it, and reading
/// them a page at a time. The artist page is a real answer; the lists are its own cards in the
/// containers YouTube Music sends them in, since the captures hold none.
@Suite struct WholeListTests {
    private let weeknd = "UClYV6hHlupm_S_ObS1W-DYw"

    private func artistPage() throws -> ArtistPage {
        try #require(Pages.artist(try fixture("artist"), id: weeknd))
    }

    /// The raw cards of one of the artist page's shelves.
    private func cards(_ title: String) throws -> [Any] {
        let carousel = try #require(try fixture("artist").objects("musicCarouselShelfRenderer").first {
            $0["header"]["musicCarouselShelfBasicHeaderRenderer"]["title"].text == title
        })
        return try #require(carousel["contents"].raw as? [Any])
    }

    private func page(_ section: [String: Any], sectionToken: String? = nil) -> JSON {
        var list: [String: Any] = ["contents": [section]]
        if let sectionToken { list["continuations"] = [["nextContinuationData": ["continuation": sectionToken]]] }
        return JSON(["contents": ["singleColumnBrowseResultsRenderer": ["tabs": [["tabRenderer": ["content": ["sectionListRenderer": list]]]]]]])
    }

    /// A grid, or what continues one, holding `cards` with `next` as its own token.
    private func grid(_ cards: [Any], next: String? = nil) -> [String: Any] {
        var grid: [String: Any] = ["items": cards]
        if let next { grid["continuations"] = [["nextContinuationData": ["continuation": next]]] }
        return grid
    }

    // MARK: Where More leads

    @Test func artistShelvesSayWhereTheRestIs() throws {
        let page = try artistPage()
        #expect(page.albums.count == 10, "YouTube sends ten of each")
        #expect(page.shelf(.albums).more == ShelfMore(browseId: "MPAD" + weeknd, params: "ggMIegYIARoCAQI%3D"))
        #expect(page.shelf(.singles).more == ShelfMore(browseId: "MPAD" + weeknd, params: "ggMIegYIAhoCAQI%3D"))
        #expect(page.shelf(.videos).more?.playlistId == "OLAK5uy_nRx2noPnJLIgL9DMxJa2IIIlRS9O6rPks")
        let live = try #require(page.shelf(.livePerformances).more), playlists = try #require(page.shelf(.playlists).more)
        #expect(live.browseId == weeknd && live.params != nil && live.playlistId == nil)
        #expect(playlists.browseId == weeknd && playlists.params != nil && playlists.params != live.params)
        #expect(page.shelf(.featuredOn).more == nil && page.shelf(.similar).more == nil, "these have no More: ten is all there are")
    }

    @Test func aSectionIsAShelfOfTheArtists() throws {
        let page = try artistPage()
        for section in ArtistPage.Section.allCases {
            let shelf = page.shelf(section)
            #expect(shelf.title == section.rawValue)
            #expect(shelf.artist == "The Weeknd")
            #expect(shelf.items.count == 10)
        }
    }

    @Test func browseShelvesKeepTheirMoreToo() throws {
        let shelves = Pages.shelves(try fixture("explore")).shelves
        #expect(shelves.first { $0.title == "New albums & singles" }?.more == ShelfMore(browseId: "FEmusic_new_releases_albums"))
        #expect(shelves.first { $0.title == "Trending" }?.more?.playlistId?.hasPrefix("OLAK5uy_") == true)
        // Quick picks' button is Play all, which opens nothing.
        #expect(Pages.shelves(try fixture("home-quick-picks")).shelves.first?.more == nil)
    }

    @Test(arguments: ["MPREb_abc", "UCsomeone"])
    func moreThatOpensAPageIsNotAList(_ id: String) {
        let carousel = JSON(["header": ["musicCarouselShelfBasicHeaderRenderer": [
            "moreContentButton": ["buttonRenderer": ["navigationEndpoint": ["browseEndpoint": ["browseId": id]]]],
        ]]])
        #expect(Pages.more(carousel) == nil)
    }

    @Test func aShelfSavedBeforeMoreStillLoads() throws {
        let old = Data(#"{"title": "Listen again", "items": []}"#.utf8)
        let shelf = try JSONDecoder().decode(Shelf.self, from: old)
        #expect(shelf.more == nil && shelf.artist == nil)
        let new = Shelf(title: "Albums", items: [], more: ShelfMore(browseId: "MPADx", params: "p"), artist: "A")
        #expect(try JSONDecoder().decode(Shelf.self, from: JSONEncoder().encode(new)) == new)
    }

    // MARK: The lists

    @Test func discographyIsAGridWithItsOwnToken() throws {
        let albums = try cards("Albums")
        let list = Pages.list(page(["gridRenderer": grid(albums, next: "GRID-2")], sectionToken: "OTHER-SHELVES"))
        #expect(list.items.count == 10)
        #expect(list.continuation == "GRID-2")
        let last = Pages.list(page(["gridRenderer": grid(albums)], sectionToken: "OTHER-SHELVES"))
        #expect(last.items.count == 10 && last.continuation == nil)
    }

    @Test func laterPagesComeInEitherShape() throws {
        let singles = try cards("Singles & EPs")
        let legacy = Pages.list(JSON(["continuationContents": ["gridContinuation": grid(singles, next: "GRID-3")]]))
        #expect(legacy.items.count == 10 && legacy.continuation == "GRID-3")
        let token: [String: Any] = ["continuationItemRenderer": ["continuationEndpoint": ["continuationCommand": ["token": "GRID-4"]]]]
        let items: [Any] = singles + [token]
        let modern = Pages.list(JSON(["onResponseReceivedActions": [["appendContinuationItemsAction": ["continuationItems": items]]]]))
        #expect(modern.items.count == 10 && modern.continuation == "GRID-4")
    }

    @Test func aShortListInARowOfCardsIsRead() throws {
        let albums = try cards("Albums")
        let list = Pages.list(page(["musicCarouselShelfRenderer": ["contents": albums]]))
        #expect(list.items.count == 10 && list.continuation == nil)
    }

    @Test func livePerformancesStayVideos() throws {
        let performances = try cards("Live performances")
        let list = Pages.list(page(["gridRenderer": grid(performances)]))
        #expect(list.items.count == 10)
        #expect(list.items.allSatisfy { if case .song(let song) = $0 { return song.isVideo }; return false })
    }

    /// A discography's cards say only a year, or a kind and a year; never whose they are.
    @Test func releasesAreTheArtists() throws {
        let page = try artistPage()
        let bare = AlbumSummary(id: "MPREb_old", title: "Older", artistLine: "", year: 1978)
        guard case .album(let album) = Pages.release(.album(bare), from: page.shelf(.albums)),
              case .album(let single) = Pages.release(.album(bare), from: page.shelf(.singles)),
              case .album(let other) = Pages.release(.album(bare), from: Shelf(title: "Albums", items: [])) else {
            Issue.record("expected albums"); return
        }
        #expect(album.kind == .album && album.artistLine == "The Weeknd" && album.year == 1978)
        #expect(single.kind == nil && single.artistLine == "The Weeknd")
        #expect(other == bare, "a shelf of nobody's in particular claims nothing")
    }
}

/// `PagedList` against pages made up here, one per token.
@MainActor
@Suite struct PagedListTests {
    struct Row: Identifiable, Sendable, Equatable { let id: Int }

    /// Answers from a script and keeps what was asked. `nil` in the script is a lost connection.
    actor Pages {
        var script: [ListPage<Row>?]
        private(set) var asked: [String?] = []

        init(_ script: [ListPage<Row>?]) { self.script = script }

        func next(_ token: String?) throws -> ListPage<Row> {
            asked.append(token)
            guard !script.isEmpty else { return ListPage(items: []) }
            guard let page = script.removeFirst() else { throw MusicError.network }
            return page
        }
    }

    private func rows(_ ids: ClosedRange<Int>) -> [Row] { ids.map(Row.init) }

    private func list(_ pages: Pages, showing items: [Row] = [], leavingOut: [Int] = [], from token: String? = nil) -> PagedList<Row> {
        PagedList(items: items, leavingOut: leavingOut, from: token) { try await pages.next($0) }
    }

    @Test func addsUnderWhatIsAlreadyShown() async {
        let pages = Pages([ListPage(items: rows(1...25), continuation: "b"), ListPage(items: rows(26...40))])
        let list = list(pages, showing: rows(1...10))
        #expect(list.items == rows(1...10), "the shelf's own cards show before anything loads")
        await list.loadMore()
        #expect(list.items == rows(1...25))
        #expect(!list.isComplete)
        await list.loadMore()
        #expect(list.items == rows(1...40))
        #expect(list.isComplete)
        await list.loadMore()
        #expect(await pages.asked == [nil, "b"], "a whole list asks for nothing")
    }

    @Test func aRepeatedTokenEndsTheList() async {
        let pages = Pages([ListPage(items: rows(1...5), continuation: "a"), ListPage(items: rows(4...8), continuation: "a")])
        let list = list(pages)
        await list.loadMore()
        await list.loadMore()
        #expect(list.items == rows(1...8), "nothing twice")
        #expect(list.isComplete)
    }

    @Test func aPageOfNothingNewIsReadPast() async {
        // The first page is just the ten already here: nothing would appear to ask for the next.
        let pages = Pages([ListPage(items: rows(1...10), continuation: "b"), ListPage(items: rows(11...20), continuation: "c")])
        let list = list(pages, showing: rows(1...10))
        await list.loadMore()
        #expect(list.items == rows(1...20))
        #expect(!list.isComplete)
    }

    @Test func freshTokensWithNothingBehindThemEnd() async {
        let pages = Pages((0..<50).map { ListPage(items: rows(1...3), continuation: "t\($0)") })
        let list = list(pages, showing: rows(1...3))
        await list.loadMore()
        #expect(list.isComplete)
        #expect(await pages.asked.count < 6)
    }

    @Test func aLostConnectionGoesOnFromWhereItStopped() async {
        let pages = Pages([ListPage(items: rows(1...5), continuation: "b"), nil, ListPage(items: rows(6...9))])
        let list = list(pages)
        await list.loadMore()
        await list.loadMore()
        #expect(list.failure as? MusicError == .network)
        #expect(list.items == rows(1...5), "what loaded stays")
        #expect(!list.isLoading && !list.isComplete)
        await list.loadMore()
        #expect(list.failure == nil)
        #expect(list.items == rows(1...9) && list.isComplete)
        #expect(await pages.asked == [nil, "b", "b"])
    }

    @Test func aShelfThatIsAllThereIsAsksForNothing() async {
        let list = PagedList(items: rows(1...3), fetch: nil)
        #expect(list.isComplete)
        await list.loadMore()
        #expect(list.items == rows(1...3) && !list.isLoading)
    }

    @Test func homeGoesOnFromItsTokenWithoutRepeatingShelves() async {
        let pages = Pages([ListPage(items: rows(8...12), continuation: "p4"), ListPage(items: rows(13...14), continuation: "p3")])
        let list = list(pages, leavingOut: Array(1...9), from: "p3")
        await list.loadMore()
        #expect(list.items == rows(10...12))
        await list.loadMore()
        #expect(list.items == rows(10...14))
        #expect(list.isComplete, "back at the token it began with")
        #expect(await pages.asked == ["p3", "p4"])
    }

    @MainActor final class Holder { var list: PagedList<Row>? }

    @Test func askingWhileAPageIsOnItsWayLoadsOnePage() async {
        let pages = Pages([ListPage(items: rows(1...5), continuation: "b"), ListPage(items: rows(6...9))])
        let holder = Holder()
        let list = PagedList<Row> { token in
            // Another card appears before this page has come.
            await holder.list?.loadMore()
            return try await pages.next(token)
        }
        holder.list = list
        await list.loadMore()
        #expect(list.items == rows(1...5))
        #expect(await pages.asked.count == 1)
    }
}
