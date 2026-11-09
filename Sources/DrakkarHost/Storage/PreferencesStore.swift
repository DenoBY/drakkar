import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// Where a host keeps the entries of its projects' preferences between runs.
///
/// On this Mac they stay in the app's `state.json`, beside what only the app keeps there, so the app gives the
/// engine its own store of that file: one writer for the file. A server's host keeps them in a file of its own
/// (``PreferencesFile``).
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
package actor PreferencesFile: PreferencesBacking {
    /// Version of the file layout; a file from a newer Drakkar is not read.
    static let currentVersion = 1
    static let fileName = "project-preferences.json"

    private struct Content: Codable {
        var version = PreferencesFile.currentVersion
        var projectPreferences: [ProjectPreferences]

        private enum CodingKeys: String, CodingKey {
            case version, projectPreferences
        }

        init(projectPreferences: [ProjectPreferences]) {
            self.projectPreferences = projectPreferences
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            version = try container.decode(Int.self, forKey: .version)
            // An entry this Drakkar cannot read costs only itself.
            projectPreferences = try container.decodeEach(ProjectPreferences.self, forKey: .projectPreferences)
        }
    }

    private let file: URL?
    private let log: any HostLog
    private var entries: [ProjectPreferences] = []
    /// The file on disk is one this run must not replace: unreadable, or from a newer Drakkar.
    private var keepsFile = false

    /// Creates the entries in the data folder `folder`; `nil` keeps them only while the host runs.
    package init(folder: URL?, log: any HostLog) {
        file = folder?.appending(path: Self.fileName, directoryHint: .notDirectory)
        self.log = log
    }

    package func loadPreferences() -> [ProjectPreferences] {
        guard let file else { return entries }
        let data: Data
        do {
            guard let read = try StoredFile.read(file) else { return [] }
            data = read
        } catch {
            log.error("Project preferences not read", detail: error.reason)
            keepsFile = true
            return []
        }
        guard let version = StoredFile.version(of: data) else { return setAside(file) }
        // Reading a newer layout could drop what this version does not know, and the next write would erase it
        // for the newer Drakkar too.
        guard version <= Self.currentVersion else {
            log.error("Project preferences come from a newer Drakkar (version \(version)); left as they are")
            keepsFile = true
            return []
        }
        guard let content = try? JSONDecoder().decode(Content.self, from: data) else { return setAside(file) }
        return content.projectPreferences
    }

    /// Moves a broken file aside, or keeps it in place when it cannot be moved.
    ///
    /// - Returns: No entries: the projects start empty.
    private func setAside(_ file: URL) -> [ProjectPreferences] {
        log.error("Project preferences file is broken; set aside")
        if !StoredFile.setAside(file) { keepsFile = true }
        return []
    }

    package func savePreferences(_ entries: [ProjectPreferences]) {
        self.entries = entries
        guard let file, !keepsFile else { return }
        do throws(StoredFile.Failure) {
            guard !entries.isEmpty else { return try StoredFile.remove(file) }
            guard let data = try? StoredFile.encode(Content(projectPreferences: entries)) else {
                return log.error("Project preferences not written: they do not encode")
            }
            try StoredFile.write(data, to: file)
        } catch {
            log.error("Project preferences not written", detail: error.reason)
        }
    }
}

/// The projects' preferences a host keeps: read from its backing once, each change laid over them setting by
/// setting and kept at once.
actor PreferencesStore {
    private let backing: any PreferencesBacking
    private let folderName: @Sendable (String) -> String
    private var entries: [ProjectPreferences]?
    private var lastSave: Task<Void, Never>?

    /// - Parameters:
    ///   - backing: Where the preferences are kept.
    ///   - folderName: The name of a folder on this machine, given its real path, as the app's stores name it.
    init(backing: any PreferencesBacking, folderName: @escaping @Sendable (String) -> String = { $0 }) {
        self.backing = backing
        self.folderName = folderName
    }

    /// The project a root names on this machine, as the app's stores name it: every link resolved, as the machine
    /// names its folders, without a trailing slash.
    ///
    /// The app reaches a project under whichever path it was opened by; one entry holds it.
    private func key(of root: URL) -> String {
        let path = folderName(DiskFiles.realPath(root.standardizedFileURL.path(percentEncoded: false)))
        return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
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

    /// Lays `change` over its project's entry and keeps them all.
    ///
    /// - Throws: When the changed entry does not decode.
    func apply(_ change: ProjectPreferencesChange) async throws {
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
