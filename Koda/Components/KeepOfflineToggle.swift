import KodaCore
import SwiftUI

/// Keep Offline for a saved album or YouTube playlist, or one of the listener's own playlists:
/// its songs stay downloaded here, new ones too. With Koda Cloud and a server that keeps the
/// mark (`keep_offline`, or `offline` in `own_playlists`) it is Keep Offline Everywhere: every
/// device of the profile downloads it for itself.
struct KeepOfflineToggle: View {
    /// The item as `OfflineKeeper` keys it.
    let key: String
    /// The songs the page has shown, so they start downloading at once.
    var songs: [Song] = []
    /// Saves an album or playlist that isn't saved: a kept item is a saved one.
    var save: (() -> Void)?
    @Environment(AppModel.self) private var app

    var body: some View {
        let kept = app.keeper.isKept(key)
        Toggle(isOn: Binding(get: { kept }, set: { on in
            if on { save?() }
            app.keeper.setKept(key, on, songs: songs)
        })) {
            Label(everywhere ? "Keep Offline Everywhere" : "Keep Offline", systemImage: "arrow.down.circle.dotted")
            if kept {
                Text(app.keeper.waiting[key] != nil ? "Waiting for Wi-Fi"
                     : everywhere ? "Every device downloads it, new songs too" : "Songs added later download too")
            }
        }
    }

    /// Whether the mark syncs: an account on a server that keeps it.
    private var everywhere: Bool {
        app.cloud.hasAccount && app.cloud.serverKeeps(key.hasPrefix("own:") ? CloudPlaylists.collection : CloudKeepOffline.collection)
    }
}
