import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// The copy list with its modes and the full setup, as a project's workspace settings read them from each
/// place they are kept.
@Suite("Workspace settings: copied and synced lines, full setup")
struct ProjectWorkspaceSettingsTests {
    @Test("Settings kept before modes sync every preset, CLAUDE.local.md of the list included, unasked")
    func legacyPreferences() throws {
        let folder = try TempFolder()
        let old = ProjectPreferences(root: folder.url, copyPaths: [".env", "CLAUDE.local.md", "vendor/"])
        let settings = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: old)
        #expect(settings.copy == [".env", "vendor/"])
        #expect(settings.sync == ["CLAUDE.local.md"])
        #expect(settings.syncedRoots == ["CLAUDE.local.md", "CLAUDE.md", ".claude"])

        let fresh = ProjectPreferences(root: folder.url)
        let never = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: fresh)
        #expect(never.copy == AgentDefinitions.known.registry.defaultCopy)
        #expect(never.syncedRoots == ["CLAUDE.md", ".claude", "CLAUDE.local.md"])
    }

    @Test("Synced lines and removed presets on this Mac decide the roots; a removed preset is not synced")
    func preferencesWithModes() throws {
        let folder = try TempFolder()
        let entry = ProjectPreferences(
            root: folder.url,
            copyPaths: [".env", ".claude/"],
            syncPaths: ["notes"],
            removedPresets: ["CLAUDE.md"]
        )
        let settings = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(settings.copy == [".env", ".claude/"])
        #expect(settings.sync == ["notes"])
        #expect(settings.removedPresets == ["CLAUDE.md"])
        #expect(settings.syncedRoots == ["notes", "CLAUDE.local.md"])
        #expect(ProjectWorkspaceSettings.isSetUpOnDisk(project: folder.url, preferences: entry))
        let removedOnly = ProjectPreferences(root: folder.url, removedPresets: [".claude"])
        #expect(ProjectWorkspaceSettings.isSetUpOnDisk(project: folder.url, preferences: removedOnly))
    }

    @Test("The project file's sync and removedPresets win over this Mac's; without sync it reads as before modes")
    func projectFile() throws {
        let folder = try TempFolder()
        let entry = ProjectPreferences(root: folder.url, copyPaths: ["mine"], syncPaths: ["mine-too"])
        try folder.write(
            #"{"copy": [".env"], "sync": ["docs/private"], "removedPresets": ["CLAUDE.local.md"]}"#,
            to: WorkspaceConfig.relativePath
        )
        let settings = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(settings.copyFromRepository)
        #expect(settings.copy == [".env"] && settings.sync == ["docs/private"])
        #expect(settings.syncedRoots == ["docs/private", "CLAUDE.md", ".claude"])

        try folder.write(#"{"copy": [".env", "CLAUDE.md"]}"#, to: WorkspaceConfig.relativePath)
        let legacy = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(legacy.copy == [".env"] && legacy.sync == ["CLAUDE.md"])
    }

    @Test(".worktreeinclude lines are copied; a preset in it is synced, as before modes")
    func worktreeInclude() throws {
        let folder = try TempFolder()
        try folder.write("vendor/\n.claude/\n", to: ".worktreeinclude")
        let entry = ProjectPreferences(root: folder.url, syncPaths: ["notes"], removedPresets: ["CLAUDE.md"])
        let settings = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(settings.copyFromRepository)
        #expect(settings.copy == ["vendor/", ".claude/settings.local.json"])
        #expect(settings.sync == [".claude"])
        #expect(settings.syncedRoots == [".claude", "CLAUDE.md", "CLAUDE.local.md"])
    }

    @Test("The full setup comes from the file, from a waiting one, from the user's checked or typed own")
    func fullSetupSources() throws {
        let folder = try TempFolder()
        var entry = ProjectPreferences(root: folder.url, setupCommand: "make up", fullSetupCommand: " make full\n")
        #expect(ProjectWorkspaceSettings.isSetUpOnDisk(project: folder.url, preferences: entry))
        #expect(
            ProjectWorkspaceSettings.isSetUpOnDisk(
                project: folder.url,
                preferences: ProjectPreferences(root: folder.url, fullSetupCommand: "make full")
            )
        )
        let typed = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(typed.fullSetup == " make full\n" && typed.commandSource == .preferences)

        entry.commandsCheckScripts = true
        let checked = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(checked.fullSetup == "make full")
        #expect(checked.commandSource.approvable?.fullSetup == "make full")

        entry.pendingCommands = .waiting(.fullSetup, as: "make agent-full", by: .agent(.claude), besides: nil)
        let waiting = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(waiting.setup == "make up" && waiting.fullSetup == "make agent-full")
        #expect(
            waiting.commandSource
                == .awaitingAllow(
                    WorkspaceCommands(setup: "make up", teardown: nil, fullSetup: "make agent-full"),
                    by: .agent(.claude)
                )
        )

        try folder.write(#"{"setup": "make up", "fullSetup": "make repo-full"}"#, to: WorkspaceConfig.relativePath)
        let file = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(file.fullSetup == "make repo-full")
        #expect(file.commandSource.approvable?.fullSetup == "make repo-full")
    }

    @Test("A changed full setup asks for Allow again; an approval made before it still holds without one")
    func fullSetupApproval() throws {
        let folder = try TempFolder()
        try folder.write(#"{"setup": "make up"}"#, to: WorkspaceConfig.relativePath)
        var entry = ProjectPreferences(root: folder.url)
        let old = #"{"setup": "make up", "files": {}}"#
        entry.approvedCommands = [try JSONDecoder().decode(WorkspaceCommands.self, from: Data(old.utf8))]
        let plain = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(plain.approvalNeeded(for: "make up", preferences: entry) == nil)

        try folder.write(#"{"setup": "make up", "fullSetup": "make full"}"#, to: WorkspaceConfig.relativePath)
        let added = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(added.approvalNeeded(for: "make full", preferences: entry) != nil)
        entry.approvedCommands.append(try #require(added.commandSource.approvable))
        #expect(added.approvalNeeded(for: "make full", preferences: entry) == nil)

        try folder.write(#"{"setup": "make up", "fullSetup": "make full -v"}"#, to: WorkspaceConfig.relativePath)
        let changed = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(changed.approvalNeeded(for: "make full -v", preferences: entry) != nil)
        #expect(changed.approvalNeeded(for: "make up", preferences: entry) != nil)
    }

    @Test("Synced lines and removed presets survive a save and load; an entry without them reads as before modes")
    func preferencesCoding() throws {
        let root = URL(filePath: "/Users/dev/Projects/sundial/", directoryHint: .isDirectory)
        let entry = ProjectPreferences(root: root, syncPaths: [], removedPresets: ["CLAUDE.md"])
        #expect(!entry.isEmpty)
        let decoded = try JSONDecoder().decode(ProjectPreferences.self, from: try JSONEncoder().encode(entry))
        #expect(decoded.syncPaths == [] && decoded.removedPresets == ["CLAUDE.md"])

        let old = #"{"root": "file:///Users/dev/Projects/sundial/", "copyPaths": [".env"]}"#
        let migrated = try JSONDecoder().decode(ProjectPreferences.self, from: Data(old.utf8))
        #expect(migrated.syncPaths == nil && migrated.removedPresets.isEmpty)
    }

    @Test("Settings kept before the shared lines read as the machine's own list, nothing shared, nothing changed")
    func sharedListMigration() throws {
        let folder = try TempFolder()
        let old = #"{"root": "\#(folder.url.absoluteString)", "copyPaths": [".env", "docs/"], "syncPaths": ["notes"]}"#
        let entry = try JSONDecoder().decode(ProjectPreferences.self, from: Data(old.utf8))
        #expect(entry.sharedCopyList == nil && entry.sharedFilesBaselines == nil)
        let settings = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(settings.shared.isEmpty)
        #expect(settings.own.copied == [".env", "docs/"] && settings.own.synced == ["notes"])
        #expect(settings.copy == [".env", "docs/"] && settings.sync == ["notes"])
    }

    @Test("The shared lines come first, then the machine's own without them; both survive a save and load")
    func sharedAndOwn() throws {
        let folder = try TempFolder()
        var entry = ProjectPreferences(root: folder.url, copyPaths: [".env", "vendor/"], syncPaths: ["docs"])
        entry.sharedCopyList = SharedCopyList(copy: [".env"], sync: ["skills"])
        entry.sharedFilesBaselines = [
            "skills": ["host-1": SharedFilesBaseline(version: SharedFilesVersion(files: ["skills/a": "x"]), at: 5)]
        ]
        let decoded = try JSONDecoder().decode(ProjectPreferences.self, from: try JSONEncoder().encode(entry))
        #expect(decoded == entry)
        let settings = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: decoded)
        #expect(settings.copy == [".env", "vendor/"])
        #expect(settings.sync == ["skills", "docs"])
        #expect(settings.own.copied == ["vendor/"] && settings.own.synced == ["docs"])
        #expect(settings.shared.sync == ["skills"])
    }

    @Test("A removal waiting on this Mac leaves the user's typed command running, with nothing to approve")
    func removalOverTyped() throws {
        let folder = try TempFolder()
        var entry = ProjectPreferences(root: folder.url, setupCommand: "make up", fullSetupCommand: "make full")
        entry.pendingCommands = .waiting(.fullSetup, as: nil, removing: "make full", by: .agent(.claude), besides: nil)
        let settings = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(settings.fullSetup == "make full" && settings.setup == "make up")
        #expect(settings.commandSource == .preferences)
        let awaiting = try #require(settings.awaiting)
        #expect(awaiting.waiting == [.fullSetup] && awaiting.removals == [.fullSetup] && !awaiting.hasNewText)
        #expect(awaiting.commands.fullSetup == nil && awaiting.commands.setup == "make up")
    }

    @Test("A removal over commands the user allowed keeps them checked, the set unchanged")
    func removalOverChecked() throws {
        let folder = try TempFolder()
        var entry = ProjectPreferences(root: folder.url, setupCommand: "make up", teardownCommand: "make down")
        entry.commandsCheckScripts = true
        entry.pendingCommands = .waiting(.teardown, as: nil, removing: "make down", by: .agent(.claude), besides: nil)
        let settings = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        let running = WorkspaceCommands(setup: "make up", teardown: "make down")
        #expect(settings.commandSource == .checked(running))
        #expect(settings.teardown == "make down")
        #expect(settings.awaiting?.commands == WorkspaceCommands(setup: "make up", teardown: nil))
    }

    @Test("A removal beside a new text: the question is about the new one and the one that still runs")
    func removalBesideNewText() throws {
        let folder = try TempFolder()
        var entry = ProjectPreferences(root: folder.url, setupCommand: "make up", teardownCommand: "make down")
        let removed = PendingWorkspaceCommands.waiting(
            .teardown,
            as: nil,
            removing: "make down",
            by: .agent(.claude),
            besides: nil
        )
        entry.pendingCommands = .waiting(.setup, as: "make new", by: .agent(.claude), besides: removed)
        let settings = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(settings.setup == "make new" && settings.teardown == "make down")
        #expect(
            settings.commandSource
                == .awaitingAllow(WorkspaceCommands(setup: "make new", teardown: "make down"), by: .agent(.claude))
        )
        #expect(settings.awaiting?.commands == WorkspaceCommands(setup: "make new", teardown: nil))
        #expect(settings.awaiting?.removals == [.teardown])
    }

    @Test("A record that removes what the user does not have waits for nothing")
    func oldRemovalOfNothing() throws {
        let folder = try TempFolder()
        var entry = ProjectPreferences(root: folder.url, setupCommand: "make up")
        entry.pendingCommands = PendingWorkspaceCommands(
            by: .projectFile,
            setup: nil,
            teardown: nil,
            waiting: [.teardown]
        )
        let nothing = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(nothing.awaiting == nil && nothing.commandSource == .preferences && nothing.setup == "make up")

        entry.pendingCommands = PendingWorkspaceCommands(by: .projectFile, setup: "make new", teardown: nil)
        let left = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(left.awaiting?.waiting == [.setup] && left.setup == "make new")

        entry.teardownCommand = "make down"
        entry.pendingCommands = PendingWorkspaceCommands(
            by: .agent(.claude),
            setup: nil,
            teardown: nil,
            waiting: [.teardown]
        )
        let unrecorded = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(unrecorded.awaiting?.removals == [.teardown] && unrecorded.teardown == "make down")
    }

    @Test("In the project's file a removal stands while the file holds its text, approved or not")
    func removalInFile() throws {
        let folder = try TempFolder()
        try folder.write(#"{"setup": "make up", "teardown": "make down\n"}"#, to: WorkspaceConfig.relativePath)
        var entry = ProjectPreferences(root: folder.url)
        entry.pendingCommands = .waiting(.teardown, as: nil, removing: "make down", by: .agent(.claude), besides: nil)
        let running = WorkspaceCommands(setup: "make up", teardown: "make down\n")

        let waiting = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(waiting.commandSource == .repository(running) && waiting.teardown == "make down\n")
        #expect(waiting.awaiting?.commands == WorkspaceCommands(setup: "make up", teardown: nil))
        #expect(waiting.awaiting?.removals == [.teardown])

        entry.approvedCommands = [running]
        let approved = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(approved.awaiting?.removals == [.teardown])

        try folder.write(#"{"setup": "make up", "teardown": "make other"}"#, to: WorkspaceConfig.relativePath)
        let rewritten = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(rewritten.awaiting == nil && rewritten.teardown == "make other")

        try folder.write(#"{"setup": "make up"}"#, to: WorkspaceConfig.relativePath)
        #expect(ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry).awaiting == nil)
    }

    @Test("In the project's file each command of a mix stands on its own; a record without the text removes nothing")
    func mixInFile() throws {
        let folder = try TempFolder()
        try folder.write(#"{"setup": "make new", "teardown": "make down"}"#, to: WorkspaceConfig.relativePath)
        var entry = ProjectPreferences(root: folder.url)
        let removed = PendingWorkspaceCommands.waiting(
            .teardown,
            as: nil,
            removing: "make down",
            by: .agent(.claude),
            besides: nil
        )
        entry.pendingCommands = .waiting(.setup, as: "make new", by: .agent(.claude), besides: removed)
        let both = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(both.awaiting?.waiting == [.setup, .teardown] && both.awaiting?.hasNewText == true)

        // Run in "Run this setup?" answered the new text; the removal still waits.
        entry.approvedCommands = [WorkspaceCommands(setup: "make new", teardown: "make down")]
        let answered = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(answered.awaiting?.waiting == [.teardown] && answered.awaiting?.hasNewText == false)
        entry.approvedCommands = []

        try folder.write(#"{"setup": "make new", "teardown": "make other"}"#, to: WorkspaceConfig.relativePath)
        let diverged = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(diverged.awaiting?.waiting == [.setup])
        #expect(diverged.awaiting?.commands.teardown == "make other")

        try folder.write(#"{"setup": "make new", "teardown": "make down"}"#, to: WorkspaceConfig.relativePath)
        entry.pendingCommands = PendingWorkspaceCommands(by: .agent(.claude), setup: "make new", teardown: nil)
        let unrecorded = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(unrecorded.awaiting?.waiting == [.setup])
    }
}
