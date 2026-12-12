#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The session a question goes to: a new one under an id the asker chose, or one asked before.
package enum AskSession: Codable, Sendable, Hashable {
    case new(String)
    case resume(String)

    /// The session's id.
    package var id: String {
        switch self {
        case .new(let id), .resume(let id): id
        }
    }
}

/// One question to an agent about the code of a copy, in a run without a terminal that only reads.
///
/// The agent starts in ``copy`` and may read it and ``history``; it writes nowhere, and its commands run only to read
/// git.
package struct AgentAskRequest: Sendable, Hashable {
    /// The copy the question is about: the working directory.
    package var copy: URL
    /// The folder of the copy's past sessions as text, which the agent may read too.
    package var history: URL
    /// A folder for this run's files alone, outside ``copy`` and ``history``: what they hold can be secret.
    ///
    /// It goes away with the run.
    package var filesFolder: URL
    /// The question, of any length and starting with any character.
    package var question: String
    package var session: AskSession
    /// The path of the agent's program from Settings, `nil` or empty to look for it.
    package var configuredProgram: String?
    /// The user's environment; the agent gets it without what its adapter leaves out, as a run of an automation.
    package var environment: [String: String]
    /// Time between the stop of the run and the kill of its program.
    package var terminationGrace: Duration

    package init(
        copy: URL,
        history: URL,
        filesFolder: URL,
        question: String,
        session: AskSession,
        configuredProgram: String? = nil,
        environment: [String: String],
        terminationGrace: Duration = .seconds(2)
    ) {
        self.copy = copy
        self.history = history
        self.filesFolder = filesFolder
        self.question = question
        self.session = session
        self.configuredProgram = configuredProgram
        self.environment = environment
        self.terminationGrace = terminationGrace
    }
}

/// Asks an agent about the code of a copy.
package protocol AgentAskRunning: Sendable {
    /// Runs the agent once on `request`.
    ///
    /// Ending the iteration stops the run: its program gets SIGTERM, and SIGKILL after the request's grace.
    ///
    /// - Parameter request: The question and where it is asked.
    /// - Returns: What the agent does as it answers, up to `.finished`; `.output` carries only what its program
    ///   printed besides the answer, such as its errors. It fails with ``AgentHeadlessRefusal`` before the agent
    ///   starts, or with `ProcessError`.
    func ask(_ request: AgentAskRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error>
}
