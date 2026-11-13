import DrakkarModel
import DrakkarServices
import Foundation

/// Rolling back one block of changes from the diff: ↶ in the gutter, Rollback this change, ⌥⌘Z.
extension ReviewStore {
    /// True when blocks of the shown file roll back one at a time.
    ///
    /// Only your branch's uncommitted changes roll back by blocks, to HEAD: "vs" mixes in what is
    /// committed. A new file has no earlier version to go back to and a deleted one no lines left; both
    /// roll back whole from CHANGED FILES.
    package var rollsBackBlocks: Bool {
        guard target?.isMain == true, comparison == .uncommitted, let selection, selection.newFileLines != nil,
            selection.file.unreadable == nil
        else { return false }
        return selection.file.kind == .modified || selection.file.kind == .renamed
    }

    /// Why the blocks of the shown file do not roll back although ``rollsBackBlocks``, `nil` when they do:
    /// the file is still in conflict in a merge or rebase stopped in the target.
    ///
    /// git gives such a file's diff in the combined form, which the rollback does not read.
    package var blockRollbackRefusal: String? {
        guard let target, let path = selection?.file.path else { return nil }
        // In a folder of several repositories the file's project stops on its own.
        if let place = CopyProject.project(of: path, in: targetProjects) {
            let stopped = target.isMain ? project?.store(of: place)?.inProgress : nil
            return stopped?.unmergedPaths.contains(place.path(of: path)) == true ? "Resolve the conflict first" : nil
        }
        let stopped = target.isMain ? project?.inProgress : target.stoppedOperation
        return stopped?.unmergedPaths.contains(path) == true ? "Resolve the conflict first" : nil
    }

    /// What notices say a block went back to.
    private static let head = "HEAD"

    /// Rolls blocks of changes of the shown file back to HEAD, the left side of the review, without asking.
    ///
    /// The blocks go back to the commit HEAD was at when the diff was read, not to where it is now: a
    /// commit since would put other lines in their place. A file written since its diff was shown, or a
    /// commit that changed the lines the diff started from, leaves it alone and the diff reloads.
    /// - Parameter blocks: Blocks of the shown file's diff.
    package func rollBack(_ blocks: [ChangeBlock]) async {
        guard let workspace = target, let selection, rollsBackBlocks, blockRollbackRefusal == nil, !blocks.isEmpty,
            !isRunning,
            let rollBackBlocks = services?.rollBackBlocks, let lines = selection.newFileLines
        else { return }
        let file = selection.file
        // In a folder of several repositories the file goes back in its own project.
        let place = CopyProject.project(of: file.path, in: targetProjects)
        let facts = place.map { slice(of: $0.prefix)?.facts } ?? targetFacts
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
            notice = .failure(title: "Rollback failed", detail: Self.rollbackFailure(error))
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

    private static func rollbackFailure(_ error: any Error) -> String {
        switch error {
        case BlockRollbackError.missingBase(let path, _): "\(path) is not in the version it goes back to"
        case is ProjectFilesError: FilesStore.describe(error)
        default: ProjectStore.message(of: error)
        }
    }
}
