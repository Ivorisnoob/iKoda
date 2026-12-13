import Foundation

/// One row of a playlist the account owns: the song, and the row's own id there
/// (`playlistSetVideoId`), which is how `browse/edit_playlist` names a row to move or remove.
public struct PlaylistRow: Hashable, Sendable {
    public var videoId: String
    public var setVideoId: String

    public init(videoId: String, setVideoId: String) {
        self.videoId = videoId
        self.setVideoId = setVideoId
    }
}

/// The `browse/edit_playlist` actions that turn a playlist into an edited copy of itself.
/// Pure, so the order of moves can be tested without an account.
public enum PlaylistEdit {
    /// A new name and description; nil leaves that one as it is.
    public static func details(title: String?, description: String?) -> [[String: String]] {
        var actions: [[String: String]] = []
        if let title { actions.append(["action": "ACTION_SET_PLAYLIST_NAME", "playlistName": title]) }
        if let description { actions.append(["action": "ACTION_SET_PLAYLIST_DESCRIPTION", "playlistDescription": description]) }
        return actions
    }

    /// Removals, then moves, taking `original` to `edited`, which holds some of its rows in a
    /// new order. Each move puts a row just before another, `movedSetVideoIdSuccessor` (the
    /// name Koda for Android found works: `movedSetVideoId` is ignored and drops the row to the
    /// end while answering success). Rows are placed from the top down, so every move has a
    /// row to go before and a row already in place never moves again.
    public static func rows(from original: [PlaylistRow], to edited: [PlaylistRow]) -> [[String: String]] {
        let kept = Set(edited.map(\.setVideoId))
        var actions: [[String: String]] = original.filter { !kept.contains($0.setVideoId) }.map {
            ["action": "ACTION_REMOVE_VIDEO", "setVideoId": $0.setVideoId, "removedVideoId": $0.videoId]
        }
        var current = original.map(\.setVideoId).filter(kept.contains)
        for (index, row) in edited.enumerated() where index < current.count && current[index] != row.setVideoId {
            guard let from = current.firstIndex(of: row.setVideoId) else { continue }
            let successor = current[index]
            current.remove(at: from)
            current.insert(row.setVideoId, at: index)
            actions.append(["action": "ACTION_MOVE_VIDEO_BEFORE", "setVideoId": row.setVideoId, "movedSetVideoIdSuccessor": successor])
        }
        return actions
    }
}
