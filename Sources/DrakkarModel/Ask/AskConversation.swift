#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A conversation about the code of a copy: one agent session, a question after another, kept on the copy's host.
package struct AskConversation: Codable, Sendable, Hashable, Identifiable {
    /// The agent's session, which every question after the first resumes.
    package var sessionID: String
    package var agent: AgentKind
    /// The model the user picked for the next questions; `nil` for the agent's default.
    package var model: String?
    /// The copy the conversation is about, its root path as the client names it.
    package var copy: String
    package var title: String
    /// The files the questions were sent with, paths from the copy's root, in the order they came.
    package var places: [String]
    /// Whether the conversation is over: it shows only in Sessions.
    package var isFinished: Bool
    /// Whether the agent began the session; until it does, the next question starts a new one, as the first may have
    /// ended before the agent kept anything to resume.
    package var isStarted: Bool
    package var messages: [AskMessage]

    package var id: String { sessionID }

    package init(
        sessionID: String,
        agent: AgentKind,
        model: String? = nil,
        copy: String,
        title: String,
        places: [String] = [],
        isFinished: Bool = false,
        isStarted: Bool = true,
        messages: [AskMessage] = []
    ) {
        self.sessionID = sessionID
        self.agent = agent
        self.model = model
        self.copy = copy
        self.title = title
        self.places = places
        self.isFinished = isFinished
        self.isStarted = isStarted
        self.messages = messages
    }

    private enum CodingKeys: String, CodingKey {
        case sessionID, agent, model, copy, title, places, isFinished, isStarted, messages
    }

    package init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        sessionID = try container.decode(String.self, forKey: .sessionID)
        agent = try container.decode(AgentKind.self, forKey: .agent)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        copy = try container.decode(String.self, forKey: .copy)
        title = try container.decodeIfPresent(String.self, forKey: .title) ?? ""
        places = try container.decodeIfPresent([String].self, forKey: .places) ?? []
        isFinished = try container.decodeIfPresent(Bool.self, forKey: .isFinished) ?? false
        // Kept before Drakkar noted it: the session most likely began.
        isStarted = try container.decodeIfPresent(Bool.self, forKey: .isStarted) ?? true
        messages = try container.decodeEachIfPresent(AskMessage.self, forKey: .messages) ?? []
    }
}

/// A question of a conversation and its answer.
package struct AskMessage: Codable, Sendable, Hashable {
    package var question: String
    /// The code the question was sent with.
    package var chips: [AskChip]
    /// The answer in Markdown; empty while there is none.
    package var answer: String
    /// Why the answer failed; `nil` while it runs and once it came.
    package var failure: AskFailure?

    package init(question: String, chips: [AskChip] = [], answer: String = "", failure: AskFailure? = nil) {
        self.question = question
        self.chips = chips
        self.answer = answer
        self.failure = failure
    }
}

/// Why the answer to a question failed.
package enum AskFailure: Codable, Sendable, Hashable {
    /// The agent failed: why, in words for the person, and what its program printed besides the answer.
    case failed(reason: String, output: String)
    /// The agent's program is not on the copy's machine.
    case programNotFound(reason: String)
}

/// Code a question was sent with: a file, or lines of it.
package struct AskChip: Codable, Sendable, Hashable {
    /// The file's path from the copy's root.
    package var path: String
    /// The first and last line, counted from 1; `nil` for the whole file.
    package var lines: ClosedRange<Int>?

    package init(path: String, lines: ClosedRange<Int>? = nil) {
        self.path = path
        self.lines = lines
    }
}

/// A question as the client sends it to the host of the copy.
package struct AskQuestion: Codable, Sendable, Hashable {
    package var agent: AgentKind
    /// The project's root, normalized, whose conversations are kept together.
    package var project: String
    /// The copy's root, where the agent starts.
    package var copy: String
    package var session: AskSession
    package var model: String?
    /// What the agent reads, the code it is about included.
    package var text: String

    package init(agent: AgentKind, project: String, copy: String, session: AskSession, model: String?, text: String) {
        self.agent = agent
        self.project = project
        self.copy = copy
        self.session = session
        self.model = model
        self.text = text
    }
}
