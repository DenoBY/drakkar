#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The session a question goes to: a new one under an id the asker chose, or one asked before.
///
/// An agent that names its sessions itself takes no id: a new one goes by the id of ``AgentHeadlessEvent/started(sessionID:)``.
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
/// The agent starts in ``copy`` and may read it, and the transcripts of its past sessions there when it keeps them apart
/// from those of other folders; it writes nowhere.
package struct AgentAskRequest: Sendable, Hashable {
    /// The copy the question is about: the working directory.
    package var copy: URL
    /// A folder for this run's files alone, outside ``copy`` and the agent's sessions: what they hold can be secret.
    ///
    /// It goes away with the run.
    package var filesFolder: URL
    /// The question, of any length and starting with any character.
    package var question: String
    package var session: AskSession
    /// The model that answers, one of the agent's `models`; `nil` leaves it to the agent, which goes on in a resumed
    /// session with the one it had.
    package var model: String?
    /// The path of the agent's program from Settings, `nil` or empty to look for it.
    package var configuredProgram: String?
    /// The user's environment; the agent gets it without what its adapter leaves out, as a run of an automation.
    package var environment: [String: String]
    /// Time between the stop of the run and the kill of its program.
    package var terminationGrace: Duration
    /// Stops the run while its caller reads on: the events end once its program is gone.
    package var stop: ProcessStop?

    package init(
        copy: URL,
        filesFolder: URL,
        question: String,
        session: AskSession,
        model: String? = nil,
        configuredProgram: String? = nil,
        environment: [String: String],
        terminationGrace: Duration = .seconds(2),
        stop: ProcessStop? = nil
    ) {
        self.copy = copy
        self.filesFolder = filesFolder
        self.question = question
        self.session = session
        self.model = model
        self.configuredProgram = configuredProgram
        self.environment = environment
        self.terminationGrace = terminationGrace
        self.stop = stop
    }
}

/// Asks an agent about the code of a copy.
package protocol AgentAskRunning: Sendable {
    /// Runs the agent once on `request`.
    ///
    /// Ending the iteration stops the run: its program gets SIGTERM, and SIGKILL after the request's grace. So does the
    /// request's ``AgentAskRequest/stop``, after which the events go on until the program is gone.
    ///
    /// - Parameter request: The question and where it is asked.
    /// - Returns: What the agent does as it answers, up to `.finished`; `.output` carries only what its program
    ///   printed besides the answer, such as its errors. It fails with ``AgentHeadlessRefusal`` before the agent
    ///   starts, or with `ProcessError`. Its reads of files come as `.readingFiles`.
    func ask(_ request: AgentAskRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error>
}
