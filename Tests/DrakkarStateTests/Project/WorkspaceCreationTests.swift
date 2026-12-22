import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// The session of the claude tab whose subagents made the agent copies.
private let copySession = "9d3fb0d7-8bac-4fc0-9be4-6c7d8e9fa0b1"

nonisolated private let claude = AgentWorktreeOwner(
    agent: "claude",
    displayName: "Claude",
    isDisposable: true,
    locksCopies: true
)

/// A project folder on disk with a `.drakkar/workspace/workspace.json`.
private func repositoryFolder(config: String?) throws -> URL {
    let root = FileManager.default.temporaryDirectory
        .appending(path: "drakkar-ws-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    if let config {
        let folder = root.appending(path: ".drakkar/workspace", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try Data(config.utf8).write(to: folder.appending(path: "workspace.json"))
    }
    return root
}

@Suite("Creating workspaces")
@MainActor
struct WorkspaceCreationTests {
    @Test("The branch is the typed name as a slug under the type; the folder stays ws-N")
    func typedBranch() async {
        let harness = Harness()
        let project = await harness.open()
        await project.creations.newWorkspace(
            NewWorkspaceRequest(branchType: "feature", branchName: "Login page!", agent: .claude)
        )
        let options = harness.worktrees.createdOptions.withLock { $0.first }
        #expect(options?.name == "ws-1")
        #expect(options?.branch == "feature/login-page")
    }

    @Test("Without a name the branch is the folder's: ws-N")
    func untypedBranch() async {
        let harness = Harness()
        let project = await harness.open()
        await project.creations.newWorkspace(
            NewWorkspaceRequest(branchType: "feature", branchName: "  ", agent: .claude)
        )
        #expect(harness.worktrees.createdOptions.withLock { $0.first?.branch } == nil)
    }

    @Test("Names that cannot be a branch or are taken say so for the form")
    func nameProblems() async {
        let harness = Harness(repository: FakeRepository(branches: ["feature/login"]))
        let project = await harness.open()
        #expect(await project.creations.branchNameProblem(type: "feature", name: nil) == nil)
        #expect(await project.creations.branchNameProblem(type: "feature", name: "  ") == nil)
        #expect(await project.creations.branchNameProblem(type: "feature", name: "fix the bug") == nil)
        #expect(await project.creations.branchNameProblem(type: "feature", name: "!!!") == .noLetters)
        #expect(await project.creations.branchNameProblem(type: "bad type", name: "x") == .invalid("bad type/x"))
        #expect(await project.creations.branchNameProblem(type: "feature", name: "Login") == .taken("feature/login"))
        #expect(await project.creations.branchNameProblem(type: "fix", name: "Login") == nil)
        #expect(BranchNameProblem.taken("a").message == "A branch named a exists already")
        // A taken branch stops the creation before git runs.
        await project.creations.newWorkspace(
            NewWorkspaceRequest(branchType: "feature", branchName: "login", agent: .claude)
        )
        #expect(harness.worktrees.createdOptions.withLock { $0.isEmpty })
        #expect(project.creations.pending.isEmpty)
        guard case .failure(_, let detail) = project.notice else {
            Issue.record("expected a notice")
            return
        }
        #expect(detail == "A branch named feature/login exists already")
    }

    @Test("A failed branch retries under the suggested branch name")
    func retryBranch() async throws {
        let harness = Harness()
        let project = await harness.open()
        harness.worktrees.failNext.withLock { $0 = true }
        await project.creations.newWorkspace(NewWorkspaceRequest(branchName: "login", agent: .claude))
        let error = try #require(project.creations.error)
        #expect(error.suggestedName == "login-2")
        await project.creations.retryWorkspaceWithSuggestedName()
        #expect(harness.worktrees.createdOptions.withLock { $0.first?.branch } == "login-2")
    }

    @Test("A refusal the name did not cause offers the same name again, and Try again keeps it")
    func retrySameName() async throws {
        let harness = Harness()
        let project = await harness.open()
        harness.worktrees.nextError.withLock {
            $0 = .git(.commandFailed(command: "worktree add", status: 1, message: "post-checkout: refused"))
        }
        await project.creations.newWorkspace(NewWorkspaceRequest(branchName: "login", agent: .claude))
        let error = try #require(project.creations.error)
        #expect(error.cause == .other)
        #expect(error.explanation == "Git refused to create it. Nothing was created.")
        await project.creations.retryWorkspace()
        #expect(project.creations.error == nil)
        #expect(harness.worktrees.createdOptions.withLock { $0.first?.branch } == "login")
    }

    @Test("Only a refused name or branch offers the next name")
    func refusalCauses() {
        let request = NewWorkspaceRequest(branchName: "login", agent: .claude)
        func cause(_ error: any Error) -> WorkspaceRefusalCause {
            WorkspaceCreation.creationError(error, name: "ws-1", agent: .claude, request: request).cause
        }
        func git(_ message: String) -> WorktreeError {
            .git(.commandFailed(command: "worktree add", status: 128, message: message))
        }
        #expect(cause(WorktreeError.nameTaken("login")) == .name)
        #expect(cause(WorktreeError.branchTaken("feature/login")) == .name)
        #expect(cause(WorktreeError.invalidBranch("feature/lo..gin")) == .name)
        #expect(cause(git("fatal: 'main' is already checked out at '/tmp/x'")) == .name)
        #expect(cause(git("fatal: 'feature/login' is already used by worktree at '/tmp/x'")) == .name)
        #expect(cause(git("fatal: a branch named 'feature/login' already exists")) == .name)
        #expect(cause(WorktreeError.fileOperationFailed(path: "/tmp/x", reason: "No space left on device")) == .other)
        #expect(cause(git("error: post-checkout hook exited with status 1")) == .other)
        #expect(cause(WorktreeError.needsWorkspaceRoot) == .other)
    }

    @Test("A workspace of several projects its host did not answer about says whether it may have been made")
    func unansweredGroup() {
        let root = URL(filePath: "/tmp/folder", directoryHint: .isDirectory)
        let request = NewWorkspaceRequest(branchName: "login", agent: .claude)
        func card(_ error: HostError) -> WorkspaceCreationError {
            let failure = GroupCreationError.host(error, root: root)
            return WorkspaceCreation.creationError(failure.error, name: "ws-1", agent: .claude, request: request)
        }
        #expect(card(.offline).explanation == "Not connected. Nothing was created.")
        #expect(card(.outcomeUnknown).explanation == "The result is unknown — check the sidebar before trying again.")
        #expect(card(.internal).explanation == card(.outcomeUnknown).explanation)
        #expect(card(.offline).gitMessage == nil)
        #expect(card(.offline).cause == .other)
    }

    @Test("⌘N hands the project's own preferences on: no copy list means the defaults, not nothing")
    func quickWorkspaceCopies() async {
        let harness = Harness()
        let project = await harness.open()
        #expect(project.settings.snapshot().copy == AgentDefinitions.known.registry.defaultCopy)
        await project.creations.newWorkspace(agent: .claude)
        #expect(harness.worktrees.createdPreferences.withLock { $0.first?.copyPaths } == nil)

        #expect(project.settings.saveWorkspaceSettings(setup: "make", teardown: nil, copy: [".env", ".venv/"]))
        await project.creations.newWorkspace(agent: .claude)
        let preferences = harness.worktrees.createdPreferences.withLock { $0.last }
        #expect(preferences?.copyPaths == [".env", ".venv/"])
        #expect(preferences?.setupCommand == "make")
    }

    @Test("Copy progress shows on the creating row")
    func copyProgress() async {
        let harness = Harness()
        let project = await harness.open()
        harness.worktrees.progressSteps.withLock {
            $0 = [CopyProgress(files: 3, bytes: 1_000), CopyProgress(files: 12, bytes: 50_000)]
        }
        let seen = Mutex<(CopyProgress?, String)>((nil, ""))
        harness.worktrees.duringCreate.withLock { hook in
            hook = {
                _ = await eventually { project.creations.pending.first?.progress?.files == 12 }
                let pending = project.creations.pending.first
                seen.withLock { $0 = (pending?.progress, pending?.note ?? "") }
            }
        }
        await project.creations.newWorkspace(agent: .shell)
        #expect(seen.withLock { $0.0 } == CopyProgress(files: 12, bytes: 50_000))
        #expect(seen.withLock { $0.1 }.hasPrefix("creating… 12 files · "))
        #expect(PendingWorkspace(agent: .shell).note == "creating…")
        #expect(project.creations.pending.isEmpty)
    }

    // MARK: - Set up workspaces for …?

    private static let vendor = NotCopiedEntry(name: "Vendor", isFolder: true, bytes: 133_000_000)

    private func asking(root: URL? = nil) -> Harness {
        Harness(
            root: root,
            workspaceFiles: FakeWorkspaceFiles(entries: [Self.vendor]),
            asksFirstWorkspaceSetup: true
        )
    }

    private func created(_ harness: Harness) -> Int {
        harness.worktrees.createdOptions.withLock { $0.count }
    }

    @Test("The first New workspace of a project never set up asks once; Nothing to set up makes it, never asking again")
    func firstWorkspaceAsks() async throws {
        let harness = asking()
        let project = await harness.open()
        #expect(!project.settings.isSetUp)
        await project.creations.newWorkspace(
            NewWorkspaceRequest(branchType: "feature", branchName: "login", agent: .claude)
        )
        guard case .setUpWorkspaces(let question) = project.dialog else {
            Issue.record("expected the setup question")
            return
        }
        #expect(question.notCopied == [Self.vendor])
        #expect(question.request.branchName == "login")
        #expect(created(harness) == 0)
        // ⌘N again while it is open: still one question, nothing made.
        await project.creations.newWorkspace(
            NewWorkspaceRequest(branchType: "feature", branchName: "login", agent: .claude)
        )
        #expect(created(harness) == 0)

        await project.creations.answerWorkspaceSetup(.nothing)
        #expect(project.dialog == nil)
        #expect(created(harness) == 1)
        #expect(harness.worktrees.createdOptions.withLock { $0.first?.branch } == "feature/login")
        #expect(harness.store.preferences.preferences(for: project.project.root).workspaceSetupAnswered)
        #expect(project.settings.isSetUp)
        await project.creations.newWorkspace(agent: .shell)
        #expect(project.dialog == nil)
        #expect(created(harness) == 2)
    }

    @Test("Esc, Set up… and Ask claude make nothing; only Set up…'s Done and the agent's save mark the project")
    func otherAnswers() async {
        let harness = asking()
        let project = await harness.open()
        for answer in [nil, WorkspaceSetupAnswer.setUp, .askAgent] {
            await project.creations.newWorkspace(agent: .claude)
            #expect(project.dialog != nil)
            if let answer {
                await project.creations.answerWorkspaceSetup(answer)
            } else {
                project.creations.cancelWorkspaceSetupQuestion()
            }
            #expect(project.dialog == nil)
            #expect(created(harness) == 0)
            #expect(!harness.store.preferences.preferences(for: project.project.root).workspaceSetupAnswered)
        }
        // An answer with no question open does nothing.
        await project.creations.answerWorkspaceSetup(.nothing)
        #expect(created(harness) == 0)
        #expect(!project.settings.isSetUp)
    }

    @Test("Settings kept in Drakkar, .worktreeinclude or .drakkar/workspace/workspace.json: no question")
    func setUpProjectsDoNotAsk() async throws {
        let kept: [(inout ProjectPreferences) -> Void] = [
            { $0.setupCommand = "make" },
            { $0.teardownCommand = "make clean" },
            { $0.copyPaths = [".env"] },
            { $0.approvedCommands = [WorkspaceCommands(setup: "make", teardown: nil)] },
        ]
        for change in kept {
            let harness = asking()
            let project = await harness.open()
            project.updatePreferences(change)
            await project.creations.newWorkspace(agent: .shell)
            #expect(project.dialog == nil)
            #expect(created(harness) == 1)
        }
        let include = try repositoryFolder(config: nil)
        defer { try? FileManager.default.removeItem(at: include) }
        try Data("vendor/\n".utf8).write(to: include.appending(path: ".worktreeinclude"))
        let file = try repositoryFolder(config: #"{"setup": "make"}"#)
        defer { try? FileManager.default.removeItem(at: file) }
        for root in [include, file] {
            let harness = asking(root: root)
            let project = await harness.open()
            await project.creations.newWorkspace(agent: .shell)
            #expect(project.dialog == nil)
            #expect(created(harness) == 1)
        }
        // A blank setup kept in Drakkar is no setup.
        let harness = asking()
        let project = await harness.open()
        project.updatePreferences { $0.setupCommand = "  " }
        #expect(!project.settings.isSetUp)
    }

    @Test("Off, as in tests by default, New workspace never asks")
    func questionOff() async {
        let harness = Harness(workspaceFiles: FakeWorkspaceFiles(entries: [Self.vendor]))
        let project = await harness.open()
        await project.creations.newWorkspace(agent: .shell)
        #expect(project.dialog == nil)
        #expect(created(harness) == 1)
    }

    @Test("Not copied yet lists names with their sizes when counted")
    func notCopiedList() {
        let env = NotCopiedEntry(name: ".env", isFolder: false, bytes: nil)
        #expect(NotCopiedEntry.list([Self.vendor, env]) == "Vendor (133 MB), .env")
        #expect(NotCopiedEntry.list([]).isEmpty)
    }
}

@Suite("Workspace settings of a project")
@MainActor
struct WorkspaceSettingsTests {
    @Test("Drakkar's own settings are editable; an empty command clears it")
    func ownSettings() async throws {
        let harness = Harness(root: try repositoryFolder(config: nil))
        let project = await harness.open()
        var settings = project.settings.snapshot()
        #expect(settings.source == .drakkar)
        #expect(settings.setup == nil)
        #expect(settings.isApproved)
        #expect(project.settings.saveWorkspaceSettings(setup: " npm i ", teardown: "npm run down", copy: [".env"]))
        settings = project.settings.snapshot()
        #expect(settings.setup == "npm i")
        #expect(settings.teardown == "npm run down")
        #expect(settings.copy == [".env"])
        #expect(
            project.settings.saveWorkspaceSettings(
                setup: "  ",
                teardown: nil,
                copy: AgentDefinitions.known.registry.defaultCopy
            )
        )
        settings = project.settings.snapshot()
        #expect(settings.setup == nil)
        #expect(settings.copy == AgentDefinitions.known.registry.defaultCopy)
        let saved = harness.store.preferences.preferences(for: project.project.root)
        #expect(saved.copyPaths == nil)
    }

    @Test("The repository's file wins, is read-only and waits for approval")
    func repositoryFile() async throws {
        let config = #"{"setup": "make up", "teardown": "make down", "copy": [".env"]}"#
        let harness = Harness(root: try repositoryFolder(config: config))
        let project = await harness.open()
        let settings = project.settings.snapshot()
        #expect(settings.source == .repoFile)
        #expect(settings.setup == "make up")
        #expect(settings.teardown == "make down")
        #expect(settings.copy == [".env"])
        #expect(settings.copyFromRepository)
        #expect(!settings.isApproved)
        #expect(!project.settings.saveWorkspaceSettings(setup: "other", teardown: nil, copy: []))
        #expect(project.settings.snapshot().setup == "make up")
        // The card holding the edits says so (WorkspaceSettingsDraft); the window gets no notice.
        #expect(project.notice == nil)
    }

    @Test("Approving stores the exact commands, runs the waiting setup and starts the agent")
    func approve() async throws {
        let config = #"{"setup": "make up"}"#
        let harness = Harness(root: try repositoryFolder(config: config))
        let project = await harness.open()
        let commands = try #require(project.settings.snapshot().repositoryCommands)
        let hash = commands.hash
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        await project.creations.newWorkspace(agent: .claude)

        let pending = try #require(project.setups.approval)
        #expect(pending.command == "make up")
        #expect(pending.hash == hash)
        #expect(project.workspaces.map(\.folderName) == ["ws-1"])
        #expect(project.tabState.tab(for: project.workspaces[0]) == nil)
        #expect(project.creations.pending.isEmpty)

        await project.setups.approveSetup(hash: hash)
        #expect(project.setups.approval == nil)
        #expect(harness.store.preferences.preferences(for: project.project.root).approvedCommands == [commands])
        #expect(harness.worktrees.setupRuns.withLock { $0 } == [pending.workspace])
        #expect(project.tabState.tab(for: project.workspaces[0]) != nil)
        #expect(project.settings.snapshot().isApproved)
    }

    @Test("A setup that fails keeps claude waiting in a shell tab with the Setup failed strip")
    func approvedSetupFails() async throws {
        let harness = Harness(root: try repositoryFolder(config: #"{"setup": "make up"}"#))
        let project = await harness.open()
        let commands = try #require(project.settings.snapshot().repositoryCommands)
        let hash = commands.hash
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        harness.worktrees.setupResult.withLock {
            $0 = .finished(ProcessResult(status: 2, stdout: Data("one\ntwo\n".utf8), stderr: Data("bad\n".utf8)))
        }
        await project.creations.newWorkspace(agent: .claude)
        await project.setups.approveSetup(hash: hash)
        let workspace = project.workspaces[0]
        guard case .failed(let failure) = project.setups.status(at: workspace.path) else {
            Issue.record("expected a failed setup")
            return
        }
        #expect(failure.code == 2)
        #expect(failure.output == "one\ntwo\nbad")
        #expect(!failure.agentRuns)
        let tab = try #require(project.tabState.tab(for: workspace))
        #expect(tab.orderedPanes.map(\.kind) == [.shell])
        #expect(project.setups.setupStrip(in: tab)?.pane.id == failure.shellPaneID)

        harness.worktrees.setupResult.withLock { $0 = .finished(ProcessResult(status: 0)) }
        await project.setups.runFailedSetupAgain(in: workspace.path)
        #expect(project.setups.status(at: workspace.path) == nil)
        #expect(project.tabs(for: workspace).count == 1)
        #expect(tab.orderedPanes.map(\.kind) == [.claude])
    }

    @Test("Start claude anyway turns the waiting shell into claude; a shell that did not start says why")
    func startAnyway() async throws {
        let harness = Harness()
        let project = await harness.open()
        harness.worktrees.createSetup.withLock { $0 = .couldNotStart(reason: "no shell") }
        await project.creations.newWorkspace(agent: .claude)
        let workspace = project.workspaces[0]
        guard case .failed(let failure) = project.setups.status(at: workspace.path) else {
            Issue.record("expected a failed setup")
            return
        }
        #expect(failure.code == nil)
        #expect(failure.output == "no shell")
        project.setups.startAgentDespiteSetup(in: workspace.path)
        #expect(project.setups.status(at: workspace.path) == nil)
        #expect(project.tabState.tab(for: workspace)?.orderedPanes.map(\.kind) == [.claude])
    }

    @Test("Setup output keeps its last 200 lines")
    func outputTail() {
        let text = (1...250).map(String.init).joined(separator: "\n") + "\n"
        let tail = WorkspaceSetups.tail(text).split(separator: "\n")
        #expect(tail.count == 200)
        #expect(tail.first == "51")
        #expect(tail.last == "250")
    }

    @Test("Skip starts the agent without the setup and remembers the commands as skipped")
    func skip() async throws {
        let harness = Harness(root: try repositoryFolder(config: #"{"setup": "make up", "teardown": "make down"}"#))
        let project = await harness.open()
        let commands = try #require(project.settings.snapshot().repositoryCommands)
        let hash = commands.hash
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        await project.creations.newWorkspace(agent: .claude)
        #expect(project.setups.approval != nil)
        project.setups.skipSetup(hash: try #require(project.setups.approval).hash)
        #expect(project.setups.approval == nil)
        #expect(harness.worktrees.setupRuns.withLock { $0.isEmpty })
        #expect(project.tabState.tab(for: project.workspaces[0]) != nil)
        #expect(harness.store.preferences.preferences(for: project.project.root).approvedCommands.isEmpty)
        let settings = project.settings.snapshot()
        #expect(settings.isSkipped)
        #expect(!settings.isApproved)
        #expect(harness.store.preferences.preferences(for: project.project.root).skippedCommands == [commands])
        let workspace = project.workspaces[0]
        guard case .skipped(let skipped) = project.setups.status(at: workspace.path) else {
            Issue.record("expected a skipped setup")
            return
        }
        #expect(skipped.summary == "make up")

        // Run setup now asks again, and its answer starts no second agent.
        await project.setups.runSkippedSetup(in: workspace.path)
        let again = try #require(project.setups.approval)
        #expect(!again.startsAgent)
        await project.setups.approveSetup(hash: hash)
        #expect(!project.settings.snapshot().isSkipped)
        #expect(harness.worktrees.setupRuns.withLock { $0 } == [workspace.path])
        #expect(project.setups.status(at: workspace.path) == nil)
        #expect(project.tabs(for: workspace).count == 1)
    }

    @Test("After Skip a new workspace neither asks nor runs the same commands; changed ones ask again")
    func skipRemembered() async throws {
        let harness = Harness(root: try repositoryFolder(config: #"{"setup": "make up", "teardown": "make down"}"#))
        let project = await harness.open()
        let commands = try #require(project.settings.snapshot().repositoryCommands)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        await project.creations.newWorkspace(agent: .claude)
        let first = try #require(project.workspaces.first)
        project.setups.skipSetup(hash: try #require(project.setups.approval).hash)

        await project.creations.newWorkspace(agent: .claude)
        #expect(project.setups.approval == nil)
        #expect(harness.worktrees.setupRuns.withLock { $0.isEmpty })
        #expect(harness.store.preferences.preferences(for: project.project.root).approvedCommands.isEmpty)
        let second = try #require(project.workspaces.first { $0 !== first })
        #expect(project.tabState.tab(for: second)?.agentPane != nil)
        guard case .skipped(let skipped) = project.setups.status(at: second.path) else {
            Issue.record("expected a skipped setup")
            return
        }
        #expect(skipped.summary == "make up")

        var changed = commands
        changed.files[".drakkar/workspace/setup.sh"] = "changed"
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: changed) }
        await project.creations.newWorkspace(agent: .claude)
        #expect(project.setups.approval?.commands == changed)
    }

    @Test("While Run setup now asks about skipped commands again, a new workspace with them joins that question")
    func skippedJoinsOpenQuestion() async throws {
        let harness = Harness(root: try repositoryFolder(config: #"{"setup": "make up"}"#))
        let project = await harness.open()
        let commands = try #require(project.settings.snapshot().repositoryCommands)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        await project.creations.newWorkspace(agent: .claude)
        let first = try #require(project.workspaces.first)
        project.setups.skipSetup(hash: try #require(project.setups.approval).hash)
        await project.setups.runSkippedSetup(in: first.path)
        #expect(project.setups.approval != nil)

        await project.creations.newWorkspace(agent: .claude)
        let second = try #require(project.workspaces.first { $0 !== first })
        #expect(project.setups.approvals.count == 1)
        #expect(project.setups.waitsForApproval(second.path))
        #expect(project.setups.status(at: second.path) == nil)
        #expect(project.tabState.tab(for: second) == nil)

        await project.setups.approveSetup(hash: try #require(project.setups.approval).hash)
        #expect(Set(harness.worktrees.setupRuns.withLock { $0 }) == [first.path, second.path])
        #expect(project.tabState.tab(for: second)?.agentPane != nil)
    }

    @Test("Run on the question Run setup now asked starts no setup in a workspace whose removal began meanwhile")
    func approvedWhileRemoved() async throws {
        let harness = Harness(root: try repositoryFolder(config: #"{"setup": "make up"}"#))
        let project = await harness.open()
        let commands = try #require(project.settings.snapshot().repositoryCommands)
        harness.worktrees.createSetup.withLock { $0 = .needsApproval(command: "make up", commands: commands) }
        await project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        project.setups.skipSetup(hash: try #require(project.setups.approval).hash)
        await project.setups.runSkippedSetup(in: workspace.path)
        let question = try #require(project.setups.approval)
        // A setup waiting for the answer does not hold a Delete back.
        #expect(!project.setups.runsCommand(at: workspace.path))
        project.removals.removingWorktrees.insert(PathKey.normalized(workspace.path))

        await project.setups.approveSetup(hash: question.hash)
        #expect(harness.worktrees.setupRuns.withLock { $0 }.isEmpty)
        #expect(project.setups.runningSetup(at: workspace.path) == nil && project.setups.tasks.isEmpty)
        #expect(project.setups.approvals.isEmpty)
    }

    @Test("Run on the question Run setup now asked starts no second setup where one started meanwhile")
    func approvedWhileRunning() async throws {
        let harness = Harness()
        let project = await harness.open()
        project.updatePreferences { entry in
            entry.pendingCommands = PendingWorkspaceCommands(by: .agent(.claude), setup: "make up", teardown: nil)
        }
        let commands = try #require(project.settings.snapshot().approvable)
        harness.worktrees.createSetup.withLock {
            $0 = .needsApproval(command: "make up", commands: commands, origin: .agent(.claude))
        }
        await project.creations.newWorkspace(agent: .claude)
        let workspace = try #require(project.workspaces.first)
        project.setups.skipSetup(hash: try #require(project.setups.approval).hash)
        await project.setups.runSkippedSetup(in: workspace.path)
        let question = try #require(project.setups.approval)

        // Done makes the setup the user's own: Run setup now runs it at once while the question stays open.
        project.updatePreferences { entry in
            entry.pendingCommands = nil
            entry.setupCommand = "make mine"
        }
        harness.worktrees.setupRunsUntilStopped.withLock { $0 = ("make mine", "") }
        let running = Task { await project.setups.runSkippedSetup(in: workspace.path) }
        #expect(await eventually { !harness.worktrees.setupRuns.withLock { $0 }.isEmpty })
        // A second setup, were one to start, ends at once rather than holding the test.
        harness.worktrees.setupRunsUntilStopped.withLock { $0 = nil }

        await project.setups.approveSetup(hash: question.hash)
        #expect(harness.worktrees.setupRuns.withLock { $0 } == [workspace.path])
        #expect(project.setups.runningSetup(at: workspace.path) == "make mine")
        #expect(project.setups.approvals.isEmpty)
        running.cancel()
        await running.value
    }
}

@Suite("Quit with agents' copies")
@MainActor
struct QuitCopiesTests {
    @Test("Only Drakkar's own work in a copy counts: not someone else's claude or process, a dead lock or a tab")
    func workingCopies() async {
        let harness = Harness()
        let outside = harness.addAgentCopy("agent-a", parent: harness.root)
        let own = harness.addAgentCopy("agent-b", parent: harness.root)
        let dead = harness.addAgentCopy("agent-c", parent: harness.root)
        let tabbed = harness.addAgentCopy("agent-d", parent: harness.root)
        // A claude started in another terminal works in agent-a: it goes on after Drakkar quits.
        harness.occupancy.reasons.withLock {
            $0[outside] = [.agentLock(agent: .claude, alive: true), .process(pid: 41, name: "claude")]
        }
        harness.occupancy.drakkarWork.withLock {
            $0[own] = [.process(pid: 42, name: "node")]
            $0[dead] = [.agentLock(agent: .claude, alive: false)]
            $0[tabbed] = [.process(pid: 43, name: "zsh")]
        }
        let project = await harness.open()
        project.tabState.addTab(in: tabbed, kind: .shell, start: nil)
        #expect(harness.store.hasAgentCopies)
        // The sidebar's check sees agent-a busy, but that is not work quitting stops.
        #expect(project.agentWorktrees.values.joined().first { $0.path == outside }?.copyState == .working)
        #expect(harness.store.workingCopies.isEmpty)
        #expect(!harness.store.shouldConfirmQuit)

        await harness.store.refreshWorkingCopies(timeout: .seconds(5))
        #expect(harness.store.workingCopies.map(\.name) == ["agent-b"])
        #expect(harness.store.workingCopiesNote == "1 agent worktree still working")
        #expect(harness.store.shouldConfirmQuit)

        // Now a claude of Drakkar's own panes holds agent-a's lock.
        harness.occupancy.drakkarWork.withLock { $0[outside] = [.agentLock(agent: .claude, alive: true)] }
        await harness.store.refreshWorkingCopies(timeout: .seconds(5))
        #expect(harness.store.workingCopiesNote == "2 agent worktrees still working")
    }

    /// An agent's copy with the marker of subagent `id` of session `copySession`, and a working claude tab on it.
    private func subagentCopy(_ harness: Harness, id: String) async -> (ProjectStore, PaneModel)? {
        let marker = DrakkarWorktreeMarker(
            id: UUID(),
            projectRoot: harness.root.path(percentEncoded: false),
            name: "agent-\(id)",
            branch: "worktree-agent-\(id)",
            base: "def",
            createdBy: .subagent,
            agentName: "agent-\(id)",
            sessionID: copySession
        )
        harness.addAgentCopy("agent-\(id)", parent: harness.root, marker: marker)
        let project = await harness.open()
        guard let pane = project.newClaudeTab(session: copySession).agentPane, await eventually({ pane.command != nil })
        else {
            return nil
        }
        harness.store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: copySession, agentID: pane.agentID))
        harness.store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: copySession, agentID: pane.agentID))
        return (project, pane)
    }

    private func start(_ harness: Harness, _ id: String, in pane: PaneModel) {
        harness.store.handle(
            ClaudeHookEvent(name: .subagentStart, sessionID: copySession, agentID: pane.agentID, subagentID: id)
        )
    }

    @Test("A copy whose subagent runs counts at once, and not after the subagent stops")
    func runningSubagent() async throws {
        let harness = Harness()
        let (_, pane) = try #require(await subagentCopy(harness, id: "a1"))
        #expect(harness.store.workingCopies.isEmpty)

        start(harness, "a1", in: pane)
        #expect(harness.store.workingCopies.map(\.name) == ["agent-a1"])
        #expect(harness.store.shouldConfirmQuit)

        harness.store.handle(
            ClaudeHookEvent(name: .subagentStop, sessionID: copySession, agentID: pane.agentID, subagentID: "a1")
        )
        #expect(harness.store.workingCopies.isEmpty)
    }

    @Test("A subagent with no SubagentStop stops counting once its claude exits or its session ends")
    func subagentOfEndedClaude() async throws {
        let harness = Harness()
        let (project, pane) = try #require(await subagentCopy(harness, id: "a2"))
        start(harness, "a2", in: pane)
        #expect(harness.store.workingCopies.map(\.name) == ["agent-a2"])
        project.panePrograms.paneExited(pane, code: 1)
        #expect(harness.store.workingCopies.isEmpty)

        let other = Harness()
        let (_, second) = try #require(await subagentCopy(other, id: "a3"))
        start(other, "a3", in: second)
        other.store.handle(
            ClaudeHookEvent(name: .sessionEnd, sessionID: copySession, agentID: second.agentID, reason: "other")
        )
        #expect(other.store.workingCopies.isEmpty)
    }

    @Test("A subagent Esc stopped no longer counts; a background one counts while its pane waits for a prompt")
    func interruptedAndBackgroundSubagents() async throws {
        let harness = Harness()
        let (_, pane) = try #require(await subagentCopy(harness, id: "a4"))
        start(harness, "a4", in: pane)
        // Esc sends no hook; the registry says the claude is idle.
        #expect(
            await harness.list([
                AgentPresence(
                    pid: 7,
                    sessionID: copySession,
                    status: .idle,
                    statusUpdatedAt: Date().addingTimeInterval(1)
                )
            ])
        )
        #expect(await eventually { !pane.displayStatus.isBusy })
        #expect(harness.store.workingCopies.isEmpty)
        // The next prompt ends what Esc left running.
        harness.store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: copySession, agentID: pane.agentID))
        #expect(harness.store.workingCopies.isEmpty)

        start(harness, "a4", in: pane)
        harness.store.handle(
            ClaudeHookEvent(
                name: .postToolUse,
                sessionID: copySession,
                agentID: pane.agentID,
                toolName: "Agent",
                toolAgentID: "a4",
                toolStatus: "async_launched"
            )
        )
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: copySession, agentID: pane.agentID))
        #expect(pane.displayStatus == .waiting(agents: 1))
        #expect(harness.store.workingCopies.map(\.name) == ["agent-a4"])
    }

    @Test("A copy's row says working while its subagent runs, and after Esc as Clean up has it; not once it stopped")
    func copyRowWhileSubagentRuns() async throws {
        let harness = Harness()
        let (project, pane) = try #require(await subagentCopy(harness, id: "a6"))
        let copy = try #require(project.agentWorktrees(of: project.main).first)
        // Its session is live and Drakkar has not heard of the subagent yet: it may work there.
        #expect(project.agentCopies.copyState(of: copy) == .working)
        let runs = harness.store.agentRuns.subagentRuns
        start(harness, "a6", in: pane)
        #expect(harness.store.agentRuns.subagentRuns > runs)
        #expect(project.agentCopies.copyState(of: copy) == .working)
        harness.store.handle(
            ClaudeHookEvent(name: .subagentStop, sessionID: copySession, agentID: pane.agentID, subagentID: "a6")
        )
        #expect(project.agentCopies.copyState(of: copy) != .working)

        let other = Harness()
        let (second, secondPane) = try #require(await subagentCopy(other, id: "a7"))
        let secondCopy = try #require(second.agentWorktrees(of: second.main).first)
        start(other, "a7", in: secondPane)
        #expect(second.agentCopies.copyState(of: secondCopy) == .working)
        // Esc sends no SubagentStop: the subagent may still work there, so the copy stays out of Clean up.
        other.store.handle(
            ClaudeHookEvent(name: .userPromptSubmit, sessionID: copySession, agentID: secondPane.agentID)
        )
        #expect(second.agentCopies.copyState(of: secondCopy) == .working)
    }

    @Test("A background subagent whose SubagentStart comes after its Agent call returned keeps its copy working")
    func lateStartOfBackgroundSubagent() async throws {
        let harness = Harness()
        let (project, pane) = try #require(await subagentCopy(harness, id: "a8"))
        let copy = try #require(project.agentWorktrees(of: project.main).first)
        harness.store.handle(
            ClaudeHookEvent(
                name: .postToolUse,
                sessionID: copySession,
                agentID: pane.agentID,
                toolName: "Agent",
                toolAgentID: "a8",
                toolStatus: "async_launched"
            )
        )
        start(harness, "a8", in: pane)
        // The main agent's turn ends; the subagent goes on in the background.
        harness.store.handle(ClaudeHookEvent(name: .stop, sessionID: copySession, agentID: pane.agentID))
        #expect(project.agentCopies.copyState(of: copy) == .working)
    }

    @Test("Without the setting there is no question; without copies there is nothing to check")
    func quiet() async {
        let harness = Harness()
        let live = harness.addAgentCopy("agent-a", parent: harness.root)
        harness.occupancy.drakkarWork.withLock { $0[live] = [.agentLock(agent: .claude, alive: true)] }
        _ = await harness.open()
        await harness.store.refreshWorkingCopies(timeout: .seconds(5))
        #expect(harness.store.shouldConfirmQuit)
        var settings = harness.store.settings
        settings.askBeforeQuitWhileWorking = false
        await harness.store.appSettings.save(settings)
        #expect(!harness.store.shouldConfirmQuit)

        let empty = Harness()
        _ = await empty.open()
        #expect(!empty.store.hasAgentCopies)
        #expect(empty.store.workingCopiesNote == nil)
    }
}
