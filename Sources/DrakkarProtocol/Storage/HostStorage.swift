import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// ``BacklogStorage`` of a machine: `backlog.*` on its host, each change task by task.
///
/// A task the host numbered anew, as another client took its number meanwhile, keeps the client's number here
/// until the caller loads the backlog again and takes it: every change sent until then has its number rewritten.
package struct HostBacklogStorage: BacklogStorage {
    /// What a project's changes go out with.
    private struct Numbers {
        /// The number each task has on the host, by the number the caller gave it.
        var renumbered: [Int: Int] = [:]
        /// The backlog last loaded while some task was renumbered: a change made from it is in the host's numbers.
        var loaded: Backlog?
    }

    private let client: HostClient
    private let outbox: ChangeOutbox<String, Backlog>
    private let numbers: NumbersByProject
    private let failed: CallFailure

    /// Reaches the machine through `client`.
    ///
    /// - Parameters:
    ///   - client: The machine's client.
    ///   - delay: How long after the first of several changes they go out.
    ///   - failed: Told of a call that failed.
    package init(client: HostClient, delay: Duration = .seconds(1), failed: @escaping CallFailure = { _, _ in }) {
        self.client = client
        self.failed = failed
        let numbers = NumbersByProject()
        self.numbers = numbers
        outbox = ChangeOutbox(delay: delay) { project, previous, latest in
            let changes = BacklogChanges(from: previous, to: latest)
            guard !changes.changeNothing(of: previous) else { return }
            let call = BacklogCall.change(project: project, changes: changes.renumbered(numbers.renumbered(project)))
            let answer = await HostStorageCalls.change(
                call,
                call.method,
                answer: BacklogChangeAnswer.self,
                on: client,
                failed: failed
            )
            numbers.add(answer?.renumbered ?? [], project: project)
        }
    }

    package func load(project: String) async -> Backlog {
        await outbox.flush()
        let call = BacklogCall.load(project: project)
        let backlog =
            await HostStorageCalls.load(call, call.method, as: Backlog.self, on: client, failed: failed) ?? Backlog()
        numbers.loaded(backlog, project: project)
        return backlog
    }

    package func keep(_ backlog: Backlog, project: String, previous: Backlog) {
        numbers.keep(from: previous, project: project)
        outbox.keep(backlog, key: project, previous: previous)
    }

    package func flush() async {
        await outbox.flush()
    }

    package func changes() -> AsyncStream<String?> {
        HostStorageCalls.changes(of: .backlog, on: client)
    }

    /// The numbers the host gave tasks of each project.
    private final class NumbersByProject: Sendable {
        private let projects = Mutex<[String: Numbers]>([:])

        /// The number each task of `project` has on the host, by the number the caller gave it.
        func renumbered(_ project: String) -> [Int: Int] {
            projects.withLock { $0[project]?.renumbered ?? [:] }
        }

        /// Takes the numbers the host gave tasks of `project` in place of the ones it was sent.
        func add(_ renumbered: [BacklogChangeAnswer.Renumbering], project: String) {
            guard !renumbered.isEmpty else { return }
            projects.withLock { projects in
                // An added task goes out under the caller's own number: the host has not numbered it before.
                for change in renumbered { projects[project, default: Numbers()].renumbered[change.from] = change.to }
            }
        }

        /// Notes a backlog of `project` the caller loaded: in the host's numbers.
        func loaded(_ backlog: Backlog, project: String) {
            projects.withLock { projects in
                guard projects[project] != nil else { return }
                projects[project]?.loaded = backlog
            }
        }

        /// Forgets the numbers of `project` once the caller changes a backlog it loaded since: it took the host's.
        func keep(from previous: Backlog, project: String) {
            projects.withLock { projects in
                guard let loaded = projects[project]?.loaded, loaded == previous else { return }
                projects[project] = nil
            }
        }
    }
}

/// ``ReviewNotesStore`` of a machine: `review.notes.*` on its host, each change note by note.
package struct HostReviewNotesStore: ReviewNotesStore {
    private let client: HostClient
    private let outbox: ChangeOutbox<String, [String: CopyReviewNotes]>
    private let failed: CallFailure

    /// Reaches the machine through `client`.
    ///
    /// - Parameters:
    ///   - client: The machine's client.
    ///   - delay: How long after the first of several changes they go out: a draft changes with every key.
    ///   - failed: Told of a call that failed.
    package init(client: HostClient, delay: Duration = .seconds(1), failed: @escaping CallFailure = { _, _ in }) {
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
    private let failed: CallFailure

    /// Reaches the machine through `client`.
    ///
    /// - Parameters:
    ///   - client: The machine's client.
    ///   - delay: How long after the first of several changes they go out.
    ///   - failed: Told of a call that failed.
    package init(client: HostClient, delay: Duration = .seconds(1), failed: @escaping CallFailure = { _, _ in }) {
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
        failed: CallFailure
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
    ///
    /// - Returns: True when the host made the change; false when the call failed, which `failed` is told.
    @discardableResult
    static func change<Call: Codable & Sendable>(
        _ call: Call,
        _ method: String,
        on client: HostClient,
        failed: @escaping CallFailure
    ) async -> Bool {
        await change(call, method, answer: Empty.self, on: client, failed: failed) != nil
    }

    /// Sends a change, as ``change(_:_:on:failed:)`` does, and reads what the host answers to it.
    ///
    /// - Returns: The answer; `nil` when the call failed, which `failed` is told.
    static func change<Call: Codable & Sendable, Answer: Codable & Sendable>(
        _ call: Call,
        _ method: String,
        answer: Answer.Type,
        on client: HostClient,
        failed: @escaping CallFailure
    ) async -> Answer? {
        await Task {
            do throws(HostError) {
                return try await client.call(RPCMethod<Call, Answer>(method, changesState: true), call)
            } catch {
                failed(method, error)
                return nil
            }
        }.value
    }

    /// The keys of a topic's events another client caused: the host tells who changed what.
    ///
    /// - Returns: The keys in the host's order; `nil` when the host cannot tell which keys changed, as when the
    ///   subscription starts or after a gap in its journal: then any may have.
    static func changes(of topic: EventTopic, on client: HostClient) -> AsyncStream<String?> {
        let own = client.connectionID.uuidString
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
