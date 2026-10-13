import Foundation
import UserNotifications
import os

/// A macOS notification about an agent in a tab.
package struct AgentNotification: Sendable, Hashable {
    /// Why the user is told.
    package enum Kind: String, Sendable, Hashable {
        case needsYou
        case finished
    }

    /// Key of the tab identifier in the notification's `userInfo`.
    package static let tabKey = "tabID"
    /// Key of the kind in the notification's `userInfo`.
    package static let kindKey = "kind"

    package var kind: Kind
    /// Identifier of the tab the agent runs in; a click brings it back.
    package var tabID: String
    /// First line, such as the project and workspace.
    package var title: String
    /// Second line, such as what the agent waits for.
    package var body: String

    package init(kind: Kind, tabID: String, title: String, body: String) {
        self.kind = kind
        self.tabID = tabID
        self.title = title
        self.body = body
    }
}

/// Posts agent notifications and counts the tabs that have one.
///
/// Whether to notify at all (Settings, app in front, tab visible) is decided by the caller.
package protocol Notifier: Sendable {
    /// Tab identifiers of notifications the user clicked.
    var activations: AsyncStream<String> { get }

    /// Starts handling clicks and asks the user for permission to notify, once per install.
    ///
    /// Call it at launch, before the first `post(_:)`.
    /// - Returns: True when notifications are allowed.
    func requestAuthorization() async -> Bool

    /// Shows `notification`, replacing an earlier one of the same tab.
    func post(_ notification: AgentNotification) async

    /// Removes the notification of a tab, once the user has seen the tab.
    func clear(tabID: String) async

    /// Forgets tabs whose notification the user dismissed in Notification Center.
    ///
    /// Dismissing tells the app nothing; call it when Drakkar becomes active.
    func refreshPending() async

    /// Streams the number of tabs with a notification, for the Dock badge; starts with the current one.
    func pendingCounts() async -> AsyncStream<Int>
}

/// `Notifier` on the UserNotifications framework.
package actor UserNotifier: Notifier {
    private static let log = Logger(subsystem: "dev.drakkar", category: "notifications")

    package nonisolated let activations: AsyncStream<String>
    private let delegate: NotificationDelegate
    /// Tabs with a notification → number of their latest post.
    private var pending: [String: Int] = [:]
    private var posts = 0
    private var listeners: [UUID: AsyncStream<Int>.Continuation] = [:]
    /// Plays the alert sound; the app layer supplies it, `UNNotificationSound` finds only bundled sounds.
    private let playSound: @Sendable () -> Void

    /// Creates a notifier; the notification center is touched only from `requestAuthorization()` on.
    ///
    /// `UNUserNotificationCenter.current()` traps in a process without an app bundle, such as tests.
    package init(playSound: @escaping @Sendable () -> Void = {}) {
        self.playSound = playSound
        let (stream, continuation) = AsyncStream.makeStream(of: String.self)
        activations = stream
        delegate = NotificationDelegate(activations: continuation)
    }

    package func requestAuthorization() async -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = delegate
        do {
            return try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            Self.log.error(
                "Notification permission request failed: \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)"
            )
            return false
        }
    }

    package func post(_ notification: AgentNotification) async {
        let request = UNNotificationRequest(
            identifier: Self.identifier(of: notification.tabID),
            content: Self.content(for: notification),
            trigger: nil
        )
        do {
            try await UNUserNotificationCenter.current().add(request)
        } catch {
            Self.log.error(
                "Posting a notification failed: \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)"
            )
            return
        }
        playSound()
        posts += 1
        pending[notification.tabID] = posts
        publishCount()
    }

    package func clear(tabID: String) {
        let identifier = Self.identifier(of: tabID)
        let center = UNUserNotificationCenter.current()
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        if pending.removeValue(forKey: tabID) != nil {
            publishCount()
        }
    }

    package func refreshPending() async {
        let before = pending
        let delivered = await Self.deliveredTabs()
        // Re-check after await: a tab posted again meanwhile may be missing from the list just read.
        let refreshed = Self.reconciled(pending, before: before, delivered: delivered)
        if refreshed.count != pending.count {
            pending = refreshed
            publishCount()
        }
    }

    /// The pending tabs that are still delivered, or were posted again since `before` was taken.
    static func reconciled(_ pending: [String: Int], before: [String: Int], delivered: Set<String>) -> [String: Int] {
        pending.filter { tab, post in delivered.contains(tab) || before[tab] != post }
    }

    /// Tab identifiers of the notifications in Notification Center.
    private static func deliveredTabs() async -> Set<String> {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getDeliveredNotifications { notifications in
                let tabs = notifications.compactMap {
                    $0.request.content.userInfo[AgentNotification.tabKey] as? String
                }
                continuation.resume(returning: Set(tabs))
            }
        }
    }

    package func pendingCounts() -> AsyncStream<Int> {
        let (stream, continuation) = AsyncStream.makeStream(of: Int.self, bufferingPolicy: .bufferingNewest(1))
        let id = UUID()
        listeners[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeListener(id) }
        }
        continuation.yield(pending.count)
        return stream
    }

    private func removeListener(_ id: UUID) {
        listeners[id] = nil
    }

    private func publishCount() {
        for listener in listeners.values {
            listener.yield(pending.count)
        }
    }

    /// One identifier per tab, so a newer notification replaces the older one.
    static func identifier(of tabID: String) -> String {
        "dev.drakkar.agent.\(tabID)"
    }

    /// The notification content, with the tab identifier and kind in `userInfo`.
    static func content(for notification: AgentNotification) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.threadIdentifier = notification.tabID
        content.userInfo = [
            AgentNotification.tabKey: notification.tabID,
            AgentNotification.kindKey: notification.kind.rawValue,
        ]
        return content
    }
}

/// Receives clicks on notifications and shows them while Drakkar is in front.
private final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    private let activations: AsyncStream<String>.Continuation

    init(activations: AsyncStream<String>.Continuation) {
        self.activations = activations
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        if let tabID = response.notification.request.content.userInfo[AgentNotification.tabKey] as? String {
            activations.yield(tabID)
        }
    }

    // The caller posts only when the user cannot see the tab, such as an agent in another window,
    // so a notification that arrives while Drakkar is in front is still shown.
    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }
}
