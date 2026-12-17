import DrakkarCore
import DrakkarModel
import DrakkarServices
import Foundation

/// A server's edit with its paths found in the copy, ready to apply in order.
struct PreparedEdit {
    /// A file the server wants moved, by paths in the copy.
    struct Rename {
        var from: String
        var to: String
        var overwrite: Bool
        var ignoreIfExists: Bool

        /// True when one holds the other, in any case as the Mac's disk goes: neither can replace the other.
        var overlaps: Bool {
            let source = from.lowercased()
            let target = to.lowercased()
            return PathKey.isStrictlyInside(source, target) || PathKey.isStrictlyInside(target, source)
        }
    }

    /// One step of the edit.
    enum Step {
        case text(path: String, edits: [LSPTextEdit])
        case rename(Rename)
        /// A step that is not applied, the file it is about and why.
        case refused(file: String, reason: String)
    }

    var steps: [Step]
    var askedAt: Date
    var sent: [UUID: String]
    var encoding: PositionEncoding
}

/// What the steps of one server's edit left for its later steps.
struct EditProgress {
    /// The text the server knows of each tab, its own earlier steps counted.
    var known: [UUID: String]
    /// The closed files its earlier steps wrote: their dates say nothing about anyone else's change.
    var written = Set<String>()
}

/// What became of a rename's references.
struct ReferenceUpdates {
    /// A file a server's edit could not reach.
    struct Failure {
        var file: String
        var reason: String
    }

    /// The failures named at most: a server that touches hundreds of files must not fill the window.
    static let shownFailures = 5

    var references = 0
    var files = Set<String>()
    var failures: [Failure] = []
    /// Why a server had no part in it, a line each.
    var notes: [String]

    mutating func applied(_ edits: Int, in file: String) {
        references += edits
        files.insert(file)
    }

    mutating func failed(_ file: String, _ reason: String) {
        guard !failures.contains(where: { $0.file == file }) else { return }
        failures.append(Failure(file: file, reason: reason))
    }

    /// What to tell the user; `nil` when there is nothing to tell.
    func outcome(of plan: RenamePlan) -> FileRenameOutcome? {
        let text = "\(plan.oldName) → \(plan.newName)"
        let notUpdated = "Renamed \(plan.oldName), references not updated"
        let refs = plural(references, "reference", "references")
        let updated = "Updated \(refs) in \(plural(files.count, "file", "files"))"
        let note = notes.isEmpty ? nil : notes.joined(separator: "\n")
        if !failures.isEmpty {
            let failed = plural(failures.count, "file", "files") + " failed"
            let title = references > 0 ? "\(updated), \(failed)" : notUpdated
            return FileRenameOutcome(tone: .error, title: title, text: text, note: note, alert: alert)
        }
        if !notes.isEmpty {
            return FileRenameOutcome(
                tone: .waiting,
                title: references > 0 ? updated : notUpdated,
                text: text,
                note: note
            )
        }
        return references > 0 ? FileRenameOutcome(tone: .done, title: updated, text: text) : nil
    }

    /// The failures as red lines: `tests/test_conn.py: changed on disk`; when nothing went through, one that
    /// says so comes first.
    private var alert: String {
        var lines = failures.prefix(Self.shownFailures).map { "\($0.file): \($0.reason)" }
        if failures.count > Self.shownFailures { lines.append("and \(failures.count - Self.shownFailures) more") }
        guard references == 0 else { return lines.joined(separator: "\n") }
        if failures.count == 1, let only = failures.first {
            return "Could not apply the edits: \(only.file) \(only.reason)"
        }
        return (["Could not apply the edits:"] + lines).joined(separator: "\n")
    }
}

/// Why a rename's edit did not reach a file, after its name.
private enum EditRefusal {
    static let changedOnDisk = "changed on disk"
    static let changedInTab = "changed in its tab"
    static let inConflict = "has a conflict to resolve"
    static let notText = "could not be read"
    static let notOnDisk = "is not on disk"
    static let outside = "is outside this copy"
    static let doesNotFit = "does not match the server's edits"
    static let taken = "already exists"
}

/// The edits of a rename's references: their paths found in the copy, applied to tabs and files.
extension FilesStore {
    // MARK: - Preparing the edits

    /// Finds the paths of a server's edit in the copy, new names in place of the renamed ones.
    ///
    /// A path counts by where its links lead, so a link out of the copy, such as a copy's `.claude`, is refused.
    func prepared(_ answer: ReferenceEdit, of plan: RenamePlan) -> PreparedEdit {
        // Its folder goes by where links lead, itself by its name: a link that is renamed stays a link to the same
        // file, whose edits stay that file's. A folder at the copy's root is no place inside the copy.
        let folder = (plan.oldPath as NSString).deletingLastPathComponent
        let parent = locate(URL(filePath: normalized(folder)))
        let old = parent.map { PathKey.joined($0.path, plan.oldName) } ?? plan.path
        let place = { [self] (uri: DocumentURI) -> String? in
            guard let path = uri.path else { return nil }
            let found = locate(URL(filePath: normalized(path)))
            guard let found, found.copy == plan.copy else { return nil }
            guard let inner = PathKey.relative(found.path, to: old) else { return found.path }
            return inner.isEmpty ? plan.target : plan.target + "/" + inner
        }
        let steps = answer.edit.changes.map { change -> PreparedEdit.Step in
            switch change {
            case .text(let uri, let edits):
                guard let path = place(uri) else {
                    return .refused(file: Self.shownName(of: uri, in: plan.copy), reason: EditRefusal.outside)
                }
                return .text(path: path, edits: edits)
            case .rename(let rename, let overwrite, let ignoreIfExists):
                guard let from = place(rename.oldUri) else {
                    return .refused(file: Self.shownName(of: rename.oldUri, in: plan.copy), reason: EditRefusal.outside)
                }
                guard let to = place(rename.newUri) else {
                    return .refused(file: Self.shownName(of: rename.newUri, in: plan.copy), reason: EditRefusal.outside)
                }
                return .rename(
                    PreparedEdit.Rename(from: from, to: to, overwrite: overwrite, ignoreIfExists: ignoreIfExists)
                )
            case .unsupported(let kind, let uri):
                let file = uri.map { Self.shownName(of: $0, in: plan.copy) } ?? "A file"
                let reason =
                    kind == "edit" ? "has edits that could not be read" : "needs a \(kind), which is not supported"
                return .refused(file: file, reason: reason)
            }
        }
        return PreparedEdit(steps: steps, askedAt: answer.askedAt, sent: answer.sent, encoding: answer.encoding)
    }

    /// A URI's path relative to the copy where it reads so, for the words of a notice.
    private static func shownName(of uri: DocumentURI, in copy: URL) -> String {
        guard let path = uri.path else { return uri.rawValue }
        guard let inner = PathKey.relative(path, to: copy.path(percentEncoded: false)), !inner.isEmpty else {
            return path
        }
        return inner
    }

    // MARK: - Applying the edits

    /// Applies the servers' edits in order, each server's steps as it listed them.
    func applyEdits(
        _ edits: [PreparedEdit],
        of plan: RenamePlan,
        moves: inout RenameMoves,
        updates: inout ReferenceUpdates
    ) async {
        for edit in edits {
            var progress = EditProgress(known: edit.sent)
            for step in edit.steps {
                switch step {
                case .refused(let file, let reason):
                    updates.failed(file, reason)
                case .text(let path, let changes):
                    let refusal = await applyText(changes, to: path, of: edit, in: plan.copy, progress: &progress)
                    if let refusal { updates.failed(path, refusal) } else { updates.applied(changes.count, in: path) }
                case .rename(let rename):
                    let refusal = await applyRename(rename, in: plan.copy, moves: &moves)
                    if let refusal { updates.failed(refusal.file, refusal.reason) }
                }
            }
        }
    }

    /// Applies one document's replacements.
    ///
    /// - Returns: Why nothing was applied; `nil` when it was.
    private func applyText(
        _ changes: [LSPTextEdit],
        to path: String,
        of edit: PreparedEdit,
        in copy: URL,
        progress: inout EditProgress
    ) async -> String? {
        // The editor's text and a file read for it have line feeds only.
        let changes = changes.map { change in
            var change = change
            change.newText = change.newText.replacingOccurrences(of: "\r\n", with: "\n")
            return change
        }
        guard let document = tabs.first(where: { $0.copy == copy && $0.path == path }) else {
            return await applyText(changes, toClosed: path, of: edit, in: copy, written: &progress.written)
        }
        guard document.content == .text else { return EditRefusal.notText }
        guard document.conflict == nil, document.diskMerge == nil else { return EditRefusal.inConflict }
        let base = progress.known[document.id] ?? document.savedText
        guard document.buffer.utf8.elementsEqual(base.utf8) else { return EditRefusal.changedInTab }
        guard let text = try? TextEditApplication.apply(changes, to: base, encoding: edit.encoding) else {
            return EditRefusal.doesNotFit
        }
        progress.known[document.id] = text
        await take(text, in: document)
        return nil
    }

    /// Puts a server's text in a tab as the user's own change, one undo step, on its way to disk as any edit.
    private func take(_ text: String, in document: EditorDocument) async {
        document.saveTask?.cancel()
        languages.moveDiagnostics(of: document, to: text)
        document.replace(with: text, undoable: true)
        countConflicts(in: document)
        document.isDirty = text != document.savedText
        if document.isDirty, document.saveState == .saved { document.saveState = .unsaved }
        languages.textChanged(document, startingServer: false)
        bufferChanged(document)
        if document.isDirty, autosaves { await save(document) }
    }

    private func applyText(
        _ changes: [LSPTextEdit],
        toClosed path: String,
        of edit: PreparedEdit,
        in copy: URL,
        written: inout Set<String>
    ) async -> String? {
        let file = copy.appending(path: path)
        let files = filesServices.files
        do {
            // The date catches a change since the question; the snapshot one since the read below.
            if !written.contains(path), let date = try await files.modificationDate(of: file), date > edit.askedAt {
                return EditRefusal.changedOnDisk
            }
            let snapshot = try await files.snapshot(file, readingAtMost: TextFormat.maximumBytes)
            switch Self.version(of: snapshot, name: file.lastPathComponent) {
            case .missing:
                return EditRefusal.notOnDisk
            case .unreadable:
                return EditRefusal.notText
            case .text(let text, let format):
                guard let changed = try? TextEditApplication.apply(changes, to: text, encoding: edit.encoding) else {
                    return EditRefusal.doesNotFit
                }
                let encoded = format.encode(changed, previous: text)
                guard case .written = try await files.write(encoded.data, to: file, ifUnchangedFrom: snapshot) else {
                    return EditRefusal.changedOnDisk
                }
                written.insert(path)
                return nil
            }
        } catch {
            return "could not be written: \(Self.describe(error))"
        }
    }

    /// Carries out a server's rename step the way a rename of the user moves the file.
    ///
    /// - Returns: The file and why it did not move; `nil` when it did, or stayed as the server allowed.
    private func applyRename(
        _ rename: PreparedEdit.Rename,
        in copy: URL,
        moves: inout RenameMoves
    ) async -> (file: String, reason: String)? {
        do {
            let isFolder = try await self.isFolder(rename.from, in: copy)
            do {
                try await moveItem(rename.from, to: rename.to, isFolder: isFolder, in: copy, moves: &moves)
            } catch ProjectFilesError.alreadyExists where rename.overwrite {
                // The Trash would take the source with its folder, or a part of the source away from it.
                guard !rename.overlaps else { return (rename.to, EditRefusal.taken) }
                try await filesServices.files.trash(copy.appending(path: rename.to))
                try await moveItem(rename.from, to: rename.to, isFolder: isFolder, in: copy, moves: &moves)
            }
            return nil
        } catch ProjectFilesError.alreadyExists {
            return rename.ignoreIfExists ? nil : (rename.to, EditRefusal.taken)
        } catch {
            return (rename.from, "could not be renamed: \(Self.describe(error))")
        }
    }
}
