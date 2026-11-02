import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// A command an agent removed on this Mac: it keeps running until Allow, and the field shows it.
extension WorkspaceSettingsTests {
    /// A project whose setup and teardown the user allowed, with the teardown waiting to go.
    private func allowedProject(_ harness: Harness) async throws -> ProjectStore {
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.setupCommand = "sh .drakkar/setup.sh"
            entry.teardownCommand = "make down"
            entry.commandsCheckScripts = true
        }
        let running = try #require(project.workspaceSettings().approvable)
        project.updatePreferences { entry in
            entry.approvedCommands = [running]
            entry.pendingCommands = .waiting(
                .teardown,
                as: nil,
                removing: "make down",
                by: .agent(.claude),
                besides: nil
            )
        }
        return project
    }

    @Test("A removal over allowed commands: they still run, the box waits, Allow takes it and the rest stays approved")
    func allowRemovalOverChecked() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = try await allowedProject(harness)
        let settings = project.workspaceSettings()
        #expect(settings.teardown == "make down" && settings.isApproved && settings.runsWithoutAsking)
        #expect(settings.changedScripts.isEmpty)
        let pending = try #require(settings.pending)
        #expect(pending.removals == [.teardown] && pending.commands.teardown == nil)
        let draft = WorkspaceSettingsDraft(settings)
        #expect(draft.teardown == "make down" && !draft.areCommandsEdited && draft.editedWaitingCommands.isEmpty)

        #expect(await project.allowWorkspaceCommands(shown: pending.commands))
        let saved = harness.store.preferences(for: root)
        #expect(saved.teardownCommand == nil && saved.pendingCommands == nil && saved.commandsCheckScripts)
        let after = project.workspaceSettings()
        #expect(after.teardown == nil && after.pending == nil && after.isApproved && after.runsWithoutAsking)
    }

    @Test("A removal over the user's typed command: Allow removes it and approves nothing")
    func allowRemovalOverTyped() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        let root = project.project.root
        project.updatePreferences { entry in
            entry.fullSetupCommand = "make full"
            entry.pendingCommands = .waiting(
                .fullSetup,
                as: nil,
                removing: "make full",
                by: .agent(.claude),
                besides: nil
            )
        }
        let settings = project.workspaceSettings()
        #expect(settings.fullSetup == "make full" && settings.approvable == nil && settings.runsWithoutAsking)

        #expect(await project.allowWorkspaceCommands(shown: try #require(settings.pending).commands))
        let saved = harness.store.preferences(for: root)
        #expect(saved.fullSetupCommand == nil && saved.pendingCommands == nil)
        #expect(!saved.commandsCheckScripts && saved.approvedCommands.isEmpty)
    }

    @Test("Done with the running command's field cleared makes the removal the user's; the rest stays approved")
    func doneClearsRemoved() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = try await allowedProject(harness)
        let shown = project.workspaceSettings()
        var draft = WorkspaceSettingsDraft(shown)
        draft.teardown = ""
        #expect(draft.areCommandsEdited && draft.editedWaitingCommands == [.teardown: ""])

        #expect(project.saveWorkspaceSettings(setup: shown.setup, teardown: "", copy: shown.copy, shown: shown))
        let saved = harness.store.preferences(for: root)
        #expect(saved.teardownCommand == nil && saved.pendingCommands == nil)
        let after = project.workspaceSettings()
        #expect(after.pending == nil && after.isApproved && after.runsWithoutAsking)
    }

    @Test("Allow with the running command's field cleared removes it, as without the edit")
    func allowClearedField() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = try await allowedProject(harness)
        let shown = try #require(project.workspaceSettings().pending).commands

        #expect(await project.allowWorkspaceCommands(shown: shown, edited: [.teardown: ""]))
        let saved = harness.store.preferences(for: root)
        #expect(saved.teardownCommand == nil && saved.pendingCommands == nil)
        #expect(project.workspaceSettings().isApproved)
    }

    @Test("Done that edits another command leaves the removal waiting and the old teardown still allowed to run")
    func doneEditsAnotherCommand() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = try await allowedProject(harness)
        let shown = project.workspaceSettings()

        #expect(
            project.saveWorkspaceSettings(setup: "make up", teardown: shown.teardown, copy: shown.copy, shown: shown)
        )
        let saved = harness.store.preferences(for: root)
        #expect(saved.setupCommand == "make up" && saved.teardownCommand == "make down")
        #expect(saved.pendingCommands?.removes(.teardown) == true)
        let after = project.workspaceSettings()
        #expect(after.teardown == "make down" && after.pending?.removals == [.teardown])
        #expect(after.isApproved && after.runsWithoutAsking)
    }

    @Test("Done with nothing edited leaves the removal waiting and the commands as they are")
    func doneLeavesRemoval() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = try await allowedProject(harness)
        let shown = project.workspaceSettings()

        #expect(
            project.saveWorkspaceSettings(setup: shown.setup, teardown: shown.teardown, copy: shown.copy, shown: shown)
        )
        let saved = harness.store.preferences(for: root)
        #expect(saved.teardownCommand == "make down" && saved.pendingCommands?.removes(.teardown) == true)
        #expect(project.workspaceSettings().runsWithoutAsking)
    }

    @Test("Allow with the user's text over a removal saves it as theirs, with the approval carried over")
    func allowOwnTextOverRemoval() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = try await allowedProject(harness)
        let shown = try #require(project.workspaceSettings().pending).commands

        #expect(await project.allowWorkspaceCommands(shown: shown, edited: [.teardown: "make my down"]))
        let saved = harness.store.preferences(for: root)
        #expect(saved.teardownCommand == "make my down" && saved.pendingCommands == nil)
        let after = project.workspaceSettings()
        #expect(after.teardown == "make my down" && after.isApproved && after.runsWithoutAsking)
    }

    @Test("A new text beside a removal holds the commands back, the set being approved or not")
    func newTextHoldsBack() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = try await allowedProject(harness)
        project.updatePreferences { entry in
            entry.pendingCommands = .waiting(
                .setup,
                as: "make agent",
                by: .agent(.claude),
                besides: entry.pendingCommands
            )
        }
        var settings = project.workspaceSettings()
        #expect(settings.setup == "make agent" && settings.teardown == "make down")
        #expect(!settings.isApproved && !settings.runsWithoutAsking)

        let running = try #require(settings.approvable)
        project.updatePreferences { $0.approvedCommands.append(running) }
        settings = project.workspaceSettings()
        #expect(settings.isApproved && !settings.runsWithoutAsking)
        #expect(settings.changedScripts.isEmpty)
    }

    @Test(
        "Run this setup? asks about the new text with the command still running; Allow of what the box shows answers it"
    )
    func questionAboutRunningSet() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.teardownCommand = "make down"
            let removed = PendingWorkspaceCommands.waiting(
                .teardown,
                as: nil,
                removing: "make down",
                by: .agent(.claude),
                besides: nil
            )
            entry.pendingCommands = .waiting(.setup, as: "make up", by: .agent(.claude), besides: removed)
        }
        let settings = project.workspaceSettings()
        let running = try #require(settings.approvable)
        #expect(running.setup == "make up" && running.teardown == "make down")
        harness.worktrees.createSetup.withLock {
            $0 = .needsApproval(command: "make up", commands: running, origin: .agent(.claude))
        }
        await project.newWorkspace(agent: .claude)
        #expect(try #require(project.setupApproval).commands == running)

        #expect(await project.allowWorkspaceCommands(shown: try #require(settings.pending).commands))
        #expect(project.setupApproval == nil)
        let saved = harness.store.preferences(for: project.project.root)
        #expect(saved.setupCommand == "make up" && saved.teardownCommand == nil)
        #expect(project.workspaceSettings().isApproved)
    }

    @Test(
        "With a changed script the scripts' box shows beside the removal, and Allow of the removal does not approve it"
    )
    func removalWithChangedScript() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = try await allowedProject(harness)
        try write(".drakkar/setup.sh", "echo two\n", in: root)
        var settings = project.workspaceSettings()
        #expect(settings.changedScripts == [".drakkar/setup.sh"] && !settings.isApproved)
        #expect(settings.pending?.removals == [.teardown] && !settings.runsWithoutAsking)
        let question = try #require(settings.approvable)
        harness.worktrees.createSetup.withLock {
            $0 = .needsApproval(command: "sh .drakkar/setup.sh", commands: question, origin: .thisMac)
        }
        await project.newWorkspace(agent: .claude)
        #expect(project.setupApproval != nil)

        #expect(await project.allowWorkspaceCommands(shown: try #require(settings.pending).commands))
        // Answering the question would approve the changed script under a removal.
        #expect(project.setupApproval != nil)
        settings = project.workspaceSettings()
        #expect(settings.teardown == nil && settings.pending == nil)
        #expect(!settings.isApproved && settings.changedScripts == [".drakkar/setup.sh"])
    }

    @Test("Allow of the last command's removal leaves nothing checked, so a changed script shows no box")
    func allowLastRemoval() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.teardownCommand = "make down"
            entry.commandsCheckScripts = true
        }
        let running = try #require(project.workspaceSettings().approvable)
        project.updatePreferences { entry in
            entry.approvedCommands = [running]
            entry.pendingCommands = .waiting(
                .teardown,
                as: nil,
                removing: "make down",
                by: .agent(.claude),
                besides: nil
            )
        }
        #expect(await project.allowWorkspaceCommands(shown: try #require(project.workspaceSettings().pending).commands))
        #expect(!harness.store.preferences(for: root).commandsCheckScripts)

        try write(".drakkar/setup.sh", "echo two\n", in: root)
        let settings = project.workspaceSettings()
        #expect(settings.approvable == nil && settings.changedScripts.isEmpty)
    }

    @Test("Allow with an edit answers Run this setup?, approving the user's text and not the agent's they replaced")
    func allowWithEditAnswersQuestion() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: "make agent",
                teardown: nil,
                waiting: [.setup]
            )
        }
        let settings = project.workspaceSettings()
        let asked = try #require(settings.approvable)
        harness.worktrees.createSetup.withLock {
            $0 = .needsApproval(command: "make agent", commands: asked, origin: .agent(.claude))
        }
        await project.newWorkspace(agent: .claude)
        let workspace = project.workspaces[0]
        #expect(project.setupApproval != nil)

        let shown = try #require(settings.pending).commands
        #expect(await project.allowWorkspaceCommands(shown: shown, edited: [.setup: "make mine"]))
        #expect(project.setupApproval == nil)
        #expect(harness.worktrees.setupRuns.withLock { $0 } == [workspace.path])
        let saved = harness.store.preferences(for: project.project.root)
        #expect(saved.setupCommand == "make mine")
        #expect(!saved.approvedCommands.contains(asked))
    }

    @Test("Allow with an edit leaves Run this setup? open while what it leaves still waits to be approved")
    func allowWithEditLeavesQuestion() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = try await allowedProject(harness)
        try write(".drakkar/setup.sh", "echo two\n", in: root)
        let settings = project.workspaceSettings()
        let running = try #require(settings.approvable)
        harness.worktrees.createSetup.withLock {
            $0 = .needsApproval(command: "sh .drakkar/setup.sh", commands: running, origin: .thisMac)
        }
        await project.newWorkspace(agent: .claude)
        #expect(project.setupApproval != nil)

        let shown = try #require(settings.pending).commands
        #expect(await project.allowWorkspaceCommands(shown: shown, edited: [.teardown: "make my down"]))
        #expect(project.setupApproval != nil)
    }

    // MARK: - Save as…

    @Test(
        "Save as… writes the command waiting to go, keeps the approval and the removal, and the file's Allow takes it"
    )
    func saveAsKeepsRemoval() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = try await allowedProject(harness)
        #expect(await project.saveWorkspaceFile())
        let config = try WorkspaceConfig.decode(
            try Data(contentsOf: root.appending(path: WorkspaceConfig.relativePath))
        )
        #expect(config.teardown == "make down")

        let settings = project.workspaceSettings()
        #expect(settings.source == .repoFile && settings.isApproved && settings.runsWithoutAsking)
        let pending = try #require(settings.pending)
        #expect(pending.removals == [.teardown])

        #expect(await project.allowWorkspaceCommands(shown: pending.commands))
        let after = try WorkspaceConfig.decode(try Data(contentsOf: root.appending(path: WorkspaceConfig.relativePath)))
        #expect(after.teardown == nil && after.setup == "sh .drakkar/setup.sh")
        #expect(project.workspaceSettings().isApproved)
    }

    @Test("Save as… over a typed command and a record without the removed text holds the text in the record")
    func saveAsCompletesOldRecord() async throws {
        let root = try projectFolder()
        let harness = Harness(root: root)
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.teardownCommand = "make down"
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: nil,
                teardown: nil,
                waiting: [.teardown]
            )
        }
        #expect(project.workspaceSettings().pending?.removals == [.teardown])
        #expect(await project.saveWorkspaceFile())

        let settings = project.workspaceSettings()
        #expect(settings.source == .repoFile && settings.isApproved)
        #expect(settings.pending?.removals == [.teardown] && settings.teardown == "make down")
        #expect(harness.store.preferences(for: root).pendingCommands?.removedText(of: .teardown) == "make down")
    }

    // MARK: - Move to this Mac

    @Test("Move: approved, the removal comes along by its author")
    func moveApprovedKeepsRemoval() async throws {
        let root = try projectFolder(config: #"{"setup": "make up", "teardown": "make down"}"#)
        let harness = Harness(root: root)
        let project = await harness.open()
        let running = try #require(project.workspaceSettings().approvable)
        project.updatePreferences { entry in
            entry.approvedCommands = [running]
            entry.pendingCommands = .waiting(
                .teardown,
                as: nil,
                removing: "make down",
                by: .agent(.claude),
                besides: nil
            )
        }
        #expect(await project.moveWorkspaceSettingsToThisMac())

        let saved = harness.store.preferences(for: root)
        #expect(saved.teardownCommand == "make down" && saved.commandsCheckScripts)
        #expect(saved.pendingCommands?.author(of: .teardown) == .agent(.claude))
        #expect(saved.pendingCommands?.removedText(of: .teardown) == "make down")
        let settings = project.workspaceSettings()
        #expect(settings.teardown == "make down" && settings.isApproved && settings.pending?.removals == [.teardown])
    }

    @Test("Move: not approved but the user's own text, the removal comes along")
    func moveOwnKeepsRemoval() async throws {
        let root = try projectFolder(config: #"{"setup": "make up", "teardown": "make down"}"#)
        let harness = Harness(root: root)
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.setupCommand = "make up"
            entry.teardownCommand = "make down"
            entry.pendingCommands = .waiting(
                .teardown,
                as: nil,
                removing: "make down",
                by: .agent(.claude),
                besides: nil
            )
        }
        #expect(await project.moveWorkspaceSettingsToThisMac())

        let saved = harness.store.preferences(for: root)
        #expect(saved.teardownCommand == "make down")
        #expect(saved.pendingCommands?.author(of: .teardown) == .agent(.claude))
        #expect(project.workspaceSettings().pending?.removals == [.teardown])
    }

    @Test("Move: neither own nor approved, the command waits as moved from the file and the removal is forgotten")
    func moveUnapprovedForgetsRemoval() async throws {
        let root = try projectFolder(config: #"{"setup": "make up", "teardown": "make down"}"#)
        let harness = Harness(root: root)
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.pendingCommands = .waiting(
                .teardown,
                as: nil,
                removing: "make down",
                by: .agent(.claude),
                besides: nil
            )
        }
        #expect(await project.moveWorkspaceSettingsToThisMac())

        let saved = harness.store.preferences(for: root)
        #expect(saved.pendingCommands?.removes(.teardown) == false)
        #expect(saved.pendingCommands?.teardown == "make down")
        #expect(saved.pendingCommands?.author(of: .teardown) == .projectFile)
        #expect(project.workspaceSettings().pending?.removals.isEmpty == true)
    }

    @Test("Move that cannot delete the file puts the removal back with the rest")
    func moveFailedRestoresRemoval() async throws {
        let root = try projectFolder(config: #"{"setup": "make up", "teardown": "make down"}"#)
        let harness = Harness(root: root)
        let project = await harness.open()
        let running = try #require(project.workspaceSettings().approvable)
        project.updatePreferences { entry in
            entry.approvedCommands = [running]
            entry.pendingCommands = .waiting(
                .teardown,
                as: nil,
                removing: "make down",
                by: .agent(.claude),
                besides: nil
            )
        }
        let before = harness.store.preferences(for: root)
        let folder = root.appending(path: ".drakkar").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }

        #expect(!(await project.moveWorkspaceSettingsToThisMac()))
        let saved = harness.store.preferences(for: root)
        #expect(saved.pendingCommands == before.pendingCommands && saved.teardownCommand == before.teardownCommand)
        #expect(saved.approvedCommands == before.approvedCommands && project.notice != nil)
    }

    private func projectFolder(config: String? = nil, scripts: [String: String] = [:]) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-ws-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let config { try write(WorkspaceConfig.relativePath, config, in: root) }
        for (name, text) in scripts { try write(".drakkar/\(name)", text, in: root) }
        return root
    }

    private func write(_ path: String, _ text: String, in root: URL) throws {
        let file = root.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }
}
