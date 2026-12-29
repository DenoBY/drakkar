import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `conversations.*` group: the agents' sessions for a client without the machine's paths.
///
/// The method is `conversations.<case>`; its params are the call itself. An id no list of the machine has is `notFound`.
package enum ConversationsCall: Codable, Hashable, Sendable {
    /// ``Conversation``s, the last changed first, on a stream.
    case list(ConversationScope)
    /// A live stream of ``ConversationLine``s until `stop` with `id`: the end of the conversation first.
    case follow(ConversationAddress, id: UUID)
    /// Asks for the items before those the stream `id` brought: they come on it, in their order among its changes.
    case earlier(id: UUID)
    /// All of an item the stream `id` brought cut: ``TranscriptItem``, on a stream; `conflict` once the conversation
    /// started over since `revision`.
    case item(id: UUID, revision: Int, number: Int)
    case stop(id: UUID)

    package var method: String {
        switch self {
        case .list: "conversations.list"
        case .follow: "conversations.follow"
        case .earlier: "conversations.earlier"
        case .item: "conversations.item"
        case .stop: "conversations.stop"
        }
    }
}

extension ConversationsCall: NamedCall {}

package enum ConversationScope: Codable, Hashable, Sendable {
    case running
    /// Of the main checkout and every workspace, those since removed too.
    case project(ProjectID)
    case workspace(WorkspaceAddress)
    case scratch
}

package enum ConversationAddress: Codable, Hashable, Sendable {
    /// Whatever session the agent of the pane is in: after a `/clear` the stream starts over with the new one.
    case agent(String)
    case session(AgentSession, in: ConversationScope)
}

package struct Conversation: Codable, Hashable, Sendable {
    package var session: AgentSession
    /// The pane of the agent that is in it now.
    package var agentID: String?
    package var title: String?
    /// What the agent asks, runs or said last; only of a running one.
    package var lastLine: String?
    /// `nil` in Scratch.
    package var workspace: ProjectWorkspace?
    package var updatedAt: Date

    package init(
        session: AgentSession,
        agentID: String? = nil,
        title: String?,
        lastLine: String? = nil,
        workspace: ProjectWorkspace? = nil,
        updatedAt: Date
    ) {
        self.session = session
        self.agentID = agentID
        self.title = title
        self.lastLine = lastLine
        self.workspace = workspace
        self.updatedAt = updatedAt
    }
}

package struct ConversationItem: Codable, Hashable, Sendable {
    /// `nil` for a kind of a newer host this client does not know.
    package var item: TranscriptItem?
    package var isCut: Bool

    package init(_ item: TranscriptItem) {
        let listed = item.listed()
        self.item = listed.item
        isCut = listed.isCut
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        item = try? container.decodeIfPresent(TranscriptItem.self, forKey: .item)
        isCut = try container.decode(Bool.self, forKey: .isCut)
    }
}

/// A line of `conversations.follow`: an item's number is its place in the conversation, counted from 0.
package enum ConversationLine: Codable, Hashable, Sendable {
    /// The end of the conversation, its first item the number `from`, in place of all that came before.
    case start(session: AgentSession?, revision: Int, from: Int, items: [ConversationItem])
    /// The items from the number `from` on, each in place of the one of its number or after the last.
    case changed(from: Int, items: [ConversationItem])
    /// The items right before those the client has, the first the number `from`.
    case earlier(from: Int, items: [ConversationItem])
    case failed(String)

    /// About the most bytes of items one line carries: a line of one item may outgrow it.
    package static let mostBytes = 256 << 10
}
