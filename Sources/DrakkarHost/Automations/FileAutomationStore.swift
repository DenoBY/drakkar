import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// ``AutomationStore`` on the folders in the host's data folder.
///
/// It writes the folders, `automation-enabled.json`, `automation-approvals.json` and what agents ask for, and never
/// `automation-schedule.json`, which belongs to the scheduler.
actor FileAutomationStore: AutomationStore {
    private static let plainFile: mode_t = 0o644
    private static let executableFile: mode_t = 0o755
    /// The most bytes a form opens of one file.
    private static let readableByteLimit = 8 << 20

    let places: AutomationPlaces
    let reader: AutomationFolderReader
    private let watcher: (any FolderWatcher)?
    let trash: AutomationTrash
    private let fold: @Sendable (String) -> String
    let now: @Sendable () -> Date

    /// Creates a store; nothing is read until asked.
    ///
    /// - Parameters:
    ///   - places: Where the automations are.
    ///   - loading: What the agents run by themselves as they load a skill's text.
    ///   - hashing: The machine's SHA-256.
    ///   - watcher: Watches `automations/` for changes, `nil` on a machine that cannot.
    ///   - fold: A name lowercased and folded to Latin as far as the machine can, for a new folder's name.
    ///   - trash: Moves a deleted file to where the machine keeps what was deleted.
    ///   - now: The current moment.
    init(
        places: AutomationPlaces,
        loading: any FlowLoadCommands,
        hashing: @escaping SHA256Source,
        watcher: (any FolderWatcher)?,
        fold: @escaping @Sendable (String) -> String,
        trash: @escaping AutomationTrash,
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.places = places
        reader = AutomationFolderReader(places: places, loading: loading, hashing: hashing)
        self.watcher = watcher
        self.trash = trash
        self.fold = fold
        self.now = now
    }

    func list() -> [AutomationEntry] {
        reader.rows().map(\.entry)
    }

    func check(_ id: UUID, inFolder slug: String) -> AutomationCheck {
        reader.check(id, inFolder: slug)
    }

    func dataFolder(of slug: String) throws(AutomationStoreError) -> URL {
        try reader.dataFolder(of: slug)
    }

    nonisolated func changes() -> AsyncStream<Void> {
        reader.changes(watcher: watcher)
    }

    // MARK: - Creating and editing

    @discardableResult
    func create(_ automation: Automation, prompt: String) throws(AutomationStoreError) -> AutomationEntry {
        let new = try newFolder(of: automation, prompt: prompt)
        try moveIn(new)
        try recordPermission(for: new.written, in: new.slug)
        return try existing(new.slug).entry
    }

    struct NewFolder {
        var slug: String
        var staging: URL
        var written: AutomationFolderContents
        var hash: String
    }

    func newFolder(of automation: Automation, prompt: String, files: [AutomationFolderEdit] = [])
        throws(AutomationStoreError) -> NewFolder
    {
        if let same = reader.rows().first(where: { $0.entry.automation?.id == automation.id }) {
            throw .refused(reason: "The automation in \(same.entry.slug) already has this id.")
        }
        let settings = try Self.settingsFile(of: automation)
        let promptData = Data(prompt.utf8)
        let taken = Set(reader.folderNames().map { $0.lowercased() })
        let slug = FlowSlug.make(fromFolded: fold(automation.name), taken: taken, fallback: "automation", reserved: [])
        // Built aside and moved in whole: nobody sees half a folder.
        let staging = places.root.appending(path: ".creating-\(UUID().uuidString)", directoryHint: .isDirectory)
        var written = AutomationFolderContents()
        var steps: [EditStep] = [
            .write(path: Automation.fileName, data: settings, executable: nil),
            .write(path: AutomationFolderReader.promptFile, data: promptData, executable: nil),
        ]
        steps += try plan(files, of: automation.id)
        do throws(AutomationStoreError) {
            for step in steps { try apply(step, in: staging, to: &written) }
            return NewFolder(slug: slug, staging: staging, written: written, hash: try Self.hash(of: written))
        } catch {
            try? FileManager.default.removeItem(at: staging)
            throw error
        }
    }

    func moveIn(_ new: NewFolder) throws(AutomationStoreError) {
        let target = places.automation(new.slug)
        do {
            try FileManager.default.moveItem(at: new.staging, to: target)
        } catch {
            try? FileManager.default.removeItem(at: new.staging)
            throw .writeFailed(path: target.path(percentEncoded: false), reason: ErrorText.of(error))
        }
    }

    private static func hash(of contents: AutomationFolderContents) throws(AutomationStoreError) -> String {
        do throws(AutomationFolderRefusal) {
            return SHA256Digest.hex(of: Data(try contents.hashParts().approvalText.utf8))
        } catch {
            throw .refused(reason: ErrorText.of(error))
        }
    }

    @discardableResult
    func edit(_ slug: String, shown: String?, edits: [AutomationFolderEdit]) throws(AutomationStoreError)
        -> AutomationEntry
    {
        let row = try existing(slug)
        guard var written = row.contents, row.entry.hash != nil else {
            guard case .broken(let reason) = row.entry.status else { throw .noSuchFolder(slug: slug) }
            throw .refused(reason: reason)
        }
        let keepsPermission = row.holdsPermission && row.entry.hash == shown
        // Everything is checked before the first file is written.
        let steps = try plan(edits, of: row.entry.automation?.id)
        try followEdit(of: row, to: written.taking(steps))
        for step in steps {
            try apply(step, in: places.automation(slug), to: &written)
        }
        if keepsPermission {
            try recordPermission(for: written, in: slug)
        }
        let edited = try existing(slug).entry
        // The user's own edit may have made what an agent asked for.
        if edited.asked == nil, let id = edited.automation?.id, requests.read()[id]?.change.isAddition == false {
            try drop(id)
        }
        return edited
    }

    func hash(of contents: AutomationFolderContents, after edits: [AutomationFolderEdit], in row: AutomationRow)
        throws(AutomationStoreError) -> String
    {
        try Self.hash(of: contents.taking(try plan(edits, of: row.entry.automation?.id)))
    }

    private func followEdit(of row: AutomationRow, to contents: AutomationFolderContents) throws(AutomationStoreError) {
        guard let id = row.entry.automation?.id, let old = row.entry.hash, var request = requests.read()[id],
            request.change.kind == .add(hash: old)
        else { return }
        request.change.kind = .add(hash: try Self.hash(of: contents))
        let followed = request
        try change { $0.put(followed) }
    }

    enum EditStep {
        case write(path: String, data: Data, executable: Bool?)
        case delete(path: String)
    }

    private func plan(_ edits: [AutomationFolderEdit], of id: UUID?) throws(AutomationStoreError) -> [EditStep] {
        var steps: [EditStep] = []
        for edit in edits {
            switch edit {
            case .settings(let automation):
                guard automation.id == id else {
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
        if Automation.isSettingsFile(path) {
            throw .refused(reason: "\(Automation.fileName) changes only through the automation's fields.")
        }
    }

    private func apply(
        _ step: EditStep,
        in folder: URL,
        to written: inout AutomationFolderContents
    ) throws(AutomationStoreError) {
        switch step {
        case .write(let path, let data, let asked):
            let executable = asked ?? written.isExecutable(path) ?? false
            // The temporary file stays out of the folder: another process's check would take it for a change.
            try AutomationDisk.write(
                data,
                to: folder.appending(path: path, directoryHint: .notDirectory),
                mode: executable ? Self.executableFile : Self.plainFile,
                temporaryFolder: places.root
            )
        case .delete(let path):
            let target = folder.appending(path: path, directoryHint: .notDirectory)
            do {
                _ = try trash(target)
            } catch {
                throw .writeFailed(path: target.path(percentEncoded: false), reason: ErrorText.of(error))
            }
        }
        written.take(step)
    }

    /// Returns the file's bytes for `automation`, checked as if read from disk: a form can hold what a file can't.
    private static func settingsFile(of automation: Automation) throws(AutomationStoreError) -> Data {
        do {
            return try Automation.parse(automation.encoded()).encoded()
        } catch let error as AutomationFileError {
            throw .refused(reason: ErrorText.of(error))
        } catch {
            throw .refused(reason: "\(Automation.fileName) can't be written: \(ErrorText.of(error))")
        }
    }

    // MARK: - Allow

    @discardableResult
    func allow(_ slug: String, shown: String) throws(AutomationStoreError) -> AutomationEntry {
        let row = try existing(slug)
        if case .broken(let reason) = row.entry.status, !row.holdsPermission {
            throw .cannotAllow(reason: reason)
        }
        guard row.entry.hash == shown, let contents = row.contents else { throw .changedSince(slug: slug) }
        if !row.holdsPermission {
            try recordPermission(for: contents, in: slug)
        }
        if let id = row.entry.automation?.id, requests.read()[id]?.change.isAddition == true { try drop(id) }
        return try existing(slug).entry
    }

    /// Writes the version `contents` as the one allowed for its `id`.
    func recordPermission(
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
            throw .refused(reason: ErrorText.of(error))
        }
        let allowed = AutomationApprovals.Allowed(
            hash: SHA256Digest.hex(of: Data(parts.approvalText.utf8)),
            slug: slug,
            files: parts.files.map { .init(path: $0.path, executable: $0.executable, digest: $0.digest) },
            runs: reader.runItems(of: automation, parts: parts, contents: contents)
        )
        try places.approvals.update { $0[automation.id] = allowed }
    }

    func existing(_ slug: String) throws(AutomationStoreError) -> AutomationRow {
        guard let row = reader.row(slug) else { throw .noSuchFolder(slug: slug) }
        return row
    }

    // MARK: - The tick

    func setEnabled(_ isEnabled: Bool, for id: UUID) throws(AutomationStoreError) {
        let moment = now()
        try places.ticks.update { $0.set(isEnabled, for: id, at: moment) }
    }

    // MARK: - Files of the tree

    func files(of slug: String) throws(AutomationStoreError) -> [AutomationFileRow] {
        _ = try existing(slug)
        var rows: [AutomationFileRow] = []
        Self.collectFiles(in: places.automation(slug), relative: "", into: &rows)
        return rows.filter { $0.path != Automation.fileName }.sorted { $0.path < $1.path }
    }

    /// A link is listed with the rest: it is what makes the row broken, and the user has to see it to delete it.
    private static func collectFiles(in folder: URL, relative: String, into rows: inout [AutomationFileRow]) {
        for name in AutomationDisk.names(in: folder) where name != ".DS_Store" {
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

    func read(_ path: String, in slug: String) throws(AutomationStoreError) -> Data {
        let file = try plainPath(path, in: slug)
        let data = AutomationDisk.readRegularFile(
            atPath: file.path(percentEncoded: false),
            limit: Self.readableByteLimit
        )
        guard let data else { throw .refused(reason: "\(path) can't be opened.") }
        return data
    }

    func writeData(_ data: Data?, path: String, in slug: String) throws(AutomationStoreError) {
        guard PathKey.isStrictlyInside(path, AutomationHashParts.dataFolder) else {
            throw .refused(reason: "\(path) isn't in \(AutomationHashParts.dataFolder)/.")
        }
        _ = try existing(slug)
        _ = try reader.dataFolder(of: slug)
        let file = try plainPath(path, in: slug)
        guard let data else {
            do {
                _ = try trash(file)
            } catch {
                throw .writeFailed(path: file.path(percentEncoded: false), reason: ErrorText.of(error))
            }
            return
        }
        try AutomationDisk.write(data, to: file, mode: Self.plainFile, temporaryFolder: places.root)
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

    func delete(_ slug: String) throws(AutomationStoreError) -> AutomationDeletion {
        let row = try existing(slug)
        let folder = places.automation(slug)
        let request = row.entry.automation.flatMap { requests.read()[$0.id] }
        let trashed: URL
        do {
            trashed = try trash(folder)
        } catch {
            throw .writeFailed(path: folder.path(percentEncoded: false), reason: ErrorText.of(error))
        }
        if let request { try? drop(request.change.automation) }
        return AutomationDeletion(
            slug: slug,
            name: row.entry.automation?.name ?? slug,
            trashed: trashed,
            request: request
        )
    }

    func restore(_ deletion: AutomationDeletion) throws(AutomationStoreError) {
        let target = places.automation(deletion.slug)
        guard !FileManager.default.fileExists(atPath: target.path(percentEncoded: false)) else {
            throw .refused(reason: "There is another automation in the folder \(deletion.slug) now.")
        }
        do {
            try FileManager.default.moveItem(at: deletion.trashed, to: target)
        } catch {
            throw .refused(reason: "The Trash no longer holds \(deletion.name).")
        }
        if let request = deletion.request { try change { $0.put(request) } }
    }
}

extension AutomationFolderContents {
    mutating func take(_ step: FileAutomationStore.EditStep) {
        switch step {
        case .write(let path, let data, let executable):
            put(data, path: path, executable: executable ?? isExecutable(path) ?? false)
        case .delete(let path): remove(path)
        }
    }

    func taking(_ steps: [FileAutomationStore.EditStep]) -> AutomationFolderContents {
        var taken = self
        for step in steps { taken.take(step) }
        return taken
    }
}
