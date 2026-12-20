import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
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
        var settings = project.settings.snapshot()
        #expect(settings.source == .drakkar)
        #expect(settings.setup == "npm ci")
        #expect(settings.pending?.by == .agent(.claude))
        #expect(settings.origin == .agent(.claude))
        #expect(!settings.isApproved)

        let revision = project.settings.revision
        #expect(project.settings.saveWorkspaceSettings(setup: "npm ci", teardown: nil, copy: [".env"]))
        #expect(project.settings.revision == revision + 1)
        var saved = harness.store.preferences.preferences(for: root)
        #expect(saved.pendingCommands?.setup == "npm ci\n")
        #expect(saved.setupCommand == "make")
        #expect(saved.copyPaths == [".env"])
        #expect(saved.workspaceSetupAnswered)
        // The agent's text with its newline is still the text shown.
        #expect(project.settings.saveWorkspaceSettings(setup: "npm ci\n", teardown: "  ", copy: [".env", "vendor/"]))
        #expect(harness.store.preferences.preferences(for: root).pendingCommands != nil)
        #expect(project.settings.snapshot().pending != nil)

        #expect(project.settings.saveWorkspaceSettings(setup: "npm install", teardown: nil, copy: [".env"]))
        saved = harness.store.preferences.preferences(for: root)
        #expect(saved.pendingCommands == nil)
        #expect(saved.setupCommand == "npm install")
        #expect(!saved.commandsCheckScripts)
        settings = project.settings.snapshot()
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
        let shown = project.settings.snapshot()
        let swapped = PendingWorkspaceCommands(by: .agent(.claude), setup: "make b", teardown: "make down")
        project.updatePreferences { $0.pendingCommands = swapped }

        #expect(project.settings.saveWorkspaceSettings(setup: "make a", teardown: nil, copy: [".env"], shown: shown))
        var saved = harness.store.preferences.preferences(for: root)
        #expect(saved.pendingCommands == swapped)
        #expect(saved.setupCommand == "make mine")
        #expect(saved.copyPaths == [".env"])
        #expect(project.settings.snapshot().setup == "make b")
        #expect(!project.settings.snapshot().isApproved)

        // Text that differs from what the card showed is the user's; the teardown swapped in since still waits.
        #expect(project.settings.saveWorkspaceSettings(setup: "make c", teardown: nil, copy: [".env"], shown: shown))
        saved = harness.store.preferences.preferences(for: root)
        #expect(saved.pendingCommands == swapped?.without([.setup]))
        #expect(saved.setupCommand == "make c")
        #expect(saved.teardownCommand == nil)
        let settings = project.settings.snapshot()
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

        #expect(project.settings.saveWorkspaceSettings(setup: "make up", teardown: "make my down", copy: [".env"]))
        let saved = harness.store.preferences.preferences(for: root)
        #expect(
            saved.pendingCommands
                == PendingWorkspaceCommands(by: .agent(.claude), setup: "make up", teardown: nil, waiting: [.setup])
        )
        #expect(saved.setupCommand == "make mine" && saved.teardownCommand == "make my down")
        let settings = project.settings.snapshot()
        #expect(settings.setup == "make up" && settings.teardown == "make my down")
        #expect(settings.pending?.by == .agent(.claude) && !settings.isApproved)
        #expect(settings.approvable?.setup == "make up" && settings.approvable?.teardown == "make my down")

        // Allow approves the pair as shown; both are then the project's.
        #expect(await project.settings.allowWorkspaceCommands(shown: try #require(settings.pending).commands))
        let allowed = harness.store.preferences.preferences(for: root)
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

        #expect(project.settings.saveWorkspaceSettings(setup: "make up", teardown: "make down", copy: [".env"]))
        #expect(harness.store.preferences.preferences(for: root).pendingCommands == pending)

        #expect(project.settings.saveWorkspaceSettings(setup: "make a", teardown: "make b", copy: [".env"]))
        let saved = harness.store.preferences.preferences(for: root)
        #expect(saved.pendingCommands == nil && !saved.commandsCheckScripts)
        #expect(saved.setupCommand == "make a" && saved.teardownCommand == "make b")
        let settings = project.settings.snapshot()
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
                setup: "sh .drakkar/workspace/setup.sh",
                teardown: nil,
                waiting: [.setup]
            )
        }
        #expect(
            await project.settings.allowWorkspaceCommands(
                shown: try #require(project.settings.snapshot().pending).commands
            )
        )

        #expect(
            project.settings.saveWorkspaceSettings(
                setup: "sh .drakkar/workspace/setup.sh",
                teardown: "make down",
                copy: [".env"]
            )
        )
        var saved = harness.store.preferences.preferences(for: root)
        #expect(saved.commandsCheckScripts)
        var settings = project.settings.snapshot()
        #expect(settings.approvable?.teardown == "make down" && settings.isApproved)
        #expect(saved.approvedCommands.contains(try #require(settings.approvable)))

        // Still checked: a script changed since asks again, as allowed on this Mac, and a teardown typed
        // meanwhile carries no approval over.
        try write(".drakkar/workspace/setup.sh", "echo two\n", in: root)
        await project.settings.reload()
        settings = project.settings.snapshot()
        #expect(!settings.isApproved && settings.origin == .thisMac)
        #expect(
            project.settings.saveWorkspaceSettings(
                setup: "sh .drakkar/workspace/setup.sh",
                teardown: "make bye",
                copy: [".env"]
            )
        )
        settings = project.settings.snapshot()
        #expect(settings.approvable?.teardown == "make bye" && !settings.isApproved)

        #expect(project.settings.saveWorkspaceSettings(setup: "make up", teardown: "make my down", copy: [".env"]))
        saved = harness.store.preferences.preferences(for: root)
        #expect(!saved.commandsCheckScripts)
        settings = project.settings.snapshot()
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
                setup: "sh .drakkar/workspace/setup.sh",
                teardown: nil,
                waiting: [.setup]
            )
        }
        let shownWaiting = project.settings.snapshot()
        #expect(await project.settings.allowWorkspaceCommands(shown: try #require(shownWaiting.pending).commands))

        // Shown while the setup waited for Allow: the card never showed it approved.
        #expect(
            project.settings.saveWorkspaceSettings(
                setup: "sh .drakkar/workspace/setup.sh",
                teardown: "make a",
                copy: [],
                shown: shownWaiting
            )
        )
        #expect(!project.settings.snapshot().isApproved)

        // Approved when shown, the script changed before Done.
        project.updatePreferences { $0.teardownCommand = nil }
        let shown = project.settings.snapshot()
        #expect(shown.isApproved)
        try write(".drakkar/workspace/setup.sh", "echo two\n", in: root)
        await project.settings.reload()
        #expect(
            project.settings.saveWorkspaceSettings(
                setup: "sh .drakkar/workspace/setup.sh",
                teardown: "make b",
                copy: [],
                shown: shown
            )
        )
        let settings = project.settings.snapshot()
        #expect(settings.approvable?.teardown == "make b" && !settings.isApproved)
        #expect(harness.store.preferences.preferences(for: root).approvedCommands.count == 1)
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
        #expect(WorkspaceGroups.setupProblem(of: created) == "its setup is not approved, so it did not run")
        #expect(ReviewFinish.teardownMessage(outcome) == "Teardown is not approved, so it did not run.")
        #expect(ReviewFinish.teardownSkipMessage(outcome) == "Teardown is not approved, so it won’t run.")
        #expect(
            ReviewFinish.teardownSkipMessage(.keptChanges(path: ".drakkar/workspace/teardown.sh"))
                == "Teardown won’t run: .drakkar/workspace/teardown.sh was changed in this workspace; what it cleans up stays."
        )
    }

    @Test("Done with nothing edited marks the question answered and changes nothing else")
    func doneWithoutEdits() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        project.settings.markWorkspaceSetupAnswered()
        let saved = harness.store.preferences.preferences(for: project.project.root)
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
                setup: "sh .drakkar/workspace/setup.sh",
                teardown: "make down"
            )
        }
        let shownBeforeScript = try #require(project.settings.snapshot().pending).commands
        try write(".drakkar/workspace/setup.sh", "echo two\n", in: root)
        await project.settings.reload()
        #expect(!(await project.settings.allowWorkspaceCommands(shown: shownBeforeScript)))

        let shownBeforeText = try #require(project.settings.snapshot().pending).commands
        project.updatePreferences {
            $0.pendingCommands = .waiting(
                .setup,
                as: "sh .drakkar/workspace/other.sh",
                by: .agent(.claude),
                besides: $0.pendingCommands
            )
        }
        #expect(!(await project.settings.allowWorkspaceCommands(shown: shownBeforeText)))
        var saved = harness.store.preferences.preferences(for: root)
        #expect(saved.approvedCommands.isEmpty)
        #expect(saved.setupCommand == "make mine")
        #expect(saved.pendingCommands != nil)

        let shown = try #require(project.settings.snapshot().pending).commands
        #expect(await project.settings.allowWorkspaceCommands(shown: shown))
        saved = harness.store.preferences.preferences(for: root)
        #expect(saved.setupCommand == "sh .drakkar/workspace/other.sh")
        #expect(saved.teardownCommand == "make down")
        #expect(saved.commandsCheckScripts)
        #expect(saved.pendingCommands == nil)
        #expect(saved.approvedCommands == [shown])
        let settings = project.settings.snapshot()
        #expect(settings.pending == nil)
        #expect(settings.approvable == shown)
        #expect(settings.isApproved)
        // Allowed, not typed: a script changed afterwards needs an approval again.
        try write(".drakkar/workspace/setup.sh", "echo three\n", in: root)
        await project.settings.reload()
        #expect(!project.settings.snapshot().isApproved)
    }

    @Test("Allow after the scripts changed names them, refuses a stale card and approves the scripts as they are")
    func allowChangedScripts() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = await harness.open()
        project.updatePreferences {
            $0.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: "sh .drakkar/workspace/setup.sh",
                teardown: nil
            )
        }
        let waiting = try #require(project.settings.snapshot().pending).commands
        #expect(project.settings.snapshot().changedScripts.isEmpty)
        #expect(await project.settings.allowWorkspaceCommands(shown: waiting))
        #expect(project.settings.snapshot().changedScripts.isEmpty)

        try write(".drakkar/workspace/setup.sh", "echo two\n", in: root)
        await project.settings.reload()
        let stale = try #require(project.settings.snapshot().approvable)
        #expect(project.settings.snapshot().changedScripts == [".drakkar/workspace/setup.sh"])
        #expect(!project.settings.snapshot().isApproved)

        try write(".drakkar/workspace/lib.sh", "echo lib\n", in: root)
        await project.settings.reload()
        let revision = project.settings.revision
        #expect(!(await project.settings.allowChangedScripts(shown: stale)))
        #expect(project.settings.revision == revision + 1)
        #expect(
            project.settings.snapshot().changedScripts == [".drakkar/workspace/lib.sh", ".drakkar/workspace/setup.sh"]
        )

        let shown = try #require(project.settings.snapshot().approvable)
        #expect(await project.settings.allowChangedScripts(shown: shown))
        let settings = project.settings.snapshot()
        #expect(settings.runsWithoutAsking && settings.changedScripts.isEmpty)
        #expect(harness.store.preferences.preferences(for: root).approvedCommands.last == shown)
        #expect(!(await project.settings.allowChangedScripts(shown: shown)))
    }

    @Test("Waiting commands ask Run this setup? as the agent's, Run setup now asks again, and Allow answers it")
    func waitingCommandsAsk() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(by: .agent(.claude), setup: "make up", teardown: nil)
        }
        let commands = try #require(project.settings.snapshot().approvable)
        harness.worktrees.createSetup.withLock {
            $0 = .needsApproval(command: "make up", commands: commands, origin: .agent(.claude))
        }
        await project.creations.newWorkspace(agent: .claude)
        #expect(try #require(project.setups.approval).origin == .agent(.claude))
        project.setups.skipSetup(hash: try #require(project.setups.approval).hash)
        let workspace = project.workspaces[0]

        await project.setups.runSkippedSetup(in: workspace.path)
        let again = try #require(project.setups.approval)
        #expect(again.origin == .agent(.claude))
        #expect(!again.startsAgent)
        #expect(await project.settings.allowWorkspaceCommands(shown: commands))
        #expect(project.setups.approval == nil)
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
        #expect(await project.settings.saveWorkspaceFile())
        let file = try WorkspaceConfig.decode(try Data(contentsOf: root.appending(path: WorkspaceConfig.relativePath)))
        #expect(file.setup == "make up")
        let saved = harness.store.preferences.preferences(for: root)
        #expect(saved.approvedCommands.isEmpty)
        #expect(saved.pendingCommands?.by == .agent(.claude))
        let settings = project.settings.snapshot()
        #expect(settings.source == .repoFile)
        #expect(settings.pending?.by == .agent(.claude))
        #expect(!settings.isApproved)

        // Allow in Project approves the file's text and leaves the file holding the commands.
        let shown = try #require(settings.pending).commands
        #expect(await project.settings.allowWorkspaceCommands(shown: shown))
        #expect(harness.store.preferences.preferences(for: root).pendingCommands == nil)
        #expect(harness.store.preferences.preferences(for: root).setupCommand == "make mine")
        #expect(project.settings.snapshot().isApproved)
    }

    @Test("Save as… approves the user's own commands")
    func saveAsApprovesOwn() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        #expect(
            project.settings.saveWorkspaceSettings(
                setup: "make up",
                teardown: nil,
                copy: AgentDefinitions.known.registry.defaultCopy
            )
        )
        #expect(await project.settings.saveWorkspaceFile())
        let settings = project.settings.snapshot()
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
        let revision = project.settings.revision

        #expect(await project.settings.moveWorkspaceSettingsToThisMac())
        #expect(!FileManager.default.fileExists(atPath: root.appending(path: WorkspaceConfig.relativePath).path))
        #expect(project.settings.revision > revision)
        let saved = harness.store.preferences.preferences(for: root)
        #expect(
            saved.pendingCommands
                == PendingWorkspaceCommands(by: .projectFile, setup: "make up", teardown: nil, waiting: [.setup])
        )
        #expect(saved.setupCommand == nil)
        #expect(saved.copyPaths == [".env", "vendor/"])
        let settings = project.settings.snapshot()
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

        #expect(await project.settings.moveWorkspaceSettingsToThisMac())
        let saved = harness.store.preferences.preferences(for: root)
        #expect(saved.setupCommand == "make mine" && saved.teardownCommand == nil && !saved.commandsCheckScripts)
        #expect(
            saved.pendingCommands
                == PendingWorkspaceCommands(by: .projectFile, setup: nil, teardown: "make down", waiting: [.teardown])
        )
        let settings = project.settings.snapshot()
        #expect(settings.setup == "make mine" && settings.teardown == "make down")
        #expect(settings.pending?.by == .projectFile && !settings.isApproved)
    }

    @Test("Move to this Mac: approved commands run as allowed ones, checked against the scripts")
    func moveApproved() async throws {
        let config = #"{"setup": "sh .drakkar/workspace/setup.sh\n", "teardown": "make down"}"#
        let root = try projectFolder(config: config, scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = await harness.open()
        let approved = try #require(project.settings.snapshot().repositoryCommands)
        project.updatePreferences { $0.approvedCommands = [approved] }

        #expect(await project.settings.moveWorkspaceSettingsToThisMac())
        let saved = harness.store.preferences.preferences(for: root)
        #expect(saved.setupCommand == "sh .drakkar/workspace/setup.sh")
        #expect(saved.teardownCommand == "make down")
        #expect(saved.commandsCheckScripts)
        #expect(saved.pendingCommands == nil)
        #expect(saved.copyPaths == nil)
        var settings = project.settings.snapshot()
        #expect(settings.source == .drakkar)
        #expect(settings.pending == nil)
        #expect(settings.isApproved)
        try write(".drakkar/workspace/setup.sh", "echo two\n", in: root)
        await project.settings.reload()
        settings = project.settings.snapshot()
        #expect(!settings.isApproved)
    }

    @Test("Move to this Mac that cannot delete the file leaves the preferences as they were and says so")
    func moveFails() async throws {
        let root = try projectFolder(config: #"{"setup": "make up", "copy": ["vendor/"]}"#)
        let harness = Harness(root: root)
        let project = await harness.open()
        project.updatePreferences { $0.setupCommand = "make mine" }
        let before = harness.store.preferences.preferences(for: root)
        let folder = root.appending(path: ".drakkar/workspace").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }

        #expect(!(await project.settings.moveWorkspaceSettingsToThisMac()))
        #expect(harness.store.preferences.preferences(for: root) == before)
        #expect(project.settings.snapshot().source == .repoFile)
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
        let shown = project.settings.snapshot()
        #expect(shown.fullSetup == "make full" && shown.pending != nil)
        var draft = WorkspaceSettingsDraft(shown)
        #expect(draft.fullSetup == "make full" && !draft.areCommandsEdited)

        // Done with the full setup as shown leaves it waiting.
        draft.teardown = "make down"
        #expect(
            project.settings.saveWorkspaceSettings(
                setup: draft.setup,
                fullSetup: draft.fullSetup,
                teardown: draft.teardown,
                list: draft.list,
                shown: draft.snapshot
            )
        )
        var saved = harness.store.preferences.preferences(for: root)
        #expect(saved.pendingCommands?.waiting == [.fullSetup] && saved.fullSetupCommand == nil)
        #expect(saved.teardownCommand == "make down")

        let pending = try #require(project.settings.snapshot().pending)
        #expect(pending.commands.fullSetup == "make full" && pending.commands.teardown == "make down")
        #expect(await project.settings.allowWorkspaceCommands(shown: pending.commands))
        saved = harness.store.preferences.preferences(for: root)
        #expect(saved.fullSetupCommand == "make full" && saved.pendingCommands == nil && saved.commandsCheckScripts)
        #expect(saved.approvedCommands.contains(pending.commands))

        // A full setup typed over an allowed one carries the approval over to the new three.
        draft = WorkspaceSettingsDraft(project.settings.snapshot())
        draft.fullSetup = "make fuller"
        #expect(draft.areCommandsEdited)
        #expect(
            project.settings.saveWorkspaceSettings(
                setup: draft.setup,
                fullSetup: draft.fullSetup,
                teardown: draft.teardown,
                list: draft.list,
                shown: draft.snapshot
            )
        )
        saved = harness.store.preferences.preferences(for: root)
        #expect(saved.fullSetupCommand == "make fuller" && saved.commandsCheckScripts)
        #expect(project.settings.snapshot().isApproved)

        // Blank clears it.
        draft = WorkspaceSettingsDraft(project.settings.snapshot())
        draft.fullSetup = "  "
        project.settings.saveWorkspaceSettings(
            setup: draft.setup,
            fullSetup: draft.fullSetup,
            teardown: draft.teardown,
            list: draft.list,
            shown: draft.snapshot
        )
        #expect(harness.store.preferences.preferences(for: root).fullSetupCommand == nil)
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
        #expect(await project.settings.saveWorkspaceFile())
        let file = try WorkspaceConfig.decode(try Data(contentsOf: root.appending(path: WorkspaceConfig.relativePath)))
        #expect(file.setup == "make up" && file.fullSetup == "make full")
        var settings = project.settings.snapshot()
        #expect(settings.source == .repoFile && settings.fullSetup == "make full" && settings.isApproved)

        #expect(await project.settings.moveWorkspaceSettingsToThisMac())
        let saved = harness.store.preferences.preferences(for: root)
        #expect(saved.setupCommand == "make up" && saved.fullSetupCommand == "make full")
        #expect(saved.pendingCommands == nil && saved.commandsCheckScripts)
        settings = project.settings.snapshot()
        #expect(settings.source == .drakkar && settings.fullSetup == "make full" && settings.runsWithoutAsking)
    }

    @Test("Move to this Mac: a file with only an unapproved fullSetup leaves it waiting as moved from the file")
    func moveOnlyFullSetup() async throws {
        let harness = Harness(root: try projectFolder(config: #"{"fullSetup": "make full"}"#))
        let project = await harness.open()
        let root = project.project.root
        #expect(project.settings.snapshot().fullSetup == "make full")
        #expect(await project.settings.moveWorkspaceSettingsToThisMac())
        let saved = harness.store.preferences.preferences(for: root)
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
        let settings = project.settings.snapshot()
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
        let shown = try #require(project.settings.snapshot().pending).commands
        let revision = project.settings.revision
        // An edit of a command that does not wait is Done's, not the box's.
        #expect(
            await project.settings.allowWorkspaceCommands(
                shown: shown,
                edited: [.setup: "make up --build\n", .teardown: "make other-down"]
            )
        )
        #expect(project.settings.revision == revision + 1)
        let saved = harness.store.preferences.preferences(for: root)
        #expect(saved.setupCommand == "make up --build")
        #expect(saved.fullSetupCommand == "make full")
        #expect(saved.teardownCommand == "make mine-down")
        #expect(saved.pendingCommands == nil && saved.commandsCheckScripts)
        let settings = project.settings.snapshot()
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
        let shown = try #require(project.settings.snapshot().pending).commands
        project.updatePreferences {
            $0.pendingCommands = .waiting(.teardown, as: "make other", by: .agent(.claude), besides: $0.pendingCommands)
        }
        #expect(!(await project.settings.allowWorkspaceCommands(shown: shown, edited: [.setup: "make mine"])))
        #expect(harness.store.preferences.preferences(for: root).setupCommand == nil)

        let fresh = try #require(project.settings.snapshot().pending).commands
        #expect(
            await project.settings.allowWorkspaceCommands(shown: fresh, edited: [.setup: "make mine", .teardown: "  "])
        )
        let saved = harness.store.preferences.preferences(for: root)
        #expect(saved.setupCommand == "make mine" && saved.teardownCommand == nil)
        #expect(saved.pendingCommands == nil && saved.approvedCommands.isEmpty && !saved.commandsCheckScripts)
        let settings = project.settings.snapshot()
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
        let shown = try #require(project.settings.snapshot().pending).commands
        #expect(
            await project.settings.allowWaitingSettings(
                commands: shown,
                edited: [.teardown: "make mine-down"],
                sync: []
            )
        )
        let saved = harness.store.preferences.preferences(for: root)
        #expect(saved.setupCommand == "make up" && saved.teardownCommand == "make mine-down")
        #expect(saved.pendingCommands == nil && project.settings.snapshot().isApproved)
    }

    // MARK: - Helpers

    /// A project folder with `.drakkar/workspace/workspace.json` when `config` is given and scripts in
    /// `.drakkar/workspace/`.
    private func projectFolder(config: String? = nil, scripts: [String: String] = [:]) throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appending(path: "drakkar-ws-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        if let config { try write(WorkspaceConfig.relativePath, config, in: root) }
        for (name, text) in scripts { try write(".drakkar/workspace/\(name)", text, in: root) }
        return root
    }

    private func write(_ path: String, _ text: String, in root: URL) throws {
        let file = root.appending(path: path)
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(text.utf8).write(to: file)
    }

    // MARK: - Allow while "Run this setup?" is open

    /// Opens "Run this setup?" about what runs now for a new workspace, with the fake refusing as the manager does.
    private func askQuestion(
        in project: ProjectStore,
        _ harness: Harness
    ) async throws -> (workspace: URL, asked: WorkspaceCommands) {
        let settings = project.settings.snapshot()
        let asked = try #require(settings.approvable)
        harness.worktrees.createSetup.withLock {
            $0 = .needsApproval(command: settings.setup ?? "", commands: asked, origin: settings.origin)
        }
        harness.worktrees.checksApproval.withLock { $0 = true }
        await project.creations.newWorkspace(agent: .claude)
        #expect(project.setups.approval?.commands == asked)
        return (project.workspaces[0].path, asked)
    }

    @Test("Allow that edits the agent's text beside allowed commands moves the question to the new set; nothing runs")
    func allowEditMovesQuestion() async throws {
        let harness = Harness(root: try projectFolder(scripts: ["setup.sh": "echo one\n"]))
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.setupCommand = "sh .drakkar/workspace/setup.sh"
            entry.commandsCheckScripts = true
        }
        let allowed = try #require(project.settings.snapshot().approvable)
        project.updatePreferences { entry in
            entry.approvedCommands = [allowed]
            entry.pendingCommands = .waiting(.teardown, as: "make agent", by: .agent(.claude), besides: nil)
        }
        let (workspace, asked) = try await askQuestion(in: project, harness)

        let shown = try #require(project.settings.snapshot().pending).commands
        #expect(await project.settings.allowWorkspaceCommands(shown: shown, edited: [.teardown: "make mine"]))

        let question = try #require(project.setups.approval)
        #expect(question.commands != asked && question.commands.teardown == "make mine")
        #expect(question.waiting.map(\.workspace) == [workspace])
        #expect(harness.worktrees.setupRuns.withLock { $0 }.isEmpty)
        let saved = harness.store.preferences.preferences(for: project.project.root)
        #expect(saved.approvedCommands == [allowed])
        #expect(project.tabs(for: project.workspaces[0]).isEmpty)

        await project.setups.approveSetup(hash: question.hash)
        #expect(project.setups.approval == nil)
        #expect(harness.worktrees.setupRuns.withLock { $0 } == [workspace])
        #expect(project.tabs(for: project.workspaces[0]).count == 1)
    }

    @Test("Allow that edits every waiting command approves nothing: the user's own text just runs")
    func allowEveryEditRuns() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: "make up",
                teardown: "make down"
            )
        }
        let (workspace, _) = try await askQuestion(in: project, harness)

        let shown = try #require(project.settings.snapshot().pending).commands
        #expect(
            await project.settings.allowWorkspaceCommands(
                shown: shown,
                edited: [.setup: "make mine", .teardown: "make mine-down"]
            )
        )
        #expect(project.setups.approval == nil)
        #expect(harness.worktrees.setupRuns.withLock { $0 } == [workspace])
        #expect(harness.store.preferences.preferences(for: project.project.root).approvedCommands.isEmpty)
    }

    @Test("Allow that edits one command approves the new set and runs it; the set the question showed stays unapproved")
    func allowOneEditRuns() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: "make up",
                teardown: "make down"
            )
        }
        let (workspace, asked) = try await askQuestion(in: project, harness)

        let shown = try #require(project.settings.snapshot().pending).commands
        #expect(await project.settings.allowWorkspaceCommands(shown: shown, edited: [.teardown: "make mine-down"]))
        #expect(project.setups.approval == nil)
        #expect(harness.worktrees.setupRuns.withLock { $0 } == [workspace])
        let approved = harness.store.preferences.preferences(for: project.project.root).approvedCommands
        #expect(approved == [try #require(project.settings.snapshot().approvable)])
        #expect(!approved.contains(asked))
    }

    @Test("Allow that edits over a removal does not pass a changed script: the question moves to the new set")
    func allowEditOverRemovalKeepsScriptsChecked() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = try await allowedProject(harness)
        try write(".drakkar/workspace/setup.sh", "echo two\n", in: root)
        await project.settings.reload()
        let (_, asked) = try await askQuestion(in: project, harness)

        let shown = try #require(project.settings.snapshot().pending).commands
        #expect(await project.settings.allowWorkspaceCommands(shown: shown, edited: [.teardown: "make my down"]))
        let question = try #require(project.setups.approval)
        #expect(question.commands != asked && question.commands.teardown == "make my down")
        #expect(harness.worktrees.setupRuns.withLock { $0 }.isEmpty)
        #expect(!project.settings.snapshot().isApproved)
    }

    @Test("Allow of a removal alone does not pass a changed script: the question moves to the set without the command")
    func allowRemovalKeepsScriptsChecked() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = try await allowedProject(harness)
        try write(".drakkar/workspace/setup.sh", "echo two\n", in: root)
        await project.settings.reload()
        let (workspace, asked) = try await askQuestion(in: project, harness)

        let shown = try #require(project.settings.snapshot().pending).commands
        #expect(await project.settings.allowWorkspaceCommands(shown: shown))
        let question = try #require(project.setups.approval)
        #expect(question.commands != asked && question.commands.teardown == nil)
        #expect(question.waiting.map(\.workspace) == [workspace])
        #expect(harness.worktrees.setupRuns.withLock { $0 }.isEmpty)
        #expect(!project.settings.snapshot().isApproved)
    }

    @Test("Allow that leaves a set the user skipped starts the agent with Setup skipped instead of asking")
    func allowEditIntoSkippedSet() async throws {
        let harness = Harness(root: try projectFolder(scripts: ["setup.sh": "echo one\n"]))
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.setupCommand = "sh .drakkar/workspace/setup.sh"
            entry.teardownCommand = "make mine"
            entry.commandsCheckScripts = true
        }
        let skipped = try #require(project.settings.snapshot().approvable)
        project.updatePreferences { entry in
            entry.skippedCommands = [skipped]
            entry.pendingCommands = .waiting(.teardown, as: "make agent", by: .agent(.claude), besides: nil)
        }
        let (workspace, _) = try await askQuestion(in: project, harness)

        let shown = try #require(project.settings.snapshot().pending).commands
        #expect(await project.settings.allowWorkspaceCommands(shown: shown, edited: [.teardown: "make mine"]))
        #expect(project.setups.approval == nil)
        #expect(harness.worktrees.setupRuns.withLock { $0 }.isEmpty)
        guard case .skipped = project.setups.status(at: workspace) else {
            Issue.record("expected Setup skipped")
            return
        }
        #expect(project.tabs(for: project.workspaces[0]).count == 1)
    }

    @Test("Allow that clears the setup leaves nothing to ask about: the agent starts")
    func allowEditClearsSetup() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(by: .agent(.claude), setup: "make up", teardown: nil)
        }
        let (_, _) = try await askQuestion(in: project, harness)

        let shown = try #require(project.settings.snapshot().pending).commands
        #expect(await project.settings.allowWorkspaceCommands(shown: shown, edited: [.setup: "  "]))
        #expect(project.setups.approval == nil)
        #expect(harness.worktrees.setupRuns.withLock { $0 }.isEmpty)
        #expect(project.tabs(for: project.workspaces[0]).count == 1)
    }

    @Test("Allow keeps a full setup waiting on the question a full setup: the moved question still runs it")
    func allowEditKeepsFullSetupWaiter() async throws {
        let harness = Harness(root: try projectFolder(scripts: ["setup.sh": "echo one\n"]))
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.setupCommand = "sh .drakkar/workspace/setup.sh"
            entry.fullSetupCommand = "make full"
            entry.commandsCheckScripts = true
        }
        let allowed = try #require(project.settings.snapshot().approvable)
        project.updatePreferences { entry in
            entry.approvedCommands = [allowed]
            entry.pendingCommands = .waiting(.teardown, as: "make agent", by: .agent(.claude), besides: nil)
        }
        await project.creations.newWorkspace(agent: .claude)
        let workspace = project.workspaces[0].path
        harness.worktrees.checksApproval.withLock { $0 = true }
        await project.setups.runFullSetup(in: workspace)
        #expect(project.setups.approval?.runs == .fullSetup)

        let shown = try #require(project.settings.snapshot().pending).commands
        #expect(await project.settings.allowWorkspaceCommands(shown: shown, edited: [.teardown: "make mine"]))
        let question = try #require(project.setups.approval)
        #expect(question.runs == .fullSetup && question.commands.teardown == "make mine")
        #expect(harness.worktrees.fullSetupRuns.withLock { $0 }.isEmpty)
    }

    // MARK: - Run and Allow never approve what the user did not see

    /// A project with its setup allowed against `.drakkar/workspace/setup.sh`, the script changed since.
    private func allowedProjectWithChangedScript(_ harness: Harness, root: URL) async throws -> ProjectStore {
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.setupCommand = "sh .drakkar/workspace/setup.sh"
            entry.commandsCheckScripts = true
        }
        let allowed = try #require(project.settings.snapshot().approvable)
        project.updatePreferences { $0.approvedCommands = [allowed] }
        try write(".drakkar/workspace/setup.sh", "echo two\n", in: root)
        await project.settings.reload()
        return project
    }

    @Test("Allow of an agent's new text does not pass a script changed since: the set asks, naming the script")
    func allowNewTextKeepsScriptsChecked() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = try await allowedProjectWithChangedScript(harness, root: root)
        let approvedBefore = harness.store.preferences.preferences(for: root).approvedCommands
        project.updatePreferences { entry in
            entry.pendingCommands = .waiting(.fullSetup, as: "true", by: .agent(.claude), besides: nil)
        }

        let shown = try #require(project.settings.snapshot().pending).commands
        #expect(await project.settings.allowWorkspaceCommands(shown: shown))

        let saved = harness.store.preferences.preferences(for: root)
        #expect(saved.fullSetupCommand == "true" && saved.pendingCommands == nil && saved.commandsCheckScripts)
        #expect(saved.approvedCommands == approvedBefore)
        let after = project.settings.snapshot()
        #expect(!after.runsWithoutAsking && after.changedScripts == [".drakkar/workspace/setup.sh"])
    }

    @Test("Allow with an edit beside an agent's text does not pass a changed script; the agent's text stays checked")
    func allowEditKeepsScriptsChecked() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = try await allowedProjectWithChangedScript(harness, root: root)
        let approvedBefore = harness.store.preferences.preferences(for: root).approvedCommands
        project.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: nil,
                teardown: "make agent-down",
                fullSetup: "make agent-full",
                waiting: [.teardown, .fullSetup]
            )
        }

        let shown = try #require(project.settings.snapshot().pending).commands
        #expect(await project.settings.allowWorkspaceCommands(shown: shown, edited: [.teardown: "make my-down"]))

        let saved = harness.store.preferences.preferences(for: root)
        #expect(saved.fullSetupCommand == "make agent-full" && saved.commandsCheckScripts)
        #expect(saved.approvedCommands == approvedBefore)
        #expect(!project.settings.snapshot().runsWithoutAsking)
    }

    @Test("Done over the text a question showed closes it and runs the user's; the replaced text stays unapproved")
    func doneClosesQuestion() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        let root = project.project.root
        project.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(by: .agent(.claude), setup: "make agent", teardown: nil)
        }
        let (workspace, asked) = try await askQuestion(in: project, harness)

        let shown = project.settings.snapshot()
        #expect(project.settings.saveWorkspaceSettings(setup: "make mine", teardown: nil, copy: [".env"], shown: shown))
        #expect(project.setups.approval == nil)
        #expect(await eventually { harness.worktrees.setupRuns.withLock { $0 } == [workspace] })
        #expect(!harness.store.preferences.preferences(for: root).approvedCommands.contains(asked))
    }

    @Test("Run on a question whose text was replaced does not approve it: an agent saving it again still waits")
    func runDoesNotApproveReplacedText() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        let root = project.project.root
        project.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(by: .agent(.claude), setup: "make agent", teardown: nil)
        }
        let (workspace, asked) = try await askQuestion(in: project, harness)
        project.updatePreferences { entry in
            entry.pendingCommands = nil
            entry.setupCommand = "make mine"
        }

        let question = try #require(project.setups.approval)
        await project.setups.approveSetup(hash: question.hash)
        #expect(harness.worktrees.setupRuns.withLock { $0 } == [workspace])
        #expect(!harness.store.preferences.preferences(for: root).approvedCommands.contains(asked))
    }

    @Test("Run on a question that showed the same text with older scripts approves what it showed")
    func runApprovesShownTextWithOlderScripts() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.setupCommand = "sh .drakkar/workspace/setup.sh"
            entry.commandsCheckScripts = true
        }
        let (_, asked) = try await askQuestion(in: project, harness)
        try write(".drakkar/workspace/setup.sh", "echo two\n", in: root)

        await project.setups.approveSetup(hash: try #require(project.setups.approval).hash)
        #expect(harness.store.preferences.preferences(for: root).approvedCommands == [asked])
        #expect(project.setups.approval?.changedFiles == [".drakkar/workspace/setup.sh"])
        #expect(harness.worktrees.setupRuns.withLock { $0 }.isEmpty)
    }
}
