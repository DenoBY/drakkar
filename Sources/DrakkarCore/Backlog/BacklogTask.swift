import Foundation

/// What kind of work a backlog task is; it picks the branch type of the workspace Start agent makes.
package enum BacklogLabel: String, Sendable, Hashable, Codable, CaseIterable {
    case bug, feature, idea, chore

    /// The branch type a workspace for a task with this label asks for: `fix` for a bug.
    package var branchType: String {
        switch self {
        case .bug: "fix"
        case .feature, .idea: "feature"
        case .chore: "chore"
        }
    }
}

/// Where a backlog task stands.
package enum BacklogStatus: String, Sendable, Hashable, Codable, CaseIterable {
    case todo, inProgress, done
}

/// The workspace a task is worked on in.
package struct BacklogWorkspace: Sendable, Hashable, Codable {
    /// The workspace's folder, normalized as State compares paths.
    package var path: String
    /// The workspace's branch when the task was linked, for showing it.
    package var branch: String?

    package init(path: String, branch: String?) {
        self.path = path
        self.branch = branch
    }
}

/// What a task in progress is worked on in.
package enum BacklogLink: Sendable, Hashable, Codable {
    /// A workspace of the project.
    case workspace(BacklogWorkspace)
    /// An agent's session in the main checkout, followed by its pane: the session changes on resume and fork.
    case mainSession(paneID: UUID, sessionID: String?)

    /// The workspace of the link, `nil` for a session in main.
    package var workspace: BacklogWorkspace? {
        if case .workspace(let workspace) = self { return workspace }
        return nil
    }
}

/// The Delete that took a task's workspace, which its Undo can bring back.
package struct BacklogDeletion: Sendable, Hashable, Codable {
    /// The trash batch of the Delete.
    package var batch: UUID
    /// The workspace the task goes back to on Undo.
    package var workspace: BacklogWorkspace

    package init(batch: UUID, workspace: BacklogWorkspace) {
        self.batch = batch
        self.workspace = workspace
    }
}

/// One task of a project's backlog.
package struct BacklogTask: Sendable, Hashable, Codable, Identifiable {
    package var id: Int { number }
    /// The task's number in its project, never given to another task.
    package let number: Int
    package var title: String
    /// The task's line on the clipboard: `#15 Show the Todo count`.
    package var copyLine: String { "#\(number) \(title)" }
    /// The description, in Markdown.
    package var body: String
    package var label: BacklogLabel?
    /// The projects of a folder of several repositories the task belongs to, by name; empty elsewhere.
    package var projects: [String]
    package var status: BacklogStatus
    package var createdAt: Date
    /// When the task went to Done; `nil` while it is not done.
    package var doneAt: Date?
    /// What the task is worked on in; `nil` for none.
    package var link: BacklogLink?
    /// The commit that finished the task: the merge, or the agent's HEAD in main.
    package var commit: String?
    /// The Delete that sent the task back to Todo, while its Undo is possible.
    package var deletion: BacklogDeletion?

    private enum CodingKeys: String, CodingKey {
        case number, title, body, label, projects, status, createdAt, doneAt, link, commit, deletion
    }

    package init(
        number: Int,
        title: String,
        body: String = "",
        label: BacklogLabel? = nil,
        projects: [String] = [],
        status: BacklogStatus = .todo,
        createdAt: Date,
        doneAt: Date? = nil,
        link: BacklogLink? = nil,
        commit: String? = nil,
        deletion: BacklogDeletion? = nil
    ) {
        self.number = number
        self.title = title
        self.body = body
        self.label = label
        self.projects = projects
        self.status = status
        self.createdAt = createdAt
        self.doneAt = doneAt
        self.link = link
        self.commit = commit
        self.deletion = deletion
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        number = try container.decode(Int.self, forKey: .number)
        title = try container.decode(String.self, forKey: .title)
        body = try container.decodeIfPresent(String.self, forKey: .body) ?? ""
        status = try container.decode(BacklogStatus.self, forKey: .status)
        createdAt = try container.decode(Date.self, forKey: .createdAt)
        doneAt = try container.decodeIfPresent(Date.self, forKey: .doneAt)
        commit = try container.decodeIfPresent(String.self, forKey: .commit)
        projects = try container.decodeIfPresent([String].self, forKey: .projects) ?? []
        // A label, link or deletion this Drakkar cannot read costs only itself, not the task.
        label = (try? container.decodeIfPresent(BacklogLabel.self, forKey: .label)) ?? nil
        link = (try? container.decodeIfPresent(BacklogLink.self, forKey: .link)) ?? nil
        deletion = (try? container.decodeIfPresent(BacklogDeletion.self, forKey: .deletion)) ?? nil
    }

    /// Tells whether a workspace the project lists holds the task in progress: Move to, Status and Delete
    /// wait until the workspace is merged or deleted.
    ///
    /// - Parameter listed: Tells whether the project lists the workspace at a normalized path; a workspace
    ///   gone from the list holds nothing, or the task could never be freed.
    /// - Returns: True while such a workspace holds the task.
    package func isHeld(listed: (String) -> Bool) -> Bool {
        guard status == .inProgress, let workspace = link?.workspace else { return false }
        return listed(workspace.path)
    }

    /// True for a task in progress linked to the workspace at the normalized `path`.
    func isWorked(in path: String) -> Bool {
        status == .inProgress && link?.workspace?.path == path
    }

    /// Puts the task back to do after its workspace was deleted by the Delete of `batch`, keeping the
    /// workspace for that Delete's Undo; a Forget (`nil`) keeps nothing.
    mutating func unlink(deletedBy batch: UUID?) {
        let workspace = link?.workspace
        status = .todo
        link = nil
        if let batch, let workspace {
            deletion = BacklogDeletion(batch: batch, workspace: workspace)
        } else {
            deletion = nil
        }
    }

    /// True for a task linked to the main checkout's pane `pane`, or to session `old` when it is not `nil`:
    /// it follows ``BacklogEvent/sessionMoved(pane:from:to:)``.
    func followsSession(pane: UUID, from old: String?) -> Bool {
        guard case .mainSession(let paneID, let session)? = link else { return false }
        return paneID == pane || (old != nil && session == old)
    }
}
