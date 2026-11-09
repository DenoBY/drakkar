import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// What a client's store tells of a call to its host that failed: the store keeps going, and the app logs it.
package typealias StorageFailure = @Sendable (_ method: String, _ error: HostError) -> Void

/// ``BacklogStorage`` of a machine: `backlog.*` on its host, each change task by task.
package struct HostBacklogStorage: BacklogStorage {
    private let client: HostClient
    private let outbox: ChangeOutbox<String, Backlog>
    private let failed: StorageFailure

    /// Reaches the machine through `client`.
    ///
    /// - Parameters:
    ///   - client: The machine's client.
    ///   - delay: How long after the first of several changes they go out.
    ///   - failed: Told of a call that failed.
    package init(client: HostClient, delay: Duration = .seconds(1), failed: @escaping StorageFailure = { _, _ in }) {
        self.client = client
        self.failed = failed
        outbox = ChangeOutbox(delay: delay) { project, previous, latest in
            let changes = BacklogChanges(from: previous, to: latest)
            guard !changes.changeNothing(of: previous) else { return }
            let call = BacklogCall.change(project: project, changes: changes)
            await HostStorageCalls.change(call, call.method, on: client, failed: failed)
        }
    }

    package func load(project: String) async -> Backlog {
        await outbox.flush()
        let call = BacklogCall.load(project: project)
        return await HostStorageCalls.load(call, call.method, as: Backlog.self, on: client, failed: failed) ?? Backlog()
    }

    package func keep(_ backlog: Backlog, project: String, previous: Backlog) {
        outbox.keep(backlog, key: project, previous: previous)
    }

    package func flush() async {
        await outbox.flush()
    }

    package func changes() -> AsyncStream<String?> {
        HostStorageCalls.changes(of: .backlog, on: client)
    }
}

/// ``ReviewNotesStore`` of a machine: `review.notes.*` on its host, each change note by note.
package struct HostReviewNotesStore: ReviewNotesStore {
    private let client: HostClient
    private let outbox: ChangeOutbox<String, [String: CopyReviewNotes]>
    private let failed: StorageFailure

    /// Reaches the machine through `client`.
    ///
    /// - Parameters:
    ///   - client: The machine's client.
    ///   - delay: How long after the first of several changes they go out: a draft changes with every key.
    ///   - failed: Told of a call that failed.
    package init(client: HostClient, delay: Duration = .seconds(1), failed: @escaping StorageFailure = { _, _ in }) {
        self.client = client
        self.failed = failed
        outbox = ChangeOutbox(delay: delay) { project, previous, latest in
            let changes = ReviewNotesChanges(from: previous, to: latest)
            guard !changes.isEmpty else { return }
            let call = ReviewNotesCall.change(project: project, changes: changes)
            await HostStorageCalls.change(call, call.method, on: client, failed: failed)
        }
    }

    package func load(project: String) async -> [String: CopyReviewNotes] {
        await outbox.flush()
        let call = ReviewNotesCall.load(project: project)
        return await HostStorageCalls.load(
            call,
            call.method,
            as: [String: CopyReviewNotes].self,
            on: client,
            failed: failed
        )
            ?? [:]
    }

    package func keep(_ copies: [String: CopyReviewNotes], project: String, previous: [String: CopyReviewNotes]) {
        outbox.keep(copies, key: project, previous: previous)
    }

    package func forget(project: String) {
        let client = client
        let failed = failed
        outbox.then {
            let call = ReviewNotesCall.forget(project: project)
            await HostStorageCalls.change(call, call.method, on: client, failed: failed)
        }
    }

    package func flush() async {
        await outbox.flush()
    }

    package func changes() -> AsyncStream<String?> {
        HostStorageCalls.changes(of: .reviewNotes, on: client)
    }
}

/// ``ProjectPreferencesStorage`` of a machine: `preferences.*` on its host, each change setting by setting.
package struct HostProjectPreferences: ProjectPreferencesStorage {
    private let client: HostClient
    private let outbox: ChangeOutbox<String, ProjectPreferences>
    private let failed: StorageFailure

    /// Reaches the machine through `client`.
    ///
    /// - Parameters:
    ///   - client: The machine's client.
    ///   - delay: How long after the first of several changes they go out.
    ///   - failed: Told of a call that failed.
    package init(client: HostClient, delay: Duration = .seconds(1), failed: @escaping StorageFailure = { _, _ in }) {
        self.client = client
        self.failed = failed
        outbox = ChangeOutbox(delay: delay) { _, previous, latest in
            guard let change = try? ProjectPreferencesChange(from: previous, to: latest) else {
                failed(PreferencesCall.load.method, .internal)
                return
            }
            guard !change.isEmpty else { return }
            let call = PreferencesCall.change(change)
            await HostStorageCalls.change(call, call.method, on: client, failed: failed)
        }
    }

    package func load() async -> [ProjectPreferences] {
        await outbox.flush()
        let call = PreferencesCall.load
        return await HostStorageCalls.load(call, call.method, as: [ProjectPreferences].self, on: client, failed: failed)
            ?? []
    }

    package func keep(_ entry: ProjectPreferences, previous: ProjectPreferences) {
        outbox.keep(entry, key: entry.root.path(percentEncoded: false), previous: previous)
    }

    package func flush() async {
        await outbox.flush()
    }

    package func changes() -> AsyncStream<URL?> {
        let keys = HostStorageCalls.changes(of: .preferences, on: client)
        return AsyncStream { continuation in
            let task = Task {
                for await key in keys { continuation.yield(key.map { URL(filePath: $0, directoryHint: .isDirectory) }) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

/// The calls the stores of a machine make.
enum HostStorageCalls {
    /// Reads a store's value from the host's stream.
    ///
    /// - Returns: The value; `nil` when the call failed, which `failed` is told.
    static func load<Call: Codable & Sendable, Value: Decodable>(
        _ call: Call,
        _ method: String,
        as type: Value.Type,
        on client: HostClient,
        failed: StorageFailure
    ) async -> Value? {
        do throws(HostError) {
            let opened = try await client.open(RPCMethod<Call, StreamedAnswer>(method, changesState: false), call)
            return try await StreamedAnswer.read(type, from: opened.stream)
        } catch {
            if error != .cancelled { failed(method, error) }
            return nil
        }
    }

    /// Sends a change: once, as its `requestKey` makes it, and to its end, as a change is never cancelled.
    static func change<Call: Codable & Sendable>(
        _ call: Call,
        _ method: String,
        on client: HostClient,
        failed: @escaping StorageFailure
    ) async {
        await Task {
            do throws(HostError) {
                _ = try await client.call(RPCMethod<Call, Empty>(method, changesState: true), call)
            } catch {
                failed(method, error)
            }
        }.value
    }

    /// The keys of a topic's events another client caused: the host tells who changed what.
    ///
    /// - Returns: The keys in the host's order; `nil` when the host cannot tell which keys changed, as when the
    ///   subscription starts or after a gap in its journal: then any may have.
    static func changes(of topic: EventTopic, on client: HostClient) -> AsyncStream<String?> {
        let own = client.clientInfo.id
        return AsyncStream { continuation in
            let task = Task {
                var position: EventPosition?
                while !Task.isCancelled {
                    do {
                        for try await delivery in await client.events([topic], after: position) {
                            switch delivery {
                            case .snapshot:
                                // A change made before the subscription, or in a gap of the journal, is not told.
                                continuation.yield(nil)
                            case .event(let event):
                                let origin = try? JSONDecoder().decode(
                                    StorageEventPayload.self,
                                    from: JSONEncoder().encode(event.payload)
                                ).origin
                                if origin != own { continuation.yield(event.key) }
                            }
                            position = delivery.position
                        }
                        break
                    } catch let lagged as SubscriptionLagged {
                        position = lagged.position
                    } catch {
                        // The host refused: it keeps no such topic.
                        break
                    }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
