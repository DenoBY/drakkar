import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where a host keeps the entries of its projects' preferences between runs: ``PreferencesFile``.
package protocol PreferencesBacking: Sendable {
    /// Reads the entries kept.
    ///
    /// - Returns: The entries; empty when nothing is kept or it cannot be read.
    func loadPreferences() async -> [ProjectPreferences]

    /// Keeps `entries` in place of what was kept.
    func savePreferences(_ entries: [ProjectPreferences]) async
}

/// The entries of a host's projects' preferences in `project-preferences.json` of its data folder, 0600, or in
/// memory without a folder.
///
/// This Mac's file was split off the app's `state.json` of v0.4.0, which it reads while it has none of its own.
package actor PreferencesFile: PreferencesBacking {
    static let fileName = "project-preferences.json"

    struct Content: Codable, Sendable {
        var projectPreferences: [ProjectPreferences]

        private enum CodingKeys: String, CodingKey {
            case projectPreferences
        }

        init(projectPreferences: [ProjectPreferences]) {
            self.projectPreferences = projectPreferences
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            // An entry this Drakkar cannot read costs only itself.
            projectPreferences = try container.decodeEach(ProjectPreferences.self, forKey: .projectPreferences)
        }
    }

    private let folder: URL?
    private let appState: URL?
    private let log: DrakkarLog
    private var entries: [ProjectPreferences] = []
    /// The file on disk is one this run must not replace: unreadable, or from a newer Drakkar.
    private var keepsFile = false

    /// Creates the entries in the data folder `folder`; `nil` keeps them only while the host runs.
    ///
    /// - Parameters:
    ///   - folder: The data folder.
    ///   - appState: This Mac's `state.json`, read while there is no file of its own; `nil` on a server.
    ///   - log: Where failures go.
    package init(folder: URL?, splitFrom appState: URL? = nil, log: DrakkarLog) {
        self.folder = folder
        self.appState = appState
        self.log = log
    }

    var file: VersionedFile<Content>? {
        folder.map { Self.file(in: $0, splitFrom: appState) }
    }

    static func file(in folder: URL, splitFrom appState: URL?) -> VersionedFile<Content> {
        VersionedFile(
            url: folder.appending(path: fileName, directoryHint: .notDirectory),
            versions: Versions.self,
            mode: 0o600,
            coding: .readable.dates(.secondsSince2001),
            splitFrom: appState.map(Versions.split(from:))
        )
    }

    /// Writes `entries` into `folder` before any host runs on it, for a harness that lays out a data folder.
    package static func write(_ entries: [ProjectPreferences], in folder: URL) throws(VersionedFileError) {
        try file(in: folder, splitFrom: nil).write(Content(projectPreferences: entries))
    }

    private enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }

        /// This Mac's `state.json` of version 4 held the entries under the same key, beside the window's state; one
        /// without them has none.
        static func split(from appState: URL) -> DataFileSplit {
            DataFileSplit(appState, version: 4, readsAs: Self.v1.rawValue) { state in
                .object(["projectPreferences": .array(state["projectPreferences"]?.arrayValue ?? [])])
            }
        }
    }

    package func loadPreferences() -> [ProjectPreferences] {
        guard let file else { return entries }
        let found = file.read()
        switch found {
        case .missing:
            return []
        case .content(let content, _):
            return content.projectPreferences
        case .unreadable(let reason):
            log.error("Project preferences not read", detail: reason)
        case .newer(let version), .older(let version):
            // Reading a newer layout could drop what this version does not know, and the next write would erase it
            // for the newer Drakkar too.
            log.error("Project preferences are of version \(version), not \(file.version); left as they are")
        case .broken:
            log.error("Project preferences file is broken; set aside")
            if file.setAside() == nil { keepsFile = true }
            return []
        }
        keepsFile = true
        return []
    }

    package func savePreferences(_ entries: [ProjectPreferences]) {
        self.entries = entries
        guard let file, !keepsFile else { return }
        do throws(VersionedFileError) {
            let missingReadsAppState = file.splitFrom != nil
            guard !entries.isEmpty || missingReadsAppState else { return try file.remove() }
            try file.write(Content(projectPreferences: entries))
        } catch {
            log.error("Project preferences not written", error: error)
        }
    }
}

/// The projects' preferences a host keeps: read from its backing once, each change laid over them setting by
/// setting and kept at once.
///
/// The settings a project's machines share (``SharedPreferences``) also go to the machine's replica of them, one file
/// per project: a change records the shared settings it names; another machine's changes go to the replica, then
/// to the entry. A replica's first use takes in what the entry set before replicas, and nothing it did not set.
actor PreferencesStore {
    private static let log = DrakkarLog(.storage)
    private let backing: any PreferencesBacking
    private let folderName: @Sendable (String) -> String
    private let replicas: ProjectFileStore<PreferencesReplicaFile>
    private var entries: [ProjectPreferences]?
    private var lastSave: Task<Void, Never>?
    /// The last call that touches entries and replicas, which the next waits for (``inTurn(_:)``).
    private var turn: Task<Void, Never>?

    /// - Parameters:
    ///   - backing: Where the preferences are kept.
    ///   - replicas: Where the replicas of the shared settings are kept.
    ///   - folderName: The name of a folder on this machine, given its real path, as the app's stores name it.
    init(
        backing: any PreferencesBacking,
        replicas: ProjectFileStore<PreferencesReplicaFile>,
        folderName: @escaping @Sendable (String) -> String = { $0 }
    ) {
        self.backing = backing
        self.replicas = replicas
        self.folderName = folderName
    }

    /// The project a root names on this machine, as the app's stores name it: every link resolved, as the machine
    /// names its folders, without a trailing slash.
    ///
    /// The app reaches a project under whichever path it was opened by; one entry holds it.
    private func key(of root: URL) -> String {
        folderName(PathKey.real(standardizing: root))
    }

    /// Returns every entry.
    func load() async -> [ProjectPreferences] {
        if let entries { return entries }
        let loaded = await backing.loadPreferences()
        // Another call may have read them while this one waited.
        if let entries { return entries }
        entries = loaded
        return loaded
    }

    /// Returns the entry of the project at `root`, under whichever path it is named; an empty one for a project
    /// with none.
    func entry(for root: URL) async -> ProjectPreferences {
        let key = key(of: root)
        return await load().last { self.key(of: $0.root) == key } ?? ProjectPreferences(root: root)
    }

    /// Lays `change` over its project's entry and keeps them all, and the shared settings it names in the project's
    /// replica.
    ///
    /// - Throws: When the changed entry does not decode.
    func apply(_ change: ProjectPreferencesChange) async throws {
        let outcome = await inTurn { store -> Result<Void, any Error> in
            do {
                return .success(try await store.keep(change))
            } catch {
                return .failure(error)
            }
        }
        try outcome.get()
    }

    /// Names the workspace at `folder` of the project at `root`, `nil` taking the user's name back, whatever other
    /// names change at once.
    func rename(workspaceAt folder: URL, of root: URL, to name: String?) async throws {
        let outcome = await inTurn { store -> Result<Void, any Error> in
            let entry = await store.entry(for: root)
            var renamed = entry
            renamed.workspaceNames[PathKey.normalized(folder)] = name
            do {
                let change = try ProjectPreferencesChange(from: entry, to: renamed)
                return .success(change.isEmpty ? () : try await store.keep(change))
            } catch {
                return .failure(error)
            }
        }
        try outcome.get()
    }

    private func keep(_ change: ProjectPreferencesChange) async throws {
        let project = key(of: change.root)
        await seedReplica(of: change.root)
        try await save(change)
        let entry = await entry(of: project) ?? ProjectPreferences(root: change.root)
        let named = Array(change.values.keys) + change.removed
        let now = HybridClock.millis(of: Date())
        await replicas.change(project) { file in
            var file = file
            file.replica.record(entry, keys: named, now: now)
            return file
        }
    }

    /// How far the replica of a project's shared settings goes; `nil` for a replica its file does not keep
    /// (``syncedReplica(of:)``).
    func position(of root: URL) async -> ReplicaPosition? {
        await inTurn { store in
            await store.syncedReplica(of: root)?.position
        }
    }

    /// The writes of the replica of a project's shared settings `position` does not cover; `nil` for a replica its
    /// file does not keep.
    func changes(of root: URL, since position: ReplicaPosition) async -> ReplicaChanges? {
        await inTurn { store in
            await store.syncedReplica(of: root)?.changes(since: position)
        }
    }

    /// The replica of a project's shared settings, seeded and on disk, to go to other machines; `nil` for one its
    /// file does not keep, unreadable, of a newer Drakkar or not written: the next run would read another, of
    /// another id, and its writes would come to the other machines twice.
    private func syncedReplica(of root: URL) async -> PreferencesReplica? {
        await seedReplica(of: root)
        let project = key(of: root)
        guard await replicas.readyToSync(project) else { return nil }
        return await replicas.content(of: project).replica
    }

    /// Lays another machine's changes over the replica of a project's shared settings, then over its entry.
    ///
    /// A shared setting this Drakkar cannot read, as of a newer one, stays out of the entry; the others go in.
    ///
    /// - Returns: How far the replica goes after, and whether the entry changed; `nil` for a replica its file does not
    ///   keep, which takes nothing.
    func applyReplica(_ changes: ReplicaChanges, of root: URL) async -> (position: ReplicaPosition, changed: Bool)? {
        await inTurn { store -> (position: ReplicaPosition, changed: Bool)? in
            let project = store.key(of: root)
            guard await store.syncedReplica(of: root) != nil else { return nil }
            let file = await store.replicas.change(project) { file in
                var file = file
                file.replica.apply(changes)
                return file
            }
            let entry = await store.entry(of: project) ?? ProjectPreferences(root: root)
            guard let change = file.replica.change(of: entry) else { return (file.replica.position, false) }
            do {
                try await store.save(change)
                return (file.replica.position, true)
            } catch {
                Self.log.error(
                    "A replica's change of a project's preferences was not saved; its settings go one by one",
                    error: error
                )
            }
            var parts = change.values.sorted { $0.key < $1.key }.map { key, value in
                ProjectPreferencesChange(root: change.root, values: [key: value], removed: [])
            }
            if !change.removed.isEmpty {
                parts.append(ProjectPreferencesChange(root: change.root, values: [:], removed: change.removed))
            }
            var changed = false
            for part in parts {
                do {
                    try await store.save(part)
                    changed = true
                } catch {
                    Self.log.error("A shared setting of a project's preferences was not saved", error: error)
                }
            }
            return (file.replica.position, changed)
        }
    }

    /// Runs `body` once the calls before it that touch entries and replicas have run: each reads an entry and its
    /// replica and writes them, and a change landing between its steps would be undone.
    private func inTurn<Value: Sendable>(_ body: @escaping @Sendable (isolated PreferencesStore) async -> Value) async
        -> Value
    {
        let previous = turn
        let run = Task {
            await previous?.value
            return await body(self)
        }
        turn = Task { _ = await run.value }
        return await run.value
    }

    /// Takes in what a project's entry set before its replica, at the replica's first use.
    private func seedReplica(of root: URL) async {
        let project = key(of: root)
        guard await replicas.content(of: project).replica.isUnused, let entry = await entry(of: project) else { return }
        let now = HybridClock.millis(of: Date())
        await replicas.change(project) { file in
            var file = file
            file.replica.seed(entry, now: now)
            return file
        }
    }

    /// The entry of the project `project` names, as kept.
    private func entry(of project: String) async -> ProjectPreferences? {
        await load().last { key(of: $0.root) == project }
    }

    /// Lays `change` over its project's entry and keeps the entries.
    private func save(_ change: ProjectPreferencesChange) async throws {
        let changed = try change.applied(to: await load(), key: key(of:))
        entries = changed
        // Saves land in the order of their changes: an older one landing last would undo the newer.
        let previous = lastSave
        let backing = backing
        let save = Task {
            await previous?.value
            await backing.savePreferences(changed)
        }
        lastSave = save
        await save.value
    }
}

/// What a project's file in `shared-preferences/` holds: the machine's replica of the settings the project's
/// machines share.
struct PreferencesReplicaFile: ProjectFileContent {
    enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    static let name = "Shared settings"
    /// The folder the files go in, in the host's data folder.
    static let folderName = "shared-preferences"

    /// The project's root, for whoever opens the file.
    var root: String
    var replica: PreferencesReplica

    init(root: String) {
        self.root = root
        replica = PreferencesReplica(id: BacklogFile.newReplicaID())
    }

    var isEmpty: Bool { replica.isUnused }
}
