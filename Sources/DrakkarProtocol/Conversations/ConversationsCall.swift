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
    /// All of an item the stream `id` brought cut, up to ``ListLimits/ofOneItem``: ``ConversationItem``, on a stream;
    /// `conflict` once its number may be another's since `revision`.
    case item(id: UUID, revision: Int, number: Int)
    case stop(id: UUID)
    /// Names a conversation, running or kept, as its agent keeps the name: `Empty`.
    case rename(ConversationAddress, title: String)

    package var method: String {
        switch self {
        case .list: "conversations.list"
        case .follow: "conversations.follow"
        case .earlier: "conversations.earlier"
        case .item: "conversations.item"
        case .stop: "conversations.stop"
        case .rename: "conversations.rename"
        }
    }

    package var changesState: Bool {
        switch self {
        case .rename: true
        case .list, .follow, .earlier, .item, .stop: false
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
    /// What the agent runs or said last; only of a running one.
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
    /// `nil` for a kind of a newer host this client does not know, and for one the host cannot tell before it read the
    /// whole conversation: it comes in a change.
    package var item: TranscriptItem?
    package var isCut: Bool

    package init(_ item: TranscriptItem?, within limits: ListLimits = ListLimits()) {
        let listed = item?.listed(within: limits)
        self.item = listed?.item
        isCut = listed?.isCut ?? false
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        item = try? container.decodeIfPresent(TranscriptItem.self, forKey: .item)
        isCut = try container.decode(Bool.self, forKey: .isCut)
    }
}

/// A line of `conversations.follow`.
///
/// The numbers of the items go in their order without gaps, from 0 for the first of the conversation, or from more when
/// the host told the end before it counted what came before. A client goes past a line of a kind it does not know: no
/// line of a new kind may change what the others build on.
package enum ConversationLine: Codable, Hashable, Sendable {
    /// The end of the conversation, in place of all that came before.
    case start(ConversationStart)
    case changed(ConversationChange)
    /// The items right before those the client has, the first the number `from`; `isBeginning` when none are before
    /// them, `nil` from an older host, whose conversations begin with 0.
    case earlier(from: Int, items: [ConversationItem], isBeginning: Bool? = nil)
    case failed(String)

    /// About the most bytes of items one line carries: a line of one item may outgrow it.
    package static let mostBytes = 256 << 10
    /// About the most of the first one, for a client on a slow way: under the least window of a stream, so it goes
    /// without a wait for credits.
    package static let mostBytesAtStart = 48 << 10
}

struct ReadConversationLine: Decodable, Sendable {
    let line: ConversationLine?

    init(from decoder: any Decoder) throws {
        line = try ConversationLine.isKnown(in: decoder) ? ConversationLine(from: decoder) : nil
    }
}

extension ConversationLine {
    fileprivate static func isKnown(in decoder: any Decoder) throws -> Bool {
        try !decoder.container(keyedBy: CodingKeys.self).allKeys.isEmpty
    }
}

package struct ConversationStart: Codable, Hashable, Sendable {
    /// `nil` before the agent has one.
    package var session: AgentSession?
    /// Another once an item may have another number than it had.
    package var revision: Int
    package var from: Int
    package var items: [ConversationItem]

    package init(session: AgentSession?, revision: Int, from: Int, items: [ConversationItem]) {
        self.session = session
        self.revision = revision
        self.from = from
        self.items = items
    }

    /// The session of an agent this client does not know reads as none.
    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        session = try? container.decodeIfPresent(AgentSession.self, forKey: .session)
        revision = try container.decode(Int.self, forKey: .revision)
        from = try container.decode(Int.self, forKey: .from)
        items = try container.decode([ConversationItem].self, forKey: .items)
    }
}

package struct ConversationChange: Codable, Hashable, Sendable {
    package var revision: Int
    /// The number of the first of ``items``, each in place of the one of its number or after the last.
    package var from: Int
    package var items: [ConversationItem]
    /// The number after the last item of the conversation: those the client has from it on are gone.
    package var count: Int

    package init(revision: Int, from: Int, items: [ConversationItem], count: Int) {
        self.revision = revision
        self.from = from
        self.items = items
        self.count = count
    }
}
