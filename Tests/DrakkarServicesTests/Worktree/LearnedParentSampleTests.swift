import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// The host reads the parent of an agent's copy the app learned, and writes the file the app wrote
/// (``LearnedParentSamples``).
@Suite("Learned parent samples", .enabled(if: TempRepository.gitAvailable, "git is not installed"))
struct LearnedParentSampleTests {
    @Test("A parent the app learned puts the copy under that workspace once its agent is gone")
    func readsTheAppsFile() async throws {
        let fixture = try await WorktreeFixture()
        let workspace = try await fixture.inventory().entry(fixture.workspace)?.worktree.path
        let parent = try #require(workspace).path(percentEncoded: false)
        let file = try await fixture.gitdir(of: fixture.copy).appending(path: "drakkar-parent.json")
        try Data(LearnedParentSamples.file(parent: parent).utf8).write(to: file)

        let inventory = try await fixture.inventory()

        #expect(samePath(inventory.entry(fixture.copy)?.parent, fixture.workspace))
    }

    @Test("A parent learned from the live agent is written as the app wrote it")
    func writesTheAppsFile() async throws {
        let fixture = try await WorktreeFixture()
        let pid = Int32(9_999_999)
        try await fixture.lockCopy(pid: pid)
        try fixture.writeSession(pid: pid, cwd: fixture.workspace)

        let inventory = try await fixture.inventory(isAlive: { $0 == pid })

        let parent = try #require(inventory.entry(fixture.copy)?.parent)
        #expect(samePath(parent, fixture.workspace))
        let file = try await fixture.gitdir(of: fixture.copy).appending(path: "drakkar-parent.json")
        let written = try String(contentsOf: file, encoding: .utf8)
        let learnedAt = try #require(written.firstMatch(of: #/"learnedAt" : "([^"]+)"/#)).output.1
        #expect(
            written
                == LearnedParentSamples.file(parent: parent.path(percentEncoded: false), learnedAt: String(learnedAt))
        )
    }
}
