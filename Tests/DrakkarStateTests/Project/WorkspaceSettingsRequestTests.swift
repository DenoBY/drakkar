import DrakkarModel
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// An agent's change of the commands: what works goes on working until the user's answer.
extension WorkspaceSettingsTests {
    private func allowedProject(_ harness: Harness, asking edits: [PendingWorkspaceCommands.Command: String?])
        async throws -> ProjectStore
    {
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.setupCommand = "sh .drakkar/workspace/setup.sh"
            entry.teardownCommand = "make down"
            entry.commandsCheckScripts = true
        }
        let running = try #require(project.settings.snapshot().approvable)
        project.updatePreferences { entry in
            entry.approvedCommands = [running]
            entry.ask(edits)
        }
        return project
    }

    private func asked(_ project: ProjectStore) throws -> AskedWorkspaceCommands {
        try #require(project.settings.snapshot().asked)
    }

    @Test("The commands allowed before run beside a request; its Allow puts the new ones in their place, approved")
    func allowRequest() async throws {
        let harness = Harness(root: try projectFolder(scripts: ["setup.sh": "echo one\n"]))
        let project = try await allowedProject(harness, asking: [.setup: "npm ci", .teardown: nil])
        let before = project.settings.snapshot()
        #expect(before.setup == "sh .drakkar/workspace/setup.sh" && before.teardown == "make down")
        #expect(before.runsWithoutAsking && !project.setups.setupNeedsApproval())
        harness.worktrees.checksApproval.withLock { $0 = true }
        await project.creations.newWorkspace(agent: .claude)
        #expect(project.setups.approval == nil)

        #expect(await project.settings.answerAllow(try asked(project)))
        let saved = harness.store.preferences.preferences(for: project.project.root)
        #expect(saved.setupCommand == "npm ci" && saved.teardownCommand == nil)
        #expect(saved.commandsCheckScripts && saved.commandsRequest == nil)
        let after = project.settings.snapshot()
        #expect(after.asked == nil && after.isApproved && after.runsWithoutAsking)
    }

    @Test("Allow over the user's typed commands checks the scripts from then on; of a removal alone it does not")
    func allowOverTyped() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        let root = project.project.root
        project.updatePreferences { entry in
            entry.fullSetupCommand = "make full"
            entry.ask([.fullSetup: nil])
        }
        #expect(project.settings.snapshot().runsWithoutAsking)
        #expect(await project.settings.answerAllow(try asked(project)))
        var saved = harness.store.preferences.preferences(for: root)
        #expect(saved.fullSetupCommand == nil && !saved.commandsCheckScripts && saved.approvedCommands.isEmpty)

        project.updatePreferences { entry in
            entry.setupCommand = "make up"
            entry.ask([.setup: "npm ci"])
        }
        #expect(await project.settings.answerAllow(try asked(project)))
        saved = harness.store.preferences.preferences(for: root)
        #expect(saved.setupCommand == "npm ci" && saved.commandsCheckScripts)
        #expect(project.settings.snapshot().isApproved)
    }

    @Test("Allow of a request, commands or scripts changed since they were shown makes nothing and says so")
    func staleAllow() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = try await allowedProject(harness, asking: [.setup: "npm ci"])
        let first = try asked(project)
        let refused = { (shown: AskedWorkspaceCommands) in
            project.notice = nil
            let kept = harness.store.preferences.preferences(for: root)
            let isRefused = await !project.settings.answerAllow(shown)
            let says = project.notice == .failure(title: "Not allowed", detail: "It changed since it was shown.")
            return isRefused && says && harness.store.preferences.preferences(for: root) == kept
        }

        // The same text asked for again is another request.
        project.updatePreferences { $0.ask([.setup: "npm ci"]) }
        #expect(await refused(first))

        let second = try asked(project)
        project.updatePreferences { $0.teardownCommand = "make mine" }
        #expect(await refused(second))

        let third = try asked(project)
        try write(".drakkar/workspace/setup.sh", "echo two\n", in: root)
        #expect(await refused(third))
    }

    @Test("Allow of a new text or a removal does not pass a script changed since: the set asks, naming the script")
    func allowKeepsScriptsChecked() async throws {
        for edits in [[.fullSetup: "true"], [.teardown: nil]] as [[PendingWorkspaceCommands.Command: String?]] {
            let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
            let harness = Harness(root: root)
            let project = try await allowedProject(harness, asking: edits)
            let approved = harness.store.preferences.preferences(for: root).approvedCommands
            try write(".drakkar/workspace/setup.sh", "echo two\n", in: root)
            await project.settings.reload()
            harness.worktrees.checksApproval.withLock { $0 = true }

            #expect(await project.settings.answerAllow(try asked(project)))
            #expect(harness.store.preferences.preferences(for: root).approvedCommands == approved)
            let after = project.settings.snapshot()
            #expect(after.asked == nil && !after.runsWithoutAsking)
            #expect(after.changedScripts == [".drakkar/workspace/setup.sh"])
        }
    }

    @Test("Decline forgets the request; the commands work as before, and a second answer finds nothing")
    func declineRequest() async throws {
        let harness = Harness(root: try projectFolder(scripts: ["setup.sh": "echo one\n"]))
        let project = try await allowedProject(harness, asking: [.setup: "npm ci"])
        let before = harness.store.preferences.preferences(for: project.project.root)
        let shown = try asked(project)
        project.settings.answerDecline(shown)
        let after = harness.store.preferences.preferences(for: project.project.root)
        #expect(after.commandsRequest == nil && after.setupCommand == before.setupCommand)
        #expect(project.settings.snapshot().runsWithoutAsking)
        #expect(!(await project.settings.answerAllow(shown)))
        #expect(throws: AgentRequestGone.self) { try project.settings.decline(shown.request.id) }
    }

    @Test("Done edits the working commands and leaves the request; one typed as the agent asked no longer waits")
    func doneBesideRequest() async throws {
        let harness = Harness(root: try projectFolder(scripts: ["setup.sh": "echo one\n"]))
        let project = try await allowedProject(harness, asking: [.setup: "npm ci", .teardown: "make agent"])
        let request = try asked(project).request
        let shown = project.settings.snapshot()
        let draft = WorkspaceSettingsDraft(shown)
        #expect(draft.setup == "sh .drakkar/workspace/setup.sh" && draft.editedWaitingCommands.isEmpty)

        #expect(
            project.settings.saveWorkspaceSettings(
                setup: "make mine",
                teardown: "make agent",
                copy: shown.copy,
                shown: shown
            )
        )
        let saved = harness.store.preferences.preferences(for: project.project.root)
        #expect(saved.setupCommand == "make mine" && saved.teardownCommand == "make agent")
        #expect(saved.commandsRequest?.id == request.id)
        #expect(saved.commandsRequest?.change.edits == [.setup: .set("npm ci")])
        #expect(try asked(project).working.setup == "make mine")
    }

    // MARK: - A command there was none of

    private func askQuestion(in project: ProjectStore, _ harness: Harness) async throws -> SetupApproval {
        let setup = try #require(project.settings.snapshot().start(.setup))
        harness.worktrees.createSetup.withLock {
            $0 = .needsApproval(command: setup.text, commands: setup.approvable ?? .none, origin: setup.origin)
        }
        harness.worktrees.checksApproval.withLock { $0 = true }
        await project.creations.newWorkspace(agent: .claude)
        return try #require(project.setups.approval)
    }

    @Test("A setup an agent adds asks Run this setup? about its whole request; Run is its Allow")
    func runAllowsRequest() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.teardownCommand = "make down"
            entry.ask([.setup: "npm ci", .fullSetup: "make full"])
        }
        #expect(project.settings.snapshot().setup == nil && project.settings.snapshot().runsWithoutAsking)
        #expect(project.setups.setupNeedsApproval())
        let question = try await askQuestion(in: project, harness)
        #expect(question.origin == .agent(.claude))
        #expect(question.commands == WorkspaceCommands(setup: "npm ci", teardown: "make down", fullSetup: "make full"))

        await project.setups.approveSetup(hash: question.hash)
        let saved = harness.store.preferences.preferences(for: project.project.root)
        #expect(saved.setupCommand == "npm ci" && saved.fullSetupCommand == "make full")
        #expect(saved.commandsRequest == nil && saved.approvedCommands == [question.commands])
        #expect(harness.worktrees.setupRuns.withLock { $0 } == [project.workspaces[0].path])
    }

    @Test("Run allows only what the question shows: a teardown the request also takes away keeps working and waiting")
    func runLeavesRemoval() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.teardownCommand = "make down"
            entry.ask([.setup: "npm ci", .teardown: nil])
        }
        let question = try await askQuestion(in: project, harness)
        #expect(question.commands == WorkspaceCommands(setup: "npm ci", teardown: "make down"))
        await project.setups.approveSetup(hash: question.hash)
        let settings = project.settings.snapshot()
        #expect(settings.setup == "npm ci" && settings.teardown == "make down" && settings.runsWithoutAsking)
        #expect(settings.asked?.changed == [.teardown] && settings.asked?.verb == .remove)
    }

    @Test("Run on a question about a text the agent replaced since approves nothing: it asks about the new one")
    func runOnReplacedRequest() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        project.updatePreferences { $0.ask([.setup: "npm ci"]) }
        let question = try await askQuestion(in: project, harness)
        project.updatePreferences { $0.ask([.setup: "npm install"]) }
        await project.setups.approveSetup(hash: question.hash)
        #expect(project.setups.approval?.commands.setup == "npm install")
        let saved = harness.store.preferences.preferences(for: project.project.root)
        #expect(saved.setupCommand == nil && saved.approvedCommands.isEmpty && saved.commandsRequest != nil)
        #expect(harness.worktrees.setupRuns.withLock { $0 }.isEmpty)
    }

    @Test("Skip keeps the request waiting; the next workspace neither runs the setup nor asks")
    func skipKeepsRequest() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        project.updatePreferences { $0.ask([.setup: "npm ci"]) }
        let question = try await askQuestion(in: project, harness)
        project.setups.skipSetup(hash: question.hash)
        #expect(try asked(project).commands.setup == "npm ci")
        #expect(!project.setups.setupNeedsApproval())
        await project.creations.newWorkspace(agent: .claude)
        #expect(project.setups.approval == nil && harness.worktrees.setupRuns.withLock { $0 }.isEmpty)
    }

    @Test("Decline closes the question about what the agent added: the agent of its workspace starts without a setup")
    func declineClosesQuestion() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        project.updatePreferences { $0.ask([.setup: "npm ci"]) }
        _ = try await askQuestion(in: project, harness)
        project.settings.answerDecline(try asked(project))
        #expect(project.setups.approval == nil)
        #expect(await eventually { project.tabs(for: project.workspaces[0]).count == 1 })
        #expect(harness.worktrees.setupRuns.withLock { $0 }.isEmpty)
    }

    @Test("A text approved before does not run while a request that brings it back waits")
    func approvedBeforeStillWaits() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.approvedCommands = [WorkspaceCommands(setup: "npm ci", teardown: nil)]
            entry.ask([.setup: "npm ci"])
        }
        #expect(project.setups.setupNeedsApproval())
        _ = try await askQuestion(in: project, harness)
        #expect(harness.worktrees.setupRuns.withLock { $0 }.isEmpty)
    }

    // MARK: - The project's file

    @Test("In the project's file a request changes nothing until Allow writes it, over the file as it was shown")
    func requestInFile() async throws {
        let root = try projectFolder(config: #"{"setup": "make up", "teardown": "make down\n", "custom": 1}"#)
        let harness = Harness(root: root)
        let project = await harness.open()
        let file = try #require(project.settings.snapshot().approvable)
        project.updatePreferences { entry in
            entry.approvedCommands = [file]
            entry.ask([.setup: "npm ci"])
        }
        let bytes = try Data(contentsOf: root.appending(path: WorkspaceConfig.relativePath))
        #expect(project.settings.snapshot().setup == "make up" && project.settings.snapshot().runsWithoutAsking)

        let stale = try asked(project)
        try write(WorkspaceConfig.relativePath, #"{"setup": "make hand", "teardown": "make down\n"}"#, in: root)
        #expect(!(await project.settings.answerAllow(stale)))
        #expect(project.notice == .failure(title: "Not allowed", detail: "It changed since it was shown."))

        try bytes.write(to: root.appending(path: WorkspaceConfig.relativePath))
        await project.settings.reload()
        #expect(await project.settings.answerAllow(try asked(project)))
        let config = try WorkspaceConfig.decode(
            try Data(contentsOf: root.appending(path: WorkspaceConfig.relativePath))
        )
        #expect(config.setup == "npm ci" && config.teardown == "make down\n")
        let after = project.settings.snapshot()
        #expect(after.asked == nil && after.isApproved && after.runsWithoutAsking)
    }

    @Test("Save as… keeps the request out of the file, and a move back to this Mac keeps it waiting")
    func requestMovesAlong() async throws {
        let root = try projectFolder(scripts: ["setup.sh": "echo one\n"])
        let harness = Harness(root: root)
        let project = try await allowedProject(harness, asking: [.setup: "npm ci", .teardown: nil])
        let request = try asked(project).request
        #expect(await project.settings.saveWorkspaceFile())
        var settings = project.settings.snapshot()
        #expect(settings.source == .repoFile && settings.teardown == "make down" && settings.runsWithoutAsking)
        #expect(settings.asked?.request == request && settings.asked?.changed == [.setup, .teardown])

        #expect(await project.settings.moveWorkspaceSettingsToThisMac())
        settings = project.settings.snapshot()
        #expect(settings.source == .drakkar && settings.setup == "sh .drakkar/workspace/setup.sh")
        #expect(settings.runsWithoutAsking && settings.asked?.request == request)
    }

    @Test("Allow that cannot write the file says so and leaves the request waiting")
    func allowCannotWrite() async throws {
        let root = try projectFolder(config: #"{"setup": "make up"}"#)
        let harness = Harness(root: root)
        let project = await harness.open()
        project.updatePreferences { $0.ask([.setup: "npm ci"]) }
        let folder = root.appending(path: ".drakkar/workspace").path(percentEncoded: false)
        try FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: folder)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder) }
        #expect(!(await project.settings.answerAllow(try asked(project))))
        #expect(project.notice != nil && project.settings.snapshot().asked != nil)
    }

    // MARK: - Old records

    @Test("What Drakkar 0.8.0 kept as an agent's becomes a request once the project's files are read")
    func oldRecordBecomesRequest() async throws {
        let harness = Harness(root: try projectFolder())
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.setupCommand = "make up"
            entry.pendingCommands = PendingWorkspaceCommands(
                by: .agent(.claude),
                setup: "npm ci",
                teardown: nil,
                waiting: [.setup]
            )
        }
        #expect(!project.settings.snapshot().runsWithoutAsking)
        await project.settings.reload()
        let settings = project.settings.snapshot()
        #expect(settings.pending == nil && settings.setup == "make up" && settings.runsWithoutAsking)
        #expect(settings.asked?.commands.setup == "npm ci")
        #expect(AgentRequestText.author(try asked(project).request.author, now: .now) == "claude")
    }

    // MARK: - Words

    @Test("The notice and the box name one command or several, with their labels where no field shows them")
    func words() throws {
        let working = WorkspaceCommands(setup: "make up", teardown: "make down")
        let asked = { (entry: ProjectPreferences) in
            entry.commandsRequest.flatMap { AskedWorkspaceCommands($0, over: working) }
        }
        var entry = ProjectPreferences(root: URL(filePath: "/p"))
        entry.ask([.setup: "npm ci"])
        let one = try #require(asked(entry))
        #expect(one.text.title(by: .claude, of: one.names) == "claude wants to change a command · Setup")
        #expect(
            one.text.head(hasRows: true)
                == "The agent wants to change this command. It works as it is until you allow it:"
        )
        #expect(one.rows(overField: true) == [AllowRow("npm ci", in: .added), AllowRow("make up", in: .removed)])
        #expect(one.rows(overField: false).map(\.caption) == ["Added · Setup", "Removed · Setup"])

        entry.ask([.setup: nil, .teardown: nil])
        let two = try #require(asked(entry))
        #expect(two.text.title(by: .claude, of: two.names) == "claude wants to remove commands · Setup and teardown")
        #expect(
            two.text.head(hasRows: true)
                == "The agent wants to remove these commands. They work as they are until you allow them:"
        )
        #expect(two.rows(overField: true).map(\.caption) == ["Removed · Setup", "Removed · Teardown"])

        entry.ask([.teardown: nil])
        let gone = try #require(asked(entry))
        #expect(gone.rows(overField: true).isEmpty && gone.field == .teardown)

        entry.ask([.fullSetup: "make full"])
        let new = try #require(asked(entry))
        #expect(
            new.text.head(hasRows: true) == "The agent wants to add this command. It works only after you allow it:"
        )
    }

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
}

extension WorkspaceCommands {
    fileprivate static let none = WorkspaceCommands(setup: nil, teardown: nil)
}
