import Foundation
import Testing

@testable import DrakkarState

struct FakeFeed: ReleaseFeed {
    var version: String?

    func latest() async throws(ReleaseFeedError) -> Release {
        guard let version else { throw .unreachable("offline") }
        return Release(version: version, page: URL(filePath: "/releases/\(version)"))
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
    func newerRelease() async {
        let harness = Harness()
        let updates = UpdateChecker(feed: FakeFeed(version: "v0.2.0"), currentVersion: "0.1.0", app: harness.store)
        await updates.check(announcing: true)
        #expect(updates.state == .available(Release(version: "v0.2.0", page: URL(filePath: "/releases/v0.2.0"))))
        #expect(updates.announcement != nil)
        updates.announcementShown()
        await updates.check(announcing: true)
        #expect(updates.announcement == nil)

        let current = UpdateChecker(feed: FakeFeed(version: "0.1.0"), currentVersion: "0.1.0", app: harness.store)
        await current.check()
        #expect(current.state == .upToDate)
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
