import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

struct FakeFeed: ReleaseFeed {
    var version: String?
    var host = "github.com"

    func latest() async throws(ReleaseFeedError) -> Release {
        guard let version, let page = URL(string: "https://\(host)/DenoBY/drakkar/releases/tag/v\(version)") else {
            throw .unreachable("offline")
        }
        return Release(version: version, page: page)
    }
}

@MainActor
@Suite("Update check")
struct UpdateCheckerTests {
    @Test("Versions compare by number, ignoring a v prefix and a pre-release suffix")
    func versions() throws {
        #expect(try #require(AppVersion("v0.10.0")) > #require(AppVersion("0.9.3")))
        #expect(AppVersion("1.2") == AppVersion("1.2.0-beta"))
        #expect(AppVersion("latest") == nil)
    }

    @Test("A newer release is available and announced once; an equal one is up to date")
    func newerRelease() async throws {
        let harness = Harness()
        let updates = UpdateChecker(feed: FakeFeed(version: "0.2.0"), currentVersion: "0.1.0", app: harness.store)
        await updates.check(announcing: true)
        guard case .available(let update) = updates.state else {
            Issue.record("expected an available update")
            return
        }
        #expect(update.version == "0.2.0")
        #expect(update.page.host() == "github.com")
        #expect(updates.announcement != nil)
        // No window is open: the notice waits in the history.
        #expect(harness.store.noticeCenter.history.map(\.content) == [.update(update)])
        updates.announcementShown()
        await updates.check(announcing: true)
        #expect(updates.announcement == nil)
        #expect(harness.store.noticeCenter.history.count == 1)

        let current = UpdateChecker(feed: FakeFeed(version: "0.1.0"), currentVersion: "0.1.0", app: harness.store)
        await current.check()
        #expect(current.state == .upToDate)
    }

    @Test("A release page outside github.com is not offered")
    func foreignPage() async {
        let harness = Harness()
        let feed = FakeFeed(version: "0.2.0", host: "example.com")
        let updates = UpdateChecker(feed: feed, currentVersion: "0.1.0", app: harness.store)
        await updates.check(announcing: true)
        #expect(updates.state == .failed)
        #expect(updates.announcement == nil)
    }

    @Test("A failed request leaves the failed state; a local build is not checked on schedule")
    func failures() async {
        let harness = Harness()
        let offline = UpdateChecker(feed: FakeFeed(version: nil), currentVersion: "0.1.0", app: harness.store)
        await offline.check()
        #expect(offline.state == .failed)
        let local = UpdateChecker(feed: FakeFeed(version: "1.0.0"), currentVersion: "0.0.0", app: harness.store)
        #expect(local.isDevelopmentBuild)
    }
}
