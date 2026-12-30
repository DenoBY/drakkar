import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What this Mac's window does for an agent's workspace tool that only it can do, with its rows, strips and Stop: the
/// engine decided it, and answers the agent once the window told what came of it.
///
/// The window applies it once, on the answer it got, and reports with ``ToolContext/applied(_:rows:)`` under the same
/// ``id``; the engine words the agent's answer from that report.
package enum WorkspaceToolApply: Codable, Hashable, Sendable {
    /// Start a workspace's setup, or its full setup, as Run again and Run full setup do, and wait for it a while.
    case runSetup(RunSetup)
    /// Add a project of the folder to a workspace of several repositories, as Add project of its row does.
    case addProject(AddProject)
    /// Make the trial workspace of `try_workspace_setup`, as the user's creations are made but with no agent and no
    /// question, and wait for it a while.
    case createTrial(CreateTrial)
    /// Make the child workspaces of `create_workspaces`, as the window makes them for its agents, each with its
    /// "creating…" row, its setup and its agent in a background tab.
    case createChildren(CreateChildren)
    case beginAgent(BeginAgent)
    case closeChat(CloseChat)
    case tellDelete(TellDelete)
    case actOnSetup(ActOnSetup)

    /// What the window reports under.
    package var id: UUID {
        switch self {
        case .runSetup(let run): run.id
        case .addProject(let add): add.id
        case .createTrial(let trial): trial.id
        case .createChildren(let create): create.id
        case .beginAgent(let begin): begin.id
        case .closeChat(let close): close.id
        case .tellDelete(let tell): tell.id
        case .actOnSetup(let act): act.id
        }
    }

    package struct BeginAgent: Codable, Hashable, Sendable {
        package enum Place: Codable, Hashable, Sendable {
            /// A new workspace of the project at `project`, from its main branch.
            case newWorkspace(project: URL, name: String, backlogTask: Int?)
            case folder(URL, project: URL)
            case scratch
            /// `project` is `nil` for a session of Scratch.
            case session(SessionSummary, project: URL?)
            case inboxItem(UUID)
        }

        package var id: UUID
        package var place: Place
        package var agent: AgentKind?
        package var model: String?
        /// The first prompt; `nil` for a session, whose agent gets its text once it runs.
        package var text: String?
        /// The paired device that asked, ``PairedDevice/id``.
        package var device: String?

        package init(
            id: UUID,
            place: Place,
            agent: AgentKind?,
            model: String?,
            text: String?,
            device: String? = nil
        ) {
            self.id = id
            self.place = place
            self.agent = agent
            self.model = model
            self.text = text
            self.device = device
        }
    }

    package struct CloseChat: Codable, Hashable, Sendable {
        package var id: UUID
        package var agentID: String

        package init(id: UUID, agentID: String) {
            self.id = id
            self.agentID = agentID
        }
    }

    package struct TellDelete: Codable, Hashable, Sendable {
        package var id: UUID
        package var project: URL
        package var workspace: URL

        package init(id: UUID, project: URL, workspace: URL) {
            self.id = id
            self.project = project
            self.workspace = workspace
        }
    }

    package struct ActOnSetup: Codable, Hashable, Sendable {
        package var id: UUID
        package var project: URL
        package var workspace: URL
        package var action: WorkspaceSetup.Action
        /// The paired device that asked, ``PairedDevice/id``.
        package var device: String?

        package init(id: UUID, project: URL, workspace: URL, action: WorkspaceSetup.Action, device: String? = nil) {
            self.id = id
            self.project = project
            self.workspace = workspace
            self.action = action
            self.device = device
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

    /// A trial workspace to make in the caller's project, its setups run as part of it.
    package struct CreateTrial: Codable, Hashable, Sendable {
        package var id: UUID
        /// Its name, `setup-trial-N`, and its branch's after ``branchType``.
        package var name: String
        /// The type of its branch: `test` for `test/setup-trial-N`.
        package var branchType: String
        /// The roots of the projects of a folder of several repositories it takes, in the folder's order; empty for
        /// one repository.
        package var projects: [URL]
        /// How long the window waits for it before it reports that it still runs; it reports again once it is made.
        package var wait: Duration

        package init(id: UUID = UUID(), name: String, branchType: String, projects: [URL], wait: Duration) {
            self.id = id
            self.name = name
            self.branchType = branchType
            self.projects = projects
            self.wait = wait
        }
    }
}

extension WorkspaceToolApply {
    /// The child workspaces to make of the caller's workspace.
    package struct CreateChildren: Codable, Hashable, Sendable {
        package var id: UUID
        /// The caller's workspace, normalized: the children's parent.
        package var parent: String
        /// The tasks whose workspaces to make, in the call's order, the others refused: each with its checked name, its
        /// branch type and its bases, `@main` read as the main checkout.
        package var children: [WorkspaceTaskArguments]

        package init(id: UUID = UUID(), parent: String, children: [WorkspaceTaskArguments]) {
            self.id = id
            self.parent = parent
            self.children = children
        }
    }
}

/// What the engine did for this Mac's window that the window shows as its own: the notices, the trash with Undo, the
/// tabs of what went.
package enum WorkspaceToolChange: Codable, Hashable, Sendable {
    /// The Delete of a workspace of one repository the window asked for, or why it did not run.
    case deleted(DeleteDone)
    /// The Delete of the caller's own workspace the window asked for, kept for the end of the caller's turn, or why it
    /// is not.
    case deferred(DeleteAnswer)
    /// The Delete of a workspace of several repositories the window asked for.
    case groupDeleted(GroupDeleteDone)
    /// The Merge of a workspace of one repository the window asked for, with the Delete after it, or why it did not
    /// run.
    case merged(MergeDone)
    /// The Merge of a workspace of several repositories the window asked for, with the Delete after it, or why it did
    /// not run.
    case groupMerged(GroupMergeDone)
    /// The workspaces just made of projects never set up: the window offers to set them up.
    case notSetUp([NotSetUp])

    /// A project never set up whose new workspaces got only their branch and synced files.
    package struct NotSetUp: Codable, Hashable, Sendable {
        /// The project's main checkout.
        package var project: URL
        /// The names of the workspaces the call made.
        package var made: [String]
        /// What they did not get.
        package var notCopied: [NotCopiedEntry]

        package init(project: URL, made: [String], notCopied: [NotCopiedEntry]) {
            self.project = project
            self.made = made
            self.notCopied = notCopied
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
        /// The trial workspace is made, its setups ran, and the window asks for its Delete.
        case trialMade(TrialMade)
        /// The window did not make the trial workspace, for the reason it gives.
        case trialFailed(String)
        /// How each child of ``WorkspaceToolApply/CreateChildren/children`` got on, in their order: its worktree is
        /// added, or why it was not made.
        case children([MadeChild])
        /// The creation of a child ``children(_:)`` told as added failed after, for `reason`; its folder is `path`.
        case childFailed(path: URL, reason: String)
        case agentBegun(BegunInWindow)
        case agentNotBegun(AgentBeginRefusal)
        /// False when the window shows no such chat.
        case chatClosed(Bool)
        /// `nil` when the window does not show the workspace.
        case deleteTold(ToldDelete?)
        /// The window shows the workspace and could not read what its Delete needs, for this reason.
        case deleteNotTold(String)
        case setupActedOn(Bool)
    }

    package struct ToldDelete: Codable, Hashable, Sendable {
        package enum Request: Codable, Hashable, Sendable {
            case workspace(WorkspaceDeleteRequest)
            case group(GroupDeleteRequest)
        }

        package var request: Request
        package var hold: WorkspaceHold?

        package init(request: Request, hold: WorkspaceHold?) {
            self.request = request
            self.hold = hold
        }
    }

    package struct BegunInWindow: Codable, Hashable, Sendable {
        /// `nil` while a new workspace is made ready.
        package var agentID: String?
        /// `nil` in Scratch and in the Inbox.
        package var folder: URL?
        package var name: String?
        package var waitsForSetup: Bool
        /// The id of a workspace of several repositories the host has no record of yet.
        package var groupID: UUID?

        package init(
            agentID: String?,
            folder: URL?,
            name: String?,
            waitsForSetup: Bool = false,
            groupID: UUID? = nil
        ) {
            self.groupID = groupID
            self.agentID = agentID
            self.folder = folder
            self.name = name
            self.waitsForSetup = waitsForSetup
        }
    }

    /// One child workspace of `create_workspaces` as the window reports it.
    package enum MadeChild: Codable, Hashable, Sendable {
        case added(AddedChild)
        /// It was not made, for the reason the window gives.
        case failed(String)
    }

    /// A child workspace whose worktree is added; its files, setup and agent may still come.
    package struct AddedChild: Codable, Hashable, Sendable {
        /// Its name in the tools.
        package var name: String
        package var branch: String
        package var path: URL
        /// True when its setup waits for "Run this setup?".
        package var waits: Bool
        /// The project whose window lists it, when that is not the caller's.
        package var project: String?

        package init(name: String, branch: String, path: URL, waits: Bool, project: String? = nil) {
            self.name = name
            self.branch = branch
            self.path = path
            self.waits = waits
            self.project = project
        }
    }

    /// A trial workspace the window made, and how it asks for its Delete.
    package struct TrialMade: Codable, Hashable, Sendable {
        /// Its folder.
        package var workspace: URL
        package var delete: TrialDelete

        package init(workspace: URL, delete: TrialDelete) {
            self.workspace = workspace
            self.delete = delete
        }
    }

    /// The Delete of a trial workspace as the window asks for it: the Delete of another workspace an agent asks for.
    package enum TrialDelete: Codable, Hashable, Sendable {
        case asked(WorkspaceChangeFacts)
        /// The window keeps the workspace, for this reason, which its notice shows.
        case kept(String)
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
