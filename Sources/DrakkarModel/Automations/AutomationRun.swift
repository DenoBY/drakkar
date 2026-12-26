#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Tokens a run spent.
package struct AutomationTokens: Sendable, Hashable, Codable {
    package var input: Int
    package var output: Int

    package init(input: Int, output: Int) {
        self.input = input
        self.output = output
    }

    /// Both directions together.
    package var total: Int {
        input + output
    }

    /// `512 tokens`, `18.4k tokens`.
    package var words: String {
        total < 1000 ? "\(total) tokens" : "\((Double(total) / 1000).onePlace)k tokens"
    }
}

/// One run of an automation: what `run.json` holds.
package struct AutomationRun: Sendable, Hashable, Codable {
    /// The name of the record's file in the run's folder.
    package static let fileName = "run.json"

    /// How a run ended, or that it has not.
    package enum Status: String, Sendable, Hashable, Codable, CaseIterable {
        case running
        case done
        /// `Run first` printed nothing or the agent found nothing to report.
        case nothingToDo = "nothing_to_do"
        case failed
        /// The user stopped it.
        case stopped
        /// Missed and past its limit, so it did not run.
        case skipped
        /// A firing or a step that did not go because the folder changed and waits for Allow.
        case waitsForAllow = "waits_for_allow"
    }

    package var id: UUID
    package var automationID: UUID
    /// The agent the run started with; `nil` when a host older than the field told of the run.
    package var agent: AgentKind?
    /// ``agent``, with the one every run had before the field.
    package var ranBy: AgentKind {
        // swiftlint:disable:next default_agent_fallback - a record without the field names no agent
        agent ?? .impliedAgent
    }
    package var status: Status
    package var startedAt: Date
    package var finishedAt: Date?
    package var tokens: AutomationTokens?
    /// The agent's own verdict, which can be set on a run its output calls a success.
    package var isError: Bool
    /// The tools the agent asked for and was refused, one name per refusal.
    package var permissionDenials: [String]
    /// The agent's session, for resuming it; `nil` when the agent did not start.
    package var sessionID: String?
    /// Why it failed, stopped or waits, in words for the person.
    package var reason: String?
    /// The Result column of Runs, such as `report in Inbox`.
    package var summary: String?

    private enum CodingKeys: String, CodingKey {
        case id
        case automationID = "automation_id"
        case agent
        case status
        case startedAt = "started_at"
        case finishedAt = "finished_at"
        case tokens
        case isError = "is_error"
        case permissionDenials = "permission_denials"
        case sessionID = "session_id"
        case reason
        case summary
    }

    package init(
        id: UUID,
        automationID: UUID,
        agent: AgentKind? = nil,
        status: Status,
        startedAt: Date,
        finishedAt: Date? = nil,
        tokens: AutomationTokens? = nil,
        isError: Bool = false,
        permissionDenials: [String] = [],
        sessionID: String? = nil,
        reason: String? = nil,
        summary: String? = nil
    ) {
        self.id = id
        self.automationID = automationID
        self.agent = agent
        self.status = status
        self.startedAt = startedAt
        self.finishedAt = finishedAt
        self.tokens = tokens
        self.isError = isError
        self.permissionDenials = permissionDenials
        self.sessionID = sessionID
        self.reason = reason
        self.summary = summary
    }

    /// Reads a record.
    ///
    /// - Throws: `AutomationFileError` with the reason.
    package static func parse(_ data: Data) throws(AutomationFileError) -> AutomationRun {
        try AutomationJSON.decode(AutomationRun.self, from: data, file: fileName)
    }

    /// Writes a record with sorted keys.
    ///
    /// - Throws: `EncodingError` from `JSONEncoder`.
    package func encoded() throws -> Data {
        try AutomationJSON.encode(self)
    }
}
