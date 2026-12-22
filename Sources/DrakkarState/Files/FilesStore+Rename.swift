import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// One rename of a file or folder of a copy.
struct RenamePlan {
    let copy: URL
    /// Relative to the copy.
    let path: String
    /// Relative to the copy.
    let target: String
    let isFolder: Bool

    init(copy: URL, path: String, name: String, isFolder: Bool) {
        self.copy = copy
        self.path = path
        self.isFolder = isFolder
        let parent = (path as NSString).deletingLastPathComponent
        target = parent.isEmpty ? name : parent + "/" + name
    }

    var oldName: String { (path as NSString).lastPathComponent }
    var newName: String { (target as NSString).lastPathComponent }
    /// The absolute path it has now.
    var oldPath: String { copy.appending(path: path).path(percentEncoded: false) }
    var serverCopy: String { copy.path(percentEncoded: false) }
    var rename: FileRename {
        FileRename(oldPath: oldPath, newPath: copy.appending(path: target).path(percentEncoded: false))
    }
}

/// What a rename moved so far, for the servers and the tree.
struct RenameMoves: Sendable {
    /// One item that moved on disk.
    struct Item: Sendable {
        var rename: FileRename
        var oldPath: String
        var isFolder: Bool
    }

    /// A tab that moved with its file.
    struct Tab: Sendable {
        /// The absolute path of its file before the first move.
        let oldPath: String
        /// True when the tab reads its file again, which puts it on its new name's server by itself.
        var readsAgain: Bool
    }

    var items: [Item] = []
    var tabs: [UUID: Tab] = [:]
    /// Servers the moved tabs were closed on.
    var sessions: [any LanguageServerSession] = []
    /// The folders whose listing changed.
    var folders: Set<String> = []
}

/// Rename… and New file… of the tree.
///
/// A rename asks the language servers what else must change, moves the file, applies their edits and tells
/// them it moved. The file moves after they answered, so what the servers read was still in place, and their
/// edits go on by the new name. Everything up to the move can be taken back.
extension FilesStore {
    // MARK: - The form

    /// Opens Rename… on a file or folder of the shown copy.
    package func beginRename(_ path: String, isFolder: Bool) {
        show(
            FileNameForm(
                store: self,
                kind: isFolder ? .directory : .file,
                copy: copyPath,
                path: path,
                folder: (path as NSString).deletingLastPathComponent,
                wantsReferences: project?.windowApp?.settings.updateReferencesOnRename ?? true
            )
        )
    }

    /// Opens New file… on a folder of the shown copy (`""` for the root); the folder opens once the file is made.
    package func beginNewFile(in folder: String) {
        show(
            FileNameForm(store: self, kind: .new, copy: copyPath, path: "", folder: folder, wantsReferences: false)
        )
    }

    private func show(_ form: FileNameForm) {
        if let shown = fileNameForm { cancel(shown) }
        form.names = listedNames(in: form.folder, of: form.copy)
        if form.offersReferences, !languages.serversAllowed {
            form.referencesUnavailable = FileLanguageServers.serversNotStarted
        }
        fileNameForm = form
        form.reading = Task { [weak self] in
            await self?.readNames(of: form)
            await self?.readReferenceSupport(of: form)
        }
    }

    /// What a folder of a copy holds as far as the tree knows, before the disk is read.
    private func listedNames(in folder: String, of copy: URL) -> FolderNames {
        var names = FolderNames()
        guard let listing = listings[copy] else { return names }
        if case .entries(let entries)? = listing.contents[folder] { names = FolderNames(entries) }
        let prefix = folder.isEmpty ? "" : folder + "/"
        for file in listing.files where file.hasPrefix(prefix) {
            let rest = file.dropFirst(prefix.count)
            guard let name = rest.split(separator: "/").first else { continue }
            names.add(String(name), isFolder: rest.contains("/"))
        }
        return names
    }

    /// Reads what the form's folder holds from the disk; a folder that cannot be read leaves what the tree knows.
    private func readNames(of form: FileNameForm) async {
        let folder =
            form.folder.isEmpty ? form.copy : form.copy.appending(path: form.folder, directoryHint: .isDirectory)
        guard let entries = try? await filesServices.files.entries(of: folder), fileNameForm === form else { return }
        form.names = FolderNames(entries)
    }

    private func readReferenceSupport(of form: FileNameForm) async {
        guard form.offersReferences else { return }
        let plan = RenamePlan(form)
        guard case .unavailable(let reason) = await languages.referenceServers(of: plan) else { return }
        // Re-check after await: the form may be gone.
        if fileNameForm === form { form.referencesUnavailable = reason }
    }

    func rememberUpdatesReferences(_ on: Bool) {
        guard let project, var updated = project.windowApp?.settings else { return }
        updated.updateReferencesOnRename = on
        project.settingsApp?.saveSoon(updated)
    }

    func apply(_ form: FileNameForm) async {
        guard fileNameForm === form, form.canApply else { return }
        form.diskProblem = nil
        form.stage = .waiting
        let work = Task { [weak self] in
            guard let self else { return }
            switch form.kind {
            case .file, .directory: await self.renameItem(of: form)
            case .new: await self.createFile(of: form)
            }
        }
        form.work = work
        await work.value
    }

    func cancel(_ form: FileNameForm) {
        guard fileNameForm === form, form.stage != .applying else { return }
        form.reading?.cancel()
        form.work?.cancel()
        form.stage = .typing
        form.showsUpdatingReferences = false
        fileNameForm = nil
    }

    private func closeForm(_ form: FileNameForm) {
        form.showsUpdatingReferences = false
        if fileNameForm === form { fileNameForm = nil }
    }

    /// Takes the name that turned out to be taken, or that the disk refused, back to the user.
    private func refuse(_ form: FileNameForm, problem: FileNameProblem? = nil) {
        form.diskProblem = problem
        form.showsUpdatingReferences = false
        form.stage = .typing
    }

    // MARK: - Rename

    private func renameItem(of form: FileNameForm) async {
        await readNames(of: form)
        // Re-check after await: Esc, or a name taken meanwhile.
        guard !Task.isCancelled, fileNameForm === form else { return }
        guard form.check.isValid else { return refuse(form) }
        let plan = RenamePlan(form)
        var asked: [AskedServer] = []
        if form.updatesReferences, case .servers(let servers) = await languages.referenceServers(of: plan) {
            // Re-check after await: Esc asks nobody.
            guard !Task.isCancelled, fileNameForm === form else { return }
            asked = await languages.ask(servers, about: plan, form: form)
        }
        // Re-check after await: Esc leaves the file as it was.
        guard !Task.isCancelled, fileNameForm === form else { return }
        form.stage = .applying
        do {
            try await carryOut(plan, asked: asked) { [weak self] in self?.closeForm(form) }
        } catch {
            refuse(form, problem: Self.refusal("Could not rename", name: plan.oldName, error))
        }
    }

    /// Renames a file or folder of the shown copy without asking about references; open tabs follow it.
    package func rename(_ path: String, to name: String) async {
        let name = name.trimmingCharacters(in: .whitespaces)
        let old = (path as NSString).lastPathComponent
        guard !name.isEmpty, name != old, !name.contains("/") else { return }
        let copy = copyPath
        do {
            let plan = RenamePlan(copy: copy, path: path, name: name, isFolder: try await isFolder(path, in: copy))
            try await carryOut(plan, asked: []) {}
        } catch {
            fail("Could not rename \(old)", error)
        }
    }

    /// Everything after the servers' answers: the move, their edits, the tabs and what the servers are told.
    ///
    /// - Parameters:
    ///   - plan: The rename.
    ///   - asked: The servers asked about it, none when the user did not want them asked.
    ///   - moved: Runs once the file moved, when nothing can be refused any more.
    /// - Throws: Why the file did not move; nothing changed then.
    private func carryOut(_ plan: RenamePlan, asked: [AskedServer], moved: () -> Void) async throws {
        let running = await languages.runningSessions(of: plan)
        // Re-check after await: Revoke takes the servers' answers back with them.
        let counted = languages.serversAllowed ? asked : []
        // Links are resolved before anything moves: afterwards the old paths no longer lead anywhere.
        let edits = counted.compactMap { server in server.edit.map { prepared($0, of: plan) } }
        var moves = RenameMoves()
        try await moveItem(plan.path, to: plan.target, isFolder: plan.isFolder, in: plan.copy, moves: &moves)
        moved()
        var updates = ReferenceUpdates(notes: counted.compactMap(\.note))
        await applyEdits(edits, of: plan, moves: &moves, updates: &updates)
        await languages.followRenames(moves)
        await languages.tellServers(running + counted.compactMap(\.session) + moves.sessions, about: moves)
        if let outcome = updates.outcome(of: plan) { project?.notice = .fileRename(outcome) }
        await refresh(plan.copy, change: .folders(moves.folders))
    }

    /// Moves a file or folder on disk with the tabs and open folders under it.
    ///
    /// It goes in the disk queue of every tab under it: a save or disk check of the old path while the file moves
    /// would bring the old file back or report it deleted. One that comes meanwhile, as an autosave, waits and
    /// finds the new path, or the old one when the disk refused.
    func moveItem(
        _ path: String,
        to target: String,
        isFolder: Bool,
        in copy: URL,
        moves: inout RenameMoves
    ) async throws {
        let earlier = moves
        let outcome: Result<RenameMoves, any Error> = await serialized(tabs(under: path, in: copy)) { [self] in
            var moves = earlier
            do {
                try await moveNow(path, to: target, isFolder: isFolder, in: copy, moves: &moves)
                return .success(moves)
            } catch {
                return .failure(error)
            }
        }
        moves = try outcome.get()
    }

    private func tabs(under path: String, in copy: URL) -> [EditorDocument] {
        tabs.filter { $0.copy == copy && PathKey.isWithin($0.path, path) }
    }

    /// Does the move of ``moveItem(_:to:isFolder:in:moves:)``: the servers forget the old paths first; when the disk
    /// refuses, they hear of them again.
    private func moveNow(
        _ path: String,
        to target: String,
        isFolder: Bool,
        in copy: URL,
        moves: inout RenameMoves
    ) async throws {
        let moving = tabs(under: path, in: copy)
        for document in moving { document.languageServer.syncTask?.cancel() }
        let closed = await languages.closeOnServers(moving, moves: &moves)
        let source = copy.appending(path: path)
        let destination = copy.appending(path: target)
        do {
            try await filesServices.files.move(source, to: destination)
        } catch {
            await languages.openOnServers(closed)
            throw error
        }
        // Re-check after await: tabs may have changed while the file moved.
        for document in tabs(under: path, in: copy) {
            let oldPath = FileLanguageServers.serverPath(of: document)
            let old = document.readsAs
            document.path = target + document.path.dropFirst(path.count)
            let language = SyntaxLanguage.forPath(document.path)
            if document.language != language { document.language = language }
            let readsAgain = renamed(document, from: old)
            let earlier = moves.tabs[document.id]
            moves.tabs[document.id] = RenameMoves.Tab(
                oldPath: earlier?.oldPath ?? oldPath,
                readsAgain: readsAgain || earlier?.readsAgain == true
            )
        }
        if var open = expanded[copy], open.remove(path) != nil {
            open.insert(target)
            expanded[copy] = open
        }
        let oldPath = source.path(percentEncoded: false)
        let rename = FileRename(oldPath: oldPath, newPath: destination.path(percentEncoded: false))
        moves.items.append(RenameMoves.Item(rename: rename, oldPath: oldPath, isFolder: isFolder))
        moves.folders.formUnion([(path as NSString).deletingLastPathComponent, target])
    }

    func isFolder(_ path: String, in copy: URL) async throws -> Bool {
        let parent = (path as NSString).deletingLastPathComponent
        let folder = parent.isEmpty ? copy : copy.appending(path: parent, directoryHint: .isDirectory)
        let entries = try await filesServices.files.entries(of: folder)
        let name = (path as NSString).lastPathComponent
        return entries.first { $0.name == name }?.isFolder ?? false
    }

    // MARK: - New file

    /// Creates the file typed in the form and opens it; `a/b.py` makes the folder too.
    private func createFile(of form: FileNameForm) async {
        await readNames(of: form)
        // Re-check after await: Esc, or a name taken meanwhile.
        guard !Task.isCancelled, fileNameForm === form else { return }
        guard form.check.isValid else { return refuse(form) }
        form.stage = .applying
        let copy = form.copy
        let path = form.targetPath
        do {
            try await filesServices.files.createFile(copy.appending(path: path))
        } catch {
            return refuse(form, problem: Self.refusal("Could not create", name: form.typedName, error))
        }
        closeForm(form)
        if !form.folder.isEmpty { expanded[copy, default: []].insert(form.folder) }
        await refresh(copy, change: .folders(Set([form.folder] + Self.parents(of: path))))
        open(path, in: copy)
    }

    private static func refusal(_ words: String, name: String, _ error: any Error) -> FileNameProblem {
        FileNameProblem(parts: [.words(words + " "), .name(name), .words(": " + describe(error))])
    }
}

extension RenamePlan {
    init(_ form: FileNameForm) {
        self.init(
            copy: form.copy,
            path: form.path,
            name: form.typedName,
            isFolder: form.kind == .directory
        )
    }
}
