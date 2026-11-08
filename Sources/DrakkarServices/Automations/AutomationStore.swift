import DrakkarCore
import DrakkarModel
import Foundation

/// Finds automations and says whether each may run, for the app and the background program alike.
package protocol AutomationCatalog: Sendable {
    /// Reads every folder under `automations/` with its status, in byte order of the folders' names.
    func list() async -> [AutomationEntry]

    /// Checks one automation right before a step of its run: `Run first`, the agent, `Run after`, a resume.
    ///
    /// Reads the whole folder again. A caller holding on to the run's first `hash` can also tell a form edit made
    /// during the run, which stays allowed.
    ///
    /// - Parameters:
    ///   - id: The automation the run belongs to.
    ///   - slug: The folder the run started in: a rename or a removal during the run refuses the step.
    /// - Returns: Whether the step goes, and if not, why.
    func check(_ id: UUID, inFolder slug: String) async -> AutomationCheck

    /// Returns the automation's `data/`, creating it when needed.
    ///
    /// - Parameter slug: The automation's folder.
    /// - Returns: The folder that scripts and the agent write to.
    /// - Throws: `AutomationStoreError` when there is no such folder or `data` is not a plain folder.
    func dataFolder(of slug: String) async throws(AutomationStoreError) -> URL

    /// Streams a value whenever something under `automations/` changes that could change a status.
    ///
    /// Writes under `data/` are left out: scripts and agents write there all the time. Watching stops when the
    /// iteration ends.
    func changes() -> AsyncStream<Void>
}

/// What only the app does to automations.
package protocol AutomationStore: AutomationCatalog {
    /// Creates an automation from the form, allowed at once and unticked.
    ///
    /// - Parameters:
    ///   - automation: Its settings.
    ///   - prompt: The text of `PROMPT.md`.
    /// - Returns: The new row.
    /// - Throws: `AutomationStoreError`.
    @discardableResult
    func create(_ automation: Automation, prompt: String) async throws(AutomationStoreError) -> AutomationEntry

    /// Creates an automation an agent asked for: unticked, and nothing allowed, so it waits for the user's Allow.
    ///
    /// - Parameters:
    ///   - automation: Its settings.
    ///   - prompt: The text of `PROMPT.md`.
    /// - Returns: The new row.
    /// - Throws: `AutomationStoreError`.
    @discardableResult
    func propose(_ automation: Automation, prompt: String) async throws(AutomationStoreError) -> AutomationEntry

    /// Saves a form's change to a folder.
    ///
    /// The permission stays only when there was one and the folder on disk was what the form showed; otherwise
    /// the change is written and the automation waits for Allow. What gets allowed is worked out from what the
    /// form wrote, never read back, so a file changed from outside at any moment of this call keeps it waiting.
    ///
    /// - Parameters:
    ///   - slug: The automation's folder.
    ///   - shown: ``AutomationEntry/hash`` of the row the form showed.
    ///   - edits: The changes, in order.
    /// - Returns: The row after the change.
    /// - Throws: `AutomationStoreError`. On a failure midway the files already written stay, and it waits for Allow.
    @discardableResult
    func edit(_ slug: String, shown: String?, edits: [AutomationFolderEdit]) async throws(AutomationStoreError)
        -> AutomationEntry

    /// Allows the version the user was shown, if it is still the one on disk.
    ///
    /// - Parameters:
    ///   - slug: The automation's folder.
    ///   - shown: ``AutomationAllowRequest/hash`` of what the user saw.
    /// - Returns: The row after Allow.
    /// - Throws: `AutomationStoreError.changedSince` when the folder is no longer what was shown,
    ///   `.cannotAllow` when Allow would not make it run.
    @discardableResult
    func allow(_ slug: String, shown: String) async throws(AutomationStoreError) -> AutomationEntry

    /// Sets the tick of an automation in the list.
    ///
    /// - Parameters:
    ///   - isEnabled: Whether the schedule runs it.
    ///   - id: The automation.
    /// - Throws: `AutomationStoreError.writeFailed`.
    func setEnabled(_ isEnabled: Bool, for id: UUID) async throws(AutomationStoreError)

    /// Lists what the tree shows of a folder: every file, `data/` included, but `automation.json`.
    ///
    /// - Parameter slug: The automation's folder.
    /// - Returns: The files, by path.
    /// - Throws: `AutomationStoreError.noSuchFolder`.
    func files(of slug: String) async throws(AutomationStoreError) -> [AutomationFileRow]

    /// Reads one file of a folder, following no link.
    ///
    /// - Parameters:
    ///   - path: Its path in the folder.
    ///   - slug: The automation's folder.
    /// - Returns: Its bytes.
    /// - Throws: `AutomationStoreError.refused` for a path out of the folder, a link, or a file too big to open.
    func read(_ path: String, in slug: String) async throws(AutomationStoreError) -> Data

    /// Changes a file of `data/`, which needs no Allow.
    ///
    /// - Parameters:
    ///   - data: The new bytes; `nil` moves the file to the Trash.
    ///   - path: Its path in the folder, starting with `data/`.
    ///   - slug: The automation's folder.
    /// - Throws: `AutomationStoreError`.
    func writeData(_ data: Data?, path: String, in slug: String) async throws(AutomationStoreError)

    /// Moves an automation's folder to the Trash.
    ///
    /// Its permission and tick stay, so an Undo brings back what it was; a row that is gone counts for neither.
    ///
    /// - Parameter slug: The automation's folder.
    /// - Returns: What ``restore(_:)`` takes.
    /// - Throws: `AutomationStoreError`.
    func delete(_ slug: String) async throws(AutomationStoreError) -> AutomationDeletion

    /// Brings back a deleted automation under the folder name it had.
    ///
    /// - Parameter deletion: What ``delete(_:)`` returned.
    /// - Throws: `AutomationStoreError.refused` when the name is taken or the Trash no longer holds it.
    func restore(_ deletion: AutomationDeletion) async throws(AutomationStoreError)
}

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
