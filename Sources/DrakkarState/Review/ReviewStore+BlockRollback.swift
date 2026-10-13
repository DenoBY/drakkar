import DrakkarCore
import DrakkarServices
import Foundation

/// Rolling back one block of changes from the diff: ↶ in the gutter, Rollback this change, ⌥⌘Z.
extension ReviewStore {
    /// True when blocks of the shown file roll back one at a time.
    ///
    /// A new file has no earlier version to go back to and a deleted one no lines left; both roll back
    /// whole from CHANGED FILES.
    package var rollsBackBlocks: Bool {
        guard let selection, selection.newFileLines != nil, !selection.file.isBinary else { return false }
        return selection.file.kind == .modified || selection.file.kind == .renamed
    }

    /// Rolls blocks of changes of the shown file back to the left side of the review, without asking.
    ///
    /// Your branch goes back to HEAD, a workspace to where it left main, as Rollback… of the file does.
    /// A file written since its diff was shown is left alone and the diff reloads.
    /// - Parameter blocks: Blocks of the shown file's diff.
    package func rollBack(_ blocks: [ChangeBlock]) async {
        guard let workspace = target, let selection, rollsBackBlocks, !blocks.isEmpty, !isRunning,
            let rollBackBlocks = services?.rollBackBlocks, let lines = selection.newFileLines
        else { return }
        let file = selection.file
        isRunning = true
        defer { isRunning = false }
        // The diff and the lines are read one after the other; a write in between leaves them apart.
        guard selection.diff.matches(newFileLines: lines) else {
            notice = .changedOnDisk(path: file.path)
            await refreshAfterChange()
            return
        }
        do {
            guard let revision = try await rollbackRevision(of: workspace) else {
                notice = .failure(
                    title: "Rollback failed",
                    detail: "\(workspace.name) has no commit in common with \(mainBranch)."
                )
                return
            }
            let request = BlockRollbackRequest(
                repository: workspace.path,
                path: file.path,
                basePath: file.oldPath ?? file.path,
                revision: revision,
                blocks: blocks,
                expectedLines: lines
            )
            switch try await rollBackBlocks(request) {
            case .rolledBack:
                notice = Self.rolledBackNotice(blocks, path: file.path, base: workspace.isMain ? "HEAD" : mainBranch)
            case .changedOnDisk:
                notice = .changedOnDisk(path: file.path)
            }
        } catch {
            notice = .failure(title: "Rollback failed", detail: Self.rollbackFailure(error))
        }
        await refreshAfterChange()
    }

    /// `Change rolled back` · `daemon/conn.py · lines 52–53 as in HEAD`; several blocks are counted.
    static func rolledBackNotice(_ blocks: [ChangeBlock], path: String, base: String) -> ReviewNotice {
        guard blocks.count == 1, let block = blocks.first else {
            return .rolledBack(title: "\(blocks.count) changes rolled back", detail: "\(path) · as in \(base)")
        }
        // The lines the block takes in the file now; a removal that came back, the lines it brought.
        let start = block.new.lowerBound + 1
        let count = block.new.isEmpty ? block.old.count : block.new.count
        let lines = count <= 1 ? "line \(start)" : "lines \(start)–\(start + count - 1)"
        return .rolledBack(title: "Change rolled back", detail: "\(path) · \(lines) as in \(base)")
    }

    private static func rollbackFailure(_ error: any Error) -> String {
        switch error {
        case BlockRollbackError.missingBase(let path, _): "\(path) is not in the version it goes back to"
        case is ProjectFilesError: FilesStore.describe(error)
        default: ProjectStore.message(of: error)
        }
    }
}
