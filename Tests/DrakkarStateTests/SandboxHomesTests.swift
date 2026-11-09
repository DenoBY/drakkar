import DrakkarCore
import DrakkarHost
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

@Suite("Sandbox homes of the harnesses")
struct SandboxHomesTests {
    @Test("The default ~/ Location and Claude Code's folder lie inside the root")
    func homesInsideRoot() async throws {
        let root = URL(filePath: "/sandbox/\(UUID().uuidString)/", directoryHint: .isDirectory)
        let homes = SandboxHomes(root: root)
        let project = root.appending(path: "drakkar", directoryHint: .isDirectory)
        let manager = homes.worktrees(
            git: FakeGit(root: project),
            workspaceSettings: WorkspaceSettingsDisk(log: SilentLog()),
            runner: SystemProcessRunner(environment: TestEnvironment.inherited),
            shell: "/bin/sh"
        )

        let layout = try await manager.layout(for: project, settings: Settings())

        let workspaces = try #require(layout.root).path(percentEncoded: false)
        #expect(workspaces.hasPrefix(root.path(percentEncoded: false)))
        #expect(homes.claude.root.path(percentEncoded: false).hasPrefix(root.path(percentEncoded: false)))
    }

    @Test("The user's own status line is read from the sandbox's settings")
    func ownStatusLineFromSandbox() async throws {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-sandbox-\(UUID().uuidString)", directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: root) }
        let homes = SandboxHomes(root: root)
        #expect(await homes.ownStatusLine() == nil)

        try FileManager.default.createDirectory(at: homes.claude.root, withIntermediateDirectories: true)
        let settings = #"{"statusLine":{"type":"command","command":"sandbox-line"}}"#
        try Data(settings.utf8).write(to: homes.claude.settingsFile)

        #expect(await homes.ownStatusLine() == "sandbox-line")
    }
}
