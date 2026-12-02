import DrakkarCore
import DrakkarModel
import Foundation
import UserNotifications

/// A macOS notification of any category: an agent in a tab, the hook server, an update.
package struct BannerNotification: Sendable, Hashable {
    /// Key of the tab identifier in the notification's `userInfo`.
    package static let tabKey = "tabID"
    /// Key of ``notice`` in the notification's `userInfo`.
    package static let noticeKey = "notice"
    /// Key in the notification's `userInfo` present when it counts in the Dock badge.
    package static let badgeKey = "badge"

    /// A click on a notification: its tab and the notice it tells of.
    package struct Activation: Sendable, Hashable {
        /// The tab it is about; `nil` for one of Drakkar itself, such as the hook server.
        package var tabID: String?
        package var notice: UUID?

        package init(tabID: String?, notice: UUID? = nil) {
            self.tabID = tabID
            self.notice = notice
        }
    }

    /// Its switches in Settings, which group its banners when it has no tab.
    package var category: NoticeCategory
    /// Identifier of the tab it is about, which a click brings back; `nil` for one of Drakkar itself.
    package var tabID: String?
    /// First line, such as the project and workspace.
    package var title: String
    /// Second line, such as what the agent waits for.
    package var body: String
    /// The sound it plays as it is posted.
    package var sound: NotificationSound
    /// The notice inside Drakkar it tells of; a click reports it.
    package var notice: UUID?
    /// What a later post replaces this one by: one with the same key takes its place, so a run of an agent's
    /// changes leaves one banner; `nil` for one that stays.
    package var replacing: String?
    /// Whether its tab counts in the Dock badge: only what the window also marks with an unseen ring does,
    /// so the badge never counts what the window does not show.
    package var countsInBadge: Bool

    package init(
        category: NoticeCategory,
        tabID: String? = nil,
        title: String,
        body: String,
        sound: NotificationSound = .none,
        notice: UUID? = nil,
        replacing: String? = nil,
        countsInBadge: Bool = false
    ) {
        self.category = category
        self.tabID = tabID
        self.title = title
        self.body = body
        self.sound = sound
        self.notice = notice
        self.replacing = replacing
        self.countsInBadge = countsInBadge
    }

    /// What groups its banners in Notification Center: its tab, else its category.
    package var thread: String {
        tabID ?? "category.\(category.rawValue)"
    }
}

/// Posts macOS notifications and counts the tabs that have one that counts in the badge.
///
/// Whether to notify at all (Settings, app in front, tab visible) is decided by the caller.
package protocol Notifier: Sendable {
    /// The notifications the user clicked.
    var activations: AsyncStream<BannerNotification.Activation> { get }

    /// Starts handling clicks and asks the user for permission to notify, once per install.
    ///
    /// Call it at launch, before the first `post(_:)`.
    /// - Returns: True when notifications are allowed.
    func requestAuthorization() async -> Bool

    /// Reads whether macOS lets Drakkar notify now; the user may change it in System Settings at any time.
    func permission() async -> NotificationPermission

    /// Shows `notification` as a new banner and plays its sound; earlier ones of the tab stay until
    /// `clear(tabID:)`, but for an earlier post with the same ``BannerNotification/replacing``, which goes.
    func post(_ notification: BannerNotification) async

    /// Removes the notification of a tab, once the user has seen the tab.
    func clear(tabID: String) async

    /// Forgets tabs whose notification the user dismissed in Notification Center.
    ///
    /// Dismissing tells the app nothing; call it when Drakkar becomes active.
    func refreshPending() async

    /// Streams the number of tabs with a notification that counts in the badge
    /// (``BannerNotification/countsInBadge``), for the Dock badge; starts with the current one.
    func pendingCounts() async -> AsyncStream<Int>
}

/// `Notifier` on the UserNotifications framework.
package actor UserNotifier: Notifier {
    private static let log = DrakkarLog(.system)

    package nonisolated let activations: AsyncStream<BannerNotification.Activation>
    private let delegate: NotificationDelegate
    /// Tabs with a notification that counts in the badge → number of their latest such post.
    private var pending: [String: Int] = [:]
    /// Threads → request identifiers posted for them in this run.
    private var identifiers: [String: Set<String>] = [:]
    /// Replacement keys → the request identifier of their latest post, which the next post of the key replaces.
    private var replaceablePosts: [String: String] = [:]
    /// Replacement keys → how many posts of them started, so a post that ends after a later one takes itself
    /// back.
    private var replaceableStarts: [String: Int] = [:]
    /// Tabs → how many times they were cleared, so a post still being added when its tab was
    /// cleared takes its banner back.
    private var clears: [String: Int] = [:]
    private var posts = 0
    private var listeners: [UUID: AsyncStream<Int>.Continuation] = [:]
    /// Plays a notification's sound; the app layer supplies it, `UNNotificationSound` finds only bundled sounds.
    private let playSound: @Sendable (NotificationSound) -> Void

    /// Creates a notifier; the notification center is touched only from `requestAuthorization()` on.
    ///
    /// `UNUserNotificationCenter.current()` traps in a process without an app bundle, such as tests.
    package init(playSound: @escaping @Sendable (NotificationSound) -> Void = { _ in }) {
        self.playSound = playSound
        let (stream, continuation) = AsyncStream.makeStream(of: BannerNotification.Activation.self)
        activations = stream
        delegate = NotificationDelegate(activations: continuation)
    }

    /// Starts receiving clicks: a click that launched the app reaches it only with a delegate set before launching ends.
    ///
    /// The clicks wait in ``activations`` until someone listens.
    package nonisolated func handleClicks() {
        UNUserNotificationCenter.current().delegate = delegate
    }

    /// Whether a process can use the notification center: only one inside an `.app` bundle with an identifier, as
    /// `UNUserNotificationCenter.current()` traps in any other, such as the bare binary of `swift build`.
    ///
    /// - Parameters:
    ///   - bundleURL: The process's main bundle, the binary's folder when it has none.
    ///   - bundleIdentifier: The main bundle's identifier; `nil` without an `Info.plist`.
    /// - Returns: True when a ``UserNotifier`` can run in it.
    package static func canPost(bundleURL: URL, bundleIdentifier: String?) -> Bool {
        bundleIdentifier != nil && bundleURL.pathExtension == "app"
    }

    /// Whether this process can use the notification center, by its main bundle.
    package static var canPost: Bool {
        canPost(bundleURL: Bundle.main.bundleURL, bundleIdentifier: Bundle.main.bundleIdentifier)
    }

    /// The notifier of a launch: a ``UserNotifier`` when the launch posts notifications and the process can, else a
    /// ``SilentNotifier``.
    ///
    /// - Parameters:
    ///   - posts: Whether the launch posts notifications at all.
    ///   - bundleURL: The process's main bundle, the binary's folder when it has none.
    ///   - bundleIdentifier: The main bundle's identifier; `nil` without an `Info.plist`.
    ///   - playSound: Plays a notification's sound.
    /// - Returns: The notifier, whose clicks are not handled yet.
    package static func forLaunch(
        posts: Bool,
        bundleURL: URL = Bundle.main.bundleURL,
        bundleIdentifier: String? = Bundle.main.bundleIdentifier,
        playSound: @escaping @Sendable (NotificationSound) -> Void
    ) -> any Notifier {
        guard posts, canPost(bundleURL: bundleURL, bundleIdentifier: bundleIdentifier) else { return SilentNotifier() }
        return UserNotifier(playSound: playSound)
    }

    /// The notification center with our delegate set, so no post precedes it.
    private func center() -> UNUserNotificationCenter {
        let center = UNUserNotificationCenter.current()
        if center.delegate !== delegate {
            center.delegate = delegate
        }
        return center
    }

    package func requestAuthorization() async -> Bool {
        let center = center()
        do {
            return try await center.requestAuthorization(options: [.alert, .sound, .badge])
        } catch {
            Self.log.error("Notification permission request failed: ", error: error)
            return false
        }
    }

    package func permission() async -> NotificationPermission {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getNotificationSettings { settings in
                continuation.resume(returning: Self.permission(of: settings.authorizationStatus))
            }
        }
    }

    /// The permission an authorization status of the notification center gives.
    static func permission(of status: UNAuthorizationStatus) -> NotificationPermission {
        switch status {
        case .notDetermined: .notDetermined
        case .denied: .denied
        case .authorized, .provisional, .ephemeral: .allowed
        @unknown default: .allowed
        }
    }

    package func post(_ notification: BannerNotification) async {
        let thread = notification.thread
        let identifier = Self.newIdentifier(of: thread)
        let clearsBefore = clears[thread, default: 0]
        let start = notification.replacing.map { key in
            replaceableStarts[key, default: 0] += 1
            return replaceableStarts[key, default: 0]
        }
        let request = UNNotificationRequest(
            identifier: identifier,
            content: Self.content(for: notification),
            trigger: nil
        )
        do {
            try await center().add(request)
        } catch {
            Self.log.error("Posting a notification failed: ", error: error)
            return
        }
        // Re-check after await: the user may have looked at the tab meanwhile.
        guard clears[thread, default: 0] == clearsBefore else {
            let center = center()
            center.removeDeliveredNotifications(withIdentifiers: [identifier])
            center.removePendingNotificationRequests(withIdentifiers: [identifier])
            return
        }
        if let key = notification.replacing {
            // Re-check after await: a later post of the key, with more in it, may have started meanwhile.
            guard start == replaceableStarts[key] else {
                center().removeDeliveredNotifications(withIdentifiers: [identifier])
                return
            }
            if let earlier = replaceablePosts.updateValue(identifier, forKey: key) {
                center().removeDeliveredNotifications(withIdentifiers: [earlier])
            }
        }
        if notification.sound != .none { playSound(notification.sound) }
        identifiers[thread, default: []].insert(identifier)
        guard notification.countsInBadge, let tabID = notification.tabID else { return }
        posts += 1
        pending[tabID] = posts
        publishCount()
    }

    package func clear(tabID: String) async {
        let delivered = await Self.delivered().map(\.identifier)
        // After the await: a post that ended meanwhile goes too, one still being added takes itself back.
        clears[tabID, default: 0] += 1
        let known = identifiers.removeValue(forKey: tabID) ?? []
        let all = known.union(delivered.filter { Self.tab(of: $0) == tabID })
        for (key, identifier) in replaceablePosts where all.contains(identifier) {
            replaceablePosts[key] = nil
            replaceableStarts[key] = nil
        }
        if !all.isEmpty {
            let center = center()
            center.removeDeliveredNotifications(withIdentifiers: Array(all))
            center.removePendingNotificationRequests(withIdentifiers: Array(all))
        }
        if pending.removeValue(forKey: tabID) != nil {
            publishCount()
        }
    }

    package func refreshPending() async {
        let before = pending
        let delivered = Self.badgeTabs(of: await Self.delivered())
        // Re-check after await: a tab posted again meanwhile may be missing from the list just read.
        let refreshed = Self.reconciled(pending, before: before, delivered: delivered)
        if refreshed.count != pending.count {
            // A dropped tab may still have a notification that does not count; `clear(tabID:)` finds
            // it among the delivered ones.
            identifiers = identifiers.filter { pending[$0.key] == nil || refreshed[$0.key] != nil }
            pending = refreshed
            publishCount()
        }
    }

    /// The pending tabs that are still delivered, or were posted again since `before` was taken.
    static func reconciled(_ pending: [String: Int], before: [String: Int], delivered: Set<String>) -> [String: Int] {
        pending.filter { tab, post in delivered.contains(tab) || before[tab] != post }
    }

    /// The tabs of `delivered` notifications that count in the badge.
    static func badgeTabs(of delivered: [Delivered]) -> Set<String> {
        Set(delivered.compactMap { $0.countsInBadge ? tab(of: $0.identifier) : nil })
    }

    /// A notification in Notification Center: its request identifier and whether it counts in the badge.
    typealias Delivered = (identifier: String, countsInBadge: Bool)

    /// The notifications in Notification Center.
    private static func delivered() async -> [Delivered] {
        await withCheckedContinuation { continuation in
            UNUserNotificationCenter.current().getDeliveredNotifications { notifications in
                continuation.resume(
                    returning: notifications.map { notification in
                        let badge = notification.request.content.userInfo[BannerNotification.badgeKey] != nil
                        return (notification.request.identifier, badge)
                    }
                )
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

    /// A fresh identifier per post: re-using one makes macOS update the old record without a banner.
    static func newIdentifier(of thread: String) -> String {
        "\(thread).\(UUID().uuidString)"
    }

    /// The tab or thread of an identifier made by `newIdentifier(of:)`; nil for any other.
    static func tab(of identifier: String) -> String? {
        guard let dot = identifier.lastIndex(of: "."), dot != identifier.startIndex else { return nil }
        let suffix = identifier[identifier.index(after: dot)...]
        guard UUID(uuidString: String(suffix)) != nil else { return nil }
        return String(identifier[..<dot])
    }

    /// The notification content, with the tab, the notice and the badge mark in `userInfo`.
    static func content(for notification: BannerNotification) -> UNMutableNotificationContent {
        let content = UNMutableNotificationContent()
        content.title = notification.title
        content.body = notification.body
        content.threadIdentifier = notification.thread
        var userInfo: [String: String] = [:]
        if let tabID = notification.tabID { userInfo[BannerNotification.tabKey] = tabID }
        if let notice = notification.notice { userInfo[BannerNotification.noticeKey] = notice.uuidString }
        if notification.countsInBadge { userInfo[BannerNotification.badgeKey] = "1" }
        content.userInfo = userInfo
        return content
    }
}

/// `Notifier` that posts nothing and is never clicked: for a launch that keeps its notices inside the app, and for a
/// process where ``UserNotifier`` cannot run (``UserNotifier/canPost``).
package struct SilentNotifier: Notifier {
    package init() {}

    package var activations: AsyncStream<BannerNotification.Activation> { AsyncStream { _ in } }
    package func requestAuthorization() async -> Bool { false }
    package func permission() async -> NotificationPermission { .notDetermined }
    package func post(_ notification: BannerNotification) async {}
    package func clear(tabID: String) async {}
    package func refreshPending() async {}
    package func pendingCounts() async -> AsyncStream<Int> { AsyncStream { $0.yield(0) } }
}

/// Receives clicks on notifications and shows them while Drakkar is in front.
private final class NotificationDelegate: NSObject, UNUserNotificationCenterDelegate, Sendable {
    private let activations: AsyncStream<BannerNotification.Activation>.Continuation

    init(activations: AsyncStream<BannerNotification.Activation>.Continuation) {
        self.activations = activations
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        let tabID = userInfo[BannerNotification.tabKey] as? String
        let notice = (userInfo[BannerNotification.noticeKey] as? String).flatMap(UUID.init(uuidString:))
        guard tabID != nil || notice != nil else { return }
        activations.yield(BannerNotification.Activation(tabID: tabID, notice: notice))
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
