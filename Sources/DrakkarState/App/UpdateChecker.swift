import Foundation
import Observation
import os

/// A published Drakkar release.
nonisolated package struct Release: Sendable, Hashable {
    /// Version without the `v` of the tag: `0.2.0`.
    package var version: String
    /// The release page, where the download is.
    package var page: URL

    package init(version: String, page: URL) {
        self.version = version
        self.page = page
    }
}

/// Why the latest release could not be read.
nonisolated package enum ReleaseFeedError: Error, Sendable, Hashable {
    /// No connection, or the request timed out.
    case unreachable(String)
    /// The server answered with an HTTP error.
    case status(Int)
    /// The answer was not a release.
    case unreadable
}

/// Reads the latest published release.
nonisolated package protocol ReleaseFeed: Sendable {
    /// The newest release that is not a draft or pre-release.
    ///
    /// - Throws: `ReleaseFeedError`.
    func latest() async throws(ReleaseFeedError) -> Release
}

/// A dotted version such as `0.10.2`; a `v` in front and a `-beta` after are ignored.
nonisolated package struct AppVersion: Sendable, Hashable, Comparable {
    package let parts: [Int]

    /// Parses `text`; `nil` when it has no number.
    package init?(_ text: String) {
        var core = Substring(text.trimmingCharacters(in: .whitespaces))
        if core.first == "v" || core.first == "V" { core = core.dropFirst() }
        core = core.prefix { $0 != "-" && $0 != "+" }
        let parts = core.split(separator: ".").map { Int($0) }
        guard !parts.isEmpty, parts.allSatisfy({ $0 != nil }) else { return nil }
        var numbers = parts.compactMap(\.self)
        // 1.2 and 1.2.0 are the same version.
        while numbers.count > 1, numbers.last == 0 { numbers.removeLast() }
        self.parts = numbers
    }

    package static func < (lhs: AppVersion, rhs: AppVersion) -> Bool {
        for index in 0..<max(lhs.parts.count, rhs.parts.count) {
            let left = index < lhs.parts.count ? lhs.parts[index] : 0
            let right = index < rhs.parts.count ? rhs.parts[index] : 0
            if left != right { return left < right }
        }
        return false
    }
}

/// What the update check knows.
package enum UpdateState: Sendable, Hashable {
    /// Not checked in this run.
    case unknown
    case checking
    case upToDate
    case available(Release)
    case failed
}

/// Checks GitHub Releases for a newer Drakkar when Settings › Updates allows it.
@Observable
package final class UpdateChecker {
    /// Version of the running app, from the bundle.
    package let currentVersion: String
    package private(set) var state: UpdateState = .unknown
    /// A newer release to tell about once, in a notice.
    package private(set) var announcement: Release?

    @ObservationIgnored private let feed: any ReleaseFeed
    @ObservationIgnored private let app: AppStore
    @ObservationIgnored private var schedule: Task<Void, Never>?
    @ObservationIgnored private var announced: Set<String> = []

    private static let log = Logger(subsystem: "dev.drakkar", category: "updates")
    private static let interval = Duration.seconds(24 * 60 * 60)
    /// `Scripts/package_app.sh` stamps this when no `VERSION` is given: a local build.
    private static let unstamped = "0.0.0"

    /// Creates the store; ``start()`` begins the daily checks.
    package init(feed: any ReleaseFeed, currentVersion: String, app: AppStore) {
        self.feed = feed
        self.currentVersion = currentVersion
        self.app = app
    }

    /// True for a local build without a version: it is not compared with releases on its own.
    package var isDevelopmentBuild: Bool {
        AppVersion(currentVersion) == AppVersion(Self.unstamped) || AppVersion(currentVersion) == nil
    }

    /// Checks now and once a day while the setting is on; local builds only check on request.
    package func start() {
        schedule?.cancel()
        guard !isDevelopmentBuild else { return }
        schedule = Task { [weak self] in
            while !Task.isCancelled {
                await self?.scheduledCheck()
                // Cancellation ends the sleep early; the loop condition stops it.
                try? await Task.sleep(for: Self.interval)
            }
        }
    }

    private func scheduledCheck() async {
        guard app.settings.checkForUpdates else { return }
        await check(announcing: true)
    }

    /// Stops the daily checks.
    package func stop() {
        schedule?.cancel()
        schedule = nil
    }

    /// Asks GitHub for the latest release.
    ///
    /// - Parameter announcing: Sets ``announcement`` for a newer release not announced before.
    package func check(announcing: Bool = false) async {
        guard state != .checking else { return }
        state = .checking
        let release: Release
        do {
            release = try await feed.latest()
        } catch {
            Self.log.error("Update check failed: \(String(describing: error), privacy: .public)")
            state = .failed
            return
        }
        guard let latest = AppVersion(release.version), let current = AppVersion(currentVersion), current < latest
        else {
            state = .upToDate
            return
        }
        state = .available(release)
        if announcing, !announced.contains(release.version) {
            announced.insert(release.version)
            announcement = release
        }
    }

    /// The UI showed the announcement.
    package func announcementShown() {
        announcement = nil
    }
}
