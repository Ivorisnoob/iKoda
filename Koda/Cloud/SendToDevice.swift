import KodaCore
import SwiftUI

// Send to Device (Koda Cloud): play or open a song, video, album, playlist or artist on another
// of the profile's devices. A connected device gets it at once; one that isn't finds it in the
// account's inbox when Koda next opens there, with a server that keeps one.

/// "Send to Device" in an item's menu: each of the profile's other devices, with Play There
/// and Open There. Shown only with a Koda Cloud account that has other devices.
struct SendToDeviceMenu: View {
    let item: CloudSendItem
    @Environment(AppModel.self) private var app

    var body: some View {
        let devices = app.cloud.devices.filter { $0.isActive && !$0.isThisDevice }
        if app.cloud.hasAccount, !app.cloud.isRemoved, !devices.isEmpty {
            Menu("Send to Device", systemImage: "laptopcomputer.and.iphone") {
                ForEach(devices) { device in
                    let name = device.name ?? CloudLive.fallbackName(platform: device.platform)
                    let isOnline = app.live.isOnline(device.id)
                    let canWait = app.cloud.serverKeeps(CloudInbox.collection)
                    Menu {
                        Button("Play There", systemImage: "play") { send("play_item", to: device.id, name: name) }
                        Button("Open There", systemImage: "arrow.up.forward.app") { send("open_item", to: device.id, name: name) }
                    } label: {
                        Label(name, systemImage: CloudLive.symbol(platform: device.platform))
                        Text(isOnline ? "On Now" : canWait ? "Gets It When Koda Opens There" : "Not On Now")
                    }
                    .disabled(!isOnline && !canWait)
                }
            }
        }
    }

    private func send(_ action: String, to device: String, name: String) {
        Task {
            if await app.live.send(action, item: item, to: device) == .unreachable {
                app.live.commandFailure = "Couldn't reach \(name)."
            }
        }
    }
}

/// A song or video another device sent to open here: it has no page of its own, so it is
/// offered with Play.
struct SentOfferAlert: ViewModifier {
    /// False while something covers this view; the offer waits until then.
    var isEnabled = true
    @Environment(AppModel.self) private var app

    func body(content: Content) -> some View {
        content.alert(app.sentOffer.map { "\($0.from) Sent a \($0.song.isVideo ? "Video" : "Song")" } ?? "",
                      isPresented: Binding(get: { isEnabled && app.sentOffer != nil }, set: { if !$0 { app.sentOffer = nil } }),
                      presenting: app.sentOffer) { offer in
            Button("Play") { app.player.play([offer.song]) }
            Button("Not Now", role: .cancel) {}
        } message: { offer in
            Text(offer.song.artistLine.isEmpty ? offer.song.title : "\(offer.song.title), \(offer.song.artistLine)")
        }
    }
}
