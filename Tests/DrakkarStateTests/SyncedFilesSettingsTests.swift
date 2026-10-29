import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// The copy list's modes as Workspace settings read, show and save them, on a repository on disk.
@Suite("Synced files in workspace settings")
@MainActor
struct SyncedFilesSettingsTests {
    /// A project on disk with `gitignore`; the store lives as long as the harness returned with it.
    private func project(gitignore: String) async throws -> (ProjectStore, Harness) {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-sync-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try await git(["init", "-q"], in: root)
        try write(".gitignore", gitignore, in: root)
        let harness = Harness(root: root)
        return (await harness.open(), harness)
    }

    @Test("A project set up before modes syncs every preset as it did, unasked; Done keeps that")
    func legacyProject() async throws {
        let (project, harness) = try await project(gitignore: "CLAUDE.md\n.claude/\nCLAUDE.local.md\n")
        defer { withExtendedLifetime(harness) {} }
        project.updatePreferences { $0.copyPaths = [".env", "CLAUDE.local.md"] }
        let shown = project.workspaceSettings()
        #expect(shown.copy == [".env"] && shown.sync == ["CLAUDE.local.md"])
        #expect(shown.copyList.syncedRoots == ["CLAUDE.local.md", "CLAUDE.md", ".claude"])

        var draft = WorkspaceSettingsDraft(shown)
        #expect(draft.row("CLAUDE.local.md")?.mode == .sync)
        #expect(!draft.isEdited)
        draft.setup = "make"
        #expect(
            project.saveWorkspaceSettings(
                setup: draft.setup,
                fullSetup: nil,
                teardown: nil,
                list: draft.list,
                shown: shown
            )
        )
        let saved = project.app?.preferences(for: project.project.root)
        #expect(saved?.copyPaths == [".env"] && saved?.syncPaths == ["CLAUDE.local.md"])
        #expect(project.workspaceSettings().copyList.syncedRoots == ["CLAUDE.local.md", "CLAUDE.md", ".claude"])
    }

    @Test("A removed preset is not synced again on its own; Add file or folder suggests it")
    func removedPreset() async throws {
        let (project, harness) = try await project(gitignore: "CLAUDE.md\n.claude/\n")
        defer { withExtendedLifetime(harness) {} }
        let root = project.project.root
        try write(".claude/skills/build/SKILL.md", "skill\n", in: root)
        try write("CLAUDE.md", "rules\n", in: root)
        var draft = WorkspaceSettingsDraft(project.workspaceSettings())
        let before = await project.copyListFacts(for: draft.rows.map(\.path))
        #expect(before.shownPresets(of: draft.list).map(\.path) == ["CLAUDE.md", ".claude"])
        #expect(before.suggestedPresets(for: draft.list).isEmpty)
        #expect(before.preset("CLAUDE.local.md")?.isAvailable == false)

        draft.removeRow(".claude")
        #expect(
            project.saveWorkspaceSettings(
                setup: nil,
                fullSetup: nil,
                teardown: nil,
                list: draft.list,
                shown: draft.snapshot
            )
        )
        let saved = project.workspaceSettings()
        #expect(saved.removedPresets == [".claude"])
        #expect(saved.copyList.syncedRoots == ["CLAUDE.md", "CLAUDE.local.md"])

        // Done with only a command edited keeps the preset out.
        var again = WorkspaceSettingsDraft(saved)
        again.setup = "make"
        #expect(
            project.saveWorkspaceSettings(
                setup: again.setup,
                fullSetup: nil,
                teardown: nil,
                list: again.list,
                shown: saved
            )
        )
        #expect(project.workspaceSettings().removedPresets == [".claude"])
        let facts = await project.copyListFacts(for: again.rows.map(\.path))
        #expect(facts.suggestedPresets(for: again.list).map(\.path) == [".claude"])
        #expect(facts.shownPresets(of: again.list).map(\.path) == ["CLAUDE.md"])
    }

    @Test("Only one path git ignores may be synced")
    func syncable() async throws {
        let (project, harness) = try await project(gitignore: "notes/\n*.log\n")
        defer { withExtendedLifetime(harness) {} }
        let root = project.project.root
        try write("notes/todo.md", "todo\n", in: root)
        try write("docs/readme.md", "readme\n", in: root)
        let facts = await project.copyListFacts(for: ["notes/", "*.log", "docs/", "missing/"])
        #expect(facts.syncable == ["notes/"])
        #expect(facts.canSync("notes/") && !facts.canSync("*.log") && !facts.canSync("docs/"))
    }

    @Test("Save as the project file and Move back to this Mac carry the modes and the removed presets")
    func projectFileRoundTrip() async throws {
        let (project, harness) = try await project(gitignore: "notes/\n")
        defer { withExtendedLifetime(harness) {} }
        let root = project.project.root
        try write("notes/todo.md", "todo\n", in: root)
        project.updatePreferences { entry in
            entry.copyPaths = [".env"]
            entry.syncPaths = ["notes"]
            entry.removedPresets = ["CLAUDE.md"]
        }
        #expect(await project.saveWorkspaceFile())
        let file = root.appending(path: WorkspaceConfig.relativePath)
        let written = try WorkspaceConfig.decode(Data(contentsOf: file))
        #expect(written.copy == [".env"] && written.sync == ["notes"] && written.removedPresets == ["CLAUDE.md"])

        project.updatePreferences { entry in
            entry.copyPaths = nil
            entry.syncPaths = nil
            entry.removedPresets = []
        }
        #expect(await project.moveWorkspaceSettingsToThisMac())
        let moved = project.app?.preferences(for: root)
        #expect(moved?.copyPaths == [".env"] && moved?.syncPaths == ["notes"] && moved?.removedPresets == ["CLAUDE.md"])
    }

    @Test("A synced path an agent saved waits while git sees it; Ignore on this Mac and Done take the mark off")
    func pendingSyncMarks() async throws {
        let (project, harness) = try await project(gitignore: "")
        defer { withExtendedLifetime(harness) {} }
        let root = project.project.root
        for path in [".env", "notes/todo.md", "docs/readme.md", "own.md"] { try write(path, "text\n", in: root) }
        project.updatePreferences { entry in
            entry.syncPaths = [".env", "notes", "docs", "own.md"]
            entry.pendingSyncPaths = [".env", "notes", "docs", "gone"]
        }
        let shown = project.workspaceSettings()
        #expect(shown.pendingSync == [".env", "notes", "docs"])
        #expect(await project.syncAwaitingAllow() == [".env", "notes", "docs"])
        let facts = await project.copyListFacts(for: shown.sync)
        #expect(facts.awaitsAllow(".env") && facts.awaitsAllow("notes/") && !facts.awaitsAllow("own.md"))
        #expect(facts.isVisibleToGit("own.md"))

        let revision = project.workspaceConfigRevision
        #expect(await project.ignoreOnThisMac(".env"))
        #expect(project.workspaceConfigRevision == revision + 1)
        #expect(project.app?.preferences(for: root).pendingSyncPaths == ["notes", "docs", "gone"])
        #expect(await project.syncAwaitingAllow() == ["notes", "docs"])

        var draft = WorkspaceSettingsDraft(project.workspaceSettings())
        draft.setMode(.copy, of: "notes")
        draft.removeRow("docs")
        #expect(
            project.saveWorkspaceSettings(
                setup: nil,
                fullSetup: nil,
                teardown: nil,
                list: draft.list,
                shown: draft.snapshot
            )
        )
        #expect(project.app?.preferences(for: root).pendingSyncPaths.isEmpty == true)
        #expect(await project.syncAwaitingAllow().isEmpty)
    }

    @Test("Allow of a project's box approves the commands shown and ignores only the paths shown that still wait")
    func allowWaitingSettings() async throws {
        let (project, harness) = try await project(gitignore: "")
        defer { withExtendedLifetime(harness) {} }
        let root = project.project.root
        for path in [".env", "notes/todo.md"] { try write(path, "text\n", in: root) }
        project.updatePreferences { entry in
            entry.syncPaths = [".env"]
            entry.pendingSyncPaths = [".env"]
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: "npm ci",
                teardown: nil,
                waiting: [.setup]
            )
        }
        let commands = try #require(project.workspaceSettings().pending?.commands)
        let paths = await project.syncAwaitingAllow()
        #expect(paths == [".env"])
        // The agent saves another synced path after the box showed.
        project.updatePreferences { entry in
            entry.syncPaths = [".env", "notes"]
            entry.pendingSyncPaths = [".env", "notes"]
        }
        let changed = WorkspaceCommands(setup: "make", teardown: nil, files: commands.files)
        #expect(await !project.allowWaitingSettings(commands: changed, sync: paths))
        #expect(await project.syncAwaitingAllow() == [".env", "notes"])

        let revision = project.workspaceConfigRevision
        #expect(await project.allowWaitingSettings(commands: commands, sync: paths))
        #expect(project.workspaceConfigRevision > revision)
        let saved = try #require(project.app?.preferences(for: root))
        #expect(saved.pendingCommands == nil && saved.setupCommand == "npm ci")
        #expect(saved.pendingSyncPaths == ["notes"])
        #expect(await project.syncAwaitingAllow() == ["notes"])
        let exclude = try String(contentsOf: root.appending(path: ".git/info/exclude"), encoding: .utf8)
        #expect(exclude.contains("/.env") && !exclude.contains("/notes"))
    }

    @Test("Merge refuses a branch that adds a link at a synced line of the project")
    func linkRefusalCoversSyncedLines() async throws {
        let disk = try await DiskWorkspaces()
        let root = disk.repo()
        let project = await disk.open(root)
        project.updatePreferences { $0.syncPaths = ["docs/private"] }
        let review = disk.center.store(for: project)
        _ = try await disk.git("checkout", "-qb", "linked", in: root)
        try FileManager.default.createDirectory(at: root.appending(path: "docs"), withIntermediateDirectories: true)
        try FileManager.default.createSymbolicLink(
            atPath: root.appending(path: "docs/private").path(percentEncoded: false),
            withDestinationPath: "/tmp"
        )
        _ = try await disk.commitAll("link", in: root)
        let refusal = try await review.agentLinkRefusal(merging: "linked", into: "main", in: root)
        #expect(refusal == .addsAgentFileLink(path: "docs/private", target: "main"))
        project.updatePreferences { $0.syncPaths = [] }
        #expect(try await review.agentLinkRefusal(merging: "linked", into: "main", in: root) == nil)
    }

    private func write(_ path: String, _ text: String, in root: URL) throws {
        let file = root.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    private func git(_ arguments: [String], in folder: URL) async throws {
        let runner = SystemProcessRunner(environment: DiskWorkspaces.environment)
        let result = try await runner.run(
            ProcessRequest(executable: "git", arguments: arguments, currentDirectory: folder)
        )
        #expect(result.succeeded, "\(result.stderrText)")
    }
}
