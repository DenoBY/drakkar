import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How a host runs one agent: reads its hooks and sessions, finds the process behind its
/// copies, keeps its own folders writable and writes the files its sessions start with.
///
/// The composition root makes one per agent and hands them to the engine through ``HostAgentAdapters``. What the agent
/// is comes from its ``AgentDefinition``, which the Mac reads too. What the agent can do shows in optional members: one
/// that runs no flows has no `flowDialect`, one the host does not install no ``setup``.
package protocol HostAgentAdapter: Sendable {
    /// The agent it runs, as the Mac and a server's host both describe it.
    var agent: any AgentDefinition { get }
    /// Reads the agent's hooks.
    var hookReader: any AgentHookReader.Type { get }
    /// The reader that keeps what the hooks told, for the life of the host; an agent whose live source needs the same
    /// shares it with the reader here.
    func newHookReader() -> any AgentHookReader
    /// The folders the agent writes in its normal work, writable from any workspace.
    var alwaysWritable: [URL] { get }
    /// The agent as a server's host installs and signs it in for its agents; `nil` where they run the user's own, as
    /// on a Mac.
    var setup: (any HostAgentSetup)? { get }

    /// Returns what tells the process behind a lock the agent wrote and the copies it made on `platform`; `nil` for an
    /// agent that makes no copies.
    func copyProbe(on platform: any HostPlatform) -> (any AgentCopyProbe)?

    /// Returns the agent's sessions on `machine`.
    func sessions(on machine: AgentSessionsMachine) -> AgentSessions

    nonisolated(nonsending) func modelsToldByProgram() async -> ToldAgentModels?

    /// Follows what tells of the agent besides its hooks, such as its registry of processes or its own server; `nil`
    /// for an agent with nothing else to tell.
    func liveSource(over sessions: AgentSessions) -> AsyncStream<AgentLiveNews>?

    /// Returns what hands the agent at `recipient` a text of Drakkar that starts its next turn: reports of its
    /// workspaces, a message of another agent, the user's notes of a review; `nil` when it takes none now, and the text
    /// waits for its next end of turn.
    ///
    /// Only an agent that takes no typed text is asked in the middle of its turn. A text is given when the courier says so, else it is brought again.
    func courier(to recipient: AgentRecipient) -> AgentCourier?

    func modelSetter(for seat: AgentSeat) -> AgentModelSetter?

    func queueSender(for seat: AgentSeat) -> AgentQueueSender?

    /// The address came with a call of a client: the adapter follows none but a place its own start could have made.
    ///
    /// The stream ends when that place is gone: the pane's next hook opens it again (``liveSourceAddress(ofPane:)``).
    func liveSource(at address: String, ofPane agentID: String) -> AsyncStream<AgentLiveNews>?

    /// Where the agent of a pane tells of itself besides its hooks, for one a person started in a shell, whose start
    /// named no address; `nil` for an agent that has no such place.
    func liveSourceAddress(ofPane agentID: String) -> String?

    func pendingAskHookReader() -> (any PendingAskHookReader)?

    /// Where the agent tells its asks of itself; `nil` for an agent that tells them only in its terminal or by a hook.
    func pendingAskSource() -> (any PendingAskSource)?

    /// Where the agent of a pane tells of itself since before this host started, as after an update of a server's host;
    /// `nil` when nothing tells there now.
    func liveSourceLeft(ofPane agentID: String) -> String?

    /// Writes the files a session of an automation goes on with in a terminal: the servers of its run and the skills
    /// of the automation, as its run had them.
    ///
    /// - Throws: ``AgentHeadlessRefusal``.
    nonisolated(nonsending) func writeAutomationSessionFiles(_ session: AgentSessionRequest)
        async throws(AgentHeadlessRefusal) -> AgentOwnValue

    /// Adds to the files of a regular start what `session` needs of its own, such as the one of a question about code.
    nonisolated(nonsending) func files(
        _ files: AgentOwnValue,
        goingOnWith session: String,
        in folder: String,
        besides folders: [String]
    ) async -> AgentOwnValue

    /// Writes the files the agents a server's host launches start with, for its hook endpoint, into the host's
    /// `support/` folder, replacing those of an earlier start.
    ///
    /// - Parameters:
    ///   - hookURL: Where the hooks post, `http://127.0.0.1:<port>/hook`.
    ///   - token: The token every hook and tool call carries.
    ///   - folders: Where the files go and where the user's own agent is.
    ///   - env: The variables the settings put over the project's and the user's
    ///     (``HostAgentSetup/agentSettingsEnvironment()``).
    /// - Returns: The files, and what was left out, which the caller logs: the agents start without it.
    /// - Throws: ``AgentFileFailure`` when the settings file cannot be written.
    func writeServerFiles(
        hookURL: String,
        token: String,
        in folders: ServerAgentFolders,
        env: [String: String]
    ) throws(AgentFileFailure) -> (files: AgentLaunchFiles, leftOut: [AgentFileFailure])
}

/// Hands an agent a text; true once the agent has it, false when it never got it.
package typealias AgentCourier = @Sendable (_ text: String) async -> Bool

package typealias AgentModelSetter = @Sendable (_ id: String) async throws(HostError) -> Void

package typealias AgentQueueSender = @Sendable () async throws(HostError) -> Bool

/// False when the agent has no terminal, or asks something there that the keys would answer.
package typealias AgentTyping = @Sendable (_ bytes: [UInt8]) async -> Bool

package struct AgentRecipient: Sendable {
    package var seat: AgentSeat
    /// Answers the hook of its end of turn that waits for a text (`/reports`); `nil` while none waits.
    package var endOfTurn: AgentCourier?
    package var type: AgentTyping?
    /// Whether the user sends the text, as the notes of a review: the turn it starts is the user's, not a wake.
    package var isFromUser: Bool

    package init(
        seat: AgentSeat,
        endOfTurn: AgentCourier? = nil,
        type: AgentTyping? = nil,
        isFromUser: Bool = false
    ) {
        self.seat = seat
        self.endOfTurn = endOfTurn
        self.type = type
        self.isFromUser = isFromUser
    }
}

package enum AgentLiveNews: Sendable {
    case running([AgentPresence])
    case notice(AgentNotice)

    /// `note` sees every update, those a slow reader of the news misses too.
    package static func running(
        _ updates: AsyncStream<[AgentPresence]>,
        note: @escaping @Sendable ([AgentPresence]) -> Void = { _ in }
    ) -> AsyncStream<AgentLiveNews> {
        AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let reading = Task {
                for await live in updates {
                    note(live)
                    continuation.yield(.running(live))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in reading.cancel() }
        }
    }
}

extension HostAgentAdapter {
    package func copyProbe(on platform: any HostPlatform) -> (any AgentCopyProbe)? { nil }

    package nonisolated(nonsending) func modelsToldByProgram() async -> ToldAgentModels? { nil }

    package func modelSetter(for seat: AgentSeat) -> AgentModelSetter? { nil }

    package func queueSender(for seat: AgentSeat) -> AgentQueueSender? { nil }

    package func liveSource(at address: String, ofPane agentID: String) -> AsyncStream<AgentLiveNews>? { nil }

    package func liveSourceAddress(ofPane agentID: String) -> String? { nil }

    package func liveSourceLeft(ofPane agentID: String) -> String? { nil }

    package func newHookReader() -> any AgentHookReader { hookReader.init() }

    package func pendingAskHookReader() -> (any PendingAskHookReader)? { nil }

    package func pendingAskSource() -> (any PendingAskSource)? { nil }

    package nonisolated(nonsending) func files(
        _ files: AgentOwnValue,
        goingOnWith session: String,
        in folder: String,
        besides folders: [String]
    ) async -> AgentOwnValue { files }

    /// The agent it runs.
    package var kind: AgentKind { agent.kind }
}

/// Where a server's host writes the files its agents start with, and where the user's own agent is found.
package struct ServerAgentFolders: Sendable {
    /// The host's `support/` folder.
    package var support: URL
    /// The user's home on the server, where the user's own agent is found as it finds itself.
    package var home: String
    /// The host's environment, which may name the user's own agent's folder.
    package var environment: [String: String]

    package init(support: URL, home: String, environment: [String: String]) {
        self.support = support
        self.home = home
        self.environment = environment
    }
}

/// The agent adapters of a host, by kind.
package struct HostAgentAdapters: Sendable {
    private let adapters: [AgentKind: any HostAgentAdapter]
    /// The adapter of ``AgentKind/defaultAgent``, whose sessions move with a workspace.
    package let defaultAgent: any HostAgentAdapter
    /// The agents the adapters run, as the Mac and a server's host both describe them.
    package let agents: AgentDefinitions
    /// What general code knows of the agents' files, copies and locks.
    package let registry: AgentRegistry

    /// Makes the set; a later adapter of the same kind replaces an earlier one.
    ///
    /// - Parameters:
    ///   - adapters: The adapters.
    ///   - registry: The profiles general code reads in place of the adapters' own, such as none for a test whose
    ///     workspaces carry no agent's files; `nil` takes the adapters'.
    /// - Precondition: `adapters` holds the adapter of ``AgentKind/defaultAgent``.
    package init(_ adapters: [any HostAgentAdapter], registry: AgentRegistry? = nil) {
        let byKind = Dictionary(adapters.map { ($0.kind, $0) }) { _, later in later }
        guard let defaultAgent = byKind[.defaultAgent] else {
            preconditionFailure("A host runs no agents without the default agent's adapter")
        }
        self.adapters = byKind
        self.defaultAgent = defaultAgent
        let agents = AgentDefinitions(adapters.map(\.agent))
        self.agents = agents
        self.registry = registry ?? agents.registry
    }

    /// The adapter of an agent, `nil` for a kind none runs.
    package subscript(kind: AgentKind) -> (any HostAgentAdapter)? {
        adapters[kind]
    }

    /// Every adapter, in the order of ``AgentKind/agents``.
    package var all: [any HostAgentAdapter] {
        AgentKind.agents.compactMap { adapters[$0] }
    }

    /// Where Scratch starts the agents the host sets up, which share it; `nil` on a host that sets up none.
    package var scratch: URL? {
        all.lazy.compactMap(\.setup).first?.scratch
    }
}

extension HostAgentAdapters {
    /// An agent that does not tell whether it is signed in counts as one that can start; `nil` on a machine whose agents
    /// are the user's own.
    nonisolated(nonsending) func startable(for ability: AgentAbility) async -> [AgentKind]? {
        let setUp = agents.all.compactMap { agent in self[agent.kind]?.setup.map { (agent.kind, $0) } }
        guard !setUp.isEmpty else { return nil }
        let installed = setUp.filter { kind, setup in
            kind.isAble(to: ability, onServer: true) && setup.program() != nil
        }
        let signedOut = await withTaskGroup(of: AgentKind?.self) { group in
            for (kind, setup) in installed {
                group.addTask { await setup.isSignedIn() == false ? kind : nil }
            }
            return await group.reduce(into: Set<AgentKind>()) { if let kind = $1 { $0.insert(kind) } }
        }
        return installed.map(\.0).filter { !signedOut.contains($0) }
    }
}
