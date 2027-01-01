#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The agent's adapter makes it whole and says which answers it takes; a list carries it ``listed(within:)``.
package struct PendingAsk: Codable, Hashable, Sendable, Identifiable {
    package var id: UUID
    package var agent: AgentKind
    package var seat: AgentSeat
    /// `nil` when the agent itself asks.
    package var subagentID: String?
    /// Whether the agent's terminal does not show the question while an answer to it may come from elsewhere.
    package var isHiddenInTerminal: Bool
    /// The keys that close the question in the terminal, for one whose agent does not tell that it was answered there.
    package var closingKeys: [TerminalKey]?
    package var receivedAt: Date
    package var content: Content
    /// Agents differ in what they take for the same content.
    package var offers: [PendingAskAnswer.Kind]
    /// Whether something of the whole ask is left out: nobody may approve it by the rest.
    package internal(set) var isCut = false

    package init(
        id: UUID = UUID(),
        agent: AgentKind,
        seat: AgentSeat,
        subagentID: String? = nil,
        isHiddenInTerminal: Bool = false,
        closingKeys: [TerminalKey]? = nil,
        receivedAt: Date,
        content: Content,
        offers: [PendingAskAnswer.Kind]
    ) {
        self.id = id
        self.agent = agent
        self.seat = seat
        self.subagentID = subagentID
        self.isHiddenInTerminal = isHiddenInTerminal
        self.closingKeys = closingKeys
        self.receivedAt = receivedAt
        self.content = content
        self.offers = offers
    }

    package enum Content: Hashable, Sendable {
        case permission(Permission)
        case questions([Question])
        case plan(Text)
        /// From a host newer than this build.
        case unknown(kind: String)
    }

    package struct Permission: Codable, Hashable, Sendable {
        package var tool: String
        package var purpose: String?
        package var subject: Subject
        package var suggestions: [Suggestion]

        package init(tool: String, purpose: String? = nil, subject: Subject, suggestions: [Suggestion] = []) {
            self.tool = tool
            self.purpose = purpose
            self.subject = subject
            self.suggestions = suggestions
        }
    }

    package enum Subject: Hashable, Sendable {
        case command(Text)
        case edits(Edits)
        case text(Text)
        /// From a host newer than this build.
        case unknown(kind: String)
    }

    package struct Text: Codable, Hashable, Sendable {
        package internal(set) var text: String
        /// Of the whole text, however much of it is here.
        package private(set) var lineCount: Int

        package init(_ whole: String) {
            text = whole
            lineCount = EditPatch.lineCount(of: whole)
        }
    }

    package struct Edits: Codable, Hashable, Sendable {
        package internal(set) var files: [FileEdit]
        /// Of the whole ask, however many of them are here.
        package private(set) var fileCount: Int

        /// - Parameter whole: The edits with every line of theirs.
        package init(_ whole: [FileEdit]) {
            files = whole
            fileCount = whole.count
        }
    }

    /// A wider leave the agent itself proposes, such as for every edit of the session.
    package struct Suggestion: Codable, Hashable, Sendable, Identifiable {
        package var id: String
        package var title: String
        package var items: [String]?
        package var scope: String?

        package init(id: String, title: String, items: [String]? = nil, scope: String? = nil) {
            self.id = id
            self.title = title
            self.items = items
            self.scope = scope
        }
    }

    package struct Question: Codable, Hashable, Sendable {
        package var header: String?
        package var text: String
        package var options: [Option]
        package var takesSeveral: Bool
        package var takesOwnText: Bool

        package init(
            header: String? = nil,
            text: String,
            options: [Option],
            takesSeveral: Bool = false,
            takesOwnText: Bool = false
        ) {
            self.header = header
            self.text = text
            self.options = options
            self.takesSeveral = takesSeveral
            self.takesOwnText = takesOwnText
        }
    }

    package struct Option: Codable, Hashable, Sendable {
        package var title: String
        package var explanation: String?

        package init(title: String, explanation: String? = nil) {
            self.title = title
            self.explanation = explanation
        }
    }
}

extension PendingAsk {
    /// The answers to put before the user: nobody approves what this build cannot show them.
    package var shownOffers: [PendingAskAnswer.Kind] {
        isUnderstood ? offers : offers.filter { !$0.approves }
    }

    private var isUnderstood: Bool {
        switch content {
        case .unknown: false
        case .permission(let permission): if case .unknown = permission.subject { false } else { true }
        case .questions, .plan: true
        }
    }

    package func takes(_ answer: PendingAskAnswer) -> Bool {
        guard offers.contains(answer.kind) else { return false }
        switch answer {
        case .allow, .deny, .startPlan:
            return true
        case .allowSuggested(let id):
            guard case .permission(let permission) = content else { return false }
            return permission.suggestions.contains { $0.id == id }
        case .denySaying(let text), .changePlan(let text):
            return !text.trimming(.whitespacesAndNewlines).isEmpty
        case .replies(let replies):
            guard case .questions(let questions) = content, replies.count == questions.count else { return false }
            return zip(questions, replies).allSatisfy { $0.takes($1) }
        }
    }
}

extension PendingAsk.Question {
    fileprivate func takes(_ reply: PendingAskAnswer.Reply) -> Bool {
        let ownText = reply.text?.trimming(.whitespacesAndNewlines) ?? ""
        let picks = reply.options.count + (ownText.isEmpty ? 0 : 1)
        return picks > 0 && (takesSeveral || picks == 1) && (takesOwnText || ownText.isEmpty)
            && Set(reply.options).count == reply.options.count && reply.options.allSatisfy(options.indices.contains)
    }
}

// Coded by hand: a kind a newer host adds must still read.
extension PendingAsk.Content: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, permission, questions, plan
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch CodingKeys(rawValue: kind) {
        case .permission: self = .permission(try container.decode(PendingAsk.Permission.self, forKey: .permission))
        case .questions: self = .questions(try container.decode([PendingAsk.Question].self, forKey: .questions))
        case .plan: self = .plan(try container.decode(PendingAsk.Text.self, forKey: .plan))
        case .kind, nil: self = .unknown(kind: kind)
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .permission(let permission):
            try container.encode(CodingKeys.permission.rawValue, forKey: .kind)
            try container.encode(permission, forKey: .permission)
        case .questions(let questions):
            try container.encode(CodingKeys.questions.rawValue, forKey: .kind)
            try container.encode(questions, forKey: .questions)
        case .plan(let plan):
            try container.encode(CodingKeys.plan.rawValue, forKey: .kind)
            try container.encode(plan, forKey: .plan)
        case .unknown(let kind):
            try container.encode(kind, forKey: .kind)
        }
    }
}

extension PendingAsk.Subject: Codable {
    private enum CodingKeys: String, CodingKey {
        case kind, command, edits, text
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(String.self, forKey: .kind)
        switch CodingKeys(rawValue: kind) {
        case .command: self = .command(try container.decode(PendingAsk.Text.self, forKey: .command))
        case .edits: self = .edits(try container.decode(PendingAsk.Edits.self, forKey: .edits))
        case .text: self = .text(try container.decode(PendingAsk.Text.self, forKey: .text))
        case .kind, nil: self = .unknown(kind: kind)
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .command(let command):
            try container.encode(CodingKeys.command.rawValue, forKey: .kind)
            try container.encode(command, forKey: .command)
        case .edits(let edits):
            try container.encode(CodingKeys.edits.rawValue, forKey: .kind)
            try container.encode(edits, forKey: .edits)
        case .text(let text):
            try container.encode(CodingKeys.text.rawValue, forKey: .kind)
            try container.encode(text, forKey: .text)
        case .unknown(let kind):
            try container.encode(kind, forKey: .kind)
        }
    }
}
