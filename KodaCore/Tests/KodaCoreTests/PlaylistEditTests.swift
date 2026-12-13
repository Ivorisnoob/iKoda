import Foundation
import Testing
@testable import KodaCore

/// Plays edit_playlist's actions against a list of row ids, the way YouTube applies them.
private func apply(_ actions: [[String: String]], to rows: [String]) -> [String] {
    var rows = rows
    for action in actions {
        switch action["action"] {
        case "ACTION_REMOVE_VIDEO":
            rows.removeAll { $0 == action["setVideoId"] }
        case "ACTION_MOVE_VIDEO_BEFORE":
            guard let moved = action["setVideoId"], let from = rows.firstIndex(of: moved) else { continue }
            rows.remove(at: from)
            if let successor = action["movedSetVideoIdSuccessor"], let to = rows.firstIndex(of: successor) {
                rows.insert(moved, at: to)
            } else {
                rows.append(moved)
            }
        default: break
        }
    }
    return rows
}

@Suite struct PlaylistEditTests {
    let rows = ["a", "b", "c", "d", "e"].map { PlaylistRow(videoId: "v" + $0, setVideoId: $0) }

    private func edited(_ ids: String) -> [PlaylistRow] {
        ids.map { id in rows.first { $0.setVideoId == String(id) }! }
    }

    @Test func nothingChangedSendsNothing() {
        #expect(PlaylistEdit.rows(from: rows, to: rows).isEmpty)
    }

    @Test func removalsNameTheRowAndItsSong() {
        let actions = PlaylistEdit.rows(from: rows, to: edited("acde"))
        #expect(actions == [["action": "ACTION_REMOVE_VIDEO", "setVideoId": "b", "removedVideoId": "vb"]])
    }

    @Test(arguments: ["eabcd", "bcdea", "edcba", "badce", "ceb", "d", ""])
    func movesAndRemovalsReachTheEditedOrder(_ order: String) {
        let actions = PlaylistEdit.rows(from: rows, to: edited(order))
        #expect(apply(actions, to: rows.map(\.setVideoId)) == order.map(String.init))
        // Every move names the row it goes before: without one YouTube drops the row at the end.
        #expect(actions.filter { $0["action"] == "ACTION_MOVE_VIDEO_BEFORE" }.allSatisfy { $0["movedSetVideoIdSuccessor"] != nil })
    }

    @Test func oneDragIsOneMove() {
        let actions = PlaylistEdit.rows(from: rows, to: edited("eabcd"))
        #expect(actions == [["action": "ACTION_MOVE_VIDEO_BEFORE", "setVideoId": "e", "movedSetVideoIdSuccessor": "a"]])
    }

    @Test func detailsSendOnlyWhatChanged() {
        #expect(PlaylistEdit.details(title: nil, description: nil).isEmpty)
        #expect(PlaylistEdit.details(title: "Road trip", description: nil) == [["action": "ACTION_SET_PLAYLIST_NAME", "playlistName": "Road trip"]])
        #expect(PlaylistEdit.details(title: nil, description: "") == [["action": "ACTION_SET_PLAYLIST_DESCRIPTION", "playlistDescription": ""]])
    }

    @Test func aPlaylistPageCarriesEachRowsOwnId() throws {
        let page = try #require(Pages.playlist(try fixture("playlist"), id: "RDCLAK5uy_lmztFiBPwa16-qz6nwMaNrtVFPzCYNOkA"))
        #expect(page.setVideoIds.count == page.songs.count)
        #expect(page.songs.first?.id == "60ItHLz5WEA")
        #expect(page.setVideoIds.first == "56B44F6D10557CC6")
        // A signed-out page is nobody's to edit.
        #expect(!page.isEditable)
    }

    // Reconstructed: Koda can't sign in to capture an owned playlist. The wrapper is the one
    // ytmusicapi reads as `owned`, around the header a signed-out page has bare.
    @Test func theAccountsOwnPlaylistIsEditable() throws {
        let root = try JSON(data: Data("""
        {"contents": {"twoColumnBrowseResultsRenderer": {"tabs": [{"tabRenderer": {"content": {"sectionListRenderer": {"contents": [
          {"musicEditablePlaylistDetailHeaderRenderer": {"header": {"musicResponsiveHeaderRenderer": {
            "title": {"runs": [{"text": "Road trip"}]}, "straplineTextOne": {"runs": [{"text": "Ivor"}]}}}}}
        ]}}}}]}}}
        """.utf8))
        let page = try #require(Pages.playlist(root, id: "PLmine"))
        #expect(page.playlist.title == "Road trip")
        #expect(page.isEditable)
    }
}

@MainActor
@Suite struct OwnedPlaylistTests {
    let mine = PlaylistSummary(id: "PLmine", title: "Road trip")
    let theirs = PlaylistSummary(id: "PLtheirs", title: "Someone's mix")

    private func library() -> Library {
        let library = Library(directory: nil)
        library.mergeAccount(liked: [], albums: [], playlists: [mine, theirs], artists: [])
        return library
    }

    @Test func ownedPlaylistsAreTheListenersAndTheRestAreSaved() {
        let library = library()
        library.setOwnedPlaylists(["PLmine", "PLnotInTheLibrary"])
        #expect(library.accountPlaylists.map(\.id) == ["PLmine"])
        #expect(library.savedPlaylists.map(\.id) == ["PLtheirs"])
        #expect(library.isOwned(playlist: "PLmine"))
        #expect(!library.isOwned(playlist: "PLnotInTheLibrary"))
    }

    @Test func aPageSaysWhoseItIs() {
        let library = library()
        library.setOwned(playlist: "PLtheirs", true)
        #expect(library.isOwned(playlist: "PLtheirs"))
        library.setOwned(playlist: "PLtheirs", false)
        #expect(!library.isOwned(playlist: "PLtheirs"))
        // Not in the library, so not kept as anyone's.
        library.setOwned(playlist: "PLelsewhere", true)
        #expect(!library.ownedPlaylists.contains("PLelsewhere"))
    }

    @Test func deletingOnTheAccountLeavesNoTraceAndSendsNothing() {
        let library = library()
        library.setOwnedPlaylists(["PLmine"])
        library.pin(.playlist(mine))
        var changes: [LibraryChange] = []
        library.onChange = { changes.append($0) }
        library.removeAccountPlaylist("PLmine")
        #expect(!library.isSaved(playlist: "PLmine"))
        #expect(library.ownedPlaylists.isEmpty)
        #expect(library.pins.isEmpty)
        #expect(changes.isEmpty)
    }

    @Test func aRenameReachesThePinToo() {
        let library = library()
        library.pin(.playlist(mine))
        library.retitleAccountPlaylist("PLmine", to: "Long drive")
        #expect(library.playlists.first { $0.id == "PLmine" }?.title == "Long drive")
        #expect(library.pins == [.playlist(PlaylistSummary(id: "PLmine", title: "Long drive"))])
    }
}
