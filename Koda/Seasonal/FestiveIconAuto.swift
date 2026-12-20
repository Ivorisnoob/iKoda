#if os(iOS)
import KodaCore
import OSLog
import UIKit

/// Koda's Christmas icon, put on by itself once a season and taken off after it
/// (`FestiveIcon.step` decides). Run a moment after the app becomes active, never over
/// onboarding: iOS changes an icon only for an app in front, and always confirms it with its own
/// alert, which can't be avoided without private API. So the alert appears once in December and
/// once after 6 January, and only for listeners on the usual icon.
@MainActor
enum FestiveIconAuto {
    private static let log = Logger(subsystem: "Koda", category: "FestiveIcon")

    static func check(settings: AppSettings) async {
        let app = UIApplication.shared
        guard app.supportsAlternateIcons, app.applicationState == .active else { return }
        let name = app.alternateIconName
        let look: FestiveIcon.Look = name == nil ? .usual : name == AppIconPicker.christmas ? .christmas : .other
        let now = Date.now
        let year = FestiveSeason.christmasYear(of: now)
        switch FestiveIcon.step(on: now, settledYear: settings.festiveIconYear, snowOn: settings.festiveSnow,
                                look: look, dressedByKoda: settings.festiveIconAuto) {
        case .nothing:
            return
        case .settle:
            settings.festiveIconYear = year
        case .dress:
            // Settled before asking, and either way: a refusal now would be a refusal every launch.
            settings.festiveIconYear = year
            do {
                try await app.setAlternateIconName(AppIconPicker.christmas)
                settings.festiveIconAuto = true
            } catch {
                log.error("Couldn't put on the Christmas icon: \(error.localizedDescription, privacy: .public)")
            }
        case .undress:
            do {
                try await app.setAlternateIconName(nil)
                settings.festiveIconAuto = false
            } catch {
                // Left to try on the next return to the app.
                log.error("Couldn't take off the Christmas icon: \(error.localizedDescription, privacy: .public)")
            }
        }
    }
}
#endif
