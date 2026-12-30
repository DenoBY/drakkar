import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// A project of a folder of several repositories that a child workspace takes, and where its branch starts
/// there.
package struct ChildWorkspaceProject: Sendable, Hashable {
    /// The project's name as the folder's projects list it.
    package var name: String
    /// `.parent` is the project's branch in the parent workspace, `.main` its main checkout's branch.
    package var base: ChildWorkspaceBase

    package init(name: String, base: ChildWorkspaceBase) {
        self.name = name
        self.base = base
    }
}

/// Who asked for a batch of child workspaces and who hears how it goes.
struct ChildBatchCaller {
    /// True to tell the user "claude created N workspaces" unless they look at the asking tab.
    var notifies: Bool
    /// The tab of the agent that asks, which the notice opens.
    var asker: TabModel?
    /// The agent that asks, kept in the markers.
    var requester: AgentRequester
    /// Hears of each request as its worktree is added and as it ends.
    var observer: ChildCreationObserver?
}

/// The child workspaces an agent makes in a folder of several repositories: each one a workspace of the
/// folder with a worktree of every project its task names.
extension WorkspaceCreation {
    /// Creates a workspace of several repositories under `parent` for each request, all at once, each with a
    /// agent that starts on its task in the workspace's folder.
    ///
    /// A request's projects come from its `projects`; a root that is a repository is always in it. In a
    /// workspace parent, a project that starts from the parent's branch and that the parent lacks is added to
    /// the parent first, as Add project does, and the child takes the branch it got there. The name must be
    /// free among the folder's workspaces and its branch in every chosen project.
    ///
    /// - Parameters:
    ///   - parent: As in ``newChildWorkspaces(parent:requests:notifies:asker:requester:observer:)``.
    ///   - requests: As there.
    ///   - caller: Who asked and who hears how it goes, as the rest of the parameters there.
    /// - Returns: One result per request, in the order given.
    func newGroupChildWorkspaces(
        parent: WorkspaceModel,
        requests: [ChildWorkspaceRequest],
        caller: ChildBatchCaller
    ) async -> [ChildWorkspaceResult] {
        let (requester, observer) = (caller.requester, caller.observer)
        guard parent.isMain || groups.workspaceGroup(of: parent) != nil else {
            let reason = AddedProjectWords.notOfProjects(
                delegate?.toolName(of: parent) ?? parent.name,
                of: model.project.name
            )
            return requests.map { _ in .failure(.creation(.unavailable(reason))) }
        }
        let joinFailures = await joinParent(parent, projectsOf: requests)
        // Re-check after await: the parent may have been deleted meanwhile.
        guard parent.isMain || model.workspaces.contains(where: { $0 === parent }) else {
            return requests.map { _ in .failure(.parentGone) }
        }
        var planned = requests.map { groupChildRequest($0, parent: parent, requester: requester, join: joinFailures) }
        var branches: [URL: Set<String>] = [:]
        let roots = Set(planned.compactMap { try? $0.get() }.flatMap { $0.projects.map(\.projectRoot) })
        for root in roots {
            branches[root] = await takenBranches(in: root)
        }
        // Re-check after await: the parent may have been deleted meanwhile.
        guard parent.isMain || model.workspaces.contains(where: { $0 === parent }) else {
            return requests.map { _ in .failure(.parentGone) }
        }
        let chosen = nameChildren(&planned, takenBranches: branches) { request in
            // The folder first: its workspaces are where the name goes.
            [model.project.root] + request.projects.map(\.projectRoot)
        }
        reservedChildNames.formUnion(chosen)
        defer { reservedChildNames.subtract(chosen) }
        for (index, plan) in planned.enumerated() {
            if case .failure(let failure) = plan { observer?.finished(index, .failure(failure)) }
        }
        let results = await create(planned, observer: observer) { [self] request, turn in
            await createGroupChild(request, turn: turn, observer: observer)
        }
        if caller.notifies {
            delegate?.notifyCreated(results.compactMap { try? $0.get().name }, parent: parent, asker: caller.asker)
        }
        return results
    }

    /// Adds to the workspace `parent` each project a request starts from the parent's branch that the parent
    /// lacks, once for the whole batch.
    ///
    /// - Returns: Why a project could not be added, by its name.
    private func joinParent(
        _ parent: WorkspaceModel,
        projectsOf requests: [ChildWorkspaceRequest]
    ) async -> [String: WorkspaceCreationFailure] {
        guard !parent.isMain, let group = groups.workspaceGroup(of: parent) else { return [:] }
        var failures: [String: WorkspaceCreationFailure] = [:]
        var joined: Set<String> = []
        for request in requests {
            for asked in request.projects where asked.base == .parent && joined.insert(asked.name).inserted {
                guard let root = model.repository.projects.first(where: { $0.name == asked.name }), !root.isRoot,
                    group.member(of: root.path) == nil
                else { continue }
                if case .failure(let failure) = await groups.addProject(root.path, to: parent) {
                    failures[asked.name] = failure
                }
            }
        }
        return failures
    }

    /// The creation request for one task, its name not yet checked against the taken ones.
    ///
    /// Each project's worktree is made from the parent's worktree of it: from its branch for `.parent`, so its
    /// Merge goes back there.
    private func groupChildRequest(
        _ request: ChildWorkspaceRequest,
        parent: WorkspaceModel,
        requester: AgentRequester,
        join failures: [String: WorkspaceCreationFailure]
    ) -> Result<NewWorkspaceRequest, ChildWorkspaceFailure> {
        let group = parent.isMain ? nil : groups.workspaceGroup(of: parent)
        let named = Dictionary(request.projects.map { ($0.name, $0.base) }, uniquingKeysWith: { first, _ in first })
        var projects: [GroupProject] = []
        for root in model.repository.projects {
            // The root's own repository is in every workspace, from the task's base unless the task names it.
            guard let asked = named[root.name] ?? (root.isRoot ? request.base : nil) else { continue }
            if asked == .parent, let failure = failures[root.name] { return .failure(.creation(failure)) }
            let member = group?.member(of: root.path)
            let memberBranch = member.map { branch(ofMember: $0) ?? group?.branch ?? "" }
            let base: String? =
                switch asked {
                case .parent: memberBranch
                case .main: nil
                case .ref(let ref): ref
                }
            projects.append(
                GroupProject(projectRoot: root.path, base: base, parent: member?.worktree, parentBranch: memberBranch)
            )
        }
        guard projects.contains(where: { PathKey.normalized($0.projectRoot) != PathKey.normalized(model.project.root) })
        else {
            let names = model.repository.projects.filter { !$0.isRoot }.map(\.name)
            return .failure(
                .creation(.unavailable("Name the projects the task changes, of \(WorkspaceTaskArguments.list(names))."))
            )
        }
        return .success(
            NewWorkspaceRequest(
                branchType: ChildWorkspaceNaming.branchType(request.type, offered: app?.settings.branchTypes ?? []),
                branchName: ChildWorkspaceNaming.name(request.name, task: request.task),
                agent: request.agent,
                model: request.model,
                projects: projects,
                task: request.task,
                parent: parent.isMain ? nil : parent.path,
                parentBranch: parent.isMain ? model.main.branch : parent.branch,
                createdBy: .agent,
                requester: requester,
                startsWithTask: true,
                backlogTask: request.backlogTask,
                device: request.device
            )
        )
    }

    /// The branch checked out in a project's worktree of a workspace, as that project's store lists it.
    private func branch(ofMember member: WorkspaceGroup.Member) -> String? {
        let key = PathKey.normalized(member.worktree)
        return delegate?.creations(at: member.project)?.model.copies.first { PathKey.normalized($0.path) == key }?
            .branch
    }

    /// Creates one planned workspace of several repositories through ``createGroupWorkspace(_:turn:onAdded:)``.
    private func createGroupChild(
        _ request: NewWorkspaceRequest,
        turn: NameTurn,
        observer: ChildCreationObserver?
    ) async -> ChildWorkspaceResult {
        let name = request.branchName ?? ""
        let branch = Self.branch(for: request) ?? ""
        var onAdded: (@MainActor @Sendable (URL) -> Void)?
        if let observer {
            onAdded = { [self] folder in
                observer.added(
                    turn.index,
                    AddedChild(
                        name: name,
                        branch: branch,
                        path: folder,
                        waitsForApproval: setups.groupSetupNeedsApproval(request),
                        groupID: pending.first { $0.addedFolder == folder }?.workspaceID
                    )
                )
            }
        }
        let result = await createGroupWorkspace(request, turn: turn, onAdded: onAdded)
        return result.map { workspace in
            ChildWorkspace(
                workspace: workspace,
                name: name,
                branch: workspace.branch ?? branch,
                stage: agentStage(of: workspace)
            )
        }
        .mapError { .creation($0) }
    }
}
