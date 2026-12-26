import DrakkarModel
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// The copy list's modes as Workspace settings read, show and save them, on a repository on disk.
@Suite("Synced files in workspace settings")
@MainActor
struct SyncedFilesSettingsTests {
    private static let otherRoots = ["AGENTS.md", ".codex", ".agents", "AGENTS.override.md"]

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
        let shown = project.settings.snapshot()
        #expect(shown.copy == [".env"] && shown.sync == ["CLAUDE.local.md"])
        #expect(shown.copyList.syncedRoots == ["CLAUDE.local.md", "CLAUDE.md", ".claude"] + Self.otherRoots)

        var draft = WorkspaceSettingsDraft(shown)
        #expect(draft.row("CLAUDE.local.md")?.mode == .sync)
        #expect(!draft.isEdited)
        draft.setup = "make"
        #expect(
            project.settings.saveWorkspaceSettings(
                setup: draft.setup,
                fullSetup: nil,
                teardown: nil,
                list: draft.list,
                shown: shown
            )
        )
        let saved = project.app?.preferencesApp.preferences(for: project.project.root)
        #expect(saved?.copyPaths == [".env"] && saved?.syncPaths == ["CLAUDE.local.md"])
        let roots = project.settings.snapshot().copyList.syncedRoots
        #expect(roots == ["CLAUDE.local.md", "CLAUDE.md", ".claude"] + Self.otherRoots)
    }

    @Test("A removed preset is not synced again on its own; Add file or folder suggests it")
    func removedPreset() async throws {
        let (project, harness) = try await project(gitignore: "CLAUDE.md\n.claude/\n")
        defer { withExtendedLifetime(harness) {} }
        let root = project.project.root
        try write(".claude/skills/build/SKILL.md", "skill\n", in: root)
        try write("CLAUDE.md", "rules\n", in: root)
        var draft = WorkspaceSettingsDraft(project.settings.snapshot())
        let before = await project.settings.copyListFacts(for: draft.rows.map(\.path))
        #expect(before.shownPresets(of: draft.list).map(\.path) == ["CLAUDE.md", ".claude"])
        #expect(before.suggestedPresets(for: draft.list).isEmpty)
        #expect(before.preset("CLAUDE.local.md")?.isAvailable == false)

        draft.removeRow(".claude")
        #expect(
            project.settings.saveWorkspaceSettings(
                setup: nil,
                fullSetup: nil,
                teardown: nil,
                list: draft.list,
                shown: draft.snapshot
            )
        )
        let saved = project.settings.snapshot()
        #expect(saved.removedPresets == [".claude"])
        #expect(saved.copyList.syncedRoots == ["CLAUDE.md", "CLAUDE.local.md"] + Self.otherRoots)

        // Done with only a command edited keeps the preset out.
        var again = WorkspaceSettingsDraft(saved)
        again.setup = "make"
        #expect(
            project.settings.saveWorkspaceSettings(
                setup: again.setup,
                fullSetup: nil,
                teardown: nil,
                list: again.list,
                shown: saved
            )
        )
        #expect(project.settings.snapshot().removedPresets == [".claude"])
        let facts = await project.settings.copyListFacts(for: again.rows.map(\.path))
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
        let facts = await project.settings.copyListFacts(for: ["notes/", "*.log", "docs/", "missing/"])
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
        #expect(await project.settings.saveWorkspaceFile())
        let file = root.appending(path: WorkspaceConfig.relativePath)
        let written = try WorkspaceConfig.decode(Data(contentsOf: file))
        #expect(written.copy == [".env"] && written.sync == ["notes"] && written.removedPresets == ["CLAUDE.md"])

        project.updatePreferences { entry in
            entry.copyPaths = nil
            entry.syncPaths = nil
            entry.removedPresets = []
        }
        #expect(await project.settings.moveWorkspaceSettingsToThisMac())
        let moved = project.app?.preferencesApp.preferences(for: root)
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
            entry.pendingLines = [".env", "notes", "docs", "gone"]
        }
        let shown = project.settings.snapshot()
        #expect(shown.pendingSync == [".env", "notes", "docs"])
        #expect(await project.settings.syncAwaitingAllow() == [".env", "notes", "docs"])
        let facts = await project.settings.copyListFacts(for: shown.sync)
        #expect(facts.awaitsAllow(".env") && facts.awaitsAllow("notes/") && !facts.awaitsAllow("own.md"))
        #expect(facts.isVisibleToGit("own.md"))

        let revision = project.settings.revision
        #expect(await project.settings.ignoreOnThisMac(".env"))
        #expect(project.settings.revision == revision + 1)
        #expect(project.app?.preferencesApp.preferences(for: root).pendingLines == ["notes", "docs", "gone"])
        #expect(await project.settings.syncAwaitingAllow() == ["notes", "docs"])

        var draft = WorkspaceSettingsDraft(project.settings.snapshot())
        draft.setMode(.copy, of: "notes")
        draft.removeRow("docs")
        #expect(
            project.settings.saveWorkspaceSettings(
                setup: nil,
                fullSetup: nil,
                teardown: nil,
                list: draft.list,
                shown: draft.snapshot
            )
        )
        #expect(project.app?.preferencesApp.preferences(for: root).pendingLines.isEmpty == true)
        #expect(await project.settings.syncAwaitingAllow().isEmpty)
    }

    @Test("Allow of a project's box approves the commands shown and ignores only the paths shown that still wait")
    func allowWaitingSettings() async throws {
        let (project, harness) = try await project(gitignore: "")
        defer { withExtendedLifetime(harness) {} }
        let root = project.project.root
        for path in [".env", "notes/todo.md"] { try write(path, "text\n", in: root) }
        project.updatePreferences { entry in
            entry.syncPaths = [".env"]
            entry.pendingLines = [".env"]
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .projectFile,
                setup: "npm ci",
                teardown: nil,
                waiting: [.setup]
            )
        }
        let commands = try #require(project.settings.snapshot().pending?.commands)
        let paths = await project.settings.syncAwaitingAllow()
        #expect(paths == [".env"])
        // The agent saves another synced path after the box showed.
        project.updatePreferences { entry in
            entry.syncPaths = [".env", "notes"]
            entry.pendingLines = [".env", "notes"]
        }
        let changed = WorkspaceCommands(setup: "make", teardown: nil, files: commands.files)
        #expect(await !project.settings.allowWaitingSettings(commands: changed, sync: paths))
        #expect(await project.settings.syncAwaitingAllow() == [".env", "notes"])

        let revision = project.settings.revision
        #expect(await project.settings.allowWaitingSettings(commands: commands, sync: paths))
        #expect(project.settings.revision > revision)
        let saved = try #require(project.app?.preferencesApp.preferences(for: root))
        #expect(saved.pendingCommands == nil && saved.setupCommand == "npm ci")
        #expect(saved.pendingLines == ["notes"])
        #expect(await project.settings.syncAwaitingAllow() == ["notes"])
        let exclude = try String(contentsOf: root.appending(path: ".git/info/exclude"), encoding: .utf8)
        #expect(exclude.contains("/.env") && !exclude.contains("/notes"))
    }

    @Test("A copied line an agent saved waits while git sees its files; Ignore on this Mac hides only those files")
    func pendingCopyMarks() async throws {
        let (project, harness) = try await project(gitignore: "")
        defer { withExtendedLifetime(harness) {} }
        let root = project.project.root
        for path in [".env.example", ".env.testing"] { try write(path, "KEY=1\n", in: root) }
        try await git(["add", ".gitignore", ".env.example"], in: root)
        project.updatePreferences { entry in
            entry.copyPaths = [".env*", "/.env.testing"]
            // A mark names a copied line exactly as written: `.env.testing` is not `/.env.testing`.
            entry.pendingLines = [".env*", ".env.testing"]
        }
        let shown = project.settings.snapshot()
        #expect(shown.pendingCopy == [".env*"] && shown.pendingSync.isEmpty)
        let facts = await project.settings.copyListFacts(for: shown.copy, copied: shown.copy)
        #expect(facts.copyVisibleToGit == [".env*": [".env.testing"], "/.env.testing": [".env.testing"]])
        #expect(facts.awaitsAllow(copyLine: ".env*") && !facts.awaitsAllow(copyLine: "/.env.testing"))
        #expect(!facts.awaitsAllow(".env*"))
        #expect(await project.settings.copyAwaitingAllow() == [CopyLinePaths(line: ".env*", paths: [".env.testing"])])

        let revision = project.settings.revision
        #expect(await project.settings.ignoreOnThisMac(copyLine: ".env*", paths: facts.visiblePaths(copyLine: ".env*")))
        #expect(project.settings.revision == revision + 1)
        #expect(try excludedEnvLines(in: root) == ["/.env.testing"])
        #expect(project.app?.preferencesApp.preferences(for: root).pendingLines == [".env.testing"])
        #expect(await project.settings.copyAwaitingAllow().isEmpty)
        #expect(await project.settings.copyListFacts(for: shown.copy, copied: shown.copy).copyVisibleToGit.isEmpty)
    }

    @Test("A copied line without a slash hides the file it finds deeper in the project")
    func copyAtAnyDepth() async throws {
        let (project, harness) = try await project(gitignore: "")
        defer { withExtendedLifetime(harness) {} }
        let root = project.project.root
        try write("sub/.env", "KEY=1\n", in: root)
        let facts = await project.settings.copyListFacts(for: [".env"], copied: [".env"])
        #expect(facts.visiblePaths(copyLine: ".env") == ["sub/.env"])
        #expect(await project.settings.ignoreOnThisMac(copyLine: ".env", paths: facts.visiblePaths(copyLine: ".env")))
        #expect(try excludedEnvLines(in: root) == ["/sub/.env"])
    }

    @Test("A ! line keeps its files out of a copied glob's: Ignore on this Mac leaves them to git")
    func copyNegation() async throws {
        let (project, harness) = try await project(gitignore: "")
        defer { withExtendedLifetime(harness) {} }
        let root = project.project.root
        for path in [".env.testing", ".env.local"] { try write(path, "KEY=1\n", in: root) }
        let facts = await project.settings.copyListFacts(
            for: [".env*", "!.env.local"],
            copied: [".env*", "!.env.local"]
        )
        #expect(facts.copyVisibleToGit == [".env*": [".env.testing"]])
        #expect(await project.settings.ignoreOnThisMac(copyLine: ".env*", paths: facts.visiblePaths(copyLine: ".env*")))
        #expect(try excludedEnvLines(in: root) == ["/.env.testing"])
    }

    @Test("Allow of the box hides the files it showed of a waiting copied line, not one found since")
    func allowWaitingCopy() async throws {
        let (project, harness) = try await project(gitignore: "")
        defer { withExtendedLifetime(harness) {} }
        let root = project.project.root
        try write(".env.testing", "KEY=1\n", in: root)
        project.updatePreferences { entry in
            entry.copyPaths = [".env*", "notes/"]
            entry.pendingLines = [".env*"]
        }
        let shown = await project.settings.copyAwaitingAllow()
        #expect(shown == [CopyLinePaths(line: ".env*", paths: [".env.testing"])])
        try write(".env.staging", "KEY=2\n", in: root)
        // A line the box did not show as waiting is not the box's to hide.
        let notWaiting = CopyLinePaths(line: "notes/", paths: ["notes/"])
        #expect(await project.settings.allowWaitingSettings(commands: nil, sync: [], copy: shown + [notWaiting]))
        #expect(try excludedEnvLines(in: root) == ["/.env.testing"])
        let exclude = try String(contentsOf: root.appending(path: ".git/info/exclude"), encoding: .utf8)
        #expect(!exclude.contains("/notes"))
        #expect(project.app?.preferencesApp.preferences(for: root).pendingLines.isEmpty == true)
    }

    @Test("Done keeps a mark only on a line still there in its mode: switched or removed, the line is the user's")
    func marksAfterDone() async throws {
        let (project, harness) = try await project(gitignore: "")
        defer { withExtendedLifetime(harness) {} }
        let root = project.project.root
        project.updatePreferences { entry in
            entry.syncPaths = ["notes", "docs"]
            entry.copyPaths = [".env*", "keep.txt", "gone*"]
            entry.pendingLines = ["notes", "docs", ".env*", "keep.txt", "gone*"]
        }
        var draft = WorkspaceSettingsDraft(project.settings.snapshot())
        #expect(draft.snapshot.pendingSync == ["notes", "docs"])
        #expect(draft.snapshot.pendingCopy == [".env*", "keep.txt", "gone*"])
        // A synced line turned copied keeps its text, which a copied mark would name as written.
        draft.setMode(.copy, of: "notes")
        draft.setMode(.sync, of: "keep.txt")
        draft.removeRow("gone*")
        #expect(
            project.settings.saveWorkspaceSettings(
                setup: nil,
                fullSetup: nil,
                teardown: nil,
                list: draft.list,
                shown: draft.snapshot
            )
        )
        #expect(project.app?.preferencesApp.preferences(for: root).pendingLines == ["docs", ".env*"])
        let saved = project.settings.snapshot()
        #expect(saved.pendingSync == ["docs"] && saved.pendingCopy == [".env*"])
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
        let refusal = try await review.finish.agentLinkRefusal(merging: "linked", into: "main", in: root)
        #expect(refusal == .addsAgentFileLink(path: "docs/private", target: "main"))
        project.updatePreferences { $0.syncPaths = [] }
        #expect(try await review.finish.agentLinkRefusal(merging: "linked", into: "main", in: root) == nil)
    }

    /// The lines of the repository's `info/exclude` that name env files; Drakkar writes others of its own.
    private func excludedEnvLines(in root: URL) throws -> [String] {
        try String(contentsOf: root.appending(path: ".git/info/exclude"), encoding: .utf8)
            .split(separator: "\n").filter { !$0.hasPrefix("#") && $0.contains(".env") }.map(String.init)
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
