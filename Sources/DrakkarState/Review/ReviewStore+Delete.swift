import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// The repository a removal reads, open in Drakkar or not: a project of a workspace of several repositories
/// may be one no store reads.
struct RemovalContext {
    var root: URL
    var services: StoreServices
    /// Where its workspaces live, `nil` to read it.
    var layout: WorktreeLayout?
    var settings: Settings
    /// Its teardown command and approvals.
    var preferences: ProjectPreferences
    /// Normalized paths of its worktrees that have Drakkar tabs.
    var tabPaths: Set<String>
    /// The first line of each setup or full setup running in its workspaces, by normalized path.
    var runningSetups: [String: String] = [:]
    /// Normalized paths of its workspaces whose full setup runs.
    var runningFullSetups: Set<String> = []
    /// The branch work is measured against: commits not in it are lost with a deleted branch.
    var base: String
    /// The tokens this Drakkar's agents carry (``AppStore/agentTokens``): a process outside its tabs that
    /// carries one was left behind by one of them.
    var agentTokens: Set<String> = []

    /// The context of an open project.
    init(project: ProjectStore, base: String) {
        root = project.project.root
        services = project.services
        layout = project.worktreeLayout
        settings = project.app?.settings ?? Settings()
        preferences = project.app?.preferences(for: root) ?? ProjectPreferences(root: root)
        tabPaths = Set(project.tabs.map { PathKey.normalized($0.workspacePath) })
        // A full setup never runs beside the setup: Delete stops it the same way.
        runningSetups = project.runningSetups.merging(project.runningFullSetups) { setup, _ in setup }
        runningFullSetups = Set(project.runningFullSetups.keys).subtracting(project.runningSetups.keys)
        self.base = base
        agentTokens = project.app?.agentTokens ?? []
    }

    /// The context of a project that is not open: nothing is known yet and it has no tabs.
    init(closedProjectAt root: URL, base: String, app: AppStore, services: StoreServices) {
        self.root = root
        self.services = services
        layout = nil
        settings = app.settings
        preferences = app.preferences(for: root)
        tabPaths = []
        self.base = base
        agentTokens = app.agentTokens
    }

    /// Returns the context of the project at `root`: the open one, else one read from disk.
    static func at(_ root: URL, base: String, app: AppStore, services: StoreServices) -> RemovalContext {
        if let project = app.project(at: root) {
            return RemovalContext(project: project, base: base)
        }
        return RemovalContext(closedProjectAt: root, base: base, app: app, services: services)
    }

    /// Reads the worktrees a removal of the worktree at `path` takes from a fresh worktree list of the
    /// repository, open in Drakkar or not.
    func snapshot(of path: URL, mergedTip: String?) async throws -> RemovalSnapshot {
        let services = services
        let root = root
        let layout: WorktreeLayout
        if let known = self.layout {
            layout = known
        } else {
            layout = try await services.worktrees.layout(for: root, settings: settings)
        }
        let preferences = preferences
        let worktrees = services.worktrees
        let workspaceSettings = services.workspaceSettings
        let agents = services.agents
        var reader = RemovalReader(
            root: root,
            inventory: services.inventory,
            occupancy: services.occupancy,
            leftBehind: services.leftBehind,
            git: services.git,
            rootLinks: { paths, folder, root in await worktrees.rootLinks(among: paths, in: folder, root: root) },
            teardown: {
                let files = try await workspaceSettings.files(of: root, copyListFiles: agents.copyListFiles)
                return ProjectWorkspaceSettings.read(files, preferences: preferences, agents: agents).teardown
            },
            base: base
        )
        reader.tabPaths = tabPaths
        reader.runningSetups = runningSetups
        reader.runningFullSetups = runningFullSetups
        reader.agentTokens = agentTokens
        return try await reader.snapshot(of: path, layout: layout, mergedTip: mergedTip)
    }
}

extension ReviewStore {
    // MARK: - Delete

    /// Opens the Delete dialog for a workspace, an agent's copy or an external worktree.
    ///
    /// This Mac's host reads the worktrees removed with it, what keeps each busy, the work each holds and what the
    /// removal needs (``beginDeleteInHost(_:)``); the dialog's ``DeleteFacts/outcome`` says whether the user must
    /// confirm first.
    package func beginDelete(_ workspace: WorkspaceModel) async {
        // A workspace of several repositories goes with all its projects: ``runGroupDelete(_:choice:)``.
        guard !workspace.isMain, let project, project.workspaceGroup(of: workspace) == nil else { return }
        await beginDeleteInHost(workspace)
    }

    /// Deletes the worktree of the open Delete dialog as the user chose, through this Mac's host: teardown, the
    /// worktrees in it, its folder, its tabs and, as `choice` says, its branch.
    ///
    /// Everything is read again first. When the worktrees now hold work or are busy beyond what the
    /// dialog showed, nothing is removed and the dialog shows the new state.
    package func runDelete(choice: RemovalChoice) async {
        guard case .delete(let facts) = dialog, !isRunning, project?.workspaceGroup(of: facts.workspace) == nil,
            let key = facts.hostKey
        else { return }
        await runDeleteInHost(facts, key: key, choice: choice)
    }

    /// Stops the setups `facts` found running, in whichever open project runs each, and returns once they
    /// ended: the dialog said so and the user went on with Delete anyway.
    func stopSetups(in facts: DeleteFacts) async {
        let members = facts.snapshot.members
        let running = members.filter { member in
            member.busy.contains { if case .setup = $0 { true } else { false } }
        }
        for member in running {
            for store in project?.app?.allStores ?? [] {
                await store.stopSetup(at: member.path)
            }
        }
    }

    /// The notice when a Merge or Delete finds the workspace already being merged or removed, by the
    /// user or by Drakkar's removal of a merged child.
    static func busyNotice(_ workspace: WorkspaceModel, _ outcome: String) -> ReviewNotice {
        .failure(
            title: "\(workspace.name) \(outcome)",
            detail: "It is being merged or removed right now. Try again when that is done."
        )
    }

    /// Stops the processes agents of this Drakkar left running in the worktrees `snapshot` removes, and
    /// returns once they ended.
    ///
    /// - Returns: Those that went and those still running, each as `ugrep (pid 812)`.
    @discardableResult
    func stopLeftBehind(in snapshot: RemovalSnapshot) async -> (stopped: [String], running: [String]) {
        let found = snapshot.leftBehind
        guard !found.isEmpty, let app = project?.app else { return ([], []) }
        let running = await app.services.leftBehind.stop(
            Set(found.map(\.pid)),
            carrying: DrakkarEnvironment.token,
            oneOf: app.agentTokens
        )
        if !running.isEmpty {
            Self.log.error("\(running.count) processes left behind did not stop before Delete")
        }
        let label = { (process: (pid: Int32, name: String)) in "\(process.name) (pid \(process.pid))" }
        return (
            found.filter { !running.contains($0.pid) }.map(label),
            found.filter { running.contains($0.pid) }.map(label)
        )
    }

    /// The title of the notice when a Delete an agent asked for keeps the workspace: after its merge, or
    /// a Delete by itself.
    static func keptTitle(_ name: String, merged: Bool) -> String {
        RemovalSnapshot.keptTitle(name, merged: merged)
    }

    /// True when an agent pane of the tabs in the folders `keys` works or waits.
    static func hasWorkingAgent(in tabs: [TabModel], at keys: Set<String>) -> Bool {
        tabs.filter { keys.contains(PathKey.normalized($0.workspacePath)) }.flatMap(\.orderedPanes).contains {
            $0.kind.isAgent && $0.displayStatus.isBusy
        }
    }

    /// Undo on a Delete notice: moves the folders back from the trash and refreshes the projects.
    ///
    /// The teardown has not run: it waits for the purge. Tabs the user closed do not reopen; the agents' tabs the
    /// Delete closed do, their agents stopped.
    package func undoDelete(_ undo: DeleteUndo) async {
        guard let app = project?.app else { return }
        guard let failures = await app.undoDelete(undo.batch) else {
            notice = .failure(
                title: "\(undo.name) not restored",
                detail: "Undo lasts 2 minutes; the folder is erased for good."
            )
            return
        }
        guard !failures.isEmpty else { return }
        guard !failures.allSatisfy(\.notReached) else {
            // Nothing moved: Undo stays on the notice for when the machine is back.
            notice = .deleted(
                title: "\(undo.name) not restored",
                detail: "Not connected to its machine. Undo again once it is back.",
                teardownFailed: false,
                output: nil,
                undo: undo
            )
            return
        }
        notice = .failure(
            title: "\(undo.name) not restored",
            detail: failures.map { "\($0.record.name): \($0.reason)" }.joined(separator: " ")
        )
    }

    /// Shows a notice for what happened, with Undo when the folders went to the trash; returns false
    /// when the removal stopped.
    ///
    /// A teardown readied for the trash runs at the purge, so a reason it will not run is told in the
    /// future tense; one that ran because a folder was erased instead tells how it ended.
    func report(_ result: RemovalResult, name: String, target: String, undo: DeleteUndo?) -> Bool {
        var title: String?
        // After Undo the agent's edit is not where it was: it says where to look.
        var details = result.steps.compactMap(\.setAside).map { "\($0.file) moved to \($0.folder)/." }
        var stopped: String?
        var teardownFailed = false
        var output: TeardownOutput?
        var undo = undo
        undo?.teardownWaits = result.steps.contains { $0.outcome == .teardownAtPurge }
        for done in result.steps {
            switch (done.step, done.outcome) {
            case (.teardown, .teardown(let outcome)) where !outcome.succeeded:
                let told = Self.teardownReport(outcome, name: name, trashed: undo != nil)
                title = title ?? told.title
                teardownFailed = teardownFailed || told.failed
                details.append(told.detail)
                output = told.output ?? output
            case (.deleteBranch(let branch, _), .failed(let reason)):
                title = title ?? "Deleted \(name); a branch stays"
                details.append("\(branch) not deleted: \(reason)")
            case (.keepBranch(let branch, _), .keptBranch(let commits)):
                title = title ?? "Deleted \(name); a branch stays"
                let only =
                    commits > 0 ? ", " + ReviewNaming.plural(commits, "commit is", "commits are") + " only there" : ""
                details.append("\(branch) is not merged into \(target)\(only).")
            case (let step, .failed(let reason)) where !step.continuesOnFailure:
                stopped = reason
            case (.dropStaleEntry(let url), .failed(let reason)):
                details.append("git's entry for \(url.lastPathComponent) stays: \(reason)")
            default:
                break
            }
        }
        if let stopped {
            notice = .failure(title: "\(name) not deleted", detail: ([stopped] + details).joined(separator: " "))
            return false
        }
        if let title {
            notice = .deleted(
                title: title,
                detail: details.joined(separator: " "),
                teardownFailed: teardownFailed,
                output: output,
                undo: undo
            )
        } else if undo != nil || !details.isEmpty {
            notice = .deleted(
                title: "\(name) deleted",
                detail: details.joined(separator: " "),
                teardownFailed: false,
                output: nil,
                undo: undo
            )
        }
        return true
    }

    /// What the Delete notice says of a teardown that did not succeed: a reason it won't run at the purge
    /// of a `trashed` folder, or how it ended when it ran because the folder was erased; only the latter
    /// is a failure, with a title and its output.
    private static func teardownReport(_ outcome: SetupOutcome, name: String, trashed: Bool) -> TeardownReport {
        if trashed, isRefusal(outcome) {
            return TeardownReport(title: nil, detail: teardownSkipMessage(outcome), failed: false, output: nil)
        }
        return TeardownReport(
            title: "Deleted \(name) · teardown failed",
            detail: teardownMessage(outcome),
            failed: true,
            output: teardownOutput(outcome, workspace: name)
        )
    }

    /// What the Delete notice says of a teardown.
    private struct TeardownReport {
        var title: String?
        var detail: String
        var failed: Bool
        var output: TeardownOutput?
    }

    /// What a teardown that ran printed, for Show full output; `nil` when it did not run or printed nothing.
    private static func teardownOutput(_ outcome: SetupOutcome, workspace: String) -> TeardownOutput? {
        guard case .finished(let result) = outcome else { return nil }
        let printed = ProjectStore.tail(result.stdoutText + result.stderrText)
        return printed.isEmpty ? nil : TeardownOutput(workspace: workspace, text: printed)
    }

    static func teardownMessage(_ outcome: SetupOutcome) -> String {
        let anyway = "the folder and the branch were removed anyway."
        switch outcome {
        case .finished(let result):
            let output = (result.stderrText + "\n" + result.stdoutText)
                .split(separator: "\n")
                .last { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
            return "Teardown exited with code \(result.status); \(anyway)" + (output.map { " \($0)" } ?? "")
        case .cancelled, .timedOut:
            return "Teardown was stopped; \(anyway)"
        case .couldNotStart(let reason):
            return "Teardown did not start (\(reason)); \(anyway)"
        case .keptChanges(let file):
            return "Teardown did not run: \(file) was changed in this workspace; what it cleans up is still there."
        case .needsApproval(_, _, .repository):
            return "Teardown from .drakkar/workspace/workspace.json is not approved, so it did not run."
        case .needsApproval(_, _, .agent):
            return "Teardown waits for Allow, so it did not run."
        case .needsApproval(_, _, .projectFile):
            return "Teardown moved from .drakkar/workspace/workspace.json waits for Allow, so it did not run."
        case .needsApproval(_, _, .thisMac):
            return "Teardown is not approved, so it did not run."
        }
    }

    /// True when `outcome` is a reason the teardown did not start, rather than how a run of it ended.
    private static func isRefusal(_ outcome: SetupOutcome) -> Bool {
        switch outcome {
        case .keptChanges, .needsApproval, .couldNotStart: true
        case .finished, .cancelled, .timedOut: false
        }
    }

    /// Why a teardown Delete readied for the purge will not run, said at Delete.
    static func teardownSkipMessage(_ outcome: SetupOutcome) -> String {
        switch outcome {
        case .keptChanges(let file):
            "Teardown won’t run: \(file) was changed in this workspace; what it cleans up stays."
        case .needsApproval(_, _, .repository):
            "Teardown from .drakkar/workspace/workspace.json is not approved, so it won’t run."
        case .needsApproval(_, _, .agent):
            "Teardown waits for Allow, so it won’t run."
        case .needsApproval(_, _, .projectFile):
            "Teardown moved from .drakkar/workspace/workspace.json waits for Allow, so it won’t run."
        case .needsApproval(_, _, .thisMac):
            "Teardown is not approved, so it won’t run."
        case .couldNotStart(let reason):
            "Teardown won’t run: \(reason)."
        case .finished, .cancelled, .timedOut:
            teardownMessage(outcome)
        }
    }

    static func removalMessage(_ error: any Error) -> String {
        switch error {
        case RemovalReadError.notListed:
            "git no longer lists it. Forget it from the sidebar instead."
        case RemovalReadError.unchecked:
            "Not connected — couldn't check what runs in it."
        case RemovalReadError.plan(let reason):
            RemovalSnapshot.reason(reason)
        case let refusal as GroupDeleteRefusal:
            refusal.reason
        default:
            ProjectStore.message(of: error)
        }
    }
}
