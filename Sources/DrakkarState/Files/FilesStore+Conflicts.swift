import DrakkarModel
import DrakkarServices
import Foundation

extension FilesStore {
    /// Returns the stop of the document's copy when git could not merge its file, `nil` otherwise.
    package func conflictOperation(of document: EditorDocument) -> GitOperation? {
        guard let operation = listings[document.copy]?.operation,
            operation.unmergedPaths.contains(document.path)
        else { return nil }
        return operation
    }

    /// Finds the conflict regions of the buffer again, for the bar over the file.
    ///
    /// Only a file git could not merge is scanned: the buffer of any other file is left alone on each edit.
    func countConflicts(in document: EditorDocument) {
        let starts =
            conflictOperation(of: document) == nil ? [] : ConflictMarkers.regionStarts(in: document.buffer)
        if document.conflictStarts != starts { document.conflictStarts = starts }
    }

    /// Follows a new status of `copy` in its tabs: the conflict bars come and go with the stop.
    func conflictStateChanged(in copy: URL) {
        for document in tabs where document.copy == copy {
            countConflicts(in: document)
        }
    }

    /// Opens the document's file in Merge… (the Merge… of the bar over a file with conflict markers): git's
    /// common version and both sides', read once the edits typed so far are on disk.
    ///
    /// - Returns: What Merge… shows; `nil` when the file is not a text conflict of the stop, an edit could not
    ///   be saved, or git keeps no text of a side (a notice says why).
    package func openConflictMerge(_ document: EditorDocument) async -> ConflictMerge? {
        guard document.content == .text, document.diskMerge == nil, let operation = conflictOperation(of: document),
            ConflictMerge.opens(document.path, of: operation)
        else { return nil }
        // Apply writes the file: an edit still in the buffer would meet a changed disk.
        if document.isDirty { await save(document) }
        guard let project, tabs.contains(where: { $0 === document }) else { return nil }
        guard !document.isDirty, document.conflict == nil else {
            project.notice = .failure(
                title: "Merge… not opened",
                detail: "Save \(document.name) first: Merge… writes the file."
            )
            return nil
        }
        // Re-check after await: the save may have met a stop that moved on.
        guard let now = conflictOperation(of: document), now.isSameStop(as: operation) else { return nil }
        do {
            return try await project.conflictMerge(document.path, of: now, in: document.copy)
        } catch {
            project.notice = .failure(title: "Merge… not opened", detail: error.detail)
            return nil
        }
    }

    /// Resolves the file of `merge` with Merge…'s result `text` (Apply), then reads it and its copy's status
    /// again: the tab shows the result, and the bar goes.
    package func applyConflictMerge(_ merge: ConflictMerge, text: String) async {
        guard let project else { return }
        if let failure = await project.applyConflictMerge(merge, text: text) {
            project.notice = .failure(title: "Not resolved", detail: failure)
        }
        await refresh(merge.copy)
        for document in tabs where document.copy == merge.copy && document.path == merge.input.path {
            await checkDisk(document)
        }
    }
}
