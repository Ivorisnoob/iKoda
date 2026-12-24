import KodaCore
import SwiftUI
import UserNotifications

/// The notice, if the listener asked for it (`AppSettings.notifiesRecap`), that a month's Recap
/// is ready: one local notification on the first of the next month at ten, planned again each
/// time the app comes forward, and only while the month so far has a story to tell. Tapping it
/// opens that month's story. Nothing leaves the device for it.
@MainActor
enum RecapNotifications {
    static let identifier = "koda.recap.month"
    /// The month's first moment, in the notice: which story it opens. Read by the delegate too.
    nonisolated static let monthKey = "recapMonth"
    /// Opens a period's story; set at launch.
    private static var open: ((RecapPeriod) -> Void)?

    static func start(app: AppModel) {
        open = { [weak app] period in app?.showRecapStory(period) }
        UNUserNotificationCenter.current().delegate = RecapNotificationDelegate.shared
    }

    /// Asked when the listener turns the notice on; false when they declined.
    static func requestPermission() async -> Bool {
        (try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])) ?? false
    }

    /// Plan the next notice, or take it away when it's off or the month is too quiet so far.
    static func update(app: AppModel) {
        let center = UNUserNotificationCenter.current()
        guard app.settings.notifiesRecap, app.settings.savesListeningHistory, let month = noticeMonth() else {
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            return
        }
        let calendar = Calendar.current
        // The history in memory is newest first, and holds far more than a month.
        let plays = app.library.history
            .drop(while: { $0.date >= month.end })
            .prefix(while: { $0.date >= month.start })
        let days = Set(plays.map { calendar.startOfDay(for: $0.date) }).count
        guard Recap.hasStory(.month, plays: plays.count, activeDays: days) else {
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            return
        }
        let content = UNMutableNotificationContent()
        content.title = "Your \(month.start.formatted(.dateTime.month(.wide))) Recap"
        content.body = "Your top songs and artists of the month, and the story of how you listened."
        content.sound = .default
        content.userInfo = [monthKey: month.start.timeIntervalSince1970]
        var when = calendar.dateComponents([.year, .month, .day], from: month.end)
        when.hour = 10
        let request = UNNotificationRequest(identifier: identifier, content: content,
                                            trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))
        center.add(request)
    }

    /// The month whose notice is still to come: this one, except on the 1st before ten, when last
    /// month's is still waiting to be sent (counting the new month then would take it away).
    private static func noticeMonth(now: Date = Date(), calendar: Calendar = .current) -> DateInterval? {
        guard let thisMonth = calendar.dateInterval(of: .month, for: now),
              let sendsAt = calendar.date(bySettingHour: 10, minute: 0, second: 0, of: thisMonth.start) else { return nil }
        guard now < sendsAt else { return thisMonth }
        return calendar.dateInterval(of: .month, for: thisMonth.start.addingTimeInterval(-1))
    }

    /// A notice was tapped: its month's story.
    fileprivate static func opened(monthStarting start: TimeInterval) {
        let date = Date(timeIntervalSince1970: start)
        open?(RecapPeriod.containing(.month, date, today: Date(), firstEver: date))
    }
}

/// Hears taps on Koda's notifications: Recap's, and those of friends. Its calls come from the system on a thread of its own, so they
/// take only plain values across to the main actor.
final class RecapNotificationDelegate: NSObject, UNUserNotificationCenterDelegate {
    static let shared = RecapNotificationDelegate()

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let info = response.notification.request.content.userInfo
        if let place = info[FriendsNotifications.placeKey] as? String {
            let profile = info[FriendsNotifications.profileKey] as? String ?? ""
            await MainActor.run { FriendsNotifications.opened(place, profile: profile) }
        } else if let start = info[RecapNotifications.monthKey] as? Double {
            await MainActor.run { RecapNotifications.opened(monthStarting: start) }
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
                                            willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }
}
