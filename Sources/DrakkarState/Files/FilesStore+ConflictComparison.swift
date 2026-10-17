import DrakkarCore
import DrakkarServices
import Foundation

/// HEAD's version of a conflicted file beside the incoming one, read-only (`Commit.dc.html`, block "Compare
/// HEAD and incoming"): the file is still resolved in the editor.
package struct ConflictComparison: Sendable, Hashable {
    /// HEAD's version (`mine`) against the incoming one (`theirs`), both grown from the common base.
    package var merge: ThreeWayMerge
    /// The places both sides changed, by their index in the differences of ``merge``: the conflicts.
    package var conflicts: [Int]
    /// The conflict in focus, by its index in ``conflicts``.
    package var current: Int
    /// The stop the versions were read at.
    package var operation: GitOperation
}

extension FilesStore {
    /// Returns the stop of the document's copy when git could not merge its file, `nil` otherwise.
    package func conflictOperation(of document: EditorDocument) -> GitOperation? {
        guard let operation = listings[document.copy]?.operation,
            operation.unmergedPaths.contains(document.path)
        else { return nil }
        return operation
    }

    /// Finds the conflict regions of the buffer again, for the bar over the file and the comparison.
    ///
    /// Only a file git could not merge is scanned: the buffer of any other file is left alone on each edit.
    func countConflicts(in document: EditorDocument) {
        let starts =
            conflictOperation(of: document) == nil ? [] : ConflictMarkers.regionStarts(in: document.buffer)
        if document.conflictStarts != starts { document.conflictStarts = starts }
    }

    /// Follows a new status of `copy` in its tabs: the conflict bars, and the comparisons of a stop gone.
    func conflictStateChanged(in copy: URL) {
        for document in tabs where document.copy == copy {
            countConflicts(in: document)
            guard let comparison = document.conflictComparison else { continue }
            if conflictOperation(of: document)?.isSameStop(as: comparison.operation) != true {
                document.conflictComparison = nil
            }
        }
    }

    /// Opens the comparison of HEAD's and the incoming version of a file with conflict markers
    /// (Compare HEAD | incoming), on the conflict at the caret.
    package func compareConflicts(_ document: EditorDocument) async {
        guard document.content == .text, document.merge == nil, !document.conflictStarts.isEmpty,
            let operation = conflictOperation(of: document)
        else { return }
        let base: String?
        let head: String?
        let incoming: String?
        do {
            base = try await stage(1, of: document)
            head = try await stage(2, of: document)
            incoming = try await stage(3, of: document)
        } catch {
            project?.notice = .failure(title: "Cannot compare \(document.name)", detail: Self.describe(error))
            return
        }
        // Re-check after await: the tab may be closed, its file gone, the stop gone or another comparison
        // opened.
        guard tabs.contains(where: { $0 === document }), document.content == .text, document.merge == nil,
            conflictOperation(of: document)?.isSameStop(as: operation) == true
        else { return }
        guard let head, let incoming else {
            project?.notice = .failure(
                title: "Cannot compare \(document.name)",
                detail: "git keeps no text of HEAD's or the incoming version."
            )
            return
        }
        // Both sides added the file: there is no base.
        let merge = ThreeWayMerge(base: Self.lines(base ?? ""), mine: Self.lines(head), theirs: Self.lines(incoming))
        let conflicts = merge.differences.indices.filter { merge.differences[$0].origin == .both }
        let atCaret = document.conflictStarts.lastIndex { $0 <= document.caret.line } ?? 0
        document.conflictComparison = ConflictComparison(
            merge: merge,
            conflicts: conflicts,
            current: min(atCaret, max(0, conflicts.count - 1)),
            operation: operation
        )
    }

    /// Reads one side of the document's file from the index, `nil` when git keeps none or it is no text.
    private func stage(_ stage: Int, of document: EditorDocument) async throws -> String? {
        // `./` makes the path relative to the copy, as the editor's path is.
        let data = try await services.git.fileContents("./\(document.path)", at: .stage(stage), in: document.copy)
        return data.flatMap { try? TextFormat.decode($0).text }
    }

    /// Moves to the next or previous conflict of the comparison (F7 / ⇧F7, ↑ ↓).
    package func moveConflict(by offset: Int, in document: EditorDocument) {
        guard var comparison = document.conflictComparison, !comparison.conflicts.isEmpty else { return }
        let count = comparison.conflicts.count
        comparison.current = (comparison.current + offset + count) % count
        document.conflictComparison = comparison
    }

    /// Focuses one conflict of the comparison, as a click on its rows does.
    package func focusConflict(_ index: Int, in document: EditorDocument) {
        guard var comparison = document.conflictComparison, comparison.conflicts.indices.contains(index) else {
            return
        }
        comparison.current = index
        document.conflictComparison = comparison
    }

    /// Closes the comparison (Close, Esc) and puts the caret on the same conflict in the file.
    ///
    /// git may join two nearby places into one region of markers: the conflicts and the regions then
    /// pair up in order, the last region taking the rest.
    package func closeConflictComparison(_ document: EditorDocument) {
        guard let comparison = document.conflictComparison else { return }
        document.conflictComparison = nil
        guard let last = document.conflictStarts.indices.last else { return }
        document.show(.line(document.conflictStarts[min(comparison.current, last)] + 1, column: 0, length: 0))
    }
}
