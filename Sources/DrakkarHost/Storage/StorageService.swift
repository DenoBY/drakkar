import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where a host keeps the data its clients ask it to: the projects' backlogs, Review's notes, the projects'
/// preferences and the workspace run log.
package struct HostStorage: Sendable {
    /// The host's data folder: `backlog/`, `review-notes/`, `ask-conversations/`, `ask-runs/` and
    /// `workspace-runs.json` go in it; `nil` keeps them only while the host runs.
    package var folder: URL?
    /// Where the projects' preferences are kept.
    package var preferences: any PreferencesBacking
    /// Where the workspaces of several repositories are kept.
    package var groups: any WorkspaceGroupsBacking

    /// Keeps the data in `folder`, the preferences with `preferences`, the workspaces of several repositories with
    /// `groups`.
    package init(folder: URL?, preferences: any PreferencesBacking, groups: any WorkspaceGroupsBacking) {
        self.folder = folder
        self.preferences = preferences
        self.groups = groups
    }

    /// Keeps everything in `folder`, the preferences and the workspaces of several repositories in files of their
    /// own there.
    ///
    /// - Parameters:
    ///   - folder: The host's data folder.
    ///   - appState: This Mac's `state.json`, which held the preferences and the workspaces of several repositories
    ///     until v0.4.0, read while they have no files of their own (``takeSplit(in:from:log:)``); `nil` on a
    ///     server.
    ///   - log: Where failures go.
    /// - Returns: The storage.
    package static func inFolder(_ folder: URL, splitFrom appState: URL? = nil, log: DrakkarLog) -> HostStorage {
        HostStorage(
            folder: folder,
            preferences: PreferencesFile(folder: folder, splitFrom: appState, log: log),
            groups: WorkspaceGroupsFile(folder: folder, splitFrom: appState, log: log)
        )
    }

    /// Writes the preferences and the workspaces of several repositories that this Mac's `state.json` of v0.4.0
    /// still holds to their files in `folder`, before anything writes `state.json` over.
    ///
    /// - Parameters:
    ///   - folder: The host's data folder.
    ///   - appState: This Mac's `state.json`.
    ///   - log: Where failures go.
    /// - Returns: False when a part was there and not written: `state.json` is then its only copy, and stays as it
    ///   is this run.
    package static func takeSplit(in folder: URL, from appState: URL, log: DrakkarLog) -> Bool {
        let preferences = take(PreferencesFile.file(in: folder, splitFrom: appState), log: log)
        let groups = take(WorkspaceGroupsFile.file(in: folder, splitFrom: appState), log: log)
        return preferences && groups
    }

    /// Writes what `file` read in place of a file of its own; false when it was there and not written.
    private static func take<Content>(_ file: VersionedFile<Content>, log: DrakkarLog) -> Bool {
        let name = file.url.lastPathComponent
        let (found, fromSplit) = file.readNotingSplit()
        guard fromSplit else { return true }
        let content: Content
        switch found {
        case .content(let read, _):
            content = read
        case .broken(let error):
            log.error("\(name) not taken from state.json", error: error)
            return false
        case .unreadable(let reason):
            log.error("\(name) not taken from state.json", detail: reason)
            return false
        case .missing, .newer, .older:
            log.error("\(name) not taken from state.json")
            return false
        }
        do throws(VersionedFileError) {
            try file.write(content)
            return true
        } catch {
            log.error("\(name) not written from state.json", error: error)
            return false
        }
    }

    /// Keeps everything only while the host runs.
    package static var inMemory: HostStorage {
        HostStorage(
            folder: nil,
            preferences: PreferencesFile(folder: nil, log: DrakkarLog.silent),
            groups: WorkspaceGroupsFile(folder: nil, log: DrakkarLog.silent)
        )
    }

    /// The folder of a store's files.
    func folder(named name: String) -> URL? {
        folder?.appending(path: name, directoryHint: .isDirectory)
    }
}

/// The `backlog.*` group: each project's backlog, a change laid over it task by task.
struct BacklogService: CallService {
    let files: ProjectFileStore<BacklogFile>

    var group: String { "backlog" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(BacklogCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        switch request {
        case .load(let project):
            return .streamed(await files.content(of: project).backlog)
        case .change(let project, let changes):
            let renumbered = Mutex<[Int: Int]>([:])
            await files.change(project) { file in
                var file = file
                let numbers = file.replica.change(changes, now: HybridClock.millis(of: Date()))
                renumbered.withLock { $0 = numbers }
                return file
            }
            call.changed(.backlog, key: project, naming: true)
            let numbers = renumbered.withLock { $0 }.sorted { $0.key < $1.key }
            return .value(BacklogChangeAnswer(renumbered: numbers.map { .init(from: $0.key, to: $0.value) }))
        case .position(let project):
            try await checkReplica(project)
            return .value(await files.content(of: project).replica.position)
        case .changes(let project, let since):
            try await checkReplica(project)
            return .streamed(await files.content(of: project).replica.changes(since: since))
        case .apply(let project, let changes):
            try await checkReplica(project)
            let changed = Mutex(false)
            let file = await files.change(project) { file in
                var file = file
                let backlogChanged = file.replica.apply(changes, now: HybridClock.millis(of: Date()))
                changed.withLock { $0 = backlogChanged }
                return file
            }
            // Another machine's change: every client reads it, the one that brought it too.
            if changed.withLock({ $0 }) { call.changed(.backlog, key: project) }
            return .streamed(file.replica.position)
        }
    }

    /// Readies the replica to sync, on disk; refuses to sync a replica its file does not keep: the next run would read
    /// another, of another id, and its tasks would come to the other machines twice.
    private func checkReplica(_ project: String) async throws(HostError) {
        guard await files.readyToSync(project) else { throw .internal }
    }
}

/// The `preferences.*` group: what Drakkar keeps about each project, a change laid over an entry setting by
/// setting.
struct PreferencesService: CallService {
    let store: PreferencesStore
    /// Told after the settings changed, and the change answered once it returns: the names of workspaces are among
    /// them, which the reports of agents' work use, so a Delete the client asks next finds its workspace counted under
    /// its new name.
    let changed: @Sendable () async -> Void

    var group: String { "preferences" }

    func answer(_ call: HostCall) async throws -> CallReply {
        let request = try call.params(PreferencesCall.self)
        guard request.method == call.method else {
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "params of another method")
        }
        switch request {
        case .load:
            return .streamed(await store.load())
        case .change(let change):
            let names = await store.entry(for: change.root).workspaceNames
            do {
                try await store.apply(change)
            } catch {
                throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "a setting of another shape")
            }
            call.changed(.preferences, key: change.root.path(percentEncoded: false), naming: true)
            await tellRenames(from: names, in: change.root, call: call)
            await changed()
            return .value(Empty())
        case .position, .changes, .apply:
            return try await synced(request, call: call)
        }
    }

    /// A device hears nothing of the preferences, but lists the workspaces by their names.
    private func tellRenames(from names: [String: String], in root: URL, call: HostCall) async {
        guard await store.entry(for: root).workspaceNames != names else { return }
        call.changed(.workspaces, key: root.path(percentEncoded: false), naming: true)
    }

    /// Answers a call of a sync of the shared settings' replica; refuses one its file does not keep: the next run
    /// would read another, of another id.
    private func synced(_ request: PreferencesCall, call: HostCall) async throws -> CallReply {
        switch request {
        case .position(let root):
            guard let position = await store.position(of: root) else { throw HostError.internal }
            return .value(position)
        case .changes(let root, let since):
            guard let changes = await store.changes(of: root, since: since) else { throw HostError.internal }
            return .streamed(changes)
        case .apply(let root, let changes):
            let names = await store.entry(for: root).workspaceNames
            guard let applied = await store.applyReplica(changes, of: root) else { throw HostError.internal }
            // Another machine's change: every client reads it, the one that brought it too.
            if applied.changed {
                call.changed(.preferences, key: root.path(percentEncoded: false))
                await tellRenames(from: names, in: root, call: call)
                await changed()
            }
            return .streamed(applied.position)
        case .load, .change:
            throw RPCErrorObject(code: RPCErrorObject.invalidParams, message: "not a call of the sync")
        }
    }
}

/// Review's notes and drafts of each project's copies: `review.notes.*`, a change laid over them note by note.
struct ReviewNotesService: Sendable {
    let files: ProjectFileStore<ReviewNotesFile>

    func answer(_ request: ReviewNotesCall, _ call: HostCall) async -> CallReply {
        switch request {
        case .load(let project):
            return .streamed(await files.content(of: project).copies)
        case .change(let project, let changes):
            await files.change(project) { file in
                ReviewNotesFile(root: project, copies: changes.applied(to: file.copies))
            }
            call.changed(.reviewNotes, key: project, naming: true)
            return .value(Empty())
        case .forget(let project):
            await files.change(project) { _ in ReviewNotesFile(root: project) }
            call.changed(.reviewNotes, key: project, naming: true)
            return .value(Empty())
        }
    }
}
