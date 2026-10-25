import DrakkarCore
import DrakkarServices
import Foundation

extension WorkspaceSettingsToolBroker {
    /// `run_workspace_setup`: Run again for an agent, in one workspace of the caller's project; with
    /// `full: true`, Run full setup.
    ///
    /// An agent in a workspace runs its own workspace's setup, the main checkout's agent that of any
    /// workspace of the project. Only a setup the user allowed runs: one waiting for Allow, skipped, not
    /// yet approved or whose `.drakkar/` scripts changed since is refused, not asked about (unless the
    /// scripts change between the check and the run: then "Run this setup?" asks, as on any run; a full
    /// setup is then only refused). The full setup runs only in a workspace whose setup ended well
    /// (``ProjectStore/fullSetupBlock(at:)``). The answer comes when the command ends, or after
    /// ``setupAnswerLimit`` with a line that it still runs.
    func runSetup(_ arguments: [String: LSPAny], for caller: Caller) async -> MCPToolResult {
        let full: Bool
        switch Self.full(in: arguments) {
        case .success(let value): full = value
        case .failure(let refusal): return .error(refusal.message)
        }
        let project = caller.project
        let target: WorkspaceModel
        switch self.target(arguments["workspace"]?.stringValue, for: caller) {
        case .success(let found): target = found
        case .failure(let refusal): return .error(refusal.message)
        }
        let id = project.toolName(of: target)
        if let refusal = Self.refusal(toRun: target, named: id, in: project, full: full) {
            return .error(refusal)
        }
        let started = full ? project.startFullSetup(in: target.path) : project.startSetupAgain(in: target.path)
        let name = full ? "full setup" : "setup"
        switch await wait(for: started) {
        case .ended(nil):
            return .error("\(id) went away while its \(name) ran.")
        case .ended(let run?) where full && run.result == .notApproved:
            return .error(Self.notAllowed)
        case .ended(let run?):
            var object = Self.facts(ofSetup: run)
            object["workspace"] = .string(id)
            if full { object["full_setup"] = true }
            return MCPToolResult(text: AgentWorkspaceBroker.text(of: .object(object)))
        case .stillRunning:
            let seconds = Int(setupAnswerLimit.components.seconds)
            return MCPToolResult(
                text: "\(id)'s \(name) still runs after \(seconds) s; Drakkar shows it on the workspace's row. "
                    + "Call workspace_settings once it ends for its outcome and output."
            )
        }
    }

    /// Why the full setup must not run in `workspace` now, beyond what stops any setup there; `nil` when
    /// it may.
    private static func refusal(toRunFull workspace: WorkspaceModel, named id: String, in project: ProjectStore)
        -> String?
    {
        switch project.fullSetupBlock(at: workspace.path) {
        case .setupRunning:
            "\(id)'s setup has not ended yet; the full setup runs only once it passed."
        case .setupFailed:
            "\(id)'s setup failed, so its full setup does not run: it brings only a ready workspace to the full "
                + "one. Fix the setup first (workspace_settings shows its output)."
        case .setupStopped:
            "\(id)'s setup was stopped by the user, so its full setup does not run: it brings only a ready "
                + "workspace to the full one."
        case .setupSkipped:
            "\(id)'s setup did not run (skipped), so its full setup does not run: it brings only a ready "
                + "workspace to the full one."
        // Refused as for any setup, in the same words.
        case .creating, .deleting, .running, nil:
            nil
        }
    }

    /// Whether `arguments` ask for the full setup, or what is wrong with them.
    private static func full(in arguments: [String: LSPAny]) -> Result<Bool, Refusal> {
        if let unknown = arguments.keys.sorted().first(where: { $0 != "workspace" && $0 != "full" }) {
            return .failure(
                Refusal(
                    message: "`\(unknown)` is not an argument: pass workspace, or nothing for your own workspace, "
                        + "and full."
                )
            )
        }
        if let value = arguments["workspace"], !value.isNull, value.stringValue == nil {
            return .failure(
                Refusal(message: "`workspace` must be a string: a workspace's name as list_workspaces gives it.")
            )
        }
        guard let value = arguments["full"], !value.isNull else { return .success(false) }
        guard case .bool(let full) = value else {
            return .failure(Refusal(message: "`full` must be true or false: true runs the project's full setup."))
        }
        return .success(full)
    }

    /// Why an agent cannot use a workspace, in one sentence.
    struct Refusal: Error {
        let message: String
    }

    /// The workspace `name` names, the caller's own without one, if the caller may run its setup.
    private func target(_ name: String?, for caller: Caller) -> Result<WorkspaceModel, Refusal> {
        let project = caller.project
        let own = project.workspace(of: caller.tab)
        // `workspace(of:)` falls back to main for a tab in no listed workspace: such a caller is neither.
        let ownKey = PathKey.normalized(caller.tab.workspacePath)
        let isListed =
            own.isMain
            ? ownKey == PathKey.normalized(project.main.path)
            : project.workspaces.contains { $0 === own } && ownKey == PathKey.normalized(own.path)
        guard isListed else {
            return .failure(
                Refusal(
                    message: "This agent runs in \(WorkspaceEnvironment.path(of: caller.tab.workspacePath)), which "
                        + "is not a workspace of \(project.project.name) (an agent's copy or another worktree): "
                        + "it cannot run a workspace's setup."
                )
            )
        }
        let name = name?.trimmingCharacters(in: .whitespaces) ?? ""
        let target: WorkspaceModel
        if name.isEmpty {
            guard !own.isMain else {
                return .failure(
                    Refusal(
                        message: "`workspace` is required in the main checkout: a workspace's name as "
                            + "list_workspaces gives it."
                    )
                )
            }
            target = own
        } else {
            switch workspaces.lookUp(name, in: project) {
            case .found(let found): target = found
            case .ambiguous(let named):
                return .failure(Refusal(message: AgentWorkspaceBroker.ambiguity(of: name, among: named, in: project)))
            case .missing: return .failure(Refusal(message: Self.notFound(name, in: project)))
            }
        }
        guard !target.isMain else {
            return .failure(
                Refusal(
                    message: "main is the project's main checkout: setup runs only in workspaces. Name a workspace."
                )
            )
        }
        guard project.workspaces.contains(where: { $0 === target }) else {
            return .failure(Refusal(message: Self.notFound(name, in: project)))
        }
        guard own.isMain || target === own else {
            let ownID = project.toolName(of: own)
            return .failure(
                Refusal(
                    message: "Only the agent in the main checkout runs the setup of other workspaces; from \(ownID) "
                        + "you may run only \(ownID)'s."
                )
            )
        }
        return .success(target)
    }

    private static func notFound(_ name: String, in project: ProjectStore) -> String {
        let copies = project.agentWorktrees.values.joined()
        if copies.contains(where: { $0.folderName.caseInsensitiveCompare(name) == .orderedSame }) {
            return "\(name) is an agent's copy: agent copies get the copy list but never run setup."
        }
        if project.creatingWorkspaces.contains(where: {
            ProjectStore.toolName(of: $0).caseInsensitiveCompare(name) == .orderedSame
        }) {
            return "\(name) is still being created; its setup runs as part of that."
        }
        return AgentWorkspaceBroker.notFound(name, in: project)
    }

    /// Why the setup, or the full setup with `full`, must not run in `workspace` now, `nil` when it may.
    private static func refusal(
        toRun workspace: WorkspaceModel,
        named id: String,
        in project: ProjectStore,
        full: Bool
    ) -> String? {
        if project.isBeingCreated(workspace) {
            return "\(id) is still being created; its setup runs as part of that."
        }
        if project.removingWorktrees.contains(PathKey.normalized(workspace.path)) {
            return "\(id) is being deleted, so its setup does not run."
        }
        if project.runsFullSetup(at: workspace.path) {
            return "\(id)'s full setup is already running; call workspace_settings once it ends."
        }
        if project.runsCommand(at: workspace.path) {
            return "\(id)'s setup or teardown is already running; call workspace_settings once it ends."
        }
        if project.waitsForApproval(workspace.path) {
            return "Not run: \(id)'s setup is waiting for the user's answer to Run this setup? in Drakkar."
        }
        let settings = project.workspaceSettings()
        guard (full ? settings.fullSetup : settings.setup) != nil else {
            let command = full ? "full setup" : "setup"
            return "\(project.project.name) has no \(command) command, so there is nothing to run."
        }
        if full, let refusal = refusal(toRunFull: workspace, named: id, in: project) { return refusal }
        // Only commands the user allowed run; asking is the user's to do, in Drakkar.
        if !settings.runsWithoutAsking { return notAllowed }
        return nil
    }

    private static let notAllowed =
        "Not run: the setup is waiting for the user's Allow in Drakkar (Workspace settings, or Run this setup?). "
        + "Tell the user; Drakkar runs only commands the user allowed."

    /// How waiting for a setup ended.
    private enum SetupWait {
        /// The setup ended with this run; `nil` when it did not run or the workspace went.
        case ended(WorkspaceCommandRun?)
        case stillRunning
    }

    /// Waits for `setup`, started before the first await so the workspace counts as running from the
    /// check on, at most ``setupAnswerLimit``; the setup goes on after that, as Run again's would.
    private func wait(for setup: Task<WorkspaceCommandRun?, Never>) async -> SetupWait {
        let limit = setupAnswerLimit
        let waiter = OnceWaiter<SetupWait>()
        return await withCheckedContinuation { continuation in
            waiter.continuation = continuation
            let timer = Task {
                try? await Task.sleep(for: limit)
                waiter.resume(.stillRunning)
            }
            Task {
                let run = await setup.value
                timer.cancel()
                waiter.resume(.ended(run))
            }
        }
    }
}

/// A continuation resumed once, by whichever of its resumers comes first.
@MainActor
private final class OnceWaiter<Value: Sendable> {
    var continuation: CheckedContinuation<Value, Never>?

    func resume(_ value: Value) {
        continuation?.resume(returning: value)
        continuation = nil
    }
}
