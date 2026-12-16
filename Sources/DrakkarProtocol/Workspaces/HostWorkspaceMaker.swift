import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// ``WorkspaceMaker`` of a machine: the `workspace.*` calls its host runs on its own disk.
///
/// A change runs to its end on the host whatever the caller does, so its outcome is waited for too: a cancelled
/// caller still learns what was made, and cleans up after the host, not alongside it. A change's stream cut before its
/// outcome is opened again under the same `requestKey`, and the host follows the same run; one it cannot follow is
/// `HostError.outcomeUnknown`. A read is cancelled with its caller. Errors come back as the host threw them: `WorktreeError`, `GroupCreationError` and
/// `GitError` as they are, anything else as the call's `HostError`.
package struct HostWorkspaceMaker: WorkspaceMaker {
    let client: HostClient

    /// Reaches the machine through `client`.
    package init(client: HostClient) {
        self.client = client
    }

    package func layout(for project: URL, root: URL?, inRepositoryFolder: String, isRepository: Bool) async throws
        -> WorktreeLayout
    {
        try await value(
            .layout(project: project, root: root, inRepositoryFolder: inRepositoryFolder, isRepository: isRepository)
        )
    }

    package func nextFreeName(in project: URL, layout: WorktreeLayout, excluding: Set<String>) async throws -> String {
        try await value(.nextFreeName(project: project, layout: layout, excluding: excluding.sorted()))
    }

    package func nextFreeGroupName(in options: GroupWorkspaceOptions, excluding: Set<String>) async throws -> String {
        try await value(.nextFreeGroupName(options: options, excluding: excluding.sorted()))
    }

    package func create(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        events: @escaping @Sendable (WorkspaceCreationEvent) -> Void
    ) async throws -> PreparedWorkspace {
        let call = WorkspaceCall.create(project: project, layout: layout, options: options, preferences: preferences)
        return try await made(by: call, events: events).prepared
    }

    package func createAndSetUp(
        _ options: WorkspaceOptions,
        in project: URL,
        layout: WorktreeLayout,
        preferences: ProjectPreferences,
        events: @escaping @Sendable (WorkspaceCreationEvent) -> Void
    ) async throws -> MadeWorkspace {
        let setup = UUID()
        let call = WorkspaceCall.create(
            project: project,
            layout: layout,
            options: options,
            preferences: preferences,
            setup: CreationSetup(id: setup)
        )
        return try await stoppingOnCancel(setup) { try await made(by: call, events: events) }
    }

    /// Makes the creation of one workspace and reads its lines to the outcome.
    private func made(
        by call: WorkspaceCall,
        events: @escaping @Sendable (WorkspaceCreationEvent) -> Void
    ) async throws -> MadeWorkspace {
        let outcome: WorkspaceCreationLine
        do {
            outcome = try await lines(of: call, as: WorkspaceCreationLine.self, events: events)
        } catch let error as HostError {
            throw WorktreeError.host(error)
        }
        switch outcome {
        case .done(let made): return made
        case .failed(let error): throw error
        case .event: throw WorktreeError.host(.internal)
        }
    }

    package func createGroup(
        _ options: GroupWorkspaceOptions,
        events: @escaping @Sendable (GroupCreationEvent) -> Void
    ) async throws(GroupCreationError) -> PreparedGroup {
        let outcome: GroupCreationLine
        do {
            outcome = try await lines(of: .createGroup(options: options), as: GroupCreationLine.self, events: events)
        } catch {
            throw .host((error as? HostError) ?? .internal, root: options.root)
        }
        switch outcome {
        case .done(let prepared): return prepared
        case .failed(let error): throw error
        case .event: throw .host(.internal, root: options.root)
        }
    }

    package func addGroupProject(_ project: GroupProjectOptions, to group: WorkspaceGroup, place: Int) async throws
        -> PreparedWorkspace
    {
        do {
            let call = WorkspaceCall.addGroupProject(project: project, group: group, place: place)
            return try await streamed(call, as: PreparedWorkspace.self)
        } catch let error as HostError {
            throw WorktreeError.host(error)
        }
    }

    package func addGroupProjectAndSetUp(
        _ project: GroupProjectOptions,
        to group: WorkspaceGroup,
        place: Int,
        projects: [String]
    ) async throws -> MadeWorkspace {
        let setup = UUID()
        let call = WorkspaceCall.addGroupProject(
            project: project,
            group: group,
            place: place,
            setup: CreationSetup(id: setup, projects: projects)
        )
        do {
            return try await stoppingOnCancel(setup) { try await streamed(call, as: MadeWorkspace.self) }
        } catch let error as HostError {
            throw WorktreeError.host(error)
        }
    }

    package func assignPorts(to worktrees: [URL], in project: URL, layout: WorktreeLayout) async -> [URL: PortBlock] {
        let call = WorkspaceCall.assignPorts(worktrees: worktrees, project: project, layout: layout)
        // A machine that cannot be asked gives no ports now; the next refresh asks again.
        guard let given: [AssignedPorts] = try? await value(call) else { return [:] }
        return Dictionary(given.map { ($0.worktree, $0.ports) }) { first, _ in first }
    }

    package func changeMarker(of worktree: URL, _ change: MarkerChange) async throws {
        let _: Empty = try await value(.changeMarker(worktree: worktree, change: change))
    }

    package func provideRootFiles(_ root: URL, into folder: URL, leaving: [URL], preferences: ProjectPreferences) async
        -> [FailedCopy]
    {
        let call = WorkspaceCall.provideRootFiles(
            root: root,
            folder: folder,
            leaving: leaving,
            preferences: preferences
        )
        do {
            return try await streamed(call, as: [FailedCopy].self)
        } catch {
            return [FailedCopy(path: root.path(percentEncoded: false), reason: ErrorText.of(error))]
        }
    }

    package func linkRootFiles(_ root: URL, into folder: URL, leaving: [URL], preferences: ProjectPreferences)
        async throws -> [FailedCopy]
    {
        let call = WorkspaceCall.linkRootFiles(root: root, folder: folder, leaving: leaving, preferences: preferences)
        return try await streamed(call, as: [FailedCopy].self)
    }

    package func refusedRootCopies(
        of root: URL,
        projects: [URL],
        copy: [String],
        sync: [String],
        removedPresets: [String]
    ) async -> [String] {
        let call = WorkspaceCall.refusedRootCopies(
            root: root,
            projects: projects,
            copy: copy,
            sync: sync,
            removedPresets: removedPresets
        )
        // A folder that cannot be read refuses nothing, as before it was read: the save goes on.
        return (try? await value(call)) ?? []
    }

    /// Makes a call whose answer is in the RPC response; a change runs to its end.
    func value<Result: Codable & Sendable>(_ call: WorkspaceCall) async throws -> Result {
        let client = client
        do {
            let method = RPCMethod<WorkspaceCall, Result>(call.method, changesState: call.changesState)
            guard call.changesState else { return try await client.call(method, call) }
            return try await toItsEnd { try await client.call(method, call) }
        } catch let error as HostError {
            throw error.asThrownOnHost
        }
    }

    /// Makes a call whose answer comes on a stream, and reads it to its end; a change runs to its end.
    func streamed<Result: Codable & Sendable>(_ call: WorkspaceCall, as type: Result.Type) async throws
        -> Result
    {
        do {
            return try await followed(call) { stream throws(HostError) in
                try await StreamedAnswer.readOutcome(type, from: stream)
            }
        } catch {
            throw error.asThrownOnHost
        }
    }

    /// Makes a creation and reads its lines to the outcome, telling `events` each event on the way.
    func lines<Event: Codable & Sendable, Outcome: Codable & Sendable, Failure: Codable & Sendable>(
        of call: WorkspaceCall,
        as type: CreationLine<Event, Outcome, Failure>.Type,
        events: @escaping @Sendable (Event) -> Void
    ) async throws -> CreationLine<Event, Outcome, Failure> {
        do {
            return try await followed(call) { stream throws(HostError) in
                try await Self.outcome(of: stream, as: type, events: events)
            }
        } catch {
            throw error.asThrownOnHost
        }
    }

    /// Opens the stream of `call` and reads it with `read`; a change runs to its end.
    ///
    /// A change whose stream is cut before its outcome is opened again under the same `requestKey` once the client
    /// is back with the run of the host it went out to: the host answers the repeat from the same run, with the lines
    /// a job kept and its outcome, so the caller learns how it went. Another run of the host, or no connection within
    /// ``reconnectWait``, leaves it `outcomeUnknown`.
    private func followed<Result: Sendable>(
        _ call: WorkspaceCall,
        read: @escaping @Sendable (InboundStream) async throws(HostError) -> Result
    ) async throws(HostError) -> Result {
        let client = client
        let method = RPCMethod<WorkspaceCall, StreamedAnswer>(call.method, changesState: call.changesState)
        guard call.changesState else { return try await read(client.open(method, call).stream) }
        let outcome = try? await toItsEnd { () async -> Swift.Result<Result, HostError> in
            let key = UUID()
            let first = ContinuousClock.now
            defer { Task { await client.forget(change: key) } }
            while true {
                do throws(HostError) {
                    return .success(try await read(client.open(method, call, requestKey: key).stream))
                } catch .outcomeUnknown {
                    guard await Self.backWithItsRun(key, client: client, since: first) else {
                        return .failure(.outcomeUnknown)
                    }
                } catch {
                    return .failure(error)
                }
            }
        }
        return try (outcome ?? .failure(.internal)).get()
    }

    /// How long a change whose stream was cut waits for the client to be connected again before its outcome stays
    /// unknown.
    static let reconnectWait: Duration = .seconds(60)

    /// Waits until the client is connected and tells whether it is to the run of the host the change `key` last went
    /// out to, while that run still remembers it.
    private static func backWithItsRun(
        _ key: UUID,
        client: HostClient,
        since first: ContinuousClock.Instant
    ) async -> Bool {
        let waitingSince = ContinuousClock.now
        while ContinuousClock.now - first < client.changeRetryLimit,
            ContinuousClock.now - waitingSince < reconnectWait
        {
            guard let sent = await client.run(reachedBy: key) else { return false }
            if case .connected = await client.state, let run = await client.run {
                return run == sent
            }
            try? await Task.sleep(for: .milliseconds(200))
        }
        return false
    }

    /// Reads the lines of a creation's stream, a JSON value a line, to its outcome.
    ///
    /// - Throws: `HostError.outcomeUnknown` when the stream ends first, `internal` for a line that does not read.
    private static func outcome<Event, Outcome, Failure>(
        of stream: InboundStream,
        as type: CreationLine<Event, Outcome, Failure>.Type,
        events: (Event) -> Void
    ) async throws(HostError) -> CreationLine<Event, Outcome, Failure> {
        var line: [UInt8] = []
        let decoder = RPCCoding.decoder
        do {
            for try await chunk in stream {
                await stream.processed(chunk)
                var start = chunk.bytes.startIndex
                while let newline = chunk.bytes[start...].firstIndex(of: UInt8(ascii: "\n")) {
                    line += chunk.bytes[start..<newline]
                    start = newline + 1
                    guard let value = try? decoder.decode(type, from: Data(line)) else { throw HostError.internal }
                    if case .event(let event) = value {
                        events(event)
                    } else {
                        return value
                    }
                    line = []
                }
                line += chunk.bytes[start...]
            }
        } catch let error as HostError {
            throw error
        } catch {
            throw .outcomeUnknown
        }
        // The host ran the creation whatever became of its answer: one cut short is no creation that failed.
        throw .outcomeUnknown
    }
}

extension GroupCreationError {
    /// The failure of a creation of a workspace of several repositories whose host gave no answer: one not reached
    /// made nothing; one whose answer was cut, or did not read, may have made it.
    ///
    /// - Parameters:
    ///   - error: Why the answer did not come.
    ///   - root: The folder of several repositories.
    /// - Returns: The failure the creation tells.
    package static func host(_ error: HostError, root: URL) -> GroupCreationError {
        GroupCreationError(project: root, error: .host(error))
    }
}

extension WorktreeError {
    /// The failure of a change whose host gave no answer: one not reached made nothing; one whose answer was cut, or
    /// did not read, may have made it.
    ///
    /// - Parameter error: Why the answer did not come.
    /// - Returns: The failure the change tells.
    package static func host(_ error: HostError) -> WorktreeError {
        .unanswered(mayHaveRun: !error.notReached)
    }
}

extension HostError: MachineCallFailure {
    /// Not connected, or a host that does not take the call: it never ran.
    package var notReached: Bool {
        switch self {
        case .offline, .versionMismatch, .unauthorized: true
        default: false
        }
    }
}
