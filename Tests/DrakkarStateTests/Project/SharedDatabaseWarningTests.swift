import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// A project folder with a `.env`.
private func folder(env: String? = "DB_DATABASE=shop\n") throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appending(path: "drakkar-shared-db-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    if let env { try Data(env.utf8).write(to: root.appending(path: ".env")) }
    return root
}

private func writeConfig(_ json: String, in root: URL) throws {
    let folder = root.appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    try Data(json.utf8).write(to: folder.appending(path: "workspace.json"))
}

@Suite("Shared database warning in a project")
@MainActor
struct SharedDatabaseWarningStateTests {
    @Test("The condition reads the setup, the copy list, .env and the dismissal")
    func condition() async throws {
        let harness = Harness(root: try folder())
        let project = await harness.open()
        #expect(project.settings.sharedDatabaseWarning)
        project.settings.saveWorkspaceSettings(
            setup: "npm i",
            teardown: nil,
            copy: AgentDefinitions.known.registry.defaultCopy
        )
        #expect(!project.settings.sharedDatabaseWarning)
        project.settings.saveWorkspaceSettings(setup: nil, teardown: nil, copy: [".claude/settings.local.json"])
        #expect(!project.settings.sharedDatabaseWarning)
        project.settings.saveWorkspaceSettings(
            setup: nil,
            teardown: nil,
            copy: AgentDefinitions.known.registry.defaultCopy
        )
        #expect(project.settings.sharedDatabaseWarning)
    }

    @Test("Don't show again is kept for the project and survives encoding")
    func dismissal() async throws {
        let harness = Harness(root: try folder())
        let project = await harness.open()
        project.setups.dismissSharedDatabaseWarning()
        #expect(!project.settings.sharedDatabaseWarning)
        let saved = harness.store.preferences.preferences(for: project.project.root)
        #expect(saved.hideSharedDatabaseWarning)
        let decoded = try JSONDecoder().decode(ProjectPreferences.self, from: try JSONEncoder().encode(saved))
        #expect(decoded.hideSharedDatabaseWarning)
        let old = try JSONDecoder().decode(ProjectPreferences.self, from: Data(#"{"root": "file:///x/"}"#.utf8))
        #expect(!old.hideSharedDatabaseWarning)
    }

    @Test("A workspace made without a setup gets the strip; × and Don't show again clear it")
    func strip() async throws {
        let harness = Harness(root: try folder())
        let project = await harness.open()
        await project.creations.newWorkspace(agent: .claude)
        let path = project.workspaces[0].path
        #expect(project.setups.status(at: path) == .sharedDatabase)
        project.setups.dismissSetupStatus(at: path)
        #expect(project.setups.status(at: path) == nil)
        project.setups.setStatus(.sharedDatabase, at: path)
        project.setups.dismissSharedDatabaseWarning()
        #expect(project.setups.status(at: path) == nil)
        await project.creations.newWorkspace(agent: .claude)
        #expect(project.setups.status(at: project.workspaces[1].path) == nil)
    }

    @Test("No strip for a shell workspace or a project without a database in .env")
    func noStrip() async throws {
        let shell = await Harness(root: try folder()).open()
        await shell.creations.newWorkspace(agent: .shell)
        #expect(shell.setups.status(at: shell.workspaces[0].path) == nil)
        let plain = await Harness(root: try folder(env: "APP=1\n")).open()
        await plain.creations.newWorkspace(agent: .claude)
        #expect(plain.setups.status(at: plain.workspaces[0].path) == nil)
    }

    @Test("When a setup appears the strip becomes Setup ready; Run setup now asks, runs it there and clears")
    func setupReady() async throws {
        let root = try folder()
        let harness = Harness(root: root)
        let project = await harness.open()
        await project.creations.newWorkspace(agent: .claude)
        let path = project.workspaces[0].path
        project.setups.promoteSharedDatabaseStrips()
        #expect(project.setups.status(at: path) == .sharedDatabase)

        try writeConfig(#"{"setup": "make up"}"#, in: root)
        await project.settings.reload()
        project.setups.promoteSharedDatabaseStrips()
        guard case .setupReady(let ready) = project.setups.status(at: path) else {
            Issue.record("expected Setup ready")
            return
        }
        #expect(ready.command == "make up")

        await project.setups.runSkippedSetup(in: path)
        let question = try #require(project.setups.approval)
        #expect(!question.startsAgent)
        await project.setups.approveSetup(hash: question.hash)
        #expect(harness.worktrees.setupRuns.withLock { $0 } == [path])
        #expect(project.setups.status(at: path) == nil)
        #expect(project.tabs(for: project.workspaces[0]).count == 1)
    }
}
