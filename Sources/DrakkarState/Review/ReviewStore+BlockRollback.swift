import DrakkarModel
import DrakkarServices
import Foundation

/// Rolling back one block of changes from the diff in a tab: ↶ in the gutter, Rollback this change, ⌥⌘Z.
extension ReviewStore {
    /// True when blocks of the file at `path` of `changes` roll back one at a time.
    ///
    /// Only your branch's uncommitted changes roll back by blocks, to HEAD: "vs" mixes in what is
    /// committed. A new file has no earlier version to go back to and a deleted one no lines left; both
    /// roll back whole from CHANGED FILES.
    package func rollsBackBlocks(of path: String, in changes: ReviewChanges) -> Bool {
        guard changes.copy.isMain, changes.comparison == .uncommitted, let selection = changes.selection(of: path),
            selection.newFileLines != nil,
            selection.file.unreadable == nil
        else { return false }
        return selection.file.kind == .modified || selection.file.kind == .renamed
    }

    /// Why the blocks of the file at `path` of `changes` do not roll back although
    /// ``rollsBackBlocks(of:in:)``, `nil` when they do: the file is still in conflict in a merge or rebase stopped
    /// in the copy.
    ///
    /// git gives such a file's diff in the combined form, which the rollback does not read.
    package func blockRollbackRefusal(of path: String, in changes: ReviewChanges) -> String? {
        let copy = changes.copy
        // In a folder of several repositories the file's project stops on its own.
        if let place = CopyProject.project(of: path, in: changes.places) {
            let stopped = copy.isMain ? project?.reviewedRepository(of: place)?.reviewGit.inProgress : nil
            return stopped?.unmergedPaths.contains(place.path(of: path)) == true ? "Resolve the conflict first" : nil
        }
        let stopped = copy.isMain ? project?.reviewGit.inProgress : copy.stoppedOperation
        return stopped?.unmergedPaths.contains(path) == true ? "Resolve the conflict first" : nil
    }

    /// What notices say a block went back to.
    private static let head = "HEAD"

    /// Rolls blocks of changes of the file at `path` of `changes` back to HEAD, the left side of the
    /// diff, without asking.
    ///
    /// The blocks go back to the commit HEAD was at when the diff was read, not to where it is now: a
    /// commit since would put other lines in their place. A file written since its diff was shown, or a
    /// commit that changed the lines the diff started from, leaves it alone and the diff reloads.
    /// - Parameters:
    ///   - blocks: Blocks of the file's diff.
    ///   - path: The file, open in a tab.
    ///   - changes: The changes it is one of.
    package func rollBack(_ blocks: [ChangeBlock], of path: String, in changes: ReviewChanges) async {
        let workspace = changes.copy
        guard let selection = changes.selection(of: path), rollsBackBlocks(of: path, in: changes),
            blockRollbackRefusal(of: path, in: changes) == nil, !blocks.isEmpty, !isRunning,
            let rollBackBlocks = services?.rollBackBlocks, let lines = selection.newFileLines
        else { return }
        let file = selection.file
        // In a folder of several repositories the file goes back in its own project.
        let place = CopyProject.project(of: file.path, in: changes.places)
        let facts = place.map { changes.slice(of: $0.prefix)?.facts } ?? changes.facts
        guard let head = facts?.status.head else { return }
        isRunning = true
        defer { isRunning = false }
        // The diff and the lines are read one after the other; a write in between leaves them apart.
        guard selection.diff.matches(newFileLines: lines) else {
            notice = .changedOnDisk(path: file.path)
            await refreshAfterChange()
            return
        }
        do {
            let request = BlockRollbackRequest(
                repository: place?.folder ?? workspace.path,
                path: place?.path(of: file.path) ?? file.path,
                basePath: place.map { $0.path(of: file.oldPath ?? file.path) } ?? file.oldPath ?? file.path,
                revision: head,
                blocks: blocks,
                expectedLines: lines,
                expectedBaseLines: selection.diff.oldSideLines
            )
            switch try await rollBackBlocks(request) {
            case .rolledBack(let index):
                notice = Self.rolledBackNotice(
                    blocks,
                    path: file.path,
                    base: Self.head,
                    keptStaged: index == .keptStaged
                )
            case .changedOnDisk:
                notice = .changedOnDisk(path: file.path)
            }
        } catch BlockRollbackError.indexNotUpdated(_, let reason) {
            notice = .failure(title: "Index not updated", detail: "Rolled back on disk only: \(reason)")
        } catch {
            notice = .failure(title: "Rollback failed", detail: ErrorText.of(error))
        }
        await refreshAfterChange()
    }

    /// `Change rolled back` · `daemon/conn.py · lines 52–53 as in HEAD`; several blocks are counted.
    ///
    /// `keptStaged` adds that the staged version of those lines, another than the one rolled back, stays.
    static func rolledBackNotice(
        _ blocks: [ChangeBlock],
        path: String,
        base: String,
        keptStaged: Bool = false
    ) -> ReviewNotice {
        let kept = keptStaged ? " · the staged version was kept" : ""
        guard blocks.count == 1, let block = blocks.first else {
            return .rolledBack(
                title: "\(blocks.count) changes rolled back",
                detail: "\(path) · as in \(base)\(kept)"
            )
        }
        // The lines the block takes in the file now; a removal that came back, the lines it brought.
        let start = block.new.lowerBound + 1
        let count = block.new.isEmpty ? block.old.count : block.new.count
        let lines = count <= 1 ? "line \(start)" : "lines \(start)–\(start + count - 1)"
        return .rolledBack(title: "Change rolled back", detail: "\(path) · \(lines) as in \(base)\(kept)")
    }
}
