import DrakkarCore
import Foundation
import os

/// What a command needs of a workspace's `.drakkar/` before it runs.
enum DrakkarFolderUse {
    /// Setup: a change made there stays, and the command does not run.
    case setup
    /// Teardown before the folder goes: a change made there is moved aside into `.drakkar.kept/`, which
    /// goes to the trash with the folder, and the approved scripts run.
    case teardown
}

/// Where a setup or teardown command runs.
struct CommandPlace {
    let workspace: URL
    /// Root of the main checkout, whose `.drakkar/` the command runs with.
    let project: URL
    let use: DrakkarFolderUse
}

/// How making a workspace's `.drakkar/` the main checkout's went.
enum DrakkarFolderCopy: Equatable {
    case done
    /// The file was changed in the workspace and stays where it is: nothing was copied.
    case kept(path: String)
    /// These files could not be copied.
    case failed([FailedCopy])
}

extension GitWorktreeManager {
    private static let folderLog = Logger(subsystem: "dev.drakkar", category: "worktree")
    /// What Drakkar last copied into a workspace's `.drakkar/`, in its gitdir: SHA-256 by path.
    static let copiedFolderFile = "drakkar-folder.json"

    /// Makes a workspace's `.drakkar/` the main checkout's, so the commands run the scripts it has.
    ///
    /// A file there is replaced only when it is what Drakkar copied last time, or when git tracks it and
    /// it has no change. Anything else, an untracked or ignored file included, is someone's work: setup
    /// leaves it and does not run, teardown moves the folder aside first.
    func copyDrakkarFolder(from project: URL, to workspace: URL, for use: DrakkarFolderUse) async
        -> DrakkarFolderCopy
    {
        let wanted = DrakkarFolder.contents(in: project)
        let current = DrakkarFolder.contents(in: workspace)
        guard !wanted.isEmpty, current != wanted else { return .done }
        let record: URL
        let unsaved: String?
        do {
            record = try await git.gitPath(Self.copiedFolderFile, in: workspace)
            unsaved = try await unsavedFile(current, wanted: wanted, copied: Self.readCopied(at: record), in: workspace)
        } catch {
            return .failed([FailedCopy(path: DrakkarFolder.name, reason: Self.reason(error))])
        }
        // Re-check after await: what git was asked about must be what the copy replaces.
        guard DrakkarFolder.contents(in: workspace) == current else { return .kept(path: DrakkarFolder.name) }
        if let unsaved {
            guard use == .teardown, Self.setAside(in: workspace) else { return .kept(path: unsaved) }
        }
        let failures = await DrakkarFolder.mirror(from: project, to: workspace)
        guard failures.isEmpty else { return .failed(failures) }
        do {
            try JSONEncoder().encode(DrakkarFolder.contents(in: workspace)).write(to: record, options: .atomic)
        } catch {
            // Without the note the next copy finds the files untracked and leaves them.
            Self.folderLog.error("Noting the copied .drakkar failed: \(String(describing: error), privacy: .private)")
        }
        return .done
    }

    /// Returns true when the workspace's `.drakkar/` is exactly what Drakkar last copied there: its
    /// changes in git's eyes are Drakkar's, not anyone's work.
    func holdsCopiedDrakkarFolder(_ workspace: URL) async throws -> Bool {
        guard let copied = Self.readCopied(at: try await git.gitPath(Self.copiedFolderFile, in: workspace)) else {
            return false
        }
        return DrakkarFolder.contents(in: workspace) == copied
    }

    /// The first file of `current` a copy would erase for good, `nil` when there is none.
    ///
    /// Git's status alone misses a `.drakkar/` that `.gitignore`, `info/exclude` or `core.excludesFile`
    /// keeps out, so a file is safe only when HEAD has it too.
    private func unsavedFile(
        _ current: [String: String],
        wanted: [String: String],
        copied: [String: String]?,
        in workspace: URL
    ) async throws -> String? {
        let replaced = current.keys.sorted().filter { path in
            current[path] == DrakkarFolder.unreadable
                || (wanted[path] != current[path] && copied?[path] != current[path])
        }
        guard !replaced.isEmpty else { return nil }
        let changes = try await git.status(in: workspace).changes
        let changed = Set(changes.flatMap { [$0.path, $0.oldPath].compactMap(\.self) })
        for path in replaced {
            if current[path] == DrakkarFolder.unreadable || changed.contains(path) { return path }
            guard try await git.fileContents(path, at: .ref("HEAD"), in: workspace) != nil else { return path }
        }
        return nil
    }

    /// Moves the workspace's `.drakkar/` to a free `.drakkar.kept`, `.drakkar.kept-2`, … beside it.
    ///
    /// - Returns: False when it could not be moved; it is left as it was then.
    private static func setAside(in workspace: URL) -> Bool {
        let fileManager = FileManager.default
        let folder = workspace.appending(path: DrakkarFolder.name, directoryHint: .isDirectory)
        var number = 1
        while true {
            let name = number == 1 ? DrakkarFolder.keptName : "\(DrakkarFolder.keptName)-\(number)"
            let aside = workspace.appending(path: name, directoryHint: .isDirectory)
            if !fileManager.fileExists(atPath: aside.path(percentEncoded: false)) {
                do {
                    try fileManager.moveItem(at: folder, to: aside)
                    return true
                } catch {
                    folderLog.error("Moving .drakkar aside failed: \(String(describing: error), privacy: .private)")
                    return false
                }
            }
            number += 1
        }
    }

    private static func readCopied(at file: URL) -> [String: String]? {
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else { return nil }
        do {
            return try JSONDecoder().decode([String: String].self, from: data)
        } catch {
            // A note that does not read is no proof the folder is Drakkar's: git decides.
            folderLog.error("Ignoring an unreadable \(copiedFolderFile, privacy: .public): \(error, privacy: .private)")
            return nil
        }
    }
}
