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
/// A change the host has not confirmed is laid over what is read (``StoreChanges``).
package struct HostBacklogStorage: BacklogStorage {
    private let outbox: ChangeOutbox<String, Backlog>
    private let sent: StoreChanges<BacklogCall, BacklogChangeAnswer>
    private let numbers: NumbersByProject

    /// Reaches the machine through `client`.
    ///
    /// - Parameters:
    ///   - client: The machine's client.
    ///   - delay: How long after the first of several changes they go out.
    ///   - failed: Told of a call that failed.
    package init(client: HostClient, delay: Duration = .seconds(1), failed: @escaping CallFailure = { _, _ in }) {
        let numbers = NumbersByProject()
        self.numbers = numbers
        let sent = StoreChanges<BacklogCall, BacklogChangeAnswer>(
            client: client,
            method: \.method,
            prepare: { call, _ in
                // In the host's numbers as they are known when it goes out, not when it was made.
                guard case .change(let project, let changes) = call else { return call }
                return .change(project: project, changes: changes.renumbered(numbers.renumbered(project)))
            },
            failed: failed,
            answered: { project, answer in numbers.add(answer.renumbered, project: project) }
        )
        self.sent = sent
        outbox = ChangeOutbox(delay: delay) { project, previous, latest in
            let changes = BacklogChanges(from: previous, to: latest)
            guard !changes.changeNothing(of: previous) else { return }
            await sent.send(.change(project: project, changes: changes), key: project)
        }
    }

    package func load(project: String) async -> Backlog? {
        await outbox.flush()
        await sent.sendUnconfirmed()
        let call = BacklogCall.load(project: project)
        guard var backlog = await sent.load(call, call.method, as: ReadBacklog.self)?.backlog else { return nil }
        for case .change(_, let changes) in sent.unconfirmed(of: project) {
            backlog = changes.applied(to: backlog).backlog
        }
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
        sent.changes(of: .backlog)
    }

    /// The numbers the host gave tasks of each project.
    private final class NumbersByProject: Sendable {
        /// What a project's changes go out with.
        private struct Numbers {
            /// The number each task has on the host, by the number the caller gave it.
            var renumbered: [Int: Int] = [:]
            /// The backlog last loaded while some task was renumbered: a change made from it is in the host's
            /// numbers.
            var loaded: Backlog?
        }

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

/// `Backlog` itself reads all or nothing: the host writes back the file it read and must not lose a task of a newer
/// Drakkar there, while a client sends only the tasks it changed.
private struct ReadBacklog: Decodable {
    let backlog: Backlog

    private enum CodingKeys: String, CodingKey {
        case tasks, nextNumber
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        backlog = Backlog(
            tasks: try container.decodeEach(BacklogTask.self, forKey: .tasks),
            nextNumber: try container.decode(Int.self, forKey: .nextNumber)
        )
    }
}

/// ``ReviewNotesStore`` of a machine: `review.notes.*` on its host, each change note by note.
///
/// A change the host has not confirmed is laid over what is read (``StoreChanges``).
package struct HostReviewNotesStore: ReviewNotesStore {
    private let outbox: ChangeOutbox<String, [String: CopyReviewNotes]>
    private let sent: StoreChanges<ReviewNotesCall, Empty>
    private let taken: TakenNotes

    /// Reaches the machine through `client`.
    ///
    /// - Parameters:
    ///   - client: The machine's client.
    ///   - delay: How long after the first of several changes they go out: a draft changes with every key.
    ///   - failed: Told of a call that failed.
    package init(client: HostClient, delay: Duration = .seconds(1), failed: @escaping CallFailure = { _, _ in }) {
        let taken = TakenNotes()
        self.taken = taken
        let sent = StoreChanges<ReviewNotesCall, Empty>(
            client: client,
            method: \.method,
            failed: failed,
            answered: { project, _ in taken.confirmed(project) }
        )
        self.sent = sent
        outbox = ChangeOutbox(delay: delay) { project, previous, latest in
            let changes = ReviewNotesChanges(from: previous, to: latest)
            guard !changes.isEmpty else { return }
            taken.sending(latest, project: project)
            await sent.send(.change(project: project, changes: changes), key: project)
        }
    }

    package func load(project: String) async -> [String: CopyReviewNotes]? {
        await outbox.flush()
        await sent.sendUnconfirmed()
        let call = ReviewNotesCall.load(project: project)
        guard var copies = await sent.load(call, call.method, as: [String: CopyReviewNotes].self) else { return nil }
        taken.read(copies, project: project, unconfirmed: sent.unconfirmed(of: project).count)
        for change in sent.unconfirmed(of: project) {
            switch change {
            case .change(_, let changes): copies = changes.applied(to: copies)
            case .forget: copies = [:]
            case .load: break
            }
        }
        return copies
    }

    package func keep(_ copies: [String: CopyReviewNotes], project: String, previous: [String: CopyReviewNotes]) {
        taken.kept(copies, previous: previous, project: project)
        outbox.keep(copies, key: project, previous: previous)
    }

    package func forget(project: String) {
        let (sent, taken) = (sent, taken)
        outbox.then {
            taken.forget(project)
            await sent.send(.forget(project: project), key: project)
        }
    }

    package func flush() async {
        await outbox.flush()
    }

    package func untaken(project: String) -> [String: CopyReviewNotes]? {
        taken.untaken(project)
    }

    package func changes() -> AsyncStream<String?> {
        sent.changes(of: .reviewNotes)
    }

    /// What the host has of each project's notes, as its answers tell, and the notes the caller kept since.
    private final class TakenNotes: Sendable {
        private struct Project {
            /// The notes as the host has them.
            var host: [String: CopyReviewNotes]
            /// The notes after each change on its way to the host, in their order.
            var sending: [[String: CopyReviewNotes]] = []
            /// The notes after the last change kept.
            var kept: [String: CopyReviewNotes]
        }

        private let projects = Mutex<[String: Project]>([:])

        func kept(_ copies: [String: CopyReviewNotes], previous: [String: CopyReviewNotes], project: String) {
            projects.withLock { projects in
                // Before the first change of a project not read here, the caller's notes are the host's.
                var entry = projects[project] ?? Project(host: previous, kept: previous)
                entry.kept = copies
                projects[project] = entry
            }
        }

        func sending(_ copies: [String: CopyReviewNotes], project: String) {
            projects.withLock { $0[project]?.sending.append(copies) }
        }

        func forget(_ project: String) {
            _ = projects.withLock { $0.removeValue(forKey: project) }
        }

        /// The host took the first change on its way.
        func confirmed(_ project: String) {
            projects.withLock { projects in
                guard var entry = projects[project], !entry.sending.isEmpty else { return }
                entry.host = entry.sending.removeFirst()
                projects[project] = entry
            }
        }

        /// The host's notes as read, with `unconfirmed` changes still on their way: the others were taken or dropped.
        func read(_ copies: [String: CopyReviewNotes], project: String, unconfirmed: Int) {
            projects.withLock { projects in
                guard var entry = projects[project] else { return }
                entry.host = copies
                entry.sending = Array(entry.sending.suffix(unconfirmed))
                projects[project] = entry
            }
        }

        func untaken(_ project: String) -> [String: CopyReviewNotes]? {
            projects.withLock { projects in
                guard let entry = projects[project], !ReviewNotesChanges(from: entry.host, to: entry.kept).isEmpty
                else { return nil }
                return entry.host
            }
        }
    }
}

/// ``ProjectPreferencesStorage`` of a machine: `preferences.*` on its host, each change setting by setting.
///
/// A change the host has not confirmed is laid over what is read (``StoreChanges``).
package struct HostProjectPreferences: ProjectPreferencesStorage {
    private let outbox: ChangeOutbox<String, ProjectPreferences>
    private let sent: StoreChanges<PreferencesCall, Empty>

    /// Reaches the machine through `client`.
    ///
    /// - Parameters:
    ///   - client: The machine's client.
    ///   - delay: How long after the first of several changes they go out.
    ///   - failed: Told of a call that failed.
    package init(client: HostClient, delay: Duration = .seconds(1), failed: @escaping CallFailure = { _, _ in }) {
        let sent = StoreChanges<PreferencesCall, Empty>(client: client, method: \.method, failed: failed)
        self.sent = sent
        outbox = ChangeOutbox(delay: delay) { key, previous, latest in
            guard let change = try? ProjectPreferencesChange(from: previous, to: latest) else {
                failed(
                    PreferencesCall.change(ProjectPreferencesChange(root: latest.root, values: [:], removed: []))
                        .method,
                    .internal
                )
                return
            }
            guard !change.isEmpty else { return }
            await sent.send(.change(change), key: key)
        }
    }

    package func load() async -> [ProjectPreferences]? {
        await outbox.flush()
        await sent.sendUnconfirmed()
        let call = PreferencesCall.load
        guard var entries = await sent.load(call, call.method, as: [ProjectPreferences].self) else { return nil }
        for case .change(let change) in sent.unconfirmed(of: nil) {
            entries = (try? change.applied(to: entries)) ?? entries
        }
        return entries
    }

    package func keep(_ entry: ProjectPreferences, previous: ProjectPreferences) {
        outbox.keep(entry, key: entry.root.path(percentEncoded: false), previous: previous)
    }

    package func flush() async {
        await outbox.flush()
    }

    package func handOver(to next: any ProjectPreferencesStorage) {
        guard let next = next as? HostProjectPreferences else { return }
        let unconfirmed = sent.takeUnconfirmed()
        let waiting = outbox.takeWaiting()
        // The older first: those that went out once, then those still waiting for their moment.
        if !unconfirmed.isEmpty { next.outbox.then { await next.sent.send(taken: unconfirmed) } }
        for change in waiting { next.outbox.keep(change.latest, key: change.key, previous: change.previous) }
    }

    package func changes() -> AsyncStream<URL?> {
        let keys = sent.changes(of: .preferences)
        return AsyncStream { continuation in
            let task = Task {
                for await key in keys { continuation.yield(key.map { URL(filePath: $0, directoryHint: .isDirectory) }) }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}
