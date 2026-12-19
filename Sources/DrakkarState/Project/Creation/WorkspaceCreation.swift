import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation
import Observation

/// What the creations of a project need from the app: the `ws-N` names promised in every project.
@MainActor
protocol WorkspaceCreationApp: AnyObject {
    var reservedWorkspaceNames: Set<String> { get set }
    var releasedWorkspaceNames: Int { get set }
}

extension AppStore: WorkspaceCreationApp {}

/// The workspaces a project is making: their "creating…" rows and the worktree service's part of each, the names
/// and branches promised to them, the card of a creation that failed, and the tasks their agents start with.
@MainActor
@Observable
package final class WorkspaceCreation {
    private static let nameReservationAttempts = 100

    /// Workspaces being created, in the order they were asked for; each has a "creating…" row.
    package internal(set) var pending: [PendingWorkspace] = []
    /// The worktree service's part of each creation, by ``PendingWorkspace/id``; Stop setup cancels it
    /// once its setup started.
    @ObservationIgnored var tasks: [PendingWorkspace.ID: Task<CreatedWorkspace, any Error>] = [:]
    /// The card of the last creation the machine refused.
    package internal(set) var error: WorkspaceCreationError?
    /// `ws-N` names promised to workspaces being created when there is no app; with one,
    /// ``AppStore/reservedWorkspaceNames`` holds them for every project (``reservedNames``).
    @ObservationIgnored private var ownReservedNames: Set<String> = []
    @ObservationIgnored private var ownReleasedNames = 0
    /// Branches promised to workspaces being created, before git has made them.
    @ObservationIgnored private(set) var reservedBranches: Set<String> = []
    /// Names chosen for agents' child workspaces whose creation has not reserved its branch yet, lowercased.
    @ObservationIgnored var reservedChildNames: Set<String> = []
    /// The first prompt of the agent each new child workspace starts, by normalized path; taken when
    /// the agent starts, after the setup.
    @ObservationIgnored var agentTasks: [String: AgentTask] = [:]
    /// The app whose projects share the promised names.
    @ObservationIgnored private weak let app: (any WorkspaceCreationApp)?

    init(app: (any WorkspaceCreationApp)?) {
        self.app = app
    }

    // MARK: - Rows

    /// Holds `branch` for a creation; false when a creation alongside holds it.
    func reserve(branch: String) -> Bool {
        reservedBranches.insert(branch).inserted
    }

    /// Takes away the "creating…" row of `id` and gives back the branch and the name its creation held.
    func finish(_ id: PendingWorkspace.ID, branch: String?, name: String?) {
        pending.removeAll { $0.id == id }
        if let branch { reservedBranches.remove(branch) }
        if let name { releaseName(name) }
    }

    /// Gives the "creating…" row of `id` its folder name once it is known.
    func nameRow(_ id: PendingWorkspace.ID, as name: String) {
        if let index = pending.firstIndex(where: { $0.id == id }) {
            pending[index].name = name
        }
    }

    /// Shows the "creating…" row of `id` running its setup: from now on Stop setup stops only that.
    func noteSetupStarted(_ command: String, of id: PendingWorkspace.ID) {
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        pending[index].setupCommand = WorkspaceSetups.firstCommand(of: command)
    }

    /// Shows how far copying into the workspace being created as `id` has got.
    func noteCopyProgress(_ copied: CopyProgress, of id: UUID) {
        // Updates hop to the main actor one by one and may arrive late or out of order.
        guard let index = pending.firstIndex(where: { $0.id == id }),
            copied.files >= (pending[index].progress?.files ?? 0)
        else { return }
        pending[index].progress = copied
    }

    /// Stop setup in the menu of a "creating…" row: stops the setup of the workspace being created as
    /// `id`, once its files are copied; it is then made with the Setup stopped strip.
    package func stopSetup(of id: PendingWorkspace.ID) {
        guard pending.first(where: { $0.id == id })?.setupCommand != nil else { return }
        tasks[id]?.cancel()
    }

    /// True while `workspace`, listed already, still copies files or runs its first setup: a refresh lists
    /// a new worktree before its creation ends.
    func isBeingCreated(_ workspace: WorkspaceModel) -> Bool {
        pending.contains { $0.name == workspace.folderName }
    }

    /// Removes the error card of a workspace that was not created.
    package func dismissError() {
        error = nil
    }

    // MARK: - Names

    /// `ws-N` names promised to workspaces being created in any open project, before their folders exist.
    var reservedNames: Set<String> {
        get { app?.reservedWorkspaceNames ?? ownReservedNames }
        set {
            if let app { app.reservedWorkspaceNames = newValue } else { ownReservedNames = newValue }
        }
    }

    /// How many reserved names were given back, in any open project.
    var releasedNames: Int {
        app?.releasedWorkspaceNames ?? ownReleasedNames
    }

    /// Gives back a name a creation held, once its worktree is made or it failed.
    func releaseName(_ name: String) {
        reservedNames.remove(name)
        if let app { app.releasedWorkspaceNames += 1 } else { ownReleasedNames += 1 }
    }

    /// Holds `name`, read as free when ``releasedNames`` was `releases`; false when it is held, or when a
    /// creation gave a name back since: that one may have made this very worktree after the read.
    func reserveName(_ name: String, readAt releases: Int) -> Bool {
        guard releasedNames == releases else { return false }
        return reservedNames.insert(name).inserted
    }

    /// Picks a free `ws-N` that no creation running alongside, in any project, holds, and holds it.
    ///
    /// - Parameter nextFree: Reads the next free name past the held ones from the machine.
    /// - Returns: The name held, `nil` when none could be held in a few tries.
    /// - Throws: The error of `nextFree`.
    func reserveName(_ nextFree: (Set<String>) async throws -> String) async throws -> String? {
        // A miss means another creation reserved a name or finished meanwhile; the bound guards a broken
        // service.
        for _ in 0..<Self.nameReservationAttempts {
            let releases = releasedNames
            let name = try await nextFree(reservedNames)
            if reserveName(name, readAt: releases) { return name }
        }
        return nil
    }

    // MARK: - Agents' tasks

    /// Keeps the task of a workspace whose agent starts with it, for when the agent starts.
    func holdTask(of request: NewWorkspaceRequest, for model: WorkspaceModel) {
        guard request.startsWithTask, request.agent.isAgent, let task = request.task else { return }
        // The name the creator chose, which a fresh workspace's row also shows once its branch is read.
        agentTasks[PathKey.normalized(model.path)] = AgentTask(
            prompt: task,
            title: request.branchName ?? model.name,
            workspace: model
        )
    }

    // MARK: - Requests

    /// The branch a request names, `nil` for the folder's own name.
    static func branch(for request: NewWorkspaceRequest) -> String? {
        guard let name = request.branchName, !name.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return BranchName.compose(type: request.branchType, name: name)
    }

    /// Where a workspace made from `request` came from.
    static func origin(of request: NewWorkspaceRequest) -> WorkspaceOrigin {
        WorkspaceOrigin(
            parent: request.parent,
            parentBranch: request.parentBranch,
            task: request.task,
            createdBy: request.createdBy,
            requester: request.requester
        )
    }

    /// A callback the worktree service may call off the main actor that hands its value to `report`
    /// on the main actor; `nil` for none.
    nonisolated static func hop<Value: Sendable>(
        _ report: (@MainActor @Sendable (Value) -> Void)?
    ) -> (@Sendable (Value) -> Void)? {
        guard let report else { return nil }
        return { value in Task { @MainActor in report(value) } }
    }

    /// Turns a creation failure into the card's text.
    static func creationError(
        _ error: any Error,
        name: String,
        agent: AgentKind,
        request: NewWorkspaceRequest
    ) -> WorkspaceCreationError {
        let words = CreationFailureWords(error as? WorktreeError, message: ErrorText.of(error))
        var card = WorkspaceCreationError(
            name: name,
            explanation: words.explanation,
            gitMessage: words.gitMessage,
            suggestedName: nextName(after: request.branchName ?? name),
            agent: agent,
            request: request
        )
        card.cause = words.refusesName ? .name : .other
        return card
    }

    /// `ws-4` → `ws-5`; any other name gets `-2`.
    static func nextName(after name: String) -> String {
        if let dash = name.lastIndex(of: "-"), let number = Int(name[name.index(after: dash)...]) {
            return "\(name[..<dash])-\(number + 1)"
        }
        return "\(name)-2"
    }
}
