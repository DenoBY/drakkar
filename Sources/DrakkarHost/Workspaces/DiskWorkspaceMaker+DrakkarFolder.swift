import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// How making a workspace's `.drakkar/workspace/` the main checkout's went.
enum DrakkarFolderCopy: Equatable {
    /// The main checkout's is in place; `setAside` tells where the workspace's own went first, if anywhere.
    case done(setAside: SetAsideScripts?)
    /// The file was changed in the workspace and stays where it is: nothing was copied.
    case kept(path: String)
    /// These files could not be copied.
    case failed([FailedCopy])
}

extension DiskWorkspaceMaker {
    /// Makes a new workspace's `.drakkar/workspace/` the main checkout's, as its setup needs it; someone's work there
    /// stays, and nothing is copied.
    ///
    /// - Returns: The files that could not be copied.
    func copyDrakkarFolder(from project: URL, to workspace: URL) async -> [FailedCopy] {
        if case .failed(let failures) = await copyDrakkarFolder(from: project, to: workspace, for: .setup) {
            return failures
        }
        return []
    }

    /// Makes a workspace's `.drakkar/workspace/` the main checkout's, so the commands run the scripts it has.
    ///
    /// A file there is replaced only when it is what Drakkar copied last time, or when git tracks it and it has no
    /// change. Anything else, an untracked or ignored file included, is someone's work: setup leaves it and does not
    /// run, teardown moves the folder aside first.
    func copyDrakkarFolder(from project: URL, to workspace: URL, for use: DrakkarFolderUse) async -> DrakkarFolderCopy {
        let wanted = ScriptsFolder.contents(in: project)
        let current = ScriptsFolder.contents(in: workspace)
        guard !wanted.isEmpty, current != wanted else { return .done(setAside: nil) }
        let record: URL
        let unsaved: String?
        do {
            record = try await copiedFolderRecord(of: workspace)
            let copied = WorktreeMarkers.copiedFolder(at: record, log: platform.log)
            unsaved = try await unsavedFile(current, wanted: wanted, copied: copied, in: workspace)
        } catch {
            return .failed([FailedCopy(path: WorkspaceConfig.folderPath, reason: Self.reason(error))])
        }
        // Re-check after await: what git was asked about must be what the copy replaces.
        guard ScriptsFolder.contents(in: workspace) == current else { return .kept(path: WorkspaceConfig.folderPath) }
        var setAside: SetAsideScripts?
        if let unsaved {
            guard use == .teardown else { return .kept(path: unsaved) }
            await excludeSetAside(in: workspace)
            guard let folder = moveAside(in: workspace) else { return .kept(path: unsaved) }
            setAside = SetAsideScripts(file: unsaved, folder: folder)
        }
        let failures = mirror(from: project, to: workspace)
        guard failures.isEmpty else { return .failed(failures) }
        do {
            try await markers.noteCopiedFolder(ScriptsFolder.contents(in: workspace), at: record)
        } catch {
            // Without the note the next copy finds the files untracked and leaves them.
            platform.log.error("Noting the copied .drakkar/workspace failed", detail: FileFailure.text(of: error))
        }
        return .done(setAside: setAside)
    }

    /// Keeps the folders a teardown moves aside out of git, so an agent's `git add -A` does not commit them.
    private func excludeSetAside(in workspace: URL) async {
        do {
            try await InfoExclude.apply(.setAsideScripts, to: try await git.gitPath("info/exclude", in: workspace))
        } catch {
            // The folder still goes aside: it shows as untracked, which costs nothing but a line in status.
            platform.log.error("Excluding .drakkar.kept failed", detail: FileFailure.text(of: error))
        }
    }

    /// Moves the workspace's `.drakkar/workspace/` to a free `.drakkar.kept`, `.drakkar.kept-2`, … beside it.
    ///
    /// - Returns: The folder's new name, `nil` when it could not be moved; it is left as it was then.
    private func moveAside(in workspace: URL) -> String? {
        let folder = ScriptsFolder.entry(in: workspace)
        var number = 1
        while true {
            let name = number == 1 ? DrakkarFolder.keptName : "\(DrakkarFolder.keptName)-\(number)"
            let aside = workspace.appending(path: name, directoryHint: .isDirectory)
            var info = stat()
            if lstat(aside.path(percentEncoded: false), &info) != 0 {
                do {
                    try FileManager.default.moveItem(at: folder, to: aside)
                    return name
                } catch {
                    platform.log.error("Moving .drakkar/workspace aside failed", detail: FileFailure.text(of: error))
                    return nil
                }
            }
            number += 1
        }
    }

    /// Where the note of what Drakkar copied into a workspace's `.drakkar/workspace/` lives: its gitdir, or the notes
    /// of a folder without git.
    func copiedFolderRecord(of workspace: URL) async throws -> URL {
        if let file = try WorkspaceNotes.file(WorktreeMarkers.copiedFolderFile, of: workspace) { return file }
        return try await git.gitPath(WorktreeMarkers.copiedFolderFile, in: workspace)
    }

    /// The first file of `current` a copy would erase for good, `nil` when there is none.
    ///
    /// Git's status alone misses a `.drakkar/workspace/` that `.gitignore`, `info/exclude` or `core.excludesFile`
    /// keeps out, so a file is safe only when HEAD has it too.
    private func unsavedFile(
        _ current: [String: String],
        wanted: [String: String],
        copied: [String: String]?,
        in workspace: URL
    ) async throws -> String? {
        let replaced = current.keys.sorted().filter { path in
            current[path] == ScriptsFolder.unreadable
                || (wanted[path] != current[path] && copied?[path] != current[path])
        }
        guard !replaced.isEmpty else { return nil }
        // Without git nothing else tells a file is safe.
        guard WorkspaceNotes.folder(of: workspace) == nil else { return replaced.first }
        let changes = try await git.status(in: workspace).changes
        let changed = Set(changes.flatMap { [$0.path, $0.oldPath].compactMap(\.self) })
        for path in replaced {
            if current[path] == ScriptsFolder.unreadable || changed.contains(path) { return path }
            guard try await git.fileContents(path, at: .ref("HEAD"), in: workspace) != nil else { return path }
        }
        return nil
    }

    /// Replaces a workspace's `.drakkar/workspace/` with a copy of the main checkout's files, links resolved.
    ///
    /// A file only the workspace's branch has could be called by an approved script, and a link would read the
    /// branch's target. Nothing happens when the main checkout has none, it was not read whole, or the copy matches.
    ///
    /// - Returns: The files that could not be copied.
    func mirror(from project: URL, to workspace: URL) -> [FailedCopy] {
        var info = stat()
        let source = project.appending(path: WorkspaceConfig.folderPath).path(percentEncoded: false)
        guard stat(source, &info) == 0, info.st_mode & S_IFMT == S_IFDIR,
            stat(workspace.path(percentEncoded: false), &info) == 0
        else { return [] }
        let files = ScriptsFolder.walk(project)
        guard files.complete, ScriptsFolder.contents(in: project) != ScriptsFolder.contents(in: workspace) else {
            return []
        }
        let manager = FileManager.default
        do {
            let replaced = ScriptsFolder.entry(in: workspace).path(percentEncoded: false)
            if lstat(replaced, &info) == 0 { try manager.removeItem(atPath: replaced) }
            try manager.createDirectory(
                at: workspace.appending(path: WorkspaceConfig.folderPath, directoryHint: .isDirectory),
                withIntermediateDirectories: true
            )
        } catch {
            return [FailedCopy(path: WorkspaceConfig.folderPath, reason: FileFailure.text(of: error))]
        }
        var failures: [FailedCopy] = []
        for (path, file) in files.files.sorted(by: { $0.key < $1.key }) {
            let destination = workspace.appending(path: path)
            do {
                try manager.createDirectory(
                    at: destination.deletingLastPathComponent(),
                    withIntermediateDirectories: true
                )
            } catch {
                failures.append(FailedCopy(path: path, reason: FileFailure.text(of: error)))
                continue
            }
            // The resolved file, so a link's target is copied as a plain file with its mode.
            if let error = platform.copy(file, to: destination.path(percentEncoded: false), event: { _ in .proceed }) {
                failures.append(FailedCopy(path: path, reason: FileFailure.text(errno: error)))
            }
        }
        return failures
    }
}
