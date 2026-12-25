import DrakkarModel
import Foundation

extension FileFlowStore {
    package func saveFile(
        _ path: String,
        data: Data,
        of shown: FlowLine,
        in flow: String,
        approvedByUser: Bool
    ) throws(FlowStoreError) {
        let change = try folderChange(of: shown, in: flow)
        let index = try change.index(of: path, flow: flow)
        try checkFilePath(path, in: change.item)
        let old = change.before.files[index]
        guard old.data != data else { return }
        try checkSize(of: change, adding: data.count - old.data.count)
        defer { refresh() }
        let versions = history.fileFolder(flow: flow, line: shown.id, path: path)
        try history.keepVersion(old.data, in: versions, fileExtension: nil)
        let new = FlowLineFile(path: path, data: data, executable: old.executable)
        try write(
            data,
            to: change.url(of: path),
            key: key(flow, change.path(of: path)),
            makingFolders: false,
            mode: new.executable == old.executable ? nil : 0o755
        )
        history.noteAuthor(of: data, by: .user, in: versions)
        var files = change.before.files
        files[index] = new
        try settle(change, files: files, approvedByUser: approvedByUser, in: flow)
    }

    package func createFile(_ path: String, data: Data, of shown: FlowLine, in flow: String)
        throws(FlowStoreError)
    {
        let change = try folderChange(of: shown, in: flow)
        try checkFilePath(path, in: change.item)
        try checkFree(path, in: change)
        try checkSize(of: change, adding: data.count, files: 1)
        defer { refresh() }
        try makeFolders(to: path, in: change.item)
        let file = FlowLineFile(path: path, data: data)
        try write(
            data,
            to: change.url(of: path),
            key: key(flow, change.path(of: path)),
            makingFolders: false,
            exclusive: true,
            mode: file.executable ? 0o755 : 0o644
        )
        history.noteAuthor(of: data, by: .user, in: history.fileFolder(flow: flow, line: shown.id, path: path))
        try settle(
            change,
            files: change.before.files + [file],
            approvedByUser: true,
            in: flow
        )
    }

    package func renameFile(_ path: String, to newPath: String, of shown: FlowLine, in flow: String)
        throws(FlowStoreError)
    {
        let change = try folderChange(of: shown, in: flow)
        let index = try change.index(of: path, flow: flow)
        try checkFilePath(path, in: change.item)
        try checkFilePath(newPath, in: change.item)
        guard newPath != path else { return }
        try checkFree(newPath, in: change, except: path)
        defer { refresh() }
        try makeFolders(to: newPath, in: change.item)
        let source = PathKey.plain(change.url(of: path))
        let target = PathKey.plain(change.url(of: newPath))
        // Only a new case of the same name may land on it, as a case-insensitive disk sees it.
        let caseOnly = path.lowercased() == newPath.lowercased()
        guard (caseOnly ? rename(source, target) : renamex_np(source, target, UInt32(RENAME_EXCL))) == 0 else {
            throw .writeFailed(path: target, reason: String(cString: strerror(errno)))
        }
        var file = change.before.files[index]
        ownWrites[key(flow, change.path(of: path))] = .some(nil)
        ownWrites[key(flow, change.path(of: newPath))] = file.digest
        history.moveFileHistory(of: shown.id, in: flow, from: path, to: newPath)
        file.path = newPath
        var files = change.before.files
        files[index] = file
        try settle(change, files: files, approvedByUser: true, in: flow)
    }

    package func deleteFile(_ path: String, of shown: FlowLine, in flow: String) throws(FlowStoreError)
        -> FlowTrashedFile
    {
        let change = try folderChange(of: shown, in: flow)
        let index = try change.index(of: path, flow: flow)
        try checkFilePath(path, in: change.item)
        let url = change.url(of: path)
        // Only into the Trash: without it, or when it refuses, nothing is deleted.
        guard let trash else {
            throw .writeFailed(path: PathKey.plain(url), reason: "the Trash is not available")
        }
        let trashed: URL
        do {
            trashed = try trash(url)
        } catch {
            throw .writeFailed(path: PathKey.plain(url), reason: ErrorText.of(error))
        }
        defer { refresh() }
        ownWrites[key(flow, change.path(of: path))] = .some(nil)
        var files = change.before.files
        let file = files.remove(at: index)
        try settle(change, files: files, approvedByUser: true, in: flow)
        return FlowTrashedFile(
            flow: flow,
            line: shown.id,
            path: path,
            trashed: trashed,
            digest: file.digest,
            executable: file.executable,
            wasWaiting: !change.approves
        )
    }

    package func restoreFile(_ trashed: FlowTrashedFile, of shown: FlowLine) throws(FlowStoreError) {
        let flow = trashed.flow
        guard shown.id == trashed.line else { throw .noSuchLine(flow: flow, line: shown.id) }
        var change = try folderChange(of: shown, in: flow)
        try checkFilePath(trashed.path, in: change.item)
        try checkFree(trashed.path, in: change)
        // A symlink or folder put in its place in the Trash is not the file.
        let source = PathKey.plain(trashed.trashed)
        let attributes = try? FileManager.default.attributesOfItem(atPath: source)
        guard attributes?[.type] as? FileAttributeType == .typeRegular,
            let data = FileManager.default.contents(atPath: source)
        else { throw .changedSince(flow: flow, line: shown.id) }
        let executable = ((attributes?[.posixPermissions] as? Int) ?? 0) & 0o111 != 0
        try checkSize(of: change, adding: data.count, files: 1)
        defer { refresh() }
        try makeFolders(to: trashed.path, in: change.item)
        let target = PathKey.plain(change.url(of: trashed.path))
        guard renamex_np(source, target, UInt32(RENAME_EXCL)) == 0 else {
            throw .writeFailed(path: target, reason: String(cString: strerror(errno)))
        }
        let file = FlowLineFile(path: trashed.path, data: data, digest: data.sha256Hex, executable: executable)
        let unchanged = file.digest == trashed.digest && executable == trashed.executable
        change.approves = change.approves && unchanged && !trashed.wasWaiting
        ownWrites[key(flow, change.path(of: trashed.path))] = file.digest
        history.noteAuthor(
            of: data,
            by: unchanged ? .user : .outside,
            in: history.fileFolder(flow: flow, line: shown.id, path: trashed.path)
        )
        try settle(change, files: change.before.files + [file], approvedByUser: true, in: flow)
    }

    /// A line's folder about to change, as it is on disk just before.
    private struct FolderChange {
        var item: FlowLayout.Item
        var before: FlowLine
        /// The change may allow what the line runs once changed: just before it, the line ran
        /// what the page showed and did not wait for Allow.
        var approves: Bool

        /// The file `path` of the folder.
        func url(of path: String) -> URL {
            item.file(path)
        }

        /// The path of the file `path` inside the flow's folder.
        func path(of path: String) -> String {
            "\(item.id)/\(path)"
        }

        /// Where the file `path` is among the line's files.
        ///
        /// - Throws: `FlowStoreError.noSuchFile` when the folder has no such file.
        func index(of path: String, flow: String) throws(FlowStoreError) -> Int {
            guard let index = before.files.firstIndex(where: { $0.path == path }) else {
                throw .noSuchFile(flow: flow, line: item.id, path: path)
            }
            return index
        }
    }

    /// The folder of `shown` as it is on disk now, and whether a change of the user's may allow it.
    ///
    /// - Throws: `FlowStoreError.noSuchLine` when `flow` has no folder of it: a file is
    ///   never written into a folder made again.
    private func folderChange(of shown: FlowLine, in flow: String) throws(FlowStoreError) -> FolderChange {
        _ = try manifestForChange(try existingFlow(flow))
        let item = FlowLayout.Item(shown.place, in: flowFolder(flow))
        guard item.isFolder, FlowLayout.exists(item.file) else { throw .noSuchLine(flow: flow, line: shown.id) }
        let before: FlowLine
        do throws(FlowFileError) {
            before = try read(item).line
        } catch {
            throw .writeFailed(path: PathKey.plain(item.url), reason: error.message)
        }
        let approval = FlowApprovals.key(for: before, inFlow: flow, loading: loading)
        let waiting = approval.map { !loadedApprovals().keys.contains($0) } ?? false
        let approves = !waiting && approval == FlowApprovals.key(for: shown, inFlow: flow, loading: loading)
        return FolderChange(item: item, before: before, approves: approves)
    }

    /// Keeps the line `change` left with `files` as this store's own; for a change of the user's
    /// allows what it runs when `change` may, and otherwise leaves it waiting, changed outside Drakkar.
    private func settle(_ change: FolderChange, files: [FlowLineFile], approvedByUser: Bool, in flow: String)
        throws(FlowStoreError)
    {
        // From what the store knew, not from the disk just read: an edit of the line's text that
        // landed before the watcher saw it stays an outside change for `refresh()`.
        var after = known[flow]?.line(change.item.id) ?? change.before
        after.files = files.sorted { $0.path < $1.path }
        known[flow]?.put(after)
        guard approvedByUser, let approval = FlowApprovals.key(for: after, inFlow: flow, loading: loading) else {
            return
        }
        if change.approves {
            try approve(approval)
        } else {
            try recordChange(approval, by: .outside)
        }
    }

    /// Refuses a path no file of the folder `item` may have: absolute, climbing out with `..`,
    /// hidden, the file with the line's text in any case, or through a symlink.
    private func checkFilePath(_ path: String, in item: FlowLayout.Item) throws(FlowStoreError) {
        guard FlowLineFile.isSafe(path, besides: item.place.kind.mainFile ?? ""),
            !FlowLineFolder.passesSymlink(path, in: item.url)
        else {
            throw .invalidFilePath(path)
        }
    }

    /// Refuses `path` when the folder of `change` has a file or folder there, in any case, or a file
    /// where a folder on its way would go; `old` is the file being renamed to it.
    private func checkFree(_ path: String, in change: FolderChange, except old: String? = nil) throws(FlowStoreError) {
        let lower = path.lowercased()
        let clash = change.before.files.contains { file in
            let name = file.path.lowercased()
            return file.path != old && (PathKey.isWithin(name, lower) || PathKey.isWithin(lower, name))
        }
        var url = change.item.url
        var onDisk = false
        let parts = path.split(separator: "/").map(String.init)
        for (index, part) in parts.enumerated() {
            url = url.appending(path: part, directoryHint: .notDirectory)
            let isLast = index == parts.count - 1
            let exists = FileManager.default.fileExists(atPath: PathKey.plain(url)) || FlowLayout.isSymlink(url)
            if isLast ? exists && old?.lowercased() != lower : exists && !FilePaths.isFolder(url) {
                onDisk = true
            }
        }
        guard !clash, !onDisk else { throw .fileTaken(path) }
    }

    /// Refuses a change that would take the folder of `change` over ``FlowLineFolder`` limits, which
    /// reading it would then refuse.
    private func checkSize(of change: FolderChange, adding bytes: Int, files: Int = 0) throws(FlowStoreError) {
        let total = change.before.files.reduce(0) { $0 + $1.data.count } + bytes
        guard change.before.files.count + files <= FlowLineFolder.fileLimit, total <= FlowLineFolder.byteLimit else {
            throw .writeFailed(
                path: PathKey.plain(change.item.url),
                reason: "a line's folder holds at most \(FlowLineFolder.fileLimit) files and "
                    + "\(FlowLineFolder.byteLimit >> 20) MB besides \(change.item.place.mainFileName)"
            )
        }
    }

    /// Makes the folders on the way to `path` inside the folder `item`, never that folder itself.
    private func makeFolders(to path: String, in item: FlowLayout.Item) throws(FlowStoreError) {
        var url = item.url
        for part in path.split(separator: "/").dropLast() {
            url = url.appending(path: String(part), directoryHint: .isDirectory)
            guard !FilePaths.isFolder(url) else { continue }
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            } catch {
                throw .writeFailed(path: PathKey.plain(url), reason: ErrorText.of(error))
            }
        }
    }
}
