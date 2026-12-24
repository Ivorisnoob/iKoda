import KodaCore
import SwiftUI
import UserNotifications

/// Notifications for what comes from friends while Koda isn't in front. They are local: they
/// come from the app's own connection, which on the iPhone lives in the background only while
/// something plays, so nothing in the app promises more than that. Permission is asked from a
/// card once there is a friend (`NoticesCard`), never at launch.
@MainActor
enum FriendsNotifications {
    /// Read by the delegate, off the main actor.
    nonisolated static let placeKey = "friendsPlace"
    nonisolated static let profileKey = "friendsProfile"
    private static let prefix = "koda.friends."
    private static var open: ((FriendsUI.Place, String) -> Void)?

    static func start(open: @escaping (FriendsUI.Place, String) -> Void) {
        self.open = open
        UNUserNotificationCenter.current().delegate = RecapNotificationDelegate.shared
    }

    /// Koda is what the listener looks at: a banner in the app says it.
    static var isInFront: Bool {
        #if os(macOS)
        NSApp.isActive
        #else
        UIApplication.shared.applicationState == .active
        #endif
    }

    static func post(_ notice: FriendsUI.Notice, profile: String) {
        let content = UNMutableNotificationContent()
        content.title = notice.title
        content.body = notice.text
        content.sound = .default
        // One stack in Notification Centre.
        content.threadIdentifier = "koda.friends"
        content.userInfo = [placeKey: notice.place.text, profileKey: profile]
        // Without permission this does nothing.
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: prefix + notice.key, content: content, trigger: nil))
    }

    /// Those still in Notification Centre go once their page has been opened.
    static func clear() {
        Task {
            let center = UNUserNotificationCenter.current()
            let ids = await center.deliveredNotifications().map(\.request.identifier).filter { $0.hasPrefix(prefix) }
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    static func opened(_ place: String, profile: String) {
        open?(FriendsUI.Place(text: place) ?? .friends, profile)
    }

    /// Nobody was asked yet.
    static func canAsk() async -> Bool {
        await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .notDetermined
    }
}

/// Offers notifications once there is a friend to hear from: with the reason, in the page rather
/// than over it, and gone for good either way.
struct NoticesCard: View {
    @AppStorage("koda.friends.noticesAsked") private var isAsked = false
    @State private var canAsk = false

    var body: some View {
        Group {
            if canAsk, !isAsked {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: "bell.badge.fill")
                            .font(.scaled(.title2))
                            .foregroundStyle(.white, .tint)
                            .symbolRenderingMode(.palette)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 3) {
                            Text("Hear from Your Friends").font(.scaled(.headline))
                            Text(Platform.isMac
                                 ? "Koda can tell you when a friend sends you something or starts a room, while it's open."
                                 : "Koda can tell you when a friend sends you something or starts a room, also from the Lock Screen while music plays.")
                                .font(.scaled(.subheadline))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    HStack(spacing: 10) {
                        Button("Not Now") { withAnimation(.smooth) { isAsked = true } }
                            .buttonStyle(.bordered)
                        Button("Allow Notifications") {
                            Task {
                                _ = await RecapNotifications.requestPermission()
                                withAnimation(.smooth) { isAsked = true }
                            }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .buttonBorderShape(.capsule)
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .friendsCard()
                .transition(.opacity)
            }
        }
        .task { canAsk = await FriendsNotifications.canAsk() }
    }
}
