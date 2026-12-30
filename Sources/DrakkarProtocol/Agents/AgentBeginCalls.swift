import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

package enum AgentBeginning: Codable, Hashable, Sendable {
    case newWorkspace(project: ProjectID)
    case backlogTask(project: ProjectID, number: Int)
    case chat(in: WorkspaceAddress)
    case scratch
    case session(AgentSession, in: ConversationScope)
    case inboxItem(UUID)
}

package struct AgentBeginParams: Codable, Hashable, Sendable {
    package var what: AgentBeginning
    /// `nil` starts the main agent of the machine; a session goes on with its own.
    package var agent: AgentKind?
    package var model: String?
    package var text: String?
    /// What a new workspace is called, taken from `text` without it: a server cannot spell a name of another script in
    /// Latin letters, a client can.
    package var name: String?
    package var files: [UUID]?

    package init(
        what: AgentBeginning,
        agent: AgentKind? = nil,
        model: String? = nil,
        text: String? = nil,
        name: String? = nil,
        files: [UUID]? = nil
    ) {
        self.what = what
        self.agent = agent
        self.model = model
        self.text = text
        self.name = name
        self.files = files
    }
}

package struct AgentFileParams: Codable, Hashable, Sendable {
    package var name: String
    package var upload: UInt32

    package init(name: String, upload: UInt32) {
        self.name = name
        self.upload = upload
    }
}

package struct AgentFileAnswer: Codable, Hashable, Sendable {
    package var id: UUID

    package init(id: UUID) {
        self.id = id
    }
}

package struct AgentFileReadParams: Codable, Hashable, Sendable {
    package var path: String

    package init(path: String) {
        self.path = path
    }
}

package enum AgentBeginAnswer: Codable, Hashable, Sendable {
    case begun(BegunAgent)
    case refused(AgentBeginRefusal)
}

package struct BegunAgent: Codable, Hashable, Sendable {
    /// `nil` while a new workspace is made ready: the topic `agents` names its agent once it starts.
    package var agentID: String?
    /// `nil` in Scratch and in the Inbox.
    package var workspace: WorkspaceAddress?
    package var name: String?
    /// Whether the setup waits for "Run this setup?" on the Mac, and the agent with it.
    package var waitsForSetup: Bool
    /// False when a session went on without the text, which its agent did not take.
    package var isTextTaken: Bool

    package init(
        agentID: String?,
        workspace: WorkspaceAddress? = nil,
        name: String? = nil,
        waitsForSetup: Bool = false,
        isTextTaken: Bool = true
    ) {
        self.agentID = agentID
        self.workspace = workspace
        self.name = name
        self.waitsForSetup = waitsForSetup
        self.isTextTaken = isTextTaken
    }
}

package struct AgentBeginRefusal: Codable, Hashable, Sendable {
    package struct Reason: RawRepresentable, Codable, Hashable, Sendable {
        package let rawValue: String

        package init(rawValue: String) {
            self.rawValue = rawValue
        }

        package static let projectClosed = Reason(rawValue: "projectClosed")
        package static let folderMissing = Reason(rawValue: "folderMissing")
        package static let windowGone = Reason(rawValue: "windowGone")
        package static let agentNotReady = Reason(rawValue: "agentNotReady")
        package static let taskTaken = Reason(rawValue: "taskTaken")
        package static let nothingToDo = Reason(rawValue: "nothingToDo")
        package static let notStarted = Reason(rawValue: "notStarted")
        package static let fileGone = Reason(rawValue: "fileGone")
    }

    package var reason: Reason
    /// A sentence for the user.
    package var message: String

    package init(_ reason: Reason, _ message: String) {
        self.reason = reason
        self.message = message
    }

    package static func projectClosed(_ project: String) -> Self {
        Self(.projectClosed, "\(project) is closed. Open it in Drakkar on your Mac.")
    }

    package static func notReady(_ agent: AgentKind, on machine: AutomationToolMachine) -> Self {
        Self(.agentNotReady, "\(agent.productName) isn't set up on \(machine.name).")
    }
}

/// What the host asks the window of this Mac to do for a client that has none; the window reports with `agent.applied`.
package struct WindowApply: Codable, Hashable, Sendable {
    package var apply: WorkspaceToolApply
    /// The connection of the one window asked.
    package var client: String

    package init(apply: WorkspaceToolApply, client: String) {
        self.apply = apply
        self.client = client
    }
}

extension RPCMethod where Params == AgentBeginParams, Result == AgentBeginAnswer {
    package static var agentBegin: Self { Self("agent.begin", changesState: true) }
}

extension RPCMethod where Params == AgentFileParams, Result == AgentFileAnswer {
    package static var agentFileUpload: Self { Self("agent.file.upload", changesState: true) }
}

extension RPCMethod where Params == AgentFileReadParams, Result == StreamedAnswer {
    /// The stream has the bytes of the file as they are, not JSON.
    package static var agentFileRead: Self { Self("agent.file.read", changesState: false) }
}

extension RPCMethod where Params == WorkspaceToolApplied, Result == Empty {
    package static var agentApplied: Self { Self("agent.applied", changesState: true) }
}
