import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

@MainActor
@Suite("Folder watches of the fixtures", .hangGuard)
struct LiveWatchesTests {
    @Test("Workspaces on disk, their app started and relaunched, leave no folder watched")
    func diskWorkspacesLeaveNone() async throws {
        var disk: DiskWorkspaces? = try await DiskWorkspaces()
        await disk?.app.start(launchDirectory: nil)
        let project = try #require(await disk?.open(disk?.repo() ?? .temporaryDirectory))
        _ = try await disk?.newWorkspace(in: project, type: "feature", name: "watched")
        #expect(await eventually { LiveWatches.ofProcess.countOfCurrentTest > 0 })
        await disk?.relaunch()
        disk = nil
        #expect(await eventually { LiveWatches.ofProcess.countOfCurrentTest == 0 })
    }

    @Test("An app whose host follows its connections leaves no folder watched")
    func automationsLeaveNone() async throws {
        var fixture: AutomationsFixture? = try AutomationsFixture(watchesConnections: true)
        _ = await fixture?.harness.open()
        #expect(await eventually { LiveWatches.ofProcess.countOfCurrentTest > 0 })
        fixture = nil
        #expect(await eventually { LiveWatches.ofProcess.countOfCurrentTest == 0 })
    }
}
