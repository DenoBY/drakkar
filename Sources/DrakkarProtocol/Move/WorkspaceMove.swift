import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a move asks: which workspace goes where.
package struct MovePlan: Hashable, Sendable {
    /// The move's id: the hosts keep its journal under it, and a move run again with it goes on from where it is.
    package var id: UUID
    /// The workspace on the machine it leaves.
    package var workspace: URL
    /// The lines of its Copy list: the files they name that git ignores go along.
    package var copy: [String]
    /// The project's place on the machine it moves to.
    package var project: URL
    /// Where that machine keeps the project's workspaces.
    package var layout: WorktreeLayout
    /// The machines as the user names them, for the note the moved agent reads.
    package var from: String
    package var to: String

    package init(
        id: UUID,
        workspace: URL,
        copy: [String],
        project: URL,
        layout: WorktreeLayout,
        from: String,
        to: String
    ) {
        self.id = id
        self.workspace = workspace
        self.copy = copy
        self.project = project
        self.layout = layout
        self.from = from
        self.to = to
    }
}

/// Where a move is, for its sheet.
package enum MoveProgress: Hashable, Sendable {
    case checking
    /// The other machine's agent is older than this one's and is brought up to this version.
    case updatingAgent(AgentKind, AgentVersion)
    case packing
    /// `sent` bytes of a part of `total` are on the other machine.
    case sending(part: MovePart, sent: UInt64, total: UInt64)
    case verifying
    case switching
    case cleaningUp
}

/// The workspace as it arrived.
package struct MoveResult: Hashable, Sendable {
    package var arrival: MoveArrival
    /// The transcript of each session that moved, by its id: what its agent resumes with.
    ///
    /// Its agent reads where the workspace went with its next prompt, from the host there.
    package var transcripts: [String: URL]
    /// Folders git did not track that were repositories of their own: they stayed and went with the old folder.
    package var left: [String]
}

/// Why a move did not happen, or did not finish.
package enum MoveFailure: Error, Hashable, Sendable {
    /// The machine the workspace leaves refused or failed a step; nothing moved.
    case source(HostError)
    /// The machine it moves to refused or failed a step; nothing moved.
    case target(HostError)
    /// The other machine's agent is older and could not be brought up to this version: nothing moved, Retry.
    case agentNotUpdated(AgentKind, AgentVersion, MoveUpdateFailure)
    /// The other machine's agent is not signed in.
    case agentSignedOut(AgentKind)
    /// The other machine lacks the room, in bytes.
    case noSpace(needed: Int64, free: Int64)
    /// A machine was not reached again in time: the move waits in both journals, to go on or be taken back.
    case interrupted
    /// The workspace moved, but the machine it left kept its copy, as `error` tells: what changed there after
    /// the pack is only there.
    case notReleased(MoveResult, HostError)
}

/// How a move reaches a machine's agent: its version, its sign-in and its update.
package protocol MoveAgent: Sendable {
    /// The version the machine's agents start with, `nil` when it has none.
    func version() async throws(HostError) -> AgentVersion?
    /// True when its agents are signed in.
    func isSignedIn() async throws(HostError) -> Bool
    /// Installs `version` for its agents.
    ///
    /// - Throws: Why it could not, `nil` when the machine was not reached to its end.
    func update(to version: AgentVersion) async throws(MoveUpdateFailure)
}

package struct MoveAgentPair: Sendable {
    /// `nil` when nothing tells its version there: the target's stays as it is.
    package var source: (any MoveAgent)?
    /// Brought up to the source's version when older.
    package var target: any MoveAgent

    package init(source: (any MoveAgent)?, target: any MoveAgent) {
        self.source = source
        self.target = target
    }
}

/// Why a machine's agent was not updated: what it said, `nil` when it was not reached to the end or did not
/// try.
package struct MoveUpdateFailure: Error, Hashable, Sendable {
    package var failure: AgentSetupFailure?
    /// The command that updates it there: what the user runs when Drakkar leaves the update to them (an installer of
    /// their own, such as npm), or what failed; `nil` when the update is not one command.
    package var command: String?

    package init(_ failure: AgentSetupFailure?, command: String? = nil) {
        self.failure = failure
        self.command = command
    }
}

extension HostAgentSetupClient: MoveAgent {
    package func version() async throws(HostError) -> AgentVersion? {
        try await status().current
    }

    package func isSignedIn() async throws(HostError) -> Bool {
        try await authStatus().signedIn
    }

    package func update(to version: AgentVersion) async throws(MoveUpdateFailure) {
        for await line in install(version) {
            switch line {
            case .downloading: continue
            case .installed: return
            case .failed(let failure): throw MoveUpdateFailure(failure)
            }
        }
        throw MoveUpdateFailure(nil)
    }
}

/// Moves one stopped workspace with its sessions from one machine to another through their hosts: the bytes go
/// from the source's host through this client to the target's, and nothing on the source goes until the target
/// verified and took the workspace.
///
/// A move run again with the same id goes on where its journals are: a step asked again does what is left of it,
/// and the bytes go on from what the target has.
package struct WorkspaceMove: Sendable {
    private let source: HostWorkspaceMove
    private let target: HostWorkspaceMove
    private let sourceClient: HostClient
    private let targetClient: HostClient
    private let agents: [AgentKind: MoveAgentPair]
    /// How long a move waits for a machine that dropped to be back.
    private let reconnectWait: Duration

    /// How many bytes go between two reports of a part's progress.
    static let progressStep: UInt64 = 1 << 20

    /// Room the target keeps free beyond what the move lays out.
    static let spareBytes: Int64 = 64 << 20

    /// The room a move of `bytes` needs on the machine it goes to: the part's file and what is laid out of it, and a
    /// spare.
    private static func room(forBytes bytes: UInt64) -> Int64 {
        2 * Int64(clamping: bytes) + spareBytes
    }

    /// The room the move `estimate` tells of needs on the machine it goes to, before it starts: the move itself
    /// checks again once it knows the commits that go too.
    package static func room(for estimate: MoveEstimate) -> Int64 {
        room(forBytes: estimate.bytes + estimate.sessions)
    }

    /// Creates a move between the hosts of two clients.
    ///
    /// - Parameters:
    ///   - source: The client of the machine the workspace leaves.
    ///   - target: The client of the machine it moves to.
    ///   - agents: The agents the move looks at before it takes their sessions along.
    ///   - reconnectWait: How long the move waits for a machine that dropped to be back.
    package init(
        source: HostClient,
        target: HostClient,
        agents: [AgentKind: MoveAgentPair],
        reconnectWait: Duration = .seconds(60)
    ) {
        self.source = HostWorkspaceMove(client: source)
        self.target = HostWorkspaceMove(client: target)
        sourceClient = source
        targetClient = target
        self.agents = agents
        self.reconnectWait = reconnectWait
    }

    /// Moves the workspace, or goes on with a move of the same id.
    ///
    /// A refusal before the target took the workspace takes the move back on both machines; a machine that stays
    /// away leaves it in the journals (`interrupted`).
    ///
    /// - Parameters:
    ///   - plan: What moves where.
    ///   - progress: Told of each step.
    /// - Returns: The workspace as it arrived.
    /// - Throws: Why it did not move, or did not finish.
    package func run(_ plan: MovePlan, progress: @escaping @Sendable (MoveProgress) -> Void) async throws(MoveFailure)
        -> MoveResult
    {
        let id = plan.id
        progress(.checking)
        if let status = try await onTarget({ () async throws(HostError) in try await target.status(id) }),
            status.step >= .committed
        {
            return try await finish(plan, progress: progress)
        }
        do throws(MoveFailure) {
            return try await move(plan, progress: progress)
        } catch {
            switch error {
            case .interrupted, .notReleased:
                // The journals keep the move to go on with; the target holds the workspace after `notReleased`.
                break
            default:
                guard await abort(id) else { return try await finish(plan, progress: progress) }
            }
            throw error
        }
    }

    private func move(_ plan: MovePlan, progress: @escaping @Sendable (MoveProgress) -> Void) async throws(MoveFailure)
        -> MoveResult
    {
        let id = plan.id
        let facts = try await onSource { () async throws(HostError) in
            try await source.prepare(id, workspace: plan.workspace, copy: plan.copy)
        }
        let sessions = try await onSource { () async throws(HostError) in
            try await source.exportSessions(id, workspace: plan.workspace, workspaceID: facts.marker.id)
        }
        for part in sessions.parts { try await align(part.agent, progress: progress) }
        let check = try await onTarget { () async throws(HostError) in
            try await target.check(id, source: facts, project: plan.project, layout: plan.layout)
        }
        progress(.packing)
        let package = try await onSource { () async throws(HostError) in try await source.pack(id, known: check.known) }
        let needed = Self.room(forBytes: package.size + (sessions.package?.size ?? 0))
        if let free = check.freeBytes, free < needed { throw .noSpace(needed: needed, free: free) }
        try await send(Leg(id: id, part: .workspace, package: package, progress: progress))
        if let package = sessions.package {
            try await send(Leg(id: id, part: .sessions, package: package, progress: progress))
        }
        progress(.verifying)
        _ = try await onTarget { () async throws(HostError) in
            try await target.importSessions(
                id,
                workspace: check.workspace,
                workspaceID: facts.marker.id,
                parts: sessions.parts
            )
        }
        try await onTarget { () async throws(HostError) in try await target.verify(id) }
        try await onSource { () async throws(HostError) in try await source.recheck(id) }
        return try await finish(plan, progress: progress)
    }

    /// Takes the workspace on the target, then removes it from the source and forgets the move on both.
    private func finish(_ plan: MovePlan, progress: @escaping @Sendable (MoveProgress) -> Void)
        async throws(MoveFailure)
        -> MoveResult
    {
        let id = plan.id
        progress(.switching)
        let arrival = try await onTarget { () async throws(HostError) in
            try await target.commit(id, from: plan.from, to: plan.to)
        }
        let sessions = try await onTarget { () async throws(HostError) in
            try await target.importSessions(id, workspace: arrival.workspace.path, workspaceID: arrival.id, parts: [])
        }
        let result = MoveResult(arrival: arrival, transcripts: sessions.transcripts, left: arrival.source.left)
        progress(.cleaningUp)
        do throws(MoveFailure) {
            try await onSource { () async throws(HostError) in try await source.release(id) }
            try await onSource { () async throws(HostError) in try await source.releaseSessions(id) }
        } catch .source(let error) where error != .move(.unknownMove) {
            throw .notReleased(result, error)
        } catch .source {
            // The source forgot the move once it released it.
        }
        try? await source.finish(id)
        try? await target.finish(id)
        return result
    }

    /// Takes the move back on both machines, as far as each can be reached; nothing on the source was removed.
    ///
    /// Once the target took the workspace nothing is taken back: the sessions and the workspace are its there. It
    /// takes it so on the abort too when its commit was cut short after the workspace was in its place, and work was
    /// done in it since.
    ///
    /// - Parameter id: The move's id.
    /// - Returns: False when the target took the workspace: the move goes on to its end.
    @discardableResult
    package func abort(_ id: UUID) async -> Bool {
        do {
            try await target.abortSessions(id)
        } catch HostError.move(.committed) {
            return false
        } catch {
            // A target that cannot be reached keeps its draft until the move is taken back again.
        }
        do {
            try await target.abort(id)
        } catch HostError.move(.committed) {
            return false
        } catch {
            // The same: the next abort takes back what is left.
        }
        try? await source.abortSessions(id)
        try? await source.abort(id)
        return true
    }

    // MARK: - Agent

    /// Brings the target's agent up to the source's version, and checks it is signed in.
    private func align(_ agent: AgentKind, progress: @Sendable (MoveProgress) -> Void) async throws(MoveFailure) {
        guard let pair = agents[agent] else { return }
        let wanted = try await onSource { () async throws(HostError) in try await pair.source?.version() }
        let current = try await onTarget { () async throws(HostError) in try await pair.target.version() }
        if let wanted, current.map({ $0 < wanted }) ?? true {
            progress(.updatingAgent(agent, wanted))
            do {
                try await pair.target.update(to: wanted)
            } catch {
                throw .agentNotUpdated(agent, wanted, error)
            }
        }
        guard try await onTarget({ () async throws(HostError) in try await pair.target.isSignedIn() }) else {
            throw .agentSignedOut(agent)
        }
    }

    // MARK: - Bytes

    /// A part of a move on its way from the source to the target.
    private struct Leg: Sendable {
        let id: UUID
        let part: MovePart
        let package: MovePackage
        let progress: @Sendable (MoveProgress) -> Void
    }

    /// Sends a part from the source to the target, from what the target has, until the target has all of it.
    private func send(_ leg: Leg) async throws(MoveFailure) {
        var restart = false
        var before: UInt64?
        while true {
            let status = try await onTarget { () async throws(HostError) in try await target.status(leg.id) }
            if leg.part == .workspace, let status, status.step >= .unpacked { return }
            let have = restart ? 0 : status?.received[leg.part.rawValue] ?? 0
            restart = false
            if leg.part == .sessions, have == leg.package.size { return }
            switch await pass(leg, from: min(have, leg.package.size)) {
            case .done:
                return
            case .again:
                // A pass that brought nothing found no more bytes on the source.
                guard before != have else { throw .source(.move(.outOfOrder)) }
                before = have
            case .startOver:
                restart = true
            case .sourceAway:
                try await waitFor(sourceClient)
            case .targetAway:
                try await waitFor(targetClient)
            case .refused(let failure):
                throw failure
            }
        }
    }

    private enum Pass {
        case done
        /// The target kept what came: the next pass goes on from there.
        case again
        /// The target holds the bytes of another pack.
        case startOver
        case sourceAway
        case targetAway
        case refused(MoveFailure)
    }

    /// Pipes the part's bytes from `offset` once: until the source's stream ends or a machine drops.
    private func pass(_ leg: Leg, from offset: UInt64) async -> Pass {
        let streams: TwoWayStream
        do {
            streams = try await target.import(leg.id, part: leg.part, package: leg.package, from: offset)
        } catch {
            return Self.isAway(error) ? .targetAway : .refused(.target(error))
        }
        let answered = Mutex(false)
        let lines = Task {
            defer { answered.withLock { $0 = true } }
            return await Self.lastLine(of: streams.inbound)
        }
        let pumped = await pump(leg, from: offset, into: streams.outbound) { answered.withLock { $0 } }
        // The target ends its answer once the upload ends; one it ended first was a refusal.
        let line = await lines.value
        switch (pumped, line) {
        case (_, .done?): return .done
        case (_, .failed(.move(.outOfOrder))?): return .startOver
        case (_, .failed(let error)?): return Self.isAway(error) ? .targetAway : .refused(.target(error))
        case (.sourceRefused(let error), _): return .refused(.source(error))
        case (.sourceAway, _): return .sourceAway
        case (.targetAway, _), (_, nil): return .targetAway
        case (.sent, .received?): return .again
        }
    }

    private enum Pumped: Equatable {
        case sent
        case sourceAway
        case targetAway
        case sourceRefused(HostError)
    }

    /// Copies the source's stream of the part into the target's upload, then ends the upload; `stop` tells that the
    /// target answered first.
    private func pump(_ leg: Leg, from offset: UInt64, into upload: OutboundStream, stop: @Sendable () -> Bool) async
        -> Pumped
    {
        let total = leg.package.size
        var at = offset
        var told = offset
        var outcome = Pumped.sent
        do {
            let bytes = try await source.export(leg.id, part: leg.part, from: offset)
            do {
                for try await chunk in bytes {
                    if stop() { break }
                    if !chunk.bytes.isEmpty {
                        guard await Self.put(chunk.bytes, at: at - offset, on: upload) else {
                            outcome = .targetAway
                            break
                        }
                        at += UInt64(chunk.bytes.count)
                        if at - told >= Self.progressStep || at == total {
                            told = at
                            leg.progress(.sending(part: leg.part, sent: at, total: total))
                        }
                    }
                    await bytes.processed(chunk)
                    if chunk.flags.contains(.end) { break }
                }
            } catch {
                outcome = .sourceAway
            }
        } catch {
            outcome = Self.isAway(error) ? .sourceAway : .sourceRefused(error)
        }
        // Ends the upload where it got to: the target keeps it and answers how much it has.
        if outcome != .targetAway, await !Self.put([], at: at - offset, flags: .end, on: upload) {
            outcome = .targetAway
        }
        return outcome
    }

    /// Writes a chunk of the upload; false once the target is away.
    ///
    /// A write the move's cancellation stopped queued its chunk all the same, so the upload goes on to its end: the
    /// target would otherwise wait for the rest, with the move's other steps held behind it.
    private static func put(_ bytes: [UInt8], at offset: UInt64, flags: DataFlags = [], on upload: OutboundStream)
        async -> Bool
    {
        do {
            try await upload.write(bytes, at: offset, flags: flags)
            return true
        } catch is CancellationError {
            return true
        } catch {
            return false
        }
    }

    /// The last line of a `move.import` answer, `nil` when its stream broke off.
    private static func lastLine(of stream: InboundStream) async -> MoveImportLine? {
        var last: MoveImportLine?
        var line: [UInt8] = []
        let decoder = RPCCoding.decoder
        do {
            for try await chunk in stream {
                await stream.processed(chunk)
                var start = chunk.bytes.startIndex
                while let newline = chunk.bytes[start...].firstIndex(of: UInt8(ascii: "\n")) {
                    line += chunk.bytes[start..<newline]
                    start = newline + 1
                    last = try? decoder.decode(MoveImportLine.self, from: Data(line))
                    line = []
                }
                line += chunk.bytes[start...]
                if chunk.flags.contains(.end) { return last }
            }
        } catch {
            return nil
        }
        return nil
    }

    // MARK: - Machines

    private func onSource<Value>(_ step: () async throws(HostError) -> Value) async throws(MoveFailure) -> Value {
        try await again(step, on: sourceClient, failing: MoveFailure.source)
    }

    private func onTarget<Value>(_ step: () async throws(HostError) -> Value) async throws(MoveFailure) -> Value {
        try await again(step, on: targetClient, failing: MoveFailure.target)
    }

    /// Runs `step`, again once the machine is back after it dropped: every step of a move can be asked again.
    private func again<Value>(
        _ step: () async throws(HostError) -> Value,
        on client: HostClient,
        failing failure: (HostError) -> MoveFailure
    ) async throws(MoveFailure) -> Value {
        while true {
            do {
                return try await step()
            } catch {
                guard Self.isAway(error) else { throw failure(error) }
                try await waitFor(client)
            }
        }
    }

    /// Waits until `client` is connected again.
    ///
    /// - Throws: `MoveFailure.interrupted` when it is not within ``reconnectWait``.
    private func waitFor(_ client: HostClient) async throws(MoveFailure) {
        let deadline = ContinuousClock.now + reconnectWait
        while ContinuousClock.now < deadline {
            if case .connected = await client.state { return }
            do {
                try await Task.sleep(for: .milliseconds(200))
            } catch {
                break
            }
        }
        throw .interrupted
    }

    /// True for a failure of a machine that dropped: the step is asked again once it is back.
    private static func isAway(_ error: HostError) -> Bool {
        switch error {
        case .offline, .outcomeUnknown: true
        default: false
        }
    }
}
