import DrakkarModel
import DrakkarServices
import Foundation

extension ReviewNotebook {
    // MARK: - Kept between launches

    /// Starts reading the notes and drafts the project's copies had at the last quit.
    func restoreNotes() {
        guard let store = services?.notes, let project else {
            notesRestored = true
            return
        }
        // Notes written while the place's server did not answer, last run: they wait for it here.
        if let held = project.heldNotesPlace.cachedHeldNotes {
            project.heldNotesPlace.cachedHeldNotes = nil
            adoptHeld(held)
            notesRestored = true
            return
        }
        let root = PathKey.normalized(project.project.root)
        notesRestore = Task { [weak self] in
            let saved = await store.load(project: root)
            self?.adopt(saved ?? [:])
        }
    }

    /// Returns once the notes kept from the last launch are in.
    func notesReady() async {
        await notesRestore?.value
    }

    /// Takes the kept notes and drafts beneath what was written or forgotten while they were read.
    private func adopt(_ saved: [String: CopyReviewNotes]) {
        for (key, copy) in saved where !forgottenBeforeRestore.contains(key) {
            let added = notesByCopy[key] ?? []
            let restored = copy.notes.filter { note in !added.contains { $0.id == note.id } }
            if !restored.isEmpty { notesByCopy[key] = restored + added }
            for (path, draft) in copy.drafts where draftPlaces[key]?[path] == nil {
                draftPlaces[key, default: [:]][path] = draft.place
                draftTexts[key, default: [:]][path] = draft.text
            }
        }
        keptNotes = saved
        forgottenBeforeRestore = []
        notesRestored = true
        if notesChangedBeforeRestore { notesChanged() }
    }

    /// Reads the notes and drafts again after another client changed them on the host.
    ///
    /// A change made here while they are read wins: they are read again after it. A read that fails leaves
    /// them as they are.
    func reloadNotes() async {
        // Held notes go to the server once it answers; what it had would replace them.
        guard notesRestored, heldBase == nil, let store = services?.notes, let project else { return }
        let root = PathKey.normalized(project.project.root)
        while true {
            let before = keptNotes
            let read = await store.load(project: root)
            // Re-check after await: a change made meanwhile went out after the read began, or waits for the server.
            guard heldBase == nil else { return }
            guard keptNotes == before else { continue }
            guard let read else {
                return ReviewStore.log.error("Reading Review's notes again failed; they stay as they are")
            }
            notesByCopy = read.mapValues(\.notes).filter { !$0.value.isEmpty }
            draftPlaces = read.mapValues { $0.drafts.mapValues(\.place) }.filter { !$0.value.isEmpty }
            draftTexts = read.mapValues { $0.drafts.mapValues(\.text) }.filter { !$0.value.isEmpty }
            keptNotes = read
            return
        }
    }

    /// Hands the notes and drafts of every copy over to be kept for the next launch.
    ///
    /// Before the kept ones are read nothing is handed over: it would replace them.
    func notesChanged() {
        guard notesRestored else {
            notesChangedBeforeRestore = true
            return
        }
        guard let store = services?.notes, let project else { return }
        if heldBase != nil || delegate?.isPlaceOffline == true {
            // The server does not answer: the change waits on this Mac with the others, for when it does.
            holdNotes()
            heldNotesChanged()
            return
        }
        let copies = currentNotes()
        store.keep(copies, project: PathKey.normalized(project.project.root), previous: keptNotes)
        keptNotes = copies
    }

    /// The notes and drafts of every copy, as they are kept.
    func currentNotes() -> [String: CopyReviewNotes] {
        var copies: [String: CopyReviewNotes] = [:]
        for (key, notes) in notesByCopy where !notes.isEmpty {
            copies[key, default: CopyReviewNotes()].notes = notes
        }
        for (key, places) in draftPlaces {
            for (path, place) in places {
                guard let text = draftTexts[key]?[path] else { continue }
                copies[key, default: CopyReviewNotes()].drafts[path] = NoteDraft(place: place, text: text)
            }
        }
        return copies
    }

    /// Drops the copy's notes from what is kept, the ones still being read too.
    func forgetKeptNotes(ofCopy key: String) {
        if !notesRestored { forgottenBeforeRestore.insert(key) }
        notesChanged()
    }

    // MARK: - Anchoring

    /// Reads the lines of the copy's files with notes that the load has not read: the notes are checked
    /// against them, and the diff shows them when the file is selected.
    ///
    /// - Parameters:
    ///   - workspace: The copy.
    ///   - found: The changed files.
    ///   - read: Lines read already, by path.
    ///   - agent: The copy's agent files, read with their lines.
    /// - Returns: Lines by path, and why a file has none: too large, or not text.
    func readNotedFiles(
        in workspace: WorkspaceModel,
        found: [FileDiff],
        read: [String: [String]],
        agent: ReviewChanges.AgentFilesRead?
    ) async -> NotedFiles {
        let paths = Set(notes(of: workspace).map(\.note.path))
        var noted = NotedFiles()
        for path in paths.sorted() where read[path] == nil && agent?.diffs[path] == nil {
            guard !Task.isCancelled else { break }
            let diff = found.first { $0.change.path == path }
            if diff?.change.kind == .deleted {
                noted.lines[path] = []
                continue
            }
            guard diff?.unreadable == nil else { continue }
            switch await readNotedFile(path, in: workspace.path) {
            case .lines(let lines): noted.lines[path] = lines
            case .unreadable(let reason): noted.unreadable[path] = reason
            case nil: break
            }
        }
        return noted
    }

    /// Reads a file with notes the way a new file is read: sized first, then decoded off the main actor.
    ///
    /// A file that is gone has no lines: its notes are checked against an empty file and marked outdated.
    ///
    /// - Returns: Its lines or why it has none; `nil` when it could not be read.
    private func readNotedFile(_ path: String, in folder: URL) async -> NotedRead? {
        guard let services else { return nil }
        let file = folder.appending(path: path)
        do {
            if let size = try await services.fileSize(file), size > ReviewStore.largestUntrackedFile {
                return .unreadable(.tooLarge(bytes: size))
            }
            guard let data = try await services.readFile(file) else { return .lines([]) }
            return await Self.decodeNoted(data)
        } catch {
            ReviewStore.log.error("Review failed to read a noted file", error: error)
            return nil
        }
    }

    @concurrent
    private nonisolated static func decodeNoted(_ data: Data) async -> NotedRead {
        do {
            return .lines(ReviewStore.lines(of: try ReviewStore.text(of: data)))
        } catch {
            return .unreadable(error)
        }
    }

    /// Files of the copy with notes that no longer differ: CHANGED FILES keeps them, so the notes stay in
    /// reach, each as a diff without changes, with why it has no lines when it has none.
    func keptForNotes(
        of workspace: WorkspaceModel,
        found: [FileDiff],
        agent: ReviewChanges.AgentFilesRead?,
        unreadable: [String: UnreadableText]
    ) -> [FileDiff] {
        let listed = Set(found.map(\.change.path))
        return Set(notes(of: workspace).map(\.note.path)).filter { !listed.contains($0) && agent?.diffs[$0] == nil }
            .sorted()
            .map { FileDiff(change: FileChange(path: $0, kind: .modified), hunks: [], unreadable: unreadable[$0]) }
    }

    /// Finds, off the main actor, the line each note of the copy is on now, or marks it outdated
    /// (``DiffDocument/anchor(_:previousLines:)``).
    ///
    /// - Parameters:
    ///   - workspace: The copy.
    ///   - found: The changed files.
    ///   - lines: Lines of files, by path.
    ///   - agent: The copy's agent files.
    ///   - previous: The lines Review read last, by path, before the new ones replace them: a note follows its line
    ///     from them.
    /// - Returns: The notes as they were and as they are anchored; `nil` without notes.
    func anchoredNotes(
        of workspace: WorkspaceModel,
        found: [FileDiff],
        lines: [String: [String]],
        agent: ReviewChanges.AgentFilesRead?,
        previous: [String: [String]]
    ) async -> AnchoredNotes? {
        guard let notes = notesByCopy[ReviewStore.key(workspace)], !notes.isEmpty else { return nil }
        let diffs = Dictionary(found.map { ($0.change.path, $0) }, uniquingKeysWith: { first, _ in first })
        var documents: [NotedDocument] = []
        for path in Set(notes.map(\.note.path)).sorted() {
            // A file with notes and no changes now is read as it is, against no diff.
            var diff = FileDiff(change: FileChange(path: path, kind: .modified), hunks: [])
            var newLines = lines[path]
            if let changed = diffs[path] {
                diff = changed
            } else if let agentFile = agent?.diffs[path] {
                (diff, newLines) = (agentFile.diff, agentFile.lines)
            }
            guard let newLines else { continue }
            documents.append(
                NotedDocument(
                    path: path,
                    document: DiffDocument(diff: diff, newFileLines: newLines),
                    previous: previous[path]
                )
            )
        }
        let anchored = await Self.anchor(notes, in: documents)
        return AnchoredNotes(before: notes, after: anchored)
    }

    @concurrent
    private nonisolated static func anchor(_ notes: [LineNote], in documents: [NotedDocument]) async -> [LineNote] {
        var anchored = notes
        for file in documents {
            let indices = notes.indices.filter { notes[$0].note.path == file.path }
            let placed = file.document.anchor(indices.map { notes[$0] }, previousLines: file.previous)
            for (index, note) in zip(indices, placed) { anchored[index] = note }
        }
        return anchored
    }

    /// Takes the anchored notes of the copy, unless they changed while they were anchored: the next load
    /// anchors them again.
    func take(_ anchored: AnchoredNotes?, of workspace: WorkspaceModel) {
        let key = ReviewStore.key(workspace)
        guard let anchored, anchored.after != anchored.before, notesByCopy[key] == anchored.before else { return }
        notesByCopy[key] = anchored.after
        notesChanged()
    }
}

/// What a load read of the files with notes.
nonisolated struct NotedFiles: Sendable {
    var lines: [String: [String]] = [:]
    /// Why a file has no lines, by path: too large, or not text.
    var unreadable: [String: UnreadableText] = [:]
}

/// A file with notes as read: its lines, or why it has none.
nonisolated enum NotedRead: Sendable {
    case lines([String])
    case unreadable(UnreadableText)
}

/// A file with notes, as anchoring reads it.
nonisolated struct NotedDocument: Sendable {
    var path: String
    var document: DiffDocument
    /// The lines the notes were last placed on, when known.
    var previous: [String]?
}

/// A copy's notes before and after anchoring.
nonisolated struct AnchoredNotes: Sendable {
    var before: [LineNote]
    var after: [LineNote]
}
