import Foundation

/// One change made here to a shared playlist. An edit goes out as the whole list
/// (`playlist_edit`), so each is kept as what was meant and done again on the playlist as it is
/// at that moment: a song someone else added meanwhile stays, one they removed isn't put back.
public enum SharedPlaylistEdit: Equatable, Sendable {
    /// Songs at the end, added by this account.
    case add([Song], by: String)
    /// A row taken out, by its id.
    case remove(row: String)
    /// Rows put together before another, or at the end when `before` is nil.
    case move(rows: [String], before: String?)
    case rename(name: String, summary: String)
}

extension SharedPlaylistSongs {
    /// A row as a list shows it. Its id is the song and which of its places in the list it is, so
    /// a playlist read again keeps its rows, and a song listed twice is two of them.
    public struct Row: Identifiable, Equatable, Sendable {
        public let id: String
        public let song: Song
        public let addedBy: String?
    }

    public var rows: [Row] {
        zip(rowIDs, entries).map { Row(id: $0, song: $1.song, addedBy: $1.addedBy) }
    }

    private var rowIDs: [String] {
        var seen: [String: Int] = [:]
        return entries.map { entry in
            let place = seen[entry.song.id, default: 0]
            seen[entry.song.id] = place + 1
            return "\(entry.song.id)#\(place)"
        }
    }

    /// Does `edit` here. A row that is no longer there is left alone, and a move whose neighbour
    /// went puts the row at the end.
    public mutating func apply(_ edit: SharedPlaylistEdit) {
        switch edit {
        case .add(let songs, let account):
            // What the playlist holds already isn't added a second time.
            let held = Set(entries.map(\.song.id))
            var added = Set<String>()
            entries += songs.filter { !held.contains($0.id) && added.insert($0.id).inserted }
                .map { Entry(song: $0, addedBy: account.isEmpty ? nil : account) }
        case .remove(let row):
            if let index = rowIDs.firstIndex(of: row) { entries.remove(at: index) }
        case .move(let rows, let before):
            // All at once: a song listed twice changes its rows' ids as one of them moves.
            let ids = rowIDs
            let moved = rows.compactMap { ids.firstIndex(of: $0) }
            guard !moved.isEmpty else { return }
            let picked = Set(moved)
            let target = before.flatMap { ids.firstIndex(of: $0) } ?? ids.count
            let stays = { (range: Range<Int>) in range.filter { !picked.contains($0) } }
            entries = (stays(0..<target) + moved + stays(target..<ids.count)).map { entries[$0] }
        case .rename(let name, let summary):
            self.name = name
            self.summary = summary
        }
    }

    public func applying(_ edits: [SharedPlaylistEdit]) -> SharedPlaylistSongs {
        var out = self
        for edit in edits { out.apply(edit) }
        return out
    }
}

extension SharedPlaylistEdit {
    /// Rows dragged from `source` to `destination`, as SwiftUI's `onMove` gives them. `rows` are
    /// those on screen, whose places the two are: the playlist may have changed since.
    public static func moving(_ rows: [SharedPlaylistSongs.Row], from source: IndexSet, to destination: Int) -> SharedPlaylistEdit? {
        guard !source.isEmpty, source.allSatisfy(rows.indices.contains) else { return nil }
        // The first row from the destination on that stays where it is.
        let before = rows.indices.first { $0 >= destination && !source.contains($0) }.map { rows[$0].id }
        return .move(rows: source.map { rows[$0].id }, before: before)
    }
}
