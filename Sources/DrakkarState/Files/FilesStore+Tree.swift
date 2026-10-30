import DrakkarServices
import Foundation

extension FilesStore {
    /// The absolute path of a tree row, for Copy path.
    package func absolutePath(_ path: String, in copy: URL? = nil) -> String {
        (copy ?? copyPath).appending(path: path).path(percentEncoded: false)
    }

    // MARK: - Rename

    /// Turns a row into a name field.
    package func beginRename(_ path: String) {
        newFileFolder = nil
        renaming = path
    }

    /// Leaves the name field without renaming.
    package func cancelRename() {
        renaming = nil
    }

    /// Renames a file or folder of the shown copy; open tabs follow it.
    package func rename(_ path: String, to name: String) async {
        renaming = nil
        let name = name.trimmingCharacters(in: .whitespaces)
        let old = (path as NSString).lastPathComponent
        guard !name.isEmpty, name != old, !name.contains("/") else { return }
        let copy = copyPath
        let parent = (path as NSString).deletingLastPathComponent
        let target = parent.isEmpty ? name : parent + "/" + name
        do {
            try await filesServices.files.move(copy.appending(path: path), to: copy.appending(path: target))
        } catch {
            fail("Could not rename \(old)", error)
            return
        }
        for document in tabs where document.copy == copy {
            let wasViewOnly = document.pictureKind?.isViewOnly == true
            if document.path == path {
                document.path = target
            } else if document.path.hasPrefix(path + "/") {
                document.path = target + document.path.dropFirst(path.count)
            }
            renamed(document, wasViewOnly: wasViewOnly)
        }
        if var open = expanded[copy], open.contains(path) {
            open.remove(path)
            open.insert(target)
            expanded[copy] = open
        }
        await refresh(copy, change: .folders([parent, target]))
    }

    // MARK: - New file

    /// Shows the New file row in a folder (`""` for the root).
    package func beginNewFile(in folder: String) {
        renaming = nil
        newFileFolder = folder
        guard !folder.isEmpty, expanded[copyPath, default: []].insert(folder).inserted else { return }
        readShown(under: folder, in: copyPath)
    }

    /// Leaves the New file row without creating anything.
    package func cancelNewFile() {
        newFileFolder = nil
    }

    /// Creates the file typed in the New file row and opens it; `a/b.py` makes the folder too.
    package func createFile(named name: String) async {
        guard let folder = newFileFolder else { return }
        newFileFolder = nil
        let name = name.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty, !name.hasPrefix("/"), !name.split(separator: "/").contains("..") else { return }
        let copy = copyPath
        let path = folder.isEmpty ? name : folder + "/" + name
        do {
            try await filesServices.files.createFile(copy.appending(path: path))
        } catch {
            fail("Could not create \(name)", error)
            return
        }
        await refresh(copy, change: .folders(Set([folder] + Self.parents(of: path))))
        open(path, in: copy)
    }

    // MARK: - Delete

    /// Asks before moving a file or folder to the Trash.
    package func requestDelete(_ row: FileTreeRow) {
        let copy = copyPath
        let closes = tabs.contains { $0.copy == copy && ($0.path == row.path || $0.path.hasPrefix(row.path + "/")) }
        let inside = row.isFolder ? files(in: row.path).count : 0
        deleteRequest = DeleteRequest(
            copy: copy,
            path: row.path,
            isFolder: row.isFolder,
            closesTabs: closes,
            fileCount: inside
        )
    }

    // MARK: - Folder contents

    /// The listed files under `folder` of the shown copy, sorted; ignored ones are not listed.
    package func files(in folder: String) -> [String] {
        let prefix = folder + "/"
        return (listings[copyPath]?.files ?? []).filter { $0.hasPrefix(prefix) }.sorted()
    }

    /// The first changed file under `folder` of the shown copy, by path; `nil` when nothing in it changed.
    package func firstChange(in folder: String) -> String? {
        let prefix = folder + "/"
        let marks = listings[copyPath]?.marks ?? [:]
        return marks.filter { $0.key.hasPrefix(prefix) && $0.value.isChange }.keys.min()
    }

    /// What Rollback… of the file or folder `path` of the shown copy finds to take back.
    package func rollback(of path: String, isFolder: Bool) -> TreeRollback {
        Self.rollback(of: path, isFolder: isFolder, marks: listings[copyPath]?.marks ?? [:])
    }

    /// What Rollback… of `path` finds among git's `marks` of the copy: a folder takes every file inside it.
    static func rollback(of path: String, isFolder: Bool, marks: [String: GitMark]) -> TreeRollback {
        let prefix = path + "/"
        let found = isFolder ? marks.filter { $0.key.hasPrefix(prefix) }.map(\.value) : marks[path].map { [$0] } ?? []
        if found.contains(where: { $0 == .modified || $0 == .added || $0 == .conflicted }) { return .available }
        return found.contains(.untracked) ? .untracked : .clean
    }

    /// Answers the Delete question.
    package func answerDelete(_ confirmed: Bool) async {
        guard let request = deleteRequest else { return }
        deleteRequest = nil
        guard confirmed else { return }
        do {
            try await filesServices.files.trash(request.copy.appending(path: request.path))
        } catch {
            fail("Could not move \((request.path as NSString).lastPathComponent) to the Trash", error)
            return
        }
        // Re-check after await: tabs may have changed while the file moved.
        for document in tabs
        where document.copy == request.copy
            && (document.path == request.path || document.path.hasPrefix(request.path + "/"))
        {
            // The user moved the file to the Trash: its tab goes with it, unsaved edits included.
            removeTab(document)
        }
        await refresh(request.copy, change: .folders([(request.path as NSString).deletingLastPathComponent]))
    }

    func fail(_ title: String, _ error: any Error) {
        project?.notice = .failure(title: title, detail: Self.describe(error))
    }
}
