import DrakkarCore
import Foundation

/// One repository of a linked workspace being created.
package struct LinkedMemberOptions: Sendable, Hashable {
    /// Root of the main checkout.
    package var project: URL
    /// From `WorktreeManager.layout(for:settings:)`; the primary member's root holds the `links` folder.
    package var layout: WorktreeLayout
    /// Branch or commit the member's branch starts at.
    package var base: String
    /// The project's own setup, copy list and approvals.
    package var preferences: ProjectPreferences
    /// The worktree of this project the member is made from, `nil` for the main checkout.
    package var parent: URL?
    /// The branch of `parent` at creation, which its Merge goes back into.
    package var parentBranch: String?

    package init(
        project: URL,
        layout: WorktreeLayout,
        base: String,
        preferences: ProjectPreferences,
        parent: URL? = nil,
        parentBranch: String? = nil
    ) {
        self.project = project
        self.layout = layout
        self.base = base
        self.preferences = preferences
        self.parent = parent
        self.parentBranch = parentBranch
    }
}

/// What a linked workspace starts from.
package struct LinkedWorkspaceOptions: Sendable, Hashable {
    /// The id the members' markers carry; the `WorkspaceLink` keeps the same one.
    package var id: UUID
    /// The `ws-N` the members share, `nil` for the next one free in all of them.
    package var name: String?
    /// The branch made in every member, such as `feature/login`; `nil` names it after the folder.
    package var branch: String?
    /// The member `claude` starts in.
    package var primary: LinkedMemberOptions
    /// The other repositories, in the order their folders are made.
    package var others: [LinkedMemberOptions]
    /// What the workspace is made to do, kept in every member's marker.
    package var task: String?
    /// Who asked for the workspace.
    package var createdBy: WorkspaceCreator
    /// The pane (`DRAKKAR_AGENT_ID`) of the agent that asked, kept in every member's marker.
    package var paneID: String?
    /// The Claude Code session of the agent that asked, kept in every member's marker.
    package var sessionID: String?

    package init(
        id: UUID,
        name: String? = nil,
        branch: String? = nil,
        primary: LinkedMemberOptions,
        others: [LinkedMemberOptions],
        task: String? = nil,
        createdBy: WorkspaceCreator = .user,
        paneID: String? = nil,
        sessionID: String? = nil
    ) {
        self.id = id
        self.name = name
        self.branch = branch
        self.primary = primary
        self.others = others
        self.task = task
        self.createdBy = createdBy
        self.paneID = paneID
        self.sessionID = sessionID
    }

    /// Every member, the primary first.
    package var members: [LinkedMemberOptions] { [primary] + others }
}

/// A linked workspace that was just created.
package struct CreatedLink: Sendable, Hashable {
    /// The `ws-N` the members share.
    package var name: String
    package var branch: String
    /// Each member with what its copy and setup did, in the order of the options.
    package var members: [CreatedWorkspace]

    package init(name: String, branch: String, members: [CreatedWorkspace]) {
        self.name = name
        self.branch = branch
        self.members = members
    }
}

/// Something a failed linked creation made and could not take back.
package struct RollbackFailure: Sendable, Hashable {
    /// Root of the project it is in.
    package var project: URL
    /// The worktree that stays, as an ordinary workspace; `nil` when only the branch stays.
    package var worktree: URL?
    package var branch: String
    /// Git's message.
    package var reason: String

    package init(project: URL, worktree: URL?, branch: String, reason: String) {
        self.project = project
        self.worktree = worktree
        self.branch = branch
        self.reason = reason
    }
}

/// Why a linked workspace was not created.
package struct LinkedCreationError: Error, Sendable, Hashable {
    /// Root of the project that refused.
    package var project: URL
    package var error: WorktreeError
    /// What was made in the other projects and could not be removed again; empty when nothing is left.
    package var leftBehind: [RollbackFailure]

    package init(project: URL, error: WorktreeError, leftBehind: [RollbackFailure] = []) {
        self.project = project
        self.error = error
        self.leftBehind = leftBehind
    }
}

extension WorktreeLayout {
    /// Returns the folders of a linked workspace's members: `<root>/links/<name>/<repository folder name>`.
    ///
    /// Two repositories with one folder name get `-2`, `-3` after the second; names that differ only in
    /// case count as one, as APFS keeps them in one folder.
    ///
    /// - Parameters:
    ///   - root: The workspace root.
    ///   - name: The link's `ws-N`.
    ///   - projects: The members' project roots, the primary first.
    /// - Returns: One folder per project, in the same order.
    package static func linkFolders(root: URL, name: String, projects: [URL]) -> [URL] {
        var taken = Set<String>()
        return projects.map { project in
            let repository = project.standardizedFileURL.lastPathComponent
            var folder = repository
            var number = 2
            while taken.contains(folder.lowercased()) {
                folder = "\(repository)-\(number)"
                number += 1
            }
            taken.insert(folder.lowercased())
            return WorktreeLocation.linkPath(root: root, linkName: name, repoName: folder)
        }
    }
}
