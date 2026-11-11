import DrakkarCore
import DrakkarModel
import Foundation

/// ``AutomationCatalog`` on the folders in Drakkar's data folder: the background program's view of them.
package actor FileAutomationCatalog: AutomationCatalog {
    private let reader: AutomationFolderReader
    private let watcher: any FileWatcher

    /// Creates a catalog; nothing is read until asked.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder.
    ///   - watcher: Watches `automations/` for changes.
    ///   - loading: What the agents run by themselves as they load a skill's text.
    package init(
        folder: AppSupportFolder,
        watcher: any FileWatcher,
        loading: any FlowLoadCommands = AgentAdapters.flowLoadCommands
    ) {
        reader = AutomationFolderReader(places: AutomationPlaces(folder: folder), loading: loading)
        self.watcher = watcher
    }

    package func list() -> [AutomationEntry] {
        reader.rows().map(\.entry)
    }

    package func check(_ id: UUID, inFolder slug: String) -> AutomationCheck {
        reader.check(id, inFolder: slug)
    }

    package func dataFolder(of slug: String) throws(AutomationStoreError) -> URL {
        try reader.dataFolder(of: slug)
    }

    package nonisolated func changes() -> AsyncStream<Void> {
        reader.changes(watcher: watcher)
    }
}

/// ``AutomationStore`` on the folders in Drakkar's data folder; only the app makes one.
///
/// It writes the folders, `automation-enabled.json` and `automation-approvals.json`, and never
/// `automation-schedule.json`, which belongs to the background program.
package actor FileAutomationStore: AutomationStore {
    private static let plainFile: mode_t = 0o644
    private static let executableFile: mode_t = 0o755

    private let places: AutomationPlaces
    private let reader: AutomationFolderReader
    private let watcher: any FileWatcher
    private let trash: FlowTrash

    /// Creates a store; nothing is read until asked.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder.
    ///   - watcher: Watches `automations/` for changes.
    ///   - trash: Moves a deleted file to the Trash.
    ///   - loading: What the agents run by themselves as they load a skill's text.
    package init(
        folder: AppSupportFolder,
        watcher: any FileWatcher,
        trash: @escaping FlowTrash,
        loading: any FlowLoadCommands = AgentAdapters.flowLoadCommands
    ) {
        places = AutomationPlaces(folder: folder)
        reader = AutomationFolderReader(places: places, loading: loading)
        self.watcher = watcher
        self.trash = trash
    }

    package func list() -> [AutomationEntry] {
        reader.rows().map(\.entry)
    }

    package func check(_ id: UUID, inFolder slug: String) -> AutomationCheck {
        reader.check(id, inFolder: slug)
    }

    package func dataFolder(of slug: String) throws(AutomationStoreError) -> URL {
        try reader.dataFolder(of: slug)
    }

    package nonisolated func changes() -> AsyncStream<Void> {
        reader.changes(watcher: watcher)
    }

    // MARK: - Creating and editing

    @discardableResult
    package func create(_ automation: Automation, prompt: String) throws(AutomationStoreError) -> AutomationEntry {
        let (slug, written) = try makeFolder(of: automation, prompt: prompt)
        try recordPermission(for: written, in: slug)
        return try existing(slug).entry
    }

    @discardableResult
    package func propose(_ automation: Automation, prompt: String) throws(AutomationStoreError) -> AutomationEntry {
        try existing(try makeFolder(of: automation, prompt: prompt).slug).entry
    }

    /// Makes the folder of a new automation, whole; this allows nothing.
    private func makeFolder(of automation: Automation, prompt: String) throws(AutomationStoreError) -> (
        slug: String, written: AutomationFolderContents
    ) {
        if let same = reader.rows().first(where: { $0.entry.automation?.id == automation.id }) {
            throw .refused(reason: "The automation in \(same.entry.slug) already has this id.")
        }
        let settings = try Self.settingsFile(of: automation)
        let promptData = Data(prompt.utf8)
        let taken = Set(reader.folderNames().map { $0.lowercased() })
        let slug = FlowSlug.make(from: automation.name, taken: taken, fallback: "automation", reserved: [])
        let target = places.automation(slug)
        // Built aside and moved in whole: nobody sees half a folder.
        let staging = places.root.appending(path: ".creating-\(UUID().uuidString)", directoryHint: .isDirectory)
        do {
            try JSONFile.write(settings, to: staging.appending(path: Automation.fileName), permissions: Self.plainFile)
            try JSONFile.write(
                promptData,
                to: staging.appending(path: AutomationFolderReader.promptFile),
                permissions: Self.plainFile
            )
            try FileManager.default.moveItem(at: staging, to: target)
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw .writeFailed(path: target.path(percentEncoded: false), reason: "\(error)")
        }
        var written = AutomationFolderContents()
        written.put(settings, path: Automation.fileName, executable: false)
        written.put(promptData, path: AutomationFolderReader.promptFile, executable: false)
        return (slug, written)
    }

    @discardableResult
    package func edit(_ slug: String, shown: String?, edits: [AutomationFolderEdit]) throws(AutomationStoreError)
        -> AutomationEntry
    {
        let row = try existing(slug)
        guard var written = row.contents, row.entry.hash != nil else {
            guard case .broken(let reason) = row.entry.status else { throw .noSuchFolder(slug: slug) }
            throw .refused(reason: reason)
        }
        let keepsPermission = row.holdsPermission && row.entry.hash == shown
        // Everything is checked before the first file is written.
        let steps = try plan(edits, of: row)
        for step in steps {
            try apply(step, in: slug, to: &written)
        }
        if keepsPermission {
            try recordPermission(for: written, in: slug)
        }
        return try existing(slug).entry
    }

    private enum EditStep {
        case write(path: String, data: Data, executable: Bool?)
        case delete(path: String)
    }

    private func plan(_ edits: [AutomationFolderEdit], of row: AutomationRow) throws(AutomationStoreError) -> [EditStep]
    {
        var steps: [EditStep] = []
        for edit in edits {
            switch edit {
            case .settings(let automation):
                guard automation.id == row.entry.automation?.id else {
                    throw .refused(reason: "\(Automation.fileName) keeps the id it has.")
                }
                steps.append(
                    .write(path: Automation.fileName, data: try Self.settingsFile(of: automation), executable: nil)
                )
            case .write(let path, let data, let executable):
                try Self.refuseFormEdit(of: path)
                steps.append(.write(path: path, data: data, executable: executable))
            case .delete(let path):
                try Self.refuseFormEdit(of: path)
                steps.append(.delete(path: path))
            }
        }
        return steps
    }

    /// Lets through only a path Allow covers: `automation.json` changes through the settings, where its `id` is kept.
    private static func refuseFormEdit(of path: String) throws(AutomationStoreError) {
        if let problem = Automation.scriptProblem(path) { throw .refused(reason: "\(path) \(problem)") }
        if path == Automation.fileName {
            throw .refused(reason: "\(Automation.fileName) changes only through the automation's fields.")
        }
    }

    private func apply(
        _ step: EditStep,
        in slug: String,
        to written: inout AutomationFolderContents
    ) throws(AutomationStoreError) {
        let folder = places.automation(slug)
        switch step {
        case .write(let path, let data, let asked):
            let executable = asked ?? written.isExecutable(path) ?? false
            // The temporary file stays out of the folder: another process's check would take it for a change.
            do throws(PersistenceError) {
                try JSONFile.write(
                    data,
                    to: folder.appending(path: path, directoryHint: .notDirectory),
                    permissions: executable ? Self.executableFile : Self.plainFile,
                    temporaryFolder: places.root
                )
            } catch {
                throw AutomationStoreError(error)
            }
            written.put(data, path: path, executable: executable)
        case .delete(let path):
            let target = folder.appending(path: path, directoryHint: .notDirectory)
            do {
                _ = try trash(target)
            } catch {
                throw .writeFailed(path: target.path(percentEncoded: false), reason: error.localizedDescription)
            }
            written.remove(path)
        }
    }

    /// Returns the file's bytes for `automation`, checked as if read from disk: a form can hold what a file can't.
    private static func settingsFile(of automation: Automation) throws(AutomationStoreError) -> Data {
        do {
            return try Automation.parse(automation.encoded()).encoded()
        } catch let error as AutomationFileError {
            throw .refused(reason: error.description)
        } catch {
            throw .refused(reason: "\(Automation.fileName) can't be written: \(error.localizedDescription)")
        }
    }

    // MARK: - Allow

    @discardableResult
    package func allow(_ slug: String, shown: String) throws(AutomationStoreError) -> AutomationEntry {
        let row = try existing(slug)
        if case .broken(let reason) = row.entry.status, !row.holdsPermission {
            throw .cannotAllow(reason: reason)
        }
        guard row.entry.hash == shown, let contents = row.contents else { throw .changedSince(slug: slug) }
        if !row.holdsPermission {
            try recordPermission(for: contents, in: slug)
        }
        return try existing(slug).entry
    }

    /// Writes the version `contents` as the one allowed for its `id`.
    private func recordPermission(
        for contents: AutomationFolderContents,
        in slug: String
    ) throws(AutomationStoreError) {
        guard let settings = contents.settings, let automation = try? Automation.parse(settings) else {
            throw .refused(reason: "\(Automation.fileName) can't be read.")
        }
        let parts: AutomationHashParts
        do throws(AutomationFolderRefusal) {
            parts = try contents.hashParts()
        } catch {
            throw .refused(reason: error.description)
        }
        let allowed = AutomationApprovals.Allowed(
            hash: Data(parts.approvalText.utf8).sha256Hex,
            slug: slug,
            files: parts.files.map { .init(path: $0.path, executable: $0.executable, digest: $0.digest) },
            runs: reader.runItems(of: automation, parts: parts, contents: contents)
        )
        do throws(PersistenceError) {
            try places.approvals.update { $0[automation.id] = allowed }
        } catch {
            throw AutomationStoreError(error)
        }
    }

    private func existing(_ slug: String) throws(AutomationStoreError) -> AutomationRow {
        guard let row = reader.row(slug) else { throw .noSuchFolder(slug: slug) }
        return row
    }

    // MARK: - The tick

    package func setEnabled(_ isEnabled: Bool, for id: UUID) throws(AutomationStoreError) {
        do throws(PersistenceError) {
            try places.ticks.update { $0.set(isEnabled, for: id, at: Date()) }
        } catch {
            throw AutomationStoreError(error)
        }
    }

    // MARK: - Files of the tree

    /// The most bytes a form opens of one file.
    private static let readableByteLimit = 8 << 20

    package func files(of slug: String) throws(AutomationStoreError) -> [AutomationFileRow] {
        _ = try existing(slug)
        var rows: [AutomationFileRow] = []
        Self.collectFiles(in: places.automation(slug), relative: "", into: &rows)
        return rows.filter { $0.path != Automation.fileName }.sorted { $0.path < $1.path }
    }

    /// A link is listed with the rest: it is what makes the row broken, and the user has to see it to delete it.
    private static func collectFiles(in folder: URL, relative: String, into rows: inout [AutomationFileRow]) {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        for name in names where name != ".DS_Store" {
            let path = relative.isEmpty ? name : "\(relative)/\(name)"
            let url = folder.appending(path: name, directoryHint: .notDirectory)
            var info = stat()
            guard lstat(url.path(percentEncoded: false), &info) == 0 else { continue }
            if info.st_mode & S_IFMT == S_IFDIR {
                collectFiles(in: url, relative: path, into: &rows)
            } else {
                rows.append(AutomationFileRow(path: path, isExecutable: info.st_mode & S_IXUSR != 0))
            }
        }
    }

    package func read(_ path: String, in slug: String) throws(AutomationStoreError) -> Data {
        let file = try plainPath(path, in: slug)
        let data = AutomationRequestFolder.readRegularFile(
            atPath: file.path(percentEncoded: false),
            limit: Self.readableByteLimit
        )
        guard let data else { throw .refused(reason: "\(path) can't be opened.") }
        return data
    }

    package func writeData(_ data: Data?, path: String, in slug: String) throws(AutomationStoreError) {
        guard path.hasPrefix("\(AutomationHashParts.dataFolder)/") else {
            throw .refused(reason: "\(path) isn't in \(AutomationHashParts.dataFolder)/.")
        }
        _ = try existing(slug)
        _ = try reader.dataFolder(of: slug)
        let file = try plainPath(path, in: slug)
        guard let data else {
            do {
                _ = try trash(file)
            } catch {
                throw .writeFailed(path: file.path(percentEncoded: false), reason: error.localizedDescription)
            }
            return
        }
        do throws(PersistenceError) {
            try JSONFile.write(data, to: file, permissions: Self.plainFile, temporaryFolder: places.root)
        } catch {
            throw AutomationStoreError(error)
        }
    }

    /// Returns the file `path` of a folder, refusing a path that leaves it or goes through a link.
    private func plainPath(_ path: String, in slug: String) throws(AutomationStoreError) -> URL {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.isEmpty, !path.hasPrefix("/"), !parts.contains(where: { ["", ".", ".."].contains($0) }) else {
            throw .refused(reason: "\(path) isn't a path inside the automation's folder.")
        }
        var current = places.automation(slug)
        for part in parts {
            current = current.appending(path: String(part), directoryHint: .notDirectory)
            var info = stat()
            guard lstat(current.path(percentEncoded: false), &info) == 0 else { break }
            guard info.st_mode & S_IFMT != S_IFLNK else { throw .refused(reason: "\(path) goes through a link.") }
        }
        return current
    }

    // MARK: - Deleting

    package func delete(_ slug: String) throws(AutomationStoreError) -> AutomationDeletion {
        let row = try existing(slug)
        let folder = places.automation(slug)
        do {
            let trashed = try trash(folder)
            return AutomationDeletion(slug: slug, name: row.entry.automation?.name ?? slug, trashed: trashed)
        } catch {
            throw .writeFailed(path: folder.path(percentEncoded: false), reason: error.localizedDescription)
        }
    }

    package func restore(_ deletion: AutomationDeletion) throws(AutomationStoreError) {
        let target = places.automation(deletion.slug)
        guard !FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) else {
            throw .refused(reason: "There is another automation in the folder \(deletion.slug) now.")
        }
        do {
            try FileManager.default.moveItem(at: deletion.trashed, to: target)
        } catch {
            throw .refused(reason: "The Trash no longer holds \(deletion.name).")
        }
    }
}
