import DrakkarCore
import DrakkarServices
import Foundation

extension FilesStore {
    /// Pause in typing after which unsaved edits go to disk on their own.
    static let autosaveDelay = Duration.milliseconds(1200)

    // MARK: - Loading

    func load(_ document: EditorDocument) async {
        let data: Data
        do {
            data = try await filesServices.files.read(document.url)
        } catch {
            document.content = .unreadable("Cannot read \(document.name): \(Self.describe(error))")
            return
        }
        do {
            let decoded = try TextFormat.decode(data)
            document.format = decoded.format
            document.savedText = decoded.text
            document.replace(with: decoded.text)
            document.content = .text
        } catch {
            switch error {
            case .binary:
                document.content = .unreadable("\(document.name) is a binary file")
            case .notUTF8:
                document.content = .unreadable("\(document.name) is not UTF-8 text")
            case .tooLarge(let bytes):
                let size = ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
                document.content = .unreadable("\(document.name) is too large to edit (\(size))")
            }
        }
        guard document.content == .text else { return }
        await refreshChanges(document)
        await openLanguageServer(for: document)
    }

    // MARK: - Editing and saving

    /// Takes the editor's text after an edit; it is saved after a pause in typing.
    package func edited(_ document: EditorDocument, text: String) {
        document.buffer = text
        let dirty = text != document.savedText
        if document.isDirty != dirty { document.isDirty = dirty }
        let state: EditorDocument.SaveState = dirty ? .unsaved : .saved
        if document.saveState != state, document.conflict == nil { document.saveState = state }
        textChanged(document)
        document.saveTask?.cancel()
        guard dirty, document.conflict == nil else { return }
        document.saveTask = Task { [weak self, weak document] in
            try? await Task.sleep(for: Self.autosaveDelay)
            guard !Task.isCancelled, let self, let document else { return }
            await self.save(document)
        }
    }

    /// Writes the editor's text to disk (⌘S, a pause in typing, closing the tab).
    ///
    /// The file is read first: if it changed since it was loaded, nothing is written and the
    /// conflict banner asks which version to keep, so an agent's edit is never overwritten.
    package func save(_ document: EditorDocument) async {
        document.saveTask?.cancel()
        guard document.content == .text, document.conflict == nil, document.merge == nil else { return }
        let text = document.buffer
        guard text != document.savedText else {
            document.isDirty = false
            document.saveState = .saved
            return
        }
        if let disk = await diskText(of: document), disk != document.savedText {
            // Re-check after await: the buffer may have been resolved meanwhile.
            guard document.conflict == nil else { return }
            raiseConflict(document, disk: disk)
            return
        }
        document.writingText = text
        defer { document.writingText = nil }
        do {
            try await filesServices.files.write(document.format.encode(text), to: document.url)
        } catch {
            document.saveState = .failed(Self.describe(error))
            return
        }
        document.savedText = text
        // Re-check after await: typing during the write leaves newer edits unsaved.
        document.isDirty = document.buffer != text
        document.saveState = document.isDirty ? .unsaved : .saved
        await languageServerSaved(document)
    }

    /// Saves every tab with unsaved edits.
    package func saveAll() async {
        for document in tabs where document.isDirty {
            await save(document)
        }
    }

    // MARK: - Changes on disk

    /// Reads the file after a change on disk: a clean buffer reloads, a dirty one gets the banner.
    func checkDisk(_ document: EditorDocument) async {
        guard document.content == .text, let disk = await diskText(of: document) else { return }
        // Re-check after await: a save or a reload may have caught up with the disk.
        if disk == document.savedText || disk == document.writingText { return }
        if document.isDirty || document.merge != nil {
            raiseConflict(document, disk: disk)
            return
        }
        document.savedText = disk
        document.replace(with: disk)
        document.saveState = .saved
        textChanged(document)
        await refreshChanges(document)
    }

    private func raiseConflict(_ document: EditorDocument, disk: String) {
        document.saveTask?.cancel()
        let agent = agent(in: document.copy)
        if var conflict = document.conflict {
            conflict.text = disk
            conflict.date = .now
            document.conflict = conflict
        } else {
            document.conflict = ExternalChange(text: disk, date: .now, agent: agent)
        }
        if var merge = document.merge, merge.theirs != disk {
            // The agent changed the file again while comparing: compare with the newest version.
            merge = Self.mergeSession(base: document.savedText, mine: document.buffer, disk: disk, agent: agent)
            document.merge = merge
        }
    }

    /// Drops unsaved edits and loads the version on disk (Take claude's).
    package func takeDiskVersion(_ document: EditorDocument) {
        guard let conflict = document.conflict else { return }
        document.savedText = conflict.text
        document.replace(with: conflict.text)
        resolve(document)
    }

    /// Writes the editor's version over the one on disk (Keep mine).
    package func keepMyVersion(_ document: EditorDocument) {
        guard let conflict = document.conflict else { return }
        document.savedText = conflict.text
        resolve(document)
        Task { await save(document) }
    }

    /// Opens the comparison of the buffer with the version on disk (Show difference).
    package func compareWithDisk(_ document: EditorDocument) {
        guard let conflict = document.conflict else { return }
        document.merge = Self.mergeSession(
            base: document.savedText,
            mine: document.buffer,
            disk: conflict.text,
            agent: conflict.agent
        )
    }

    /// Chooses a side for one difference; choosing the chosen side again clears it.
    package func choose(_ side: ThreeWayMerge.Side, at index: Int, in document: EditorDocument) {
        guard var merge = document.merge, merge.choices.indices.contains(index) else { return }
        merge.choices[index] = merge.choices[index] == side ? nil : side
        merge.current = index
        document.merge = merge
    }

    /// Moves to the next or previous difference (F7 / ⇧F7).
    package func moveDifference(by offset: Int, in document: EditorDocument) {
        guard var merge = document.merge, !merge.choices.isEmpty else { return }
        merge.current = (merge.current + offset + merge.choices.count) % merge.choices.count
        document.merge = merge
    }

    /// Focuses one difference, as a click on its chip does.
    package func focusDifference(_ index: Int, in document: EditorDocument) {
        guard var merge = document.merge, merge.choices.indices.contains(index) else { return }
        merge.current = index
        document.merge = merge
    }

    /// Closes the comparison; the banner stays and nothing is saved.
    package func cancelComparison(_ document: EditorDocument) {
        document.merge = nil
    }

    /// Puts the chosen sides into the buffer and saves it (Apply ⌘S).
    package func applyComparison(_ document: EditorDocument) {
        guard let merge = document.merge, merge.openCount == 0 else { return }
        let lines = merge.merge.result(merge.choices)
        let text = lines.joined(separator: "\n")
        document.savedText = merge.theirs
        document.replace(with: text)
        resolve(document)
        textChanged(document)
        Task { await save(document) }
    }

    private func resolve(_ document: EditorDocument) {
        document.conflict = nil
        document.merge = nil
        document.isDirty = document.buffer != document.savedText
        document.saveState = document.isDirty ? .unsaved : .saved
        textChanged(document)
        Task { await refreshChanges(document) }
    }

    static func mergeSession(base: String, mine: String, disk: String, agent: String?) -> MergeSession {
        let merge = ThreeWayMerge(base: lines(base), mine: lines(mine), theirs: lines(disk))
        let choices = merge.automaticChoices
        return MergeSession(
            merge: merge,
            choices: choices,
            current: choices.firstIndex { $0 == nil } ?? 0,
            theirs: disk,
            date: .now,
            agent: agent
        )
    }

    /// Lines of a text; the last line keeps no terminator, so joining with `\n` gives it back.
    static func lines(_ text: String) -> [String] {
        text.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
    }

    private func diskText(of document: EditorDocument) async -> String? {
        guard let data = try? await filesServices.files.read(document.url) else { return nil }
        return try? TextFormat.decode(data).text
    }

    // MARK: - Git changes of the file

    /// Reads how the copy changed the file: `+36 −8 vs main` and the gutter bars.
    func refreshChanges(_ document: EditorDocument) async {
        guard let project, project.repository.isGit else { return }
        let mark = listings[document.copy]?.marks[document.path]
        if mark == .untracked {
            let count = document.buffer.isEmpty ? 0 : Self.lines(document.buffer).count
            document.changes = FileChangeSummary(additions: count, deletions: 0, against: "not in git", lines: [])
            return
        }
        let isMain = document.copy == project.main.path
        let target: DiffTarget = isMain ? .workingTree : .sinceMergeBase(base: project.main.branch ?? "HEAD")
        let against = isMain ? "uncommitted" : "vs \(project.mainName)"
        guard
            let diff = try? await services.git.diff(target, paths: [document.path], contextLines: 0, in: document.copy)
                .first
        else {
            document.changes = nil
            return
        }
        var summary = FileChangeSummary(additions: 0, deletions: 0, against: against, lines: [])
        for hunk in diff.hunks {
            let added = hunk.lines.filter { $0.kind == .added }.compactMap(\.newNumber)
            let removed = hunk.lines.count { $0.kind == .removed }
            summary.additions += added.count
            summary.deletions += removed
            if let first = added.first, let last = added.last {
                summary.lines.append(LineChange(lines: first...last, kind: removed > 0 ? .changed : .added))
            } else if removed > 0 {
                let at = max(1, hunk.newStart + 1)
                summary.lines.append(LineChange(lines: at...at, kind: .removed))
            }
        }
        if document.changes != summary { document.changes = summary }
    }

    static func describe(_ error: any Error) -> String {
        switch error {
        case ProjectFilesError.failed(let message), ProjectFilesError.searchFailed(let message): message
        case ProjectFilesError.alreadyExists(let name): "\(name) already exists"
        case let error as GitError: String(describing: error)
        default: error.localizedDescription
        }
    }
}
