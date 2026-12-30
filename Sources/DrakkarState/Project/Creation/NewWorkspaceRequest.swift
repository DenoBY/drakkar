import DrakkarModel
import Foundation

/// What a new workspace starts from (the New workspace form).
///
/// Setup, teardown and the copied files are not part of it: they are the project's workspace settings.
package struct NewWorkspaceRequest: Sendable, Hashable {
    /// The branch type chosen in the form, such as `feature`; `nil` for a branch without one.
    package var branchType: String?
    /// What the user typed for the branch; `BranchName.compose` makes the branch of it. `nil` or
    /// blank names the branch after the folder, `ws-N`.
    package var branchName: String?
    /// Branch or commit to start from, `nil` for the main branch.
    package var base: String?
    /// What starts in the new tab.
    package var agent: AgentKind
    package var model: String?
    /// The projects of a folder of several repositories the workspace takes, each with its base; empty in
    /// a project of one repository.
    package var projects: [GroupProject]
    /// What the workspace is made to do, kept in its marker; the form has no field for it.
    package var task: String?
    /// The workspace this one is made from, `nil` for the main checkout; the marker keeps it.
    package var parent: URL?
    /// The branch of `parent` at creation, which its Merge goes back into.
    package var parentBranch: String?
    /// Who asked for the workspace.
    package var createdBy: WorkspaceCreator
    /// The agent that asked, for an agent's child workspace: it waits for the child once its turn is over.
    package var requester: AgentRequester
    /// True when the agent's tab opens in the background, named after the workspace, with `task`
    /// already sent: an agent's child workspace.
    package var startsWithTask: Bool
    /// True for a trial workspace of `try_workspace_setup`: no agent starts and nothing asks "Run this
    /// setup?"; its marker says so.
    package var setupTrial = false
    /// The number of the backlog task the workspace is made for; the task goes in progress there once it
    /// is made, also after "Set up workspaces?" answered.
    package var backlogTask: Int?
    /// The paired device that asked, ``PairedDevice/id``.
    package var device: String?

    package init(
        branchType: String? = nil,
        branchName: String? = nil,
        base: String? = nil,
        agent: AgentKind,
        model: String? = nil,
        projects: [GroupProject] = [],
        task: String? = nil,
        parent: URL? = nil,
        parentBranch: String? = nil,
        createdBy: WorkspaceCreator = .user,
        requester: AgentRequester = AgentRequester(),
        startsWithTask: Bool = false,
        backlogTask: Int? = nil,
        device: String? = nil
    ) {
        self.branchType = branchType
        self.branchName = branchName
        self.base = base
        self.agent = agent
        self.model = model
        self.projects = projects
        self.task = task
        self.parent = parent
        self.parentBranch = parentBranch
        self.createdBy = createdBy
        self.requester = requester
        self.startsWithTask = startsWithTask
        self.backlogTask = backlogTask
        self.device = device
    }
}

/// A project of a folder of several repositories in a New workspace request: it gets a worktree in the
/// workspace's folder.
package struct GroupProject: Sendable, Hashable {
    /// Root of the project's main checkout: the folder itself or a repository on its first level.
    package var projectRoot: URL
    /// Branch or commit its worktree starts from, `nil` for the branch of its main checkout.
    package var base: String?
    /// The worktree of that project the new one is made from, `nil` for its main checkout.
    package var parent: URL?
    /// The branch of `parent` at creation.
    package var parentBranch: String?

    package init(projectRoot: URL, base: String? = nil, parent: URL? = nil, parentBranch: String? = nil) {
        self.projectRoot = projectRoot
        self.base = base
        self.parent = parent
        self.parentBranch = parentBranch
    }
}
