import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What this Mac's window does for an agent's workspace tool that only it can do, with its rows, strips and Stop: the
/// engine decided it, and answers the agent once the window told what came of it.
///
/// The window applies it once, on the answer it got, and reports with ``AgentToolParams/applied`` under the same
/// ``id``; the engine words the agent's answer from that report.
package enum WorkspaceToolApply: Codable, Hashable, Sendable {
    /// Start a workspace's setup, or its full setup, as Run again and Run full setup do, and wait for it a while.
    case runSetup(RunSetup)
    /// Add a project of the folder to a workspace of several repositories, as Add project of its row does.
    case addProject(AddProject)

    /// What the window reports under.
    package var id: UUID {
        switch self {
        case .runSetup(let run): run.id
        case .addProject(let add): add.id
        }
    }

    /// A setup to start in a workspace of the caller's project.
    package struct RunSetup: Codable, Hashable, Sendable {
        package var id: UUID
        /// The workspace's folder, normalized.
        package var workspace: String
        package var full: Bool
        /// The projects of a workspace of several repositories whose setups run, in the folder's order; `nil` for a
        /// workspace of one repository.
        package var projects: [String]?
        /// How long the window waits for the setup before it reports that it still runs.
        package var wait: Duration

        package init(id: UUID = UUID(), workspace: String, full: Bool, projects: [String]?, wait: Duration) {
            self.id = id
            self.workspace = workspace
            self.full = full
            self.projects = projects
            self.wait = wait
        }
    }

    /// A project to add to a workspace of several repositories of the caller's project.
    package struct AddProject: Codable, Hashable, Sendable {
        package var id: UUID
        /// The workspace's folder, normalized.
        package var workspace: String
        /// The project's root, a repository on the folder's first level.
        package var project: URL

        package init(id: UUID = UUID(), workspace: String, project: URL) {
            self.id = id
            self.workspace = workspace
            self.project = project
        }
    }
}

/// What came of a ``WorkspaceToolApply`` in this Mac's window, which the engine words for the agent.
package struct WorkspaceToolApplied: Codable, Hashable, Sendable {
    /// The apply's ``WorkspaceToolApply/id``.
    package var id: UUID
    package var outcome: Outcome

    package enum Outcome: Codable, Hashable, Sendable {
        /// The setup of a workspace of one repository ended; `nil` when it did not start or the workspace went.
        case setupRan(WorkspaceCommandRun?)
        /// The setups of a workspace of several repositories ended, each project's in the folder's order.
        case groupRan([ProjectRun])
        /// The setup did not start: one runs there already, the full setup with `full`, as since the engine decided.
        case alreadyRunning(full: Bool)
        /// The setup outlasted ``WorkspaceToolApply/RunSetup/wait`` and runs on.
        case stillRuns
        /// The project is in the workspace now; `nil` when the workspace went before the window added it.
        case projectAdded(AddedProject?)
        /// The window did not add the project, for the reason it gives.
        case addFailed(String)
    }

    /// A project added to a workspace of several repositories.
    package struct AddedProject: Codable, Hashable, Sendable {
        /// Its worktree in the workspace's folder.
        package var worktree: URL
        /// What its branch started from there, `nil` when not known.
        package var base: String?
        /// Its setup's run there, `nil` when it has no setup.
        package var setup: WorkspaceCommandRun?

        package init(worktree: URL, base: String?, setup: WorkspaceCommandRun?) {
            self.worktree = worktree
            self.base = base
            self.setup = setup
        }
    }

    /// One project's setup of a workspace of several repositories.
    package struct ProjectRun: Codable, Hashable, Sendable {
        package var project: String
        /// `nil` when its worktree went away.
        package var run: WorkspaceCommandRun?

        package init(project: String, run: WorkspaceCommandRun?) {
            self.project = project
            self.run = run
        }
    }

    package init(id: UUID, outcome: Outcome) {
        self.id = id
        self.outcome = outcome
    }
}
