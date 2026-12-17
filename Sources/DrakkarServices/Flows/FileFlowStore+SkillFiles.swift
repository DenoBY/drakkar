import DrakkarModel
import Foundation

extension FileFlowStore {
    package func saveSkillFile(
        _ path: String,
        data: Data,
        of shown: FlowLine,
        in flow: String,
        approvedByUser: Bool
    ) throws(FlowStoreError) {
        let change = try skillChange(of: shown, in: flow)
        let index = try change.index(of: path, flow: flow)
        try checkFilePath(path, in: change.item)
        let old = change.skill.files[index]
        guard old.data != data else { return }
        try checkSize(of: change, adding: data.count - old.data.count)
        defer { refresh() }
        let versions = history.fileFolder(flow: flow, line: shown.id, path: path)
        try history.keepVersion(old.data, in: versions, fileExtension: nil)
        try write(data, to: change.url(of: path), key: key(flow, change.path(of: path)), makingFolders: false)
        history.noteAuthor(of: data, by: .user, in: versions)
        var files = change.skill.files
        files[index] = FlowSkillFolder.file(path: path, data: data, executable: old.executable)
        try settle(change, files: files, approvedByUser: approvedByUser, in: flow)
    }

    package func createSkillFile(_ path: String, data: Data, of shown: FlowLine, in flow: String)
        throws(FlowStoreError)
    {
        let change = try skillChange(of: shown, in: flow)
        try checkFilePath(path, in: change.item)
        try checkFree(path, in: change)
        try checkSize(of: change, adding: data.count, files: 1)
        defer { refresh() }
        try makeFolders(to: path, in: change.item)
        try write(
            data,
            to: change.url(of: path),
            key: key(flow, change.path(of: path)),
            makingFolders: false,
            exclusive: true
        )
        history.noteAuthor(of: data, by: .user, in: history.fileFolder(flow: flow, line: shown.id, path: path))
        try settle(
            change,
            files: change.skill.files + [FlowSkillFolder.file(path: path, data: data)],
            approvedByUser: true,
            in: flow
        )
    }

    package func renameSkillFile(_ path: String, to newPath: String, of shown: FlowLine, in flow: String)
        throws(FlowStoreError)
    {
        let change = try skillChange(of: shown, in: flow)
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
        var file = change.skill.files[index]
        ownWrites[key(flow, change.path(of: path))] = .some(nil)
        ownWrites[key(flow, change.path(of: newPath))] = file.digest
        history.moveFileHistory(of: shown.id, in: flow, from: path, to: newPath)
        file.path = newPath
        var files = change.skill.files
        files[index] = file
        try settle(change, files: files, approvedByUser: true, in: flow)
    }

    package func deleteSkillFile(_ path: String, of shown: FlowLine, in flow: String) throws(FlowStoreError)
        -> FlowTrashedFile
    {
        let change = try skillChange(of: shown, in: flow)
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
            throw .writeFailed(path: PathKey.plain(url), reason: error.localizedDescription)
        }
        defer { refresh() }
        ownWrites[key(flow, change.path(of: path))] = .some(nil)
        var files = change.skill.files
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

    package func restoreSkillFile(_ trashed: FlowTrashedFile, of shown: FlowLine) throws(FlowStoreError) {
        let flow = trashed.flow
        guard shown.id == trashed.line else { throw .noSuchLine(flow: flow, line: shown.id) }
        var change = try skillChange(of: shown, in: flow)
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
        let file = FlowSkillFolder.file(path: trashed.path, data: data, executable: executable)
        let unchanged = file.digest == trashed.digest && executable == trashed.executable
        change.approves = change.approves && unchanged && !trashed.wasWaiting
        ownWrites[key(flow, change.path(of: trashed.path))] = file.digest
        history.noteAuthor(
            of: data,
            by: unchanged ? .user : .outside,
            in: history.fileFolder(flow: flow, line: shown.id, path: trashed.path)
        )
        try settle(change, files: change.skill.files + [file], approvedByUser: true, in: flow)
    }

    /// A skill folder about to change, as it is on disk just before.
    private struct SkillChange {
        var item: FlowLayout.Item
        var before: FlowLine
        var skill: FlowSkill
        /// The change may allow what the skill runs once changed: just before it, the skill ran
        /// what the page showed and did not wait for Allow.
        var approves: Bool

        /// The file `path` of the folder.
        func url(of path: String) -> URL {
            item.url.appending(path: path, directoryHint: .notDirectory)
        }

        /// The path of the file `path` inside the flow's folder.
        func path(of path: String) -> String {
            "\(item.path)/\(path)"
        }

        /// Where the file `path` is among the skill's files.
        ///
        /// - Throws: `FlowStoreError.noSuchFile` when the folder has no such file.
        func index(of path: String, flow: String) throws(FlowStoreError) -> Int {
            guard let index = skill.files.firstIndex(where: { $0.path == path }) else {
                throw .noSuchFile(flow: flow, line: item.id, path: path)
            }
            return index
        }
    }

    /// The skill folder of `shown` as it is on disk now, and whether a change of the user's may allow it.
    ///
    /// - Throws: `FlowStoreError.noSuchLine` when `flow` has no skill folder with its id: a file is
    ///   never written into a skill folder made again.
    private func skillChange(of shown: FlowLine, in flow: String) throws(FlowStoreError) -> SkillChange {
        guard case .skill = shown.kind else { throw .noSuchLine(flow: flow, line: shown.id) }
        let manifest = try manifestForChange(try existingFlow(flow))
        guard
            let item = FlowLayout(folder: flowFolder(flow), sets: manifest.sets.map(\.id), reserved: reservedNames)
                .item(shown.id),
            item.isSkillFolder
        else { throw .noSuchLine(flow: flow, line: shown.id) }
        let before: FlowLine
        do throws(FlowFileError) {
            before = try readSkillFolder(item.url, id: shown.id).0
        } catch {
            throw .writeFailed(path: PathKey.plain(item.url), reason: error.message)
        }
        guard case .skill(let skill) = before.kind else { throw .noSuchLine(flow: flow, line: shown.id) }
        let approval = FlowApprovals.key(for: before, inFlow: flow, loading: loading)
        let waiting = approval.map { !loadedApprovals().keys.contains($0) } ?? false
        let approves = !waiting && approval == FlowApprovals.key(for: shown, inFlow: flow, loading: loading)
        return SkillChange(item: item, before: before, skill: skill, approves: approves)
    }

    /// Keeps the skill `change` left with `files` as this store's own; for a change of the user's
    /// allows what it runs when `change` may, and otherwise leaves it waiting, changed outside Drakkar.
    private func settle(_ change: SkillChange, files: [FlowSkillFile], approvedByUser: Bool, in flow: String)
        throws(FlowStoreError)
    {
        // From what the store knew, not from the disk just read: an edit of SKILL.md's header that
        // landed before the watcher saw it stays an outside change for `refresh()`.
        var after = known[flow]?.line(change.item.id) ?? change.before
        var skill: FlowSkill
        if case .skill(let known) = after.kind { skill = known } else { skill = change.skill }
        skill.files = files.sorted { $0.path < $1.path }
        after.kind = .skill(skill)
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

    /// Refuses a path no file of the skill folder `item` may have: absolute, climbing out with `..`,
    /// hidden, `SKILL.md` in any case, or through a symlink.
    private func checkFilePath(_ path: String, in item: FlowLayout.Item) throws(FlowStoreError) {
        guard FlowSkillFolder.isSafe(path), !FlowSkillFolder.passesSymlink(path, in: item.url) else {
            throw .invalidFilePath(path)
        }
    }

    /// Refuses `path` when the folder of `change` has a file or folder there, in any case, or a file
    /// where a folder on its way would go; `old` is the file being renamed to it.
    private func checkFree(_ path: String, in change: SkillChange, except old: String? = nil) throws(FlowStoreError) {
        let lower = path.lowercased()
        let clash = change.skill.files.contains { file in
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

    /// Refuses a change that would take the folder of `change` over ``FlowSkillFolder`` limits, which
    /// reading it would then refuse.
    private func checkSize(of change: SkillChange, adding bytes: Int, files: Int = 0) throws(FlowStoreError) {
        let total = change.skill.files.reduce(0) { $0 + $1.data.count } + bytes
        guard change.skill.files.count + files <= FlowSkillFolder.fileLimit, total <= FlowSkillFolder.byteLimit else {
            throw .writeFailed(
                path: PathKey.plain(change.item.url),
                reason: "a skill folder holds at most \(FlowSkillFolder.fileLimit) files and "
                    + "\(FlowSkillFolder.byteLimit >> 20) MB besides \(FlowFile.skillFileName)"
            )
        }
    }

    /// Makes the folders on the way to `path` inside the skill folder `item`, never the skill folder
    /// itself.
    private func makeFolders(to path: String, in item: FlowLayout.Item) throws(FlowStoreError) {
        var url = item.url
        for part in path.split(separator: "/").dropLast() {
            url = url.appending(path: String(part), directoryHint: .isDirectory)
            guard !FilePaths.isFolder(url) else { continue }
            do {
                try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
            } catch {
                throw .writeFailed(path: PathKey.plain(url), reason: error.localizedDescription)
            }
        }
    }
}
