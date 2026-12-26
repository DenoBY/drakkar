import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The automations of a machine through its host (`automation.*`), as the app keeps them: the store of folders,
/// their runs and what the scheduler is asked.
package struct HostAutomations: AutomationStore {
    private let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    /// The models `agent` offers on the machine to pick from; `nil` when it does not tell, or its host is older.
    package func models(of agent: AgentKind) async -> [AgentModel]? {
        try? await client.call(.agentModels, AgentModelsParams(agent: agent)).models
    }

    // MARK: - The store

    package func list() async -> [AutomationEntry] {
        await listIfRead() ?? []
    }

    package func listIfRead() async -> [AutomationEntry]? {
        try? await call(.list, as: [AutomationEntry].self)
    }

    package func check(_ id: UUID, inFolder slug: String) async -> AutomationCheck {
        do throws(AutomationStoreError) {
            return try await call(.check(id: id, slug: slug), as: AutomationCheck.self)
        } catch {
            return .refused(reason: ErrorText.of(error))
        }
    }

    /// The folder lives on the host's machine: only the host writes it.
    package func dataFolder(of slug: String) async throws(AutomationStoreError) -> URL {
        throw .refused(reason: "\(slug)/data is written on its machine.")
    }

    package func changes() -> AsyncStream<Void> {
        Self.changes(of: .automations, on: client)
    }

    package func create(_ automation: Automation, prompt: String) async throws(AutomationStoreError) -> AutomationEntry
    {
        try await call(.create(automation: automation, prompt: prompt), as: AutomationEntry.self)
    }

    package func edit(_ slug: String, shown: String?, edits: [AutomationFolderEdit]) async throws(AutomationStoreError)
        -> AutomationEntry
    {
        try await call(.edit(slug: slug, shown: shown, edits: edits), as: AutomationEntry.self)
    }

    package func allow(_ slug: String, shown: String) async throws(AutomationStoreError) -> AutomationEntry {
        try await call(.allow(slug: slug, shown: shown), as: AutomationEntry.self)
    }

    package func allowRequest(_ id: UUID, in slug: String, shown: String) async throws(AutomationStoreError)
        -> AutomationEntry
    {
        try await call(.allowRequest(slug: slug, request: id, shown: shown), as: AutomationEntry.self)
    }

    package func declineRequest(_ id: UUID, in slug: String) async throws(AutomationStoreError) -> AutomationDeletion? {
        try await call(.declineRequest(slug: slug, request: id), as: AutomationDeletion?.self)
    }

    package func followRenames(_ renames: [ConnectionRename], in slug: String) async throws(AutomationStoreError) {
        _ = try await call(.followRenames(slug: slug, renames: renames), as: Empty.self)
    }

    package func setEnabled(_ isEnabled: Bool, for id: UUID) async throws(AutomationStoreError) {
        _ = try await call(.setEnabled(id: id, isEnabled: isEnabled), as: Empty.self)
    }

    package func files(of slug: String) async throws(AutomationStoreError) -> [AutomationFileRow] {
        try await call(.files(slug: slug), as: [AutomationFileRow].self)
    }

    package func read(_ path: String, in slug: String) async throws(AutomationStoreError) -> Data {
        try await call(.read(slug: slug, path: path), as: Data.self)
    }

    package func writeData(_ data: Data?, path: String, in slug: String) async throws(AutomationStoreError) {
        _ = try await call(.writeData(slug: slug, path: path, data: data), as: Empty.self)
    }

    package func delete(_ slug: String) async throws(AutomationStoreError) -> AutomationDeletion {
        try await call(.delete(slug: slug), as: AutomationDeletion.self)
    }

    package func restore(_ deletion: AutomationDeletion) async throws(AutomationStoreError) {
        _ = try await call(.restore(deletion), as: Empty.self)
    }

    // MARK: - Moving to another machine

    /// Reads the automation in `slug` to move it to another machine.
    ///
    /// - Throws: `HostError.automationMove` while it runs or asks in the Inbox, `HostError.automation` for a folder
    ///   that cannot move.
    package func export(_ slug: String) async throws(HostError) -> AutomationExport {
        let call = AutomationCall.export(slug: slug)
        let opened = try await client.open(
            RPCMethod<AutomationCall, StreamedAnswer>(call.method, changesState: false),
            call
        )
        return try await StreamedAnswer.read(AutomationExport.self, from: opened.stream)
    }

    /// The bytes the export of the automation in `slug` would carry now: what its move needs on the machine it goes to.
    ///
    /// - Throws: `HostError.automationMove(.tooLarge)` past the package's limit, `HostError.automation` for a folder
    ///   that cannot move.
    package func exportSize(_ slug: String) async throws(HostError) -> Int {
        let call = AutomationCall.exportSize(slug: slug)
        return try await client.call(RPCMethod<AutomationCall, Int>(call.method, changesState: false), call)
    }

    /// Writes an automation another machine exported; an automation of a project names `projectPath`, where the
    /// project is on this machine, when one is given.
    ///
    /// - Throws: `HostError.automationMove(.exists)` when its name or id is taken here, `.invalidPackage` for a
    ///   `projectPath` given to an automation of no project or one that is no absolute path.
    package func `import`(_ package: AutomationPackage, projectPath: String? = nil) async throws(HostError)
        -> AutomationImport
    {
        let call = AutomationCall.import(package: package, projectPath: projectPath)
        return try await client.call(RPCMethod<AutomationCall, AutomationImport>(call.method, changesState: true), call)
    }

    /// Ends a move on the machine the automation left: deletes it while it still holds what `key` was exported from.
    ///
    /// - Throws: `HostError.automationMove(.changed)` when it changed since the export.
    package func deleteMoved(_ slug: String, exported key: String) async throws(HostError) -> AutomationDeletion {
        let call = AutomationCall.delete(slug: slug, exported: key)
        return try await client.call(
            RPCMethod<AutomationCall, AutomationDeletion>(call.method, changesState: true),
            call
        )
    }

    // MARK: - Runs and the scheduler

    /// The runs of an automation, newest first; none when the host did not answer.
    package func runs(of id: UUID) async -> [AutomationRun] {
        (try? await call(.runs(id: id), as: [AutomationRun].self)) ?? []
    }

    /// The runs going on; `nil` when the host did not answer.
    package func running() async -> [AutomationRun]? {
        try? await call(.running, as: [AutomationRun].self)
    }

    /// What a run printed; nothing when the host did not answer.
    package func output(of run: AutomationRun) async -> Data {
        (try? await call(.output(run: run), as: Data.self)) ?? Data()
    }

    /// The result a run left.
    package func result(of run: AutomationRun) async -> String? {
        (try? await call(.result(run: run), as: String?.self)) ?? nil
    }

    /// When the scheduler runs automations; `nil` when the host did not answer.
    package func mode() async -> AutomationRunMode? {
        try? await call(.mode, as: AutomationRunMode.self)
    }

    /// Changes when the scheduler runs automations.
    package func setMode(_ mode: AutomationRunMode) async throws(AutomationStoreError) {
        _ = try await call(.setMode(mode), as: Empty.self)
    }

    /// Gives a server's scheduler the Mac's clock: its schedules fire by it from now on.
    package func setTimeZone(_ zone: AutomationTimeZone) async throws(AutomationStoreError) {
        _ = try await call(.setTimeZone(zone), as: Empty.self)
    }

    /// Asks the scheduler for `action`; it takes the request at its next look.
    package func request(_ action: AutomationRequest.Action) async throws(AutomationStoreError) -> AutomationRequest {
        try await call(.request(action), as: AutomationRequest.self)
    }

    /// A change of the runs, told by the host.
    package func runChanges() -> AsyncStream<Void> {
        Self.changes(of: .runs, on: client)
    }

    /// One run by its id; `nil` when it is gone or the host did not answer.
    package func find(_ run: UUID) async -> AutomationRun? {
        (try? await call(.find(run: run), as: AutomationRun?.self)) ?? nil
    }

    /// What a run prints, from its first byte; the stream ends when the record goes.
    package func followOutput(of run: AutomationRun) -> AsyncThrowingStream<Data, any Error> {
        let id = UUID()
        let pieces = HostLiveLines.lines(
            of: AutomationCall.follow(run: run, id: id),
            stop: AutomationCall.stopFollowing(id: id),
            as: AutomationOutputPiece.self,
            on: client,
            buffering: .everyLine
        )
        return AsyncThrowingStream { continuation in
            let task = Task {
                // A follow opened again starts from the first byte: only what goes past what came is new.
                var had: UInt64 = 0
                for await piece in pieces {
                    let end = piece.at + UInt64(piece.data.count)
                    guard end > had else { continue }
                    continuation.yield(piece.data.dropFirst(had > piece.at ? Int(had - piece.at) : 0))
                    had = end
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// The requests no one took yet; `nil` when the host did not answer.
    package func pendingRequests() async -> [AutomationRequest]? {
        try? await call(.requests, as: [AutomationRequest].self)
    }

    /// Takes a request of the window's; false when it was gone or the host did not answer.
    package func take(_ request: UUID) async -> Bool {
        (try? await call(.take(request: request), as: Bool.self)) ?? false
    }

    /// Whether a run under way holds the session; `nil` when the host did not answer.
    package func sessionInUse(run: UUID?, session: String?) async -> Bool? {
        try? await call(.sessionInUse(run: run, session: session), as: Bool.self)
    }

    // MARK: - Changes told

    /// Which of `versions` (the hash of each automation) the user was told of already; `nil` when the host did not
    /// answer.
    ///
    /// - Parameters:
    ///   - versions: The versions that wait for Allow.
    ///   - includingScheduler: Count those the scheduler took note of while no window was there too.
    /// - Returns: The automations told of.
    package func told(_ versions: [UUID: String], includingScheduler: Bool) async -> Set<UUID>? {
        let asked = versions.map { AutomationVersion(id: $0.key, hash: $0.value) }
        let request = AutomationCall.told(versions: asked, includingScheduler: includingScheduler)
        return (try? await call(request, as: [UUID].self)).map(Set.init)
    }

    /// Notes that the window told of `hash` of the automation `id`.
    package func noteTold(_ id: UUID, hash: String) async throws(AutomationStoreError) {
        _ = try await call(.noteTold(id: id, hash: hash), as: Empty.self)
    }

    /// A change of the requests, told by the host.
    package func requestChanges() -> AsyncStream<Void> {
        Self.changes(of: .automationRequests, on: client)
    }

    // MARK: - Calls

    private func call<Result: Codable & Sendable>(_ call: AutomationCall, as type: Result.Type)
        async throws(AutomationStoreError) -> Result
    {
        do throws(HostError) {
            let method = RPCMethod<AutomationCall, StreamedAnswer>(call.method, changesState: call.changesState)
            guard call.streamsAnswer else {
                return try await client.call(
                    RPCMethod<AutomationCall, Result>(call.method, changesState: call.changesState),
                    call
                )
            }
            let opened = try await client.open(method, call)
            return try await StreamedAnswer.read(type, from: opened.stream)
        } catch {
            throw Self.storeError(error)
        }
    }

    /// The store's error for a call that failed: the host's own, or one in the words the app uses for the
    /// connection, naming no machine.
    static func storeError(_ error: HostError) -> AutomationStoreError {
        if case .automation(let error) = error { return error }
        return switch error {
        case .outcomeUnknown: .refused(reason: "The result is unknown — look again.")
        default: .refused(reason: ErrorText.of(error))
        }
    }

    /// A stream that yields when the host tells of a change of `topic`, and at the start of the subscription and
    /// after a gap: a change then is not told.
    static func changes(of topic: EventTopic, on client: HostClient) -> AsyncStream<Void> {
        let (stream, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let task = Task {
            for await _ in client.follow([topic], afterLag: .whereItStopped) {
                continuation.yield()
            }
            continuation.finish()
        }
        continuation.onTermination = { _ in task.cancel() }
        return stream
    }
}

/// The Inbox of a machine through its host (`inbox.*`).
package struct HostInbox: Sendable {
    private let client: HostClient

    package init(client: HostClient) {
        self.client = client
    }

    /// Every item; `nil` when the host did not answer.
    package func all() async -> [InboxItem]? {
        try? await call(.list, as: [InboxItem].self)
    }

    /// One item; `nil` when it is gone or the host did not answer.
    package func item(_ id: UUID) async -> InboxItem? {
        (try? await call(.get(id: id), as: InboxItem?.self)) ?? nil
    }

    /// Writes a new item.
    package func write(_ item: InboxItem) async throws(AutomationStoreError) {
        _ = try await call(.add(item), as: Empty.self)
    }

    /// Changes an item as its file holds it: `change` runs again on what the host holds while another change came
    /// first.
    package func update(_ id: UUID, _ change: @Sendable (inout InboxItem) -> Void) async throws(AutomationStoreError) {
        // A host that does not answer fails the change: only an item that is gone changes nothing.
        guard var current = try await call(.get(id: id), as: InboxItem?.self) else { return }
        // Each round loses only to a change made between its read and its write.
        for _ in 0..<8 {
            var changed = current
            change(&changed)
            guard changed != current else { return }
            let answer = try await call(.replace(expected: current, item: changed), as: InboxReplacement.self)
            guard !answer.replaced, let now = answer.current else { return }
            current = now
        }
        throw .refused(reason: "The Inbox item kept changing.")
    }

    /// Moves an item's file to the machine's trash; `nil` when it had none.
    package func trash(_ id: UUID) async throws(AutomationStoreError) -> String? {
        try await call(.delete(id: id), as: InboxTrashedItem.self).trashed
    }

    /// Puts a deleted item back.
    package func restore(_ id: UUID, from trashed: String) async throws(AutomationStoreError) {
        _ = try await call(.restore(id: id, trashed: trashed), as: Empty.self)
    }

    /// A change of the Inbox, told by the host.
    package func changes() -> AsyncStream<Void> {
        HostAutomations.changes(of: .inbox, on: client)
    }

    private func call<Result: Codable & Sendable>(_ call: InboxCall, as type: Result.Type)
        async throws(AutomationStoreError) -> Result
    {
        do throws(HostError) {
            guard call.streamsAnswer else {
                return try await client.call(
                    RPCMethod<InboxCall, Result>(call.method, changesState: call.changesState),
                    call
                )
            }
            let opened = try await client.open(
                RPCMethod<InboxCall, StreamedAnswer>(call.method, changesState: call.changesState),
                call
            )
            return try await StreamedAnswer.read(type, from: opened.stream)
        } catch {
            throw HostAutomations.storeError(error)
        }
    }
}
