import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a machine seals into a push for a device.
///
/// It carries facts, not the words of a notification: which of them show, and with what buttons, is the device's to
/// decide, as it knows the user's settings of it.
package struct PushMessage: Hashable, Sendable {
    package enum Content: Hashable, Sendable {
        case news(PushNews)
        /// The news of these keys is over: a notification of theirs from before ``PushMessage/at`` goes.
        case over([String])
    }

    /// Grows only with a change an earlier build would misread; new fields are not one.
    package static let version = 1

    package var host: HostID
    package var at: Timestamp
    package var content: Content

    package init(host: HostID, at: Timestamp, _ content: Content) {
        self.host = host
        self.at = at
        self.content = content
    }

    /// The message as JSON of `limit` bytes at most, its longest texts cut for it.
    ///
    /// - Returns: `nil` when it does not fit even without its texts.
    package func json(within limit: Int) -> [UInt8]? {
        if let json, json.count <= limit { return json }
        guard case .news(var news) = content else { return nil }
        news.isWhole = false
        var message = self
        for text in [\PushNews.detail, \.purpose, \.headline, \.place, \.project] {
            guard let whole = news[keyPath: text] else { continue }
            func cut(to bytes: Int) -> [UInt8]? {
                news[keyPath: text] = bytes > 0 ? whole.prefix(utf8: bytes) : nil
                message.content = .news(news)
                return message.json.flatMap { $0.count <= limit ? $0 : nil }
            }
            guard cut(to: 0) != nil else { continue }
            var (fits, tooMuch) = (0, min(whole.utf8.count, limit) + 1)
            while tooMuch - fits > 1 {
                let middle = (fits + tooMuch) / 2
                if cut(to: middle) == nil { tooMuch = middle } else { fits = middle }
            }
            return cut(to: fits)
        }
        return nil
    }

    private var json: [UInt8]? {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        return (try? encoder.encode(self)).map(Array.init)
    }
}

extension PushMessage: Codable {
    private enum CodingKeys: String, CodingKey {
        case version = "v"
        case host, at, over
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard try container.decode(Int.self, forKey: .version) == Self.version else {
            throw DecodingError.dataCorruptedError(
                forKey: .version,
                in: container,
                debugDescription: "of another version"
            )
        }
        host = try container.decode(HostID.self, forKey: .host)
        at = try container.decode(Timestamp.self, forKey: .at)
        if let keys = try container.decodeIfPresent([String].self, forKey: .over) {
            content = .over(keys)
        } else {
            content = .news(try PushNews(from: decoder))
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(Self.version, forKey: .version)
        try container.encode(host, forKey: .host)
        try container.encode(at, forKey: .at)
        switch content {
        case .news(let news): try news.encode(to: encoder)
        case .over(let keys): try container.encode(keys, forKey: .over)
        }
    }
}

extension String {
    fileprivate func prefix(utf8 limit: Int) -> String {
        guard utf8.count > limit else { return self }
        var end = utf8.index(startIndex, offsetBy: limit)
        while Index(end, within: self) == nil { end = utf8.index(before: end) }
        return String(self[..<end])
    }
}

package struct PushNews: Hashable, Sendable {
    package struct Kind: RawRepresentable, Codable, Hashable, Sendable {
        package let rawValue: String

        package init(rawValue: String) {
            self.rawValue = rawValue
        }

        /// The agent's question, which takes an answer from the device (``PushNews/ask``).
        package static let ask = Kind(rawValue: "ask")
        package static let needsYou = Kind(rawValue: "needsYou")
        package static let failed = Kind(rawValue: "failed")
        package static let limit = Kind(rawValue: "limit")
        package static let setup = Kind(rawValue: "setup")
        package static let signIn = Kind(rawValue: "signIn")
        package static let done = Kind(rawValue: "done")
        package static let automation = Kind(rawValue: "automation")
    }

    package struct Ask: Codable, Hashable, Sendable {
        package struct Subject: RawRepresentable, Codable, Hashable, Sendable {
            package let rawValue: String

            package init(rawValue: String) {
                self.rawValue = rawValue
            }

            package static let command = Subject(rawValue: "command")
            package static let text = Subject(rawValue: "text")
            package static let edits = Subject(rawValue: "edits")
            package static let questions = Subject(rawValue: "questions")
            package static let plan = Subject(rawValue: "plan")
        }

        package var id: PendingAsk.ID
        package var offers: [PendingAskAnswer.Kind]
        package var subject: Subject

        package init(id: PendingAsk.ID, offers: [PendingAskAnswer.Kind], subject: Subject) {
            self.id = id
            self.offers = offers
            self.subject = subject
        }
    }

    package enum Target: Hashable, Sendable {
        case agent(String)
        case inbox(UUID)
        case setup(WorkspaceAddress)
        case machine
    }

    package var key: String
    package var kind: Kind
    /// The name of the workspace, `Scratch` or the automation's name.
    package var place: String?
    package var project: String?
    package var agent: AgentKind?
    package var headline: String?
    package var purpose: String?
    package var detail: String?
    /// Of the whole detail, however much of it is here.
    package var lines: Int
    /// Whether nothing is left out of it: nobody may approve an ask by a part of it.
    package var isWhole: Bool
    /// Taken out twice, Markdown loses what the agent meant to be read, as in `__init__`; an earlier host does not say.
    package var isPlain: Bool?
    package var ask: Ask?
    package var target: Target?

    package init(
        key: String,
        kind: Kind,
        place: String? = nil,
        project: String? = nil,
        agent: AgentKind? = nil,
        headline: String? = nil,
        purpose: String? = nil,
        detail: String? = nil,
        lines: Int = 0,
        isWhole: Bool = true,
        isPlain: Bool? = nil,
        ask: Ask? = nil,
        target: Target? = nil
    ) {
        self.key = key
        self.kind = kind
        self.place = place
        self.project = project
        self.agent = agent
        self.headline = headline
        self.purpose = purpose
        self.detail = detail
        self.lines = lines
        self.isWhole = isWhole
        self.isPlain = isPlain
        self.ask = ask
        self.target = target
    }

    package static func key(ofAsk id: PendingAsk.ID) -> String { "ask:\(id.uuidString.lowercased())" }

    package static func key(ofSetup workspace: UUID) -> String { "setup:\(workspace.uuidString.lowercased())" }
}

extension PushNews {
    /// What the user may allow stays as it is, to the character.
    package var inPlainText: PushNews {
        guard isPlain != true, isProse, let detail else { return self }
        let text = PlainMarkdown.text(detail)
        let taken = PendingAsk.Text(detail).lineCount - PendingAsk.Text(text).lineCount
        var news = self
        news.detail = text
        news.lines = max(lines - taken, 0)
        news.isPlain = true
        return news
    }

    private var isProse: Bool {
        guard let ask else { return [.done, .failed, .limit, .automation].contains(kind) }
        return [.questions, .plan].contains(ask.subject) && !ask.offers.contains(.allow)
    }
}

extension PushNews: Codable {
    private enum CodingKeys: String, CodingKey {
        case key, kind, place, project, agent, headline, purpose, detail, lines, isWhole, isPlain, ask
        case target = "to"
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        key = try container.decode(String.self, forKey: .key)
        kind = try container.decode(Kind.self, forKey: .kind)
        place = try container.decodeIfPresent(String.self, forKey: .place)
        project = try container.decodeIfPresent(String.self, forKey: .project)
        agent = try? container.decodeIfPresent(AgentKind.self, forKey: .agent)
        headline = try container.decodeIfPresent(String.self, forKey: .headline)
        purpose = try container.decodeIfPresent(String.self, forKey: .purpose)
        detail = try container.decodeIfPresent(String.self, forKey: .detail)
        lines = try container.decodeIfPresent(Int.self, forKey: .lines) ?? 0
        isWhole = try container.decodeIfPresent(Bool.self, forKey: .isWhole) ?? false
        isPlain = try container.decodeIfPresent(Bool.self, forKey: .isPlain)
        ask = try container.decodeIfPresent(Ask.self, forKey: .ask)
        target = try? container.decodeIfPresent(Target.self, forKey: .target)
    }
}

extension PushNews.Target: Codable {
    private enum CodingKeys: CodingKey {
        case agent, inbox, setup, machine
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let agent = try container.decodeIfPresent(String.self, forKey: .agent) {
            self = .agent(agent)
        } else if let item = try container.decodeIfPresent(UUID.self, forKey: .inbox) {
            self = .inbox(item)
        } else if let workspace = try container.decodeIfPresent(WorkspaceAddress.self, forKey: .setup) {
            self = .setup(workspace)
        } else if container.contains(.machine) {
            self = .machine
        } else {
            throw DecodingError.dataCorrupted(
                DecodingError.Context(codingPath: decoder.codingPath, debugDescription: "no known target")
            )
        }
    }

    package func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .agent(let id): try container.encode(id, forKey: .agent)
        case .inbox(let id): try container.encode(id, forKey: .inbox)
        case .setup(let workspace): try container.encode(workspace, forKey: .setup)
        case .machine: try container.encode(true, forKey: .machine)
        }
    }
}
