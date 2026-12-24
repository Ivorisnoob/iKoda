import KodaCore
import Observation
import SwiftUI

/// One shared playlist as this device shows it: what the client has, with the changes made here
/// that it doesn't have yet done on top. One thing at a time, and each edit is done on the
/// playlist as it is at that moment (`CloudFriends.edit`), so nobody's change is written over with
/// an older list. Kept by `FriendsUI`, so an edit goes on after its page closed.
@MainActor
@Observable
final class SharedPlaylistModel {
    let id: String
    private(set) var name = ""
    private(set) var summary = ""
    private(set) var rows: [SharedPlaylistSongs.Row] = []
    /// It was read at least once.
    private(set) var isLoaded = false
    /// It couldn't be read.
    private(set) var isUnreadable = false
    /// A row is held over the list: nothing moves under it until it is let go.
    @ObservationIgnored var isDragged = false {
        didSet { if oldValue, !isDragged { show(); goOn() } }
    }

    var songs: [Song] { rows.map(\.song) }
    /// Each song once: what counts as "in it".
    var songIDs: Set<String> { Set(rows.map(\.song.id)) }

    @ObservationIgnored private let friends: CloudFriends
    @ObservationIgnored private var stored: SharedPlaylistSongs?
    @ObservationIgnored private var edits: [SharedPlaylistEdit] = []
    @ObservationIgnored private var isStale = false
    @ObservationIgnored private var isWorking = false

    init(id: String, friends: CloudFriends) {
        self.id = id
        self.friends = friends
    }

    /// There may be something new in it.
    func read() {
        isStale = true
        goOn()
    }

    func edit(_ edit: SharedPlaylistEdit) {
        edits.append(edit)
        show()
        goOn()
    }

    func add(_ songs: [Song]) { edit(.add(songs, by: friends.state.me.account)) }

    /// Every one of these songs out, wherever it is listed.
    func remove(_ songs: [Song]) {
        let ids = Set(songs.map(\.id))
        // From the end: taking out the first of a song listed twice gives the second its id.
        for row in rows.reversed() where ids.contains(row.song.id) { edit(.remove(row: row.id)) }
    }

    func move(from source: IndexSet, to destination: Int) {
        if let move = SharedPlaylistEdit.moving(rows, from: source, to: destination) { edit(move) }
    }

    // MARK: One thing at a time

    private func goOn() {
        guard !isWorking else { return }
        isWorking = true
        Task {
            while true {
                if !edits.isEmpty {
                    await send()
                } else if isStale, !isDragged {
                    isStale = false
                    let fresh = await fetch()
                    isUnreadable = fresh == nil && stored == nil
                    if let fresh { stored = fresh }
                    show()
                } else {
                    break
                }
            }
            isWorking = false
        }
    }

    private func send() async {
        let batch = edits
        do {
            // Back once the client holds it; it reaches the others when it can.
            try await friends.edit(playlist: id, batch)
        } catch {
            friends.problem = error as? CloudFriends.Problem ?? CloudFriends.Problem(action: "playlist_edit", code: (error as? CloudCore.Failure)?.kind ?? "other")
        }
        if let fresh = await fetch() { stored = fresh }
        edits.removeFirst(batch.count)
        show()
    }

    private func fetch() async -> SharedPlaylistSongs? {
        guard let answer = try? await friends.ask("playlist_get", ["playlist": id]) else { return nil }
        let json = FriendsJSON(answer)
        return await Task.detached { SharedPlaylistSongs(json.object) }.value
    }

    private func show() {
        guard !isDragged, let now = stored?.applying(edits) else { return }
        let fresh = now.rows
        if fresh != rows { withAnimation(isLoaded ? .smooth(duration: 0.3) : nil) { rows = fresh } }
        if name != now.name { name = now.name }
        if summary != now.summary { summary = now.summary }
        if !isLoaded { isLoaded = true }
    }
}
