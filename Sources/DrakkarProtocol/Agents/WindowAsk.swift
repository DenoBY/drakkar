import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package enum WindowAsk: Codable, Hashable, Sendable {
    case beginAgent(BeginAgent)
    case closeChat(CloseChat)
    case tellDelete(TellDelete)
    case actOnSetup(ActOnSetup)

    package var id: UUID {
        switch self {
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
}

package struct WindowAnswer: Codable, Hashable, Sendable {
    package var id: UUID
    package var outcome: Outcome

    package enum Outcome: Codable, Hashable, Sendable {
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

    package init(id: UUID, outcome: Outcome) {
        self.id = id
        self.outcome = outcome
    }
}
