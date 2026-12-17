#if os(iOS)
import SwiftUI
import UIKit

/// Koda's icon or its Christmas one (Koda/AppIconChristmas.icon, an alternate icon). iOS
/// confirms the change itself with an alert.
struct AppIconPicker: View {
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
        .alert("Couldn't Change the Icon", isPresented: Binding(get: { failure != nil }, set: { if !$0 { failure = nil } })) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(failure ?? "")
        }
    }

    private func choose(_ name: String) {
        let wanted = name.isEmpty ? nil : name
        guard wanted != UIApplication.shared.alternateIconName else { return }
        current = wanted
        Task {
            do {
                try await UIApplication.shared.setAlternateIconName(wanted)
            } catch {
                failure = error.localizedDescription
            }
            current = UIApplication.shared.alternateIconName
        }
    }
}
#endif
