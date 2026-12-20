#if os(iOS)
import KodaCore
import SwiftUI
import UIKit

/// Koda's icon or its Christmas one (Koda/AppIconChristmas.icon, an alternate icon). iOS
/// confirms the change itself with an alert. A choice made here is the listener's: Koda won't
/// put the hat back on this season or take it off after it (`FestiveIconAuto`).
struct AppIconPicker: View {
    @Environment(AppModel.self) private var app
    @Environment(\.scenePhase) private var scenePhase
    static let christmas = "AppIconChristmas"
    @State private var current = UIApplication.shared.alternateIconName
    @State private var failure: String?

    /// The Christmas icon is on.
    static var isAlternate: Bool { UIApplication.shared.alternateIconName != nil }

    var body: some View {
        Picker(selection: Binding(get: { current ?? "" }, set: { choose($0) })) {
            Text("Koda").tag("")
            Text("Christmas").tag(Self.christmas)
        } label: {
            SettingLabel("App Icon", systemImage: "app.gift.fill", tint: .red)
        }
        .disabled(!UIApplication.shared.supportsAlternateIcons)
        // Koda may have changed the icon itself (`FestiveIconAuto`) while this was on screen.
        .onChange(of: scenePhase) { current = UIApplication.shared.alternateIconName }
        .alert("Couldn't Change the Icon", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func choose(_ name: String) {
        let wanted = name.isEmpty ? nil : name
        current = wanted
        // Already showing (Koda may have put it on itself): still the listener's choice now.
        guard wanted != UIApplication.shared.alternateIconName else { return keep() }
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(wanted)
                keep()
            } catch {
                failure = error.localizedDescription
            }
            current = UIApplication.shared.alternateIconName
        }
    }

    /// The icon showing is the listener's: Koda neither re-dresses it this season nor takes it off after.
    private func keep() {
        app.settings.festiveIconAuto = false
        if FestiveSeason.isSnowing(on: .now) { app.settings.festiveIconYear = FestiveSeason.christmasYear(of: .now) }
    }
}
#endif
