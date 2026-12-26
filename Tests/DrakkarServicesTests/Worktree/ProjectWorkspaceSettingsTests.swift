import DrakkarHost
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

/// The copy list with its modes and the full setup, as a project's workspace settings read them from each
/// place they are kept.
@Suite("Workspace settings: copied and synced lines, full setup")
struct ProjectWorkspaceSettingsTests {
    private static let codexToo = ["AGENTS.md", ".codex", ".agents", "AGENTS.override.md"]

    @Test("Settings kept before modes sync every preset, CLAUDE.local.md of the list included, unasked")
    func legacyPreferences() throws {
        let folder = try TempFolder()
        let old = ProjectPreferences(root: folder.url, copyPaths: [".env", "CLAUDE.local.md", "vendor/"])
        let settings = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: old)
        #expect(settings.copy == [".env", "vendor/"])
        #expect(settings.sync == ["CLAUDE.local.md"])
        #expect(settings.syncedRoots == ["CLAUDE.local.md", "CLAUDE.md", ".claude"] + Self.codexToo)

        let fresh = ProjectPreferences(root: folder.url)
        let never = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: fresh)
        #expect(never.copy == AgentDefinitions.known.registry.defaultCopy)
        #expect(never.syncedRoots == ["CLAUDE.md", ".claude", "CLAUDE.local.md"] + Self.codexToo)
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
        #expect(settings.syncedRoots == ["notes", "CLAUDE.local.md"] + Self.codexToo)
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
        #expect(settings.syncedRoots == ["docs/private", "CLAUDE.md", ".claude"] + Self.codexToo)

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
        #expect(settings.syncedRoots == [".claude", "CLAUDE.md", "CLAUDE.local.md"] + Self.codexToo)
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

        entry.pendingCommands = PendingWorkspaceCommands(
            by: .projectFile,
            setup: nil,
            teardown: nil,
            fullSetup: "make moved-full",
            waiting: [.fullSetup]
        )
        let waiting = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(waiting.setup == "make up" && waiting.fullSetup == "make moved-full")
        #expect(
            waiting.commandSource
                == .awaitingAllow(
                    WorkspaceCommands(setup: "make up", teardown: nil, fullSetup: "make moved-full"),
                    by: .projectFile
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
        #expect(plain.start(.setup)?.approvalNeeded(by: entry) == nil)

        try folder.write(#"{"setup": "make up", "fullSetup": "make full"}"#, to: WorkspaceConfig.relativePath)
        let added = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(added.start(.fullSetup)?.approvalNeeded(by: entry) != nil)
        entry.approvedCommands.append(try #require(added.commandSource.approvable))
        #expect(added.start(.fullSetup)?.approvalNeeded(by: entry) == nil)

        try folder.write(#"{"setup": "make up", "fullSetup": "make full -v"}"#, to: WorkspaceConfig.relativePath)
        let changed = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(changed.start(.fullSetup)?.approvalNeeded(by: entry) != nil)
        #expect(changed.start(.setup)?.approvalNeeded(by: entry) != nil)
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

    @Test("An agent's request changes nothing that works, for the user's typed commands and for those they allowed")
    func requestOverOwn() throws {
        let folder = try TempFolder()
        var entry = ProjectPreferences(root: folder.url, setupCommand: "make up", teardownCommand: "make down")
        entry.ask([.setup: "make new", .teardown: nil])
        let typed = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(typed.setup == "make up" && typed.teardown == "make down" && typed.commandSource == .preferences)
        #expect(typed.start(.setup)?.approvalNeeded(by: entry) == nil)
        let asked = try #require(typed.asked)
        #expect(asked.changed == [.setup, .teardown] && asked.added.isEmpty && asked.verb == .change)
        #expect(asked.commands == WorkspaceCommands(setup: "make new", teardown: nil))
        #expect(asked.working == WorkspaceCommands(setup: "make up", teardown: "make down"))

        entry.commandsCheckScripts = true
        let running = WorkspaceCommands(setup: "make up", teardown: "make down")
        entry.approvedCommands = [running]
        let checked = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(checked.commandSource == .checked(running) && checked.asked == asked)
        #expect(checked.start(.setup)?.approvalNeeded(by: entry) == nil)
        #expect(checked.start(.teardown)?.approvalNeeded(by: entry) == nil)
    }

    @Test("A command a request adds asks about what Allow would leave, while the others run; a teardown has no start")
    func requestAdds() throws {
        let folder = try TempFolder()
        var entry = ProjectPreferences(root: folder.url, teardownCommand: "make down")
        entry.ask([.setup: "make new"])
        let settings = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(settings.setup == nil && settings.asked?.verb == .add)
        let whole = WorkspaceCommands(setup: "make new", teardown: "make down")
        #expect(
            settings.start(.setup)?.approvalNeeded(by: entry)
                == .needsApproval(command: "make new", commands: whole, origin: .agent(.claude))
        )
        #expect(settings.start(.teardown)?.approvalNeeded(by: entry) == nil)
        #expect(ProjectWorkspaceSettings.isSetUpOnDisk(project: folder.url, preferences: entry))

        // An approval of the same text before is no answer to the request.
        entry.approvedCommands = [whole]
        let start = try #require(settings.start(.setup))
        #expect(entry.setupGate(for: start, asked: []) == .waits)
        entry.skippedCommands = [whole]
        #expect(entry.setupGate(for: start, asked: []) == .skips)

        entry.ask([.teardown: "make agent-down"])
        entry.teardownCommand = nil
        let teardown = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(teardown.start(.teardown) == nil && teardown.asked?.added == [.teardown])
    }

    @Test("In the project's file the request stands over the file's text; a text it already has waits no more")
    func requestOverFile() throws {
        let folder = try TempFolder()
        try folder.write(#"{"setup": "make up", "teardown": "make down\n"}"#, to: WorkspaceConfig.relativePath)
        var entry = ProjectPreferences(root: folder.url)
        entry.ask([.setup: "make new", .teardown: "make down"])
        let file = WorkspaceCommands(setup: "make up", teardown: "make down\n")
        entry.approvedCommands = [file]
        let settings = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(settings.commandSource == .repository(file) && settings.setup == "make up")
        #expect(settings.start(.setup)?.approvalNeeded(by: entry) == nil)
        #expect(settings.asked?.changed == [.setup])
        #expect(settings.asked?.commands == WorkspaceCommands(setup: "make new", teardown: "make down\n"))

        try folder.write(#"{"setup": "make new", "teardown": "make down"}"#, to: WorkspaceConfig.relativePath)
        #expect(ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry).asked == nil)
    }

    @Test("A second change builds on the one that waits; a command back to its working text leaves it")
    func secondChange() throws {
        let working = WorkspaceCommands(setup: "make up", teardown: nil)
        let first = WorkspaceCommandsChange.asking([.setup: .set("make new\n")], over: working, besides: nil)
        #expect(first?.edits == [.setup: .set("make new")])
        let second = WorkspaceCommandsChange.asking([.teardown: .set("make down")], over: working, besides: first)
        #expect(second?.edits == [.setup: .set("make new"), .teardown: .set("make down")])
        let back = WorkspaceCommandsChange.asking([.setup: .set("make up")], over: working, besides: second)
        #expect(back?.edits == [.teardown: .set("make down")])
        #expect(WorkspaceCommandsChange.asking([.teardown: .clear], over: working, besides: back) == nil)
    }

    @Test("A request survives a save and load; an unreadable one is gone and the user's commands run")
    func requestCoding() throws {
        var entry = ProjectPreferences(root: URL(filePath: "/p/", directoryHint: .isDirectory), setupCommand: "make up")
        entry.ask([.setup: "make new", .teardown: nil])
        let data = try JSONEncoder().encode(entry)
        #expect(try JSONDecoder().decode(ProjectPreferences.self, from: data) == entry)
        let broken = #"{"root": "file:///p/", "setupCommand": "make up", "commandsRequest": {"change": 1}}"#
        let read = try JSONDecoder().decode(ProjectPreferences.self, from: Data(broken.utf8))
        #expect(read.commandsRequest == nil && read.setupCommand == "make up")
    }

    // MARK: - Commands Drakkar 0.8.0 kept as an agent's

    private func taking(_ entry: ProjectPreferences, in folder: TempFolder) -> ProjectPreferences {
        var taken = entry
        let settings = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        let files = WorkspaceSettingsDisk.files(
            of: folder.url,
            copyListFiles: AgentDefinitions.known.registry.copyListFiles,
            log: DrakkarLog.silent
        )
        taken.takeOldAgentCommands(files: files, settings: settings)
        return taken
    }

    @Test("An old agent's commands on this Mac do not run before they are a request, and are one after")
    func oldAgentCommands() throws {
        let folder = try TempFolder()
        var entry = ProjectPreferences(root: folder.url, setupCommand: "make up", teardownCommand: "make down")
        entry.pendingCommands = PendingWorkspaceCommands(by: .agent(.claude), setup: "make new", teardown: nil)
        let before = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: entry)
        #expect(before.start(.setup)?.approvalNeeded(by: entry) != nil)

        let taken = taking(entry, in: folder)
        #expect(taken.pendingCommands == nil && taken.setupCommand == "make up")
        #expect(taken.commandsRequest?.change.edits == [.setup: .set("make new"), .teardown: .clear])
        #expect(taken.commandsRequest?.author.agent == .claude)
        let after = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: taken)
        #expect(after.setup == "make up" && after.start(.setup)?.approvalNeeded(by: taken) == nil)
    }

    @Test("An old agent's text in workspace.json leaves a later request as it is at every read")
    func oldAgentTextBesideRequest() throws {
        let folder = try TempFolder()
        let file = folder.url.appending(path: WorkspaceConfig.relativePath)
        try FileManager.default.createDirectory(
            at: file.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        try Data(#"{"setup": "make new"}"#.utf8).write(to: file)
        var entry = ProjectPreferences(root: folder.url)
        entry.pendingCommands = PendingWorkspaceCommands(
            by: .agent(.claude),
            setup: "make new",
            teardown: nil,
            waiting: [.setup]
        )
        entry.ask([.teardown: "make down"])
        let taken = taking(entry, in: folder)
        #expect(taken.commandsRequest == entry.commandsRequest)
    }

    @Test("An old agent's commands Run allowed as they are become the project's; a moved one stays as it waits")
    func oldAgentCommandsAllowed() throws {
        let folder = try TempFolder()
        var entry = ProjectPreferences(root: folder.url, teardownCommand: "make down")
        entry.pendingCommands = PendingWorkspaceCommands(
            by: .agent(.claude),
            setup: "make new",
            teardown: nil,
            waiting: [.setup]
        )
        entry.approvedCommands = [WorkspaceCommands(setup: "make new", teardown: "make down")]
        let allowed = taking(entry, in: folder)
        #expect(allowed.setupCommand == "make new" && allowed.teardownCommand == "make down")
        #expect(allowed.commandsCheckScripts && allowed.pendingCommands == nil && allowed.commandsRequest == nil)

        entry.approvedCommands = []
        entry.pendingCommands = PendingWorkspaceCommands(
            authors: [.setup: .projectFile, .fullSetup: .agent(.claude)],
            setup: "make moved",
            teardown: nil,
            fullSetup: "make full"
        )
        let mixed = taking(entry, in: folder)
        #expect(mixed.pendingCommands?.authors == [.setup: .projectFile])
        #expect(mixed.commandsRequest?.change.edits == [.fullSetup: .set("make full")])
    }

    @Test("In the project's file an old agent's new text keeps waiting there; its removal is a request")
    func oldAgentCommandsInFile() throws {
        let folder = try TempFolder()
        try folder.write(#"{"setup": "make new", "teardown": "make down"}"#, to: WorkspaceConfig.relativePath)
        let old = """
            {"root": "file:///p/", "pendingCommands": {"authors": {"setup": {"agent": {"_0": "claude"}}, "teardown": \
            {"agent": {"_0": "claude"}}}, "setup": "make new", "removedTexts": {"teardown": "make down"}}}
            """
        let entry = try JSONDecoder().decode(ProjectPreferences.self, from: Data(old.utf8))
        #expect(entry.pendingCommands?.waiting == [.setup, .teardown])
        let taken = taking(entry, in: folder)
        #expect(taken.pendingCommands?.waiting == [.setup])
        #expect(taken.commandsRequest?.change.edits == [.teardown: .clear])
        let settings = ProjectWorkspaceSettings.onDisk(project: folder.url, preferences: taken)
        #expect(settings.awaiting?.waiting == [.setup] && settings.asked?.changed == [.teardown])
        #expect(settings.start(.setup)?.approvalNeeded(by: taken) != nil)

        try folder.write(#"{"setup": "make new", "teardown": "make other"}"#, to: WorkspaceConfig.relativePath)
        #expect(taking(entry, in: folder).commandsRequest == nil)
    }
}
