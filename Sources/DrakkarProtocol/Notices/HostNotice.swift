import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Something a host tells the user, kept on its disk until a client dismisses it: an agent done, failed or waiting
/// for an answer, work waiting for Allow, trouble of the machine, an automation's record for the Inbox.
///
/// A client that was away finds what happened meanwhile with `notices.list`; one subscribed to the `notices` topic
/// hears each change as a ``NoticeChange``.
package struct HostNotice: Codable, Hashable, Sendable {
    /// Why the user is told; a kind this build does not know still decodes.
    package struct Kind: RawRepresentable, Codable, Hashable, Sendable {
        package let rawValue: String

        package init(rawValue: String) {
            self.rawValue = rawValue
        }

        /// An agent ended its turn with nothing left in the background.
        package static let done = Kind(rawValue: "done")
        /// An agent's turn ended in an error.
        package static let failed = Kind(rawValue: "failed")
        /// An agent's turn ended at the usage limit of the user's subscription.
        package static let limit = Kind(rawValue: "limit")
        /// An agent waits for the user: a question or a permission.
        package static let needsYou = Kind(rawValue: "needsYou")
        /// Work waits for the user's Allow, such as a new workspace's setup.
        package static let approval = Kind(rawValue: "approval")
        /// The machine needs the user, such as a Claude login or access to git.
        package static let machine = Kind(rawValue: "machine")
        /// An automation's record for the Inbox.
        package static let automation = Kind(rawValue: "automation")

        /// True for a kind whose agent or work waits for the user's answer.
        package var waitsForAnswer: Bool { self == .needsYou || self == .approval }
    }

    package var id: UUID
    /// The notice's place in the host's journal of notices, which only grows, across restarts too.
    package var seq: UInt64
    /// When the host posted it, to the millisecond: the same in a snapshot, an event and a list.
    package var at: Timestamp
    package var kind: Kind
    /// What the notice is about, such as `agent:<id>`: a later notice of the same subject replaces it.
    package var subject: String
    /// The agent the notice is about, `nil` for other notices.
    package var agent: AgentKind?
    /// The agent's pane, `nil` for an agent outside one or a notice of no agent.
    package var agentID: String?
    package var sessionID: String?
    /// The folder the agent works in, or the project of an automation: the client finds the project by it.
    package var folder: String?
    /// The headline, such as an automation's name; `nil` where the client makes its own.
    package var title: String?
    /// What the agent said, without its Markdown, or the detail of a failure: the start of it, ``bodyLimit`` characters
    /// at most.
    package var body: String?
    /// What an agent that waits for the user asks.
    package var ask: AgentAsk.Draft?
    /// The trouble of a ``Kind/machine`` notice.
    package var trouble: MachineTrouble?
    /// The Inbox record of an ``Kind/automation`` notice.
    package var inboxItem: UUID?

    package init(
        id: UUID = UUID(),
        seq: UInt64 = 0,
        at: Timestamp,
        kind: Kind,
        subject: String,
        agent: AgentKind? = nil,
        agentID: String? = nil,
        sessionID: String? = nil,
        folder: String? = nil,
        title: String? = nil,
        body: String? = nil,
        ask: AgentAsk.Draft? = nil,
        trouble: MachineTrouble? = nil,
        inboxItem: UUID? = nil
    ) {
        self.id = id
        self.seq = seq
        self.at = at
        self.kind = kind
        self.subject = subject
        self.agent = agent
        self.agentID = agentID
        self.sessionID = sessionID
        self.folder = folder
        self.title = title
        self.body = body.map { Self.cut($0, to: Self.bodyLimit) }
        self.ask = ask.map(Self.limited)
        self.trouble = trouble
        self.inboxItem = inboxItem
    }

    /// The most characters of a ``body``: enough for a banner; the whole message is in the agent's transcript.
    package static let bodyLimit = 1000
    /// The most characters of the subject of an ``ask``.
    ///
    /// Enough for the line shown, which a command's first lines give; a heredoc's command could outgrow a frame.
    package static let askLimit = 1000

    /// `ask` with its subject cut to ``askLimit``.
    package static func limited(_ ask: AgentAsk.Draft) -> AgentAsk.Draft {
        var limited = ask
        switch ask.subject {
        case .text(let text): limited.subject = .text(cut(text, to: askLimit))
        case .path(let path): limited.subject = .path(cut(path, to: askLimit))
        case .command(let command): limited.subject = .command(cut(command, to: askLimit))
        }
        return limited
    }

    private static func cut(_ text: String, to limit: Int) -> String {
        text.count > limit ? String(text.prefix(limit - 1)) + "…" : text
    }

    /// The subject of an agent's notices: its pane, or its session outside one.
    package static func subject(ofAgent key: String) -> String { "agent:\(key)" }

    /// The subject of the machine's `trouble`: one notice each.
    package static func subject(of trouble: MachineTrouble) -> String { "machine:\(trouble.rawValue)" }

    /// The subject of the lost sign-in of `agent`: each agent has its own, and a turn of one does not end another's.
    package static func subject(ofSignInOf agent: AgentKind) -> String {
        let subject = subject(of: .agentLogin)
        return agent == .impliedAgent ? subject : "\(subject).\(agent.rawValue)"
    }

    /// The subject of an Inbox record.
    package static func subject(ofInboxItem id: UUID) -> String { "inbox:\(id.uuidString.lowercased())" }

    /// The subject of an automation that waits for Allow.
    package static func subject(ofAutomation id: UUID) -> String { "automation:\(id.uuidString.lowercased())" }
}

/// What a machine needs of the user before its agents can work; a trouble this build does not know still decodes.
package struct MachineTrouble: RawRepresentable, Codable, Hashable, Sendable {
    package let rawValue: String

    package init(rawValue: String) {
        self.rawValue = rawValue
    }

    /// The machine's agent is not signed in, or its login ran out.
    package static let agentLogin = MachineTrouble(rawValue: "claudeLogin")
    /// The machine's git cannot reach a project's remote.
    package static let gitAccess = MachineTrouble(rawValue: "gitAccess")
    /// The machine's disk is nearly full.
    package static let diskSpace = MachineTrouble(rawValue: "diskSpace")
}

/// A change of a host's notices: the payload of a `notices` event.
package enum NoticeChange: Codable, Hashable, Sendable {
    /// A notice the host posted.
    case posted(HostNotice)
    /// Notices dismissed by a client, or replaced by a later one of their subject; `seq` is the dismissal's place in
    /// the journal.
    case dismissed(ids: [UUID], seq: UInt64)

    /// The change's place in the host's journal of notices.
    package var seq: UInt64 {
        switch self {
        case .posted(let notice): notice.seq
        case .dismissed(_, let seq): seq
        }
    }
}

/// A device put a notice before the user: a Mac they are away from need not ring for it.
package struct NoticeShown: Codable, Hashable, Sendable {
    package var id: UUID
    package var inboxItem: UUID?

    package init(id: UUID, inboxItem: UUID? = nil) {
        self.id = id
        self.inboxItem = inboxItem
    }
}

/// What a client tells the user of the notices it was away for: one summary, not a banner each.
package struct NoticeSummary: Codable, Hashable, Sendable {
    /// How many notices.
    package var events: Int
    /// How many agents, or works waiting for Allow, wait for the user's answer.
    package var waiting: Int

    package init(events: Int, waiting: Int) {
        self.events = events
        self.waiting = waiting
    }

    /// The summary of `notices`.
    package init(of notices: [HostNotice]) {
        events = notices.count
        waiting = Set(notices.filter(\.kind.waitsForAnswer).map(\.subject)).count
    }
}

/// A place in a host's journal of notices: a client lists what changed after it.
package struct NoticePosition: Codable, Hashable, Sendable {
    /// The journal: a new one, after its file was lost, has places of its own.
    package var journal: UUID
    package var seq: UInt64

    package init(journal: UUID, seq: UInt64) {
        self.journal = journal
        self.seq = seq
    }
}

package struct SeenNotice: Codable, Hashable, Sendable {
    package var id: UUID
    package var agentID: String

    package init(id: UUID, agentID: String) {
        self.id = id
        self.agentID = agentID
    }
}

/// The notices a client did not know of, the answer of `notices.list`, a page at a time.
package struct NoticesPage: Codable, Hashable, Sendable {
    /// The place the client lists after next: the page's last, the journal's head once nothing is left.
    package var position: NoticePosition
    /// True when the page starts the notices still standing over, and the client replaces what it knew: it listed
    /// from no position, or from one the journal no longer tells about.
    package var complete: Bool
    /// True when more notices follow: the client lists again after ``position``.
    package var more: Bool
    /// The notices standing posted after the position, oldest first.
    package var notices: [HostNotice]
    /// The notices dismissed after the position up to the page's end; empty when ``complete``.
    package var dismissed: [UUID]
    package var seen: [SeenNotice]
    /// The summary of all the notices standing after the position asked for, this page's and the pages that follow.
    package var summary: NoticeSummary

    package init(
        position: NoticePosition,
        complete: Bool,
        more: Bool,
        notices: [HostNotice],
        dismissed: [UUID],
        seen: [SeenNotice] = [],
        summary: NoticeSummary
    ) {
        self.position = position
        self.seen = seen
        self.complete = complete
        self.more = more
        self.notices = notices
        self.dismissed = dismissed
        self.summary = summary
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        position = try container.decode(NoticePosition.self, forKey: .position)
        complete = try container.decode(Bool.self, forKey: .complete)
        more = try container.decode(Bool.self, forKey: .more)
        notices = try container.decodeEach(HostNotice.self, forKey: .notices)
        dismissed = try container.decode([UUID].self, forKey: .dismissed)
        seen = try container.decodeIfPresent([SeenNotice].self, forKey: .seen) ?? []
        summary = try container.decode(NoticeSummary.self, forKey: .summary)
    }
}

/// A call of the `notices.*` group: the host's notices.
///
/// The method is `notices.<name>`; its params are the call itself.
package enum NoticesCall: Codable, Hashable, Sendable {
    /// The notices changed after `after`, a ``NoticesPage``; `nil` lists those standing from the start.
    case list(after: NoticePosition?)
    /// Dismisses notices on every client; one already gone is no failure.
    case dismiss(ids: [UUID])

    /// The method's name.
    package var method: String {
        switch self {
        case .list: "notices.list"
        case .dismiss: "notices.dismiss"
        }
    }

    /// True for a call that changes what the host keeps: it carries a `requestKey`.
    package var changesState: Bool {
        switch self {
        case .list: false
        case .dismiss: true
        }
    }
}

extension NoticesCall: NamedCall {}

/// The notices of one machine, through `notices.*`.
package struct HostNotices: Sendable {
    private let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    /// A page of the notices changed after `position`; of all those standing for `nil`.
    package func list(after position: NoticePosition?) async throws(HostError) -> NoticesPage {
        let call = NoticesCall.list(after: position)
        return try await client.call(RPCMethod<NoticesCall, NoticesPage>(call.method, changesState: false), call)
    }

    /// Dismisses notices on every client.
    package func dismiss(_ ids: [UUID]) async throws(HostError) {
        let call = NoticesCall.dismiss(ids: ids)
        let _: Empty = try await client.call(RPCMethod(call.method, changesState: call.changesState), call)
    }
}
