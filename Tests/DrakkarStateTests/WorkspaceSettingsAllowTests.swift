import DrakkarCore
import DrakkarServices
import Foundation
import Testing

@testable import DrakkarState

/// Commands someone other than the user saved: what Done, Allow, Save as… and Move do with them.
extension WorkspaceSettingsTests {
    @Test("Done that edits setup takes it as the user's; Done that edits only Copy leaves the waiting ones waiting")
    func doneKeepsWaitingCommands() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        let root = project.project.root
        project.updatePreferences { entry in
            entry.setupCommand = "make"
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: "npm ci\n",
                teardown: nil,
                waiting: [.setup]
            )
        }
        var settings = project.workspaceSettings()
        #expect(settings.source == .drakkar)
        #expect(settings.setup == "npm ci")
        #expect(settings.pending?.by == .agent(.claude))
        #expect(settings.origin == .agent(.claude))
        #expect(!settings.isApproved)

        let revision = project.workspaceConfigRevision
        #expect(project.saveWorkspaceSettings(setup: "npm ci", teardown: nil, copy: [".env"]))
        #expect(project.workspaceConfigRevision == revision + 1)
        var saved = harness.store.preferences(for: root)
        #expect(saved.pendingCommands?.setup == "npm ci\n")
        #expect(saved.setupCommand == "make")
        #expect(saved.copyPaths == [".env"])
        #expect(saved.workspaceSetupAnswered)
        // The agent's text with its newline is still the text shown.
        #expect(project.saveWorkspaceSettings(setup: "npm ci\n", teardown: "  ", copy: [".env", "vendor/"]))
        #expect(harness.store.preferences(for: root).pendingCommands != nil)
        #expect(project.workspaceSettings().pending != nil)

        #expect(project.saveWorkspaceSettings(setup: "npm install", teardown: nil, copy: [".env"]))
        saved = harness.store.preferences(for: root)
        #expect(saved.pendingCommands == nil)
        #expect(saved.setupCommand == "npm install")
        #expect(!saved.commandsCheckScripts)
        settings = project.workspaceSettings()
        #expect(settings.pending == nil)
        #expect(settings.setup == "npm install")
        #expect(settings.isApproved)
    }

    @Test("Done after an agent swapped the waiting commands trusts none left as shown: the swapped ones keep waiting")
    func doneAfterSwap() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        let root = project.project.root
        project.updatePreferences { entry in
            entry.setupCommand = "make mine"
            entry.pendingCommands = PendingWorkspaceCommands(by: .agent(.claude), setup: "make a", teardown: nil)
        }
        let shown = project.workspaceSettings()
        let swapped = PendingWorkspaceCommands(by: .agent(.claude), setup: "make b", teardown: "make down")
        project.updatePreferences { $0.pendingCommands = swapped }

        #expect(project.saveWorkspaceSettings(setup: "make a", teardown: nil, copy: [".env"], shown: shown))
        var saved = harness.store.preferences(for: root)
        #expect(saved.pendingCommands == swapped)
        #expect(saved.setupCommand == "make mine")
        #expect(saved.copyPaths == [".env"])
        #expect(project.workspaceSettings().setup == "make b")
        #expect(!project.workspaceSettings().isApproved)

        // Text that differs from what the card showed is the user's; the teardown swapped in since still waits.
        #expect(project.saveWorkspaceSettings(setup: "make c", teardown: nil, copy: [".env"], shown: shown))
        saved = harness.store.preferences(for: root)
        #expect(saved.pendingCommands == swapped?.without([.setup]))
        #expect(saved.setupCommand == "make c")
        #expect(saved.teardownCommand == nil)
        let settings = project.workspaceSettings()
        #expect(settings.setup == "make c" && settings.teardown == "make down" && settings.pending != nil)
    }

    @Test("Done that edits only the teardown leaves the agent's setup waiting and takes the teardown as the user's")
    func doneEditsOneCommand() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        let root = project.project.root
        project.updatePreferences { entry in
            entry.setupCommand = "make mine"
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: "make up",
                teardown: "make down"
            )
        }

        #expect(project.saveWorkspaceSettings(setup: "make up", teardown: "make my down", copy: [".env"]))
        let saved = harness.store.preferences(for: root)
        #expect(
            saved.pendingCommands
                == PendingWorkspaceCommands(by: .agent(.claude), setup: "make up", teardown: nil, waiting: [.setup])
        )
        #expect(saved.setupCommand == "make mine" && saved.teardownCommand == "make my down")
        let settings = project.workspaceSettings()
        #expect(settings.setup == "make up" && settings.teardown == "make my down")
        #expect(settings.pending?.by == .agent(.claude) && !settings.isApproved)
        #expect(settings.approvable?.setup == "make up" && settings.approvable?.teardown == "make my down")

        // Allow approves the pair as shown; both are then the project's.
        #expect(await project.allowWorkspaceCommands(shown: try #require(settings.pending).commands))
        let allowed = harness.store.preferences(for: root)
        #expect(allowed.pendingCommands == nil && allowed.commandsCheckScripts)
        #expect(allowed.setupCommand == "make up" && allowed.teardownCommand == "make my down")
    }

    @Test("Done that edits both commands leaves nothing waiting; Done without edits leaves both waiting")
    func doneEditsBothOrNone() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        let root = project.project.root
        let pending = PendingWorkspaceCommands(by: .agent(.claude), setup: "make up", teardown: "make down")
        project.updatePreferences { $0.pendingCommands = pending }

        #expect(project.saveWorkspaceSettings(setup: "make up", teardown: "make down", copy: [".env"]))
        #expect(harness.store.preferences(for: root).pendingCommands == pending)

        #expect(project.saveWorkspaceSettings(setup: "make a", teardown: "make b", copy: [".env"]))
        let saved = harness.store.preferences(for: root)
        #expect(saved.pendingCommands == nil && !saved.commandsCheckScripts)
        #expect(saved.setupCommand == "make a" && saved.teardownCommand == "make b")
        let settings = project.workspaceSettings()
        #expect(settings.pending == nil && settings.approvable == nil && settings.isApproved)
    }

    @Test("Done that edits one command of a pair allowed with the scripts as they are approves the new pair")
    func doneCarriesApproval() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = await harness.open()
        project.updatePreferences {
            $0.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: "sh .drakkar/setup.sh",
                teardown: nil,
                waiting: [.setup]
            )
        }
        #expect(await project.allowWorkspaceCommands(shown: try #require(project.workspaceSettings().pending).commands))

        #expect(project.saveWorkspaceSettings(setup: "sh .drakkar/setup.sh", teardown: "make down", copy: [".env"]))
        var saved = harness.store.preferences(for: root)
        #expect(saved.commandsCheckScripts)
        var settings = project.workspaceSettings()
        #expect(settings.approvable?.teardown == "make down" && settings.isApproved)
        #expect(saved.approvedCommands.contains(try #require(settings.approvable)))

        // Still checked: a script changed since asks again, as allowed on this Mac, and a teardown typed
        // meanwhile carries no approval over.
        try write(".drakkar/setup.sh", "echo two\n", in: root)
        settings = project.workspaceSettings()
        #expect(!settings.isApproved && settings.origin == .thisMac)
        #expect(project.saveWorkspaceSettings(setup: "sh .drakkar/setup.sh", teardown: "make bye", copy: [".env"]))
        settings = project.workspaceSettings()
        #expect(settings.approvable?.teardown == "make bye" && !settings.isApproved)

        #expect(project.saveWorkspaceSettings(setup: "make up", teardown: "make my down", copy: [".env"]))
        saved = harness.store.preferences(for: root)
        #expect(!saved.commandsCheckScripts)
        settings = project.workspaceSettings()
        #expect(settings.approvable == nil && settings.isApproved)
    }

    @Test("Done carries no approval over when the scripts or the pair changed since the card read them")
    func doneCarriesNoStaleApproval() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = await harness.open()
        project.updatePreferences {
            $0.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: "sh .drakkar/setup.sh",
                teardown: nil,
                waiting: [.setup]
            )
        }
        let shownWaiting = project.workspaceSettings()
        #expect(await project.allowWorkspaceCommands(shown: try #require(shownWaiting.pending).commands))

        // Shown while the setup waited for Allow: the card never showed it approved.
        #expect(
            project.saveWorkspaceSettings(
                setup: "sh .drakkar/setup.sh",
                teardown: "make a",
                copy: [],
                shown: shownWaiting
            )
        )
        #expect(!project.workspaceSettings().isApproved)

        // Approved when shown, the script changed before Done.
        project.updatePreferences { $0.teardownCommand = nil }
        let shown = project.workspaceSettings()
        #expect(shown.isApproved)
        try write(".drakkar/setup.sh", "echo two\n", in: root)
        #expect(
            project.saveWorkspaceSettings(setup: "sh .drakkar/setup.sh", teardown: "make b", copy: [], shown: shown)
        )
        let settings = project.workspaceSettings()
        #expect(settings.approvable?.teardown == "make b" && !settings.isApproved)
        #expect(harness.store.preferences(for: root).approvedCommands.count == 1)
    }

    @Test("Commands allowed on this Mac and not approved again name no file in a linked member's problem or Delete")
    func thisMacTextsNameNoFile() {
        let outcome = SetupOutcome.needsApproval(
            command: "make up",
            commands: WorkspaceCommands(setup: "make up", teardown: "make down"),
            origin: .thisMac
        )
        let workspace = Workspace(name: "ws-1", path: URL(filePath: "/tmp/ws-1"), branch: "ws-1", isMain: false)
        let created = CreatedWorkspace(workspace: workspace, setup: outcome)
        #expect(ProjectStore.setupProblem(of: created) == "its setup is not approved, so it did not run")
        #expect(ReviewStore.teardownMessage(outcome) == "Teardown is not approved, so it did not run.")
        #expect(ReviewStore.teardownSkipMessage(outcome) == "Teardown is not approved, so it won’t run.")
        #expect(
            ReviewStore.teardownSkipMessage(.keptChanges(path: ".drakkar/teardown.sh"))
                == "Teardown won’t run: .drakkar/teardown.sh was changed in this workspace; what it cleans up stays."
        )
    }

    @Test("Done with nothing edited marks the question answered and changes nothing else")
    func doneWithoutEdits() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        project.markWorkspaceSetupAnswered()
        let saved = harness.store.preferences(for: project.project.root)
        #expect(saved.workspaceSetupAnswered)
        #expect(saved.setupCommand == nil)
        #expect(saved.copyPaths == nil)
    }

    @Test("Allow refuses commands or scripts changed since they were shown and approves exactly what was shown")
    func allowOnlyWhatWasShown() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.setupCommand = "make mine"
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: "sh .drakkar/setup.sh",
                teardown: "make down"
            )
        }
        let shownBeforeScript = try #require(project.workspaceSettings().pending).commands
        try write(".drakkar/setup.sh", "echo two\n", in: root)
        #expect(!(await project.allowWorkspaceCommands(shown: shownBeforeScript)))

        let shownBeforeText = try #require(project.workspaceSettings().pending).commands
        project.updatePreferences {
            $0.pendingCommands = .waiting(
                .setup,
                as: "sh .drakkar/other.sh",
                by: .agent(.claude),
                besides: $0.pendingCommands
            )
        }
        #expect(!(await project.allowWorkspaceCommands(shown: shownBeforeText)))
        var saved = harness.store.preferences(for: root)
        #expect(saved.approvedCommands.isEmpty)
        #expect(saved.setupCommand == "make mine")
        #expect(saved.pendingCommands != nil)

        let shown = try #require(project.workspaceSettings().pending).commands
        #expect(await project.allowWorkspaceCommands(shown: shown))
        saved = harness.store.preferences(for: root)
        #expect(saved.setupCommand == "sh .drakkar/other.sh")
        #expect(saved.teardownCommand == "make down")
        #expect(saved.commandsCheckScripts)
        #expect(saved.pendingCommands == nil)
        #expect(saved.approvedCommands == [shown])
        let settings = project.workspaceSettings()
        #expect(settings.pending == nil)
        #expect(settings.approvable == shown)
        #expect(settings.isApproved)
        // Allowed, not typed: a script changed afterwards needs an approval again.
        try write(".drakkar/setup.sh", "echo three\n", in: root)
        #expect(!project.workspaceSettings().isApproved)
    }

    @Test("Allow after the scripts changed names them, refuses a stale card and approves the scripts as they are")
    func allowChangedScripts() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = await harness.open()
        project.updatePreferences {
            $0.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: "sh .drakkar/setup.sh",
                teardown: nil
            )
        }
        let waiting = try #require(project.workspaceSettings().pending).commands
        #expect(project.workspaceSettings().changedScripts.isEmpty)
        #expect(await project.allowWorkspaceCommands(shown: waiting))
        #expect(project.workspaceSettings().changedScripts.isEmpty)

        try write(".drakkar/setup.sh", "echo two\n", in: root)
        let stale = try #require(project.workspaceSettings().approvable)
        #expect(project.workspaceSettings().changedScripts == [".drakkar/setup.sh"])
        #expect(!project.workspaceSettings().isApproved)

        try write(".drakkar/lib.sh", "echo lib\n", in: root)
        let revision = project.workspaceConfigRevision
        #expect(!(await project.allowChangedScripts(shown: stale)))
        #expect(project.workspaceConfigRevision == revision + 1)
        #expect(project.workspaceSettings().changedScripts == [".drakkar/lib.sh", ".drakkar/setup.sh"])

        let shown = try #require(project.workspaceSettings().approvable)
        #expect(await project.allowChangedScripts(shown: shown))
        let settings = project.workspaceSettings()
        #expect(settings.runsWithoutAsking && settings.changedScripts.isEmpty)
        #expect(harness.store.preferences(for: root).approvedCommands.last == shown)
        #expect(!(await project.allowChangedScripts(shown: shown)))
    }

    @Test("Waiting commands ask Run this setup? as the agent's, Run setup now asks again, and Allow answers it")
    func waitingCommandsAsk() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(by: .agent(.claude), setup: "make up", teardown: nil)
        }
        let commands = try #require(project.workspaceSettings().approvable)
        harness.worktrees.createSetup.withLock {
            $0 = .needsApproval(command: "make up", commands: commands, origin: .agent(.claude))
        }
        await project.newWorkspace(agent: .claude)
        #expect(try #require(project.setupApproval).origin == .agent(.claude))
        project.skipSetup()
        let workspace = project.workspaces[0]

        await project.runSkippedSetup(in: workspace.path)
        let again = try #require(project.setupApproval)
        #expect(again.origin == .agent(.claude))
        #expect(!again.startsAgent)
        #expect(await project.allowWorkspaceCommands(shown: commands))
        #expect(project.setupApproval == nil)
        #expect(harness.worktrees.setupRuns.withLock { $0 } == [workspace.path])
        #expect(project.tabs(for: workspace).count == 1)
    }

    @Test("Save as… writes the waiting commands to the file and leaves them waiting with their author")
    func saveAsKeepsWaiting() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        let root = project.project.root
        project.updatePreferences { entry in
            entry.setupCommand = "make mine"
            entry.pendingCommands = PendingWorkspaceCommands(by: .agent(.claude), setup: "make up", teardown: nil)
        }
        #expect(await project.saveWorkspaceFile())
        let file = try WorkspaceConfig.decode(try Data(contentsOf: root.appending(path: WorkspaceConfig.relativePath)))
        #expect(file.setup == "make up")
        let saved = harness.store.preferences(for: root)
        #expect(saved.approvedCommands.isEmpty)
        #expect(saved.pendingCommands?.by == .agent(.claude))
        let settings = project.workspaceSettings()
        #expect(settings.source == .repoFile)
        #expect(settings.pending?.by == .agent(.claude))
        #expect(!settings.isApproved)

        // Allow in Project approves the file's text and leaves the file holding the commands.
        let shown = try #require(settings.pending).commands
        #expect(await project.allowWorkspaceCommands(shown: shown))
        #expect(harness.store.preferences(for: root).pendingCommands == nil)
        #expect(harness.store.preferences(for: root).setupCommand == "make mine")
        #expect(project.workspaceSettings().isApproved)
    }

    @Test("Save as… approves the user's own commands")
    func saveAsApprovesOwn() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        #expect(
            project.saveWorkspaceSettings(setup: "make up", teardown: nil, copy: AgentAdapters.registry.defaultCopy)
        )
        #expect(await project.saveWorkspaceFile())
        let settings = project.workspaceSettings()
        #expect(settings.source == .repoFile)
        #expect(settings.pending == nil)
        #expect(settings.isApproved)
    }

    @Test("Move to this Mac: unapproved commands wait as moved from the file, the copy list comes along")
    func moveUnapproved() async throws {
        let config = #"{"setup": "make up\n", "copy": [".env", "vendor/"]}"#
        let harness = Harness(root: try projectFolder(config: config))
        let project = await harness.open()
        let root = project.project.root
        project.updatePreferences { $0.setupCommand = "make mine" }
        let revision = project.workspaceConfigRevision

        #expect(await project.moveWorkspaceSettingsToThisMac())
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: WorkspaceConfig.relativePath).path))
        #expect(project.workspaceConfigRevision > revision)
        let saved = harness.store.preferences(for: root)
        #expect(
            saved.pendingCommands
                == PendingWorkspaceCommands(by: .projectFile, setup: "make up", teardown: nil, waiting: [.setup])
        )
        #expect(saved.setupCommand == nil)
        #expect(saved.copyPaths == [".env", "vendor/"])
        let settings = project.workspaceSettings()
        #expect(settings.source == .drakkar)
        #expect(settings.setup == "make up")
        #expect(settings.pending?.by == .projectFile)
        #expect(settings.origin == .projectFile)
        #expect(!settings.isApproved)
    }

    @Test("Move to this Mac: an unapproved file's command that is the user's own text stays theirs, the other waits")
    func moveKeepsOwnCommand() async throws {
        let config = #"{"setup": "make mine\n", "teardown": "make down"}"#
        let harness = Harness(root: try projectFolder(config: config))
        let project = await harness.open()
        let root = project.project.root
        project.updatePreferences { $0.setupCommand = "make mine" }

        #expect(await project.moveWorkspaceSettingsToThisMac())
        let saved = harness.store.preferences(for: root)
        #expect(saved.setupCommand == "make mine" && saved.teardownCommand == nil && !saved.commandsCheckScripts)
        #expect(
            saved.pendingCommands
                == PendingWorkspaceCommands(by: .projectFile, setup: nil, teardown: "make down", waiting: [.teardown])
        )
        let settings = project.workspaceSettings()
        #expect(settings.setup == "make mine" && settings.teardown == "make down")
        #expect(settings.pending?.by == .projectFile && !settings.isApproved)
    }

    @Test("Move to this Mac: approved commands run as allowed ones, checked against the scripts")
    func moveApproved() async throws {
        let config = #"{"setup": "sh .drakkar/setup.sh\n", "teardown": "make down"}"#
        let root = try projectFolder(config: config, scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = await harness.open()
        let approved = try #require(project.workspaceSettings().repositoryCommands)
        project.updatePreferences { $0.approvedCommands = [approved] }

        #expect(await project.moveWorkspaceSettingsToThisMac())
        let saved = harness.store.preferences(for: root)
        #expect(saved.setupCommand == "sh .drakkar/setup.sh")
        #expect(saved.teardownCommand == "make down")
        #expect(saved.commandsCheckScripts)
        #expect(saved.pendingCommands == nil)
        #expect(saved.copyPaths == nil)
        var settings = project.workspaceSettings()
        #expect(settings.source == .drakkar)
        #expect(settings.pending == nil)
        #expect(settings.isApproved)
        try write(".drakkar/setup.sh", "echo two\n", in: root)
        settings = project.workspaceSettings()
        #expect(!settings.isApproved)
    }

    @Test("Move to this Mac that cannot delete the file leaves the preferences as they were and says so")
    func moveFails() async throws {
        let root = try projectFolder(config: #"{"setup": "make up", "copy": ["vendor/"]}"#)
        let harness = Harness(root: root)
        let project = await harness.open()
        project.updatePreferences { $0.setupCommand = "make mine" }
        let before = harness.store.preferences(for: root)
        let folder = root.appending(path: ".drakkar").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }

        #expect(!(await project.moveWorkspaceSettingsToThisMac()))
        #expect(harness.store.preferences(for: root) == before)
        #expect(project.workspaceSettings().source == .repoFile)
        guard case .failure(let title, _) = project.notice else {
            Issue.record("expected a notice")
            return
        }
        #expect(title == "Not moved")
    }

    @Test("Done takes a typed full setup as the user's; one left as shown keeps waiting; Allow approves all three")
    func doneWithFullSetup() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        let root = project.project.root
        project.updatePreferences { entry in
            entry.setupCommand = "make up"
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: nil,
                teardown: nil,
                fullSetup: "make full",
                waiting: [.fullSetup]
            )
        }
        let shown = project.workspaceSettings()
        #expect(shown.fullSetup == "make full" && shown.pending != nil)
        var draft = WorkspaceSettingsDraft(shown)
        #expect(draft.fullSetup == "make full" && !draft.areCommandsEdited)

        // Done with the full setup as shown leaves it waiting.
        draft.teardown = "make down"
        #expect(
            project.saveWorkspaceSettings(
                setup: draft.setup,
                fullSetup: draft.fullSetup,
                teardown: draft.teardown,
                list: draft.list,
                shown: draft.snapshot
            )
        )
        var saved = harness.store.preferences(for: root)
        #expect(saved.pendingCommands?.waiting == [.fullSetup] && saved.fullSetupCommand == nil)
        #expect(saved.teardownCommand == "make down")

        let pending = try #require(project.workspaceSettings().pending)
        #expect(pending.commands.fullSetup == "make full" && pending.commands.teardown == "make down")
        #expect(await project.allowWorkspaceCommands(shown: pending.commands))
        saved = harness.store.preferences(for: root)
        #expect(saved.fullSetupCommand == "make full" && saved.pendingCommands == nil && saved.commandsCheckScripts)
        #expect(saved.approvedCommands.contains(pending.commands))

        // A full setup typed over an allowed one carries the approval over to the new three.
        draft = WorkspaceSettingsDraft(project.workspaceSettings())
        draft.fullSetup = "make fuller"
        #expect(draft.areCommandsEdited)
        #expect(
            project.saveWorkspaceSettings(
                setup: draft.setup,
                fullSetup: draft.fullSetup,
                teardown: draft.teardown,
                list: draft.list,
                shown: draft.snapshot
            )
        )
        saved = harness.store.preferences(for: root)
        #expect(saved.fullSetupCommand == "make fuller" && saved.commandsCheckScripts)
        #expect(project.workspaceSettings().isApproved)

        // Blank clears it.
        draft = WorkspaceSettingsDraft(project.workspaceSettings())
        draft.fullSetup = "  "
        project.saveWorkspaceSettings(
            setup: draft.setup,
            fullSetup: draft.fullSetup,
            teardown: draft.teardown,
            list: draft.list,
            shown: draft.snapshot
        )
        #expect(harness.store.preferences(for: root).fullSetupCommand == nil)
    }

    @Test("Save as… writes the full setup to the file and Move brings it back allowed as it was")
    func fullSetupToFileAndBack() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        let root = project.project.root
        project.updatePreferences { entry in
            entry.setupCommand = "make up"
            entry.fullSetupCommand = "make full"
        }
        #expect(await project.saveWorkspaceFile())
        let file = try WorkspaceConfig.decode(try Data(contentsOf: root.appending(path: WorkspaceConfig.relativePath)))
        #expect(file.setup == "make up" && file.fullSetup == "make full")
        var settings = project.workspaceSettings()
        #expect(settings.source == .repoFile && settings.fullSetup == "make full" && settings.isApproved)

        #expect(await project.moveWorkspaceSettingsToThisMac())
        let saved = harness.store.preferences(for: root)
        #expect(saved.setupCommand == "make up" && saved.fullSetupCommand == "make full")
        #expect(saved.pendingCommands == nil && saved.commandsCheckScripts)
        settings = project.workspaceSettings()
        #expect(settings.source == .drakkar && settings.fullSetup == "make full" && settings.runsWithoutAsking)
    }

    @Test("Move to this Mac: a file with only an unapproved fullSetup leaves it waiting as moved from the file")
    func moveOnlyFullSetup() async throws {
        let harness = Harness(root: try projectFolder(config: #"{"fullSetup": "make full"}"#))
        let project = await harness.open()
        let root = project.project.root
        #expect(project.workspaceSettings().fullSetup == "make full")
        #expect(await project.moveWorkspaceSettingsToThisMac())
        let saved = harness.store.preferences(for: root)
        #expect(
            saved.pendingCommands
                == PendingWorkspaceCommands(
                    by: .projectFile,
                    setup: nil,
                    teardown: nil,
                    fullSetup: "make full",
                    waiting: [.fullSetup]
                )
        )
        #expect(saved.fullSetupCommand == nil)
        let settings = project.workspaceSettings()
        #expect(settings.fullSetup == "make full" && settings.pending?.by == .projectFile)
    }

    @Test("Allow with one waiting command edited saves it as the user's and approves the others as shown")
    func allowWithOneEdit() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        let root = project.project.root
        project.updatePreferences { entry in
            entry.teardownCommand = "make mine-down"
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: "make up",
                teardown: nil,
                fullSetup: "make full",
                waiting: [.setup, .fullSetup]
            )
        }
        let shown = try #require(project.workspaceSettings().pending).commands
        let revision = project.workspaceConfigRevision
        // An edit of a command that does not wait is Done's, not the box's.
        #expect(
            await project.allowWorkspaceCommands(
                shown: shown,
                edited: [.setup: "make up --build\n", .teardown: "make other-down"]
            )
        )
        #expect(project.workspaceConfigRevision == revision + 1)
        let saved = harness.store.preferences(for: root)
        #expect(saved.setupCommand == "make up --build")
        #expect(saved.fullSetupCommand == "make full")
        #expect(saved.teardownCommand == "make mine-down")
        #expect(saved.pendingCommands == nil && saved.commandsCheckScripts)
        let settings = project.workspaceSettings()
        #expect(settings.pending == nil && settings.isApproved)
        #expect(
            settings.approvable?.setup == "make up --build" && settings.approvable?.fullSetup == "make full"
                && settings.approvable?.teardown == "make mine-down"
        )
        #expect(saved.approvedCommands == [try #require(settings.approvable)])
    }

    @Test("Allow with every waiting command edited only saves them; with commands changed since shown it does nothing")
    func allowWithEveryEdit() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        let root = project.project.root
        project.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: "make up",
                teardown: "make down"
            )
        }
        let shown = try #require(project.workspaceSettings().pending).commands
        project.updatePreferences {
            $0.pendingCommands = .waiting(.teardown, as: "make other", by: .agent(.claude), besides: $0.pendingCommands)
        }
        #expect(!(await project.allowWorkspaceCommands(shown: shown, edited: [.setup: "make mine"])))
        #expect(harness.store.preferences(for: root).setupCommand == nil)

        let fresh = try #require(project.workspaceSettings().pending).commands
        #expect(await project.allowWorkspaceCommands(shown: fresh, edited: [.setup: "make mine", .teardown: "  "]))
        let saved = harness.store.preferences(for: root)
        #expect(saved.setupCommand == "make mine" && saved.teardownCommand == nil)
        #expect(saved.pendingCommands == nil && saved.approvedCommands.isEmpty && !saved.commandsCheckScripts)
        let settings = project.workspaceSettings()
        #expect(settings.pending == nil && settings.setup == "make mine" && settings.teardown == nil)
    }

    @Test("Allow of a project's box on the folder's item saves the edit it showed and approves the rest")
    func allowWaitingWithEdit() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        let root = project.project.root
        project.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: "make up",
                teardown: "make down"
            )
        }
        let shown = try #require(project.workspaceSettings().pending).commands
        #expect(await project.allowWaitingSettings(commands: shown, edited: [.teardown: "make mine-down"], sync: []))
        let saved = harness.store.preferences(for: root)
        #expect(saved.setupCommand == "make up" && saved.teardownCommand == "make mine-down")
        #expect(saved.pendingCommands == nil && project.workspaceSettings().isApproved)
    }

    // MARK: - Helpers

    /// A project folder with `.drakkar/workspace.json` when `config` is given and scripts in `.drakkar/`.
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
