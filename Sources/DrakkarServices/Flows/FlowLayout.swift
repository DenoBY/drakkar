import DrakkarCore
import Foundation

/// Where the lines of one flow are on disk: files and skill folders at the root of the flow's
/// folder, or in the folder of one of its sets.
///
/// A set folder is a direct subfolder named by a set of `flow.json`, without a `SKILL.md`. A line's
/// set is its `set` key, not its folder: reading takes a line wherever it is, and ``move(_:to:in:)``
/// puts it in the folder of its set.
struct FlowLayout {
    /// The file or skill folder of one line.
    struct Item: Sendable, Hashable {
        var id: String
        /// The set folder it is in, `nil` at the root of the flow's folder.
        var folder: String?
        /// A folder with `SKILL.md`, rather than a `<id>.md` file.
        var isSkillFolder: Bool
        /// The file or the skill folder.
        var url: URL

        /// The item `id` would be in `folder` of the flow folder `flowFolder`.
        init(id: String, folder: String?, isSkillFolder: Bool, in flowFolder: URL) {
            self.id = id
            self.folder = folder
            self.isSkillFolder = isSkillFolder
            let parent = folder.map { flowFolder.appending(path: $0, directoryHint: .isDirectory) } ?? flowFolder
            url =
                isSkillFolder
                ? parent.appending(path: id, directoryHint: .isDirectory)
                : parent.appending(path: FlowFile.fileName(of: id), directoryHint: .notDirectory)
        }

        /// Its path inside the flow's folder: `plan-gate.md`, `planning/plan`.
        var path: String {
            let name = isSkillFolder ? id : FlowFile.fileName(of: id)
            return folder.map { "\($0)/\(name)" } ?? name
        }

        /// The file holding the line's text: the file itself, or the folder's `SKILL.md`.
        var file: URL {
            isSkillFolder ? url.appending(path: FlowFile.skillFileName, directoryHint: .notDirectory) : url
        }

        /// That file's path inside the flow's folder.
        var filePath: String {
            isSkillFolder ? "\(path)/\(FlowFile.skillFileName)" : path
        }
    }

    /// Something in the flow's folder that is not read as a line, by its path inside the folder.
    struct Problem: Sendable, Hashable {
        var path: String
        var message: String
        /// The flow is read without it, rather than keeping a last good version of it.
        var isSkipped = false
    }

    /// One item per line id, in reading order: the root first, then the set folders in the order
    /// of `flow.json`; skill folders before files in each.
    private(set) var items: [Item] = []
    private(set) var problems: [Problem] = []

    /// Reads where the lines of the flow folder `folder` are.
    ///
    /// - Parameters:
    ///   - folder: The flow's folder.
    ///   - sets: The set ids of its `flow.json`, in order.
    init(folder: URL, sets: [String]) {
        var setFolders: [String: URL] = [:]
        var others: [URL] = []
        for entry in Self.visibleItems(in: folder) where Self.isFolder(entry) && !Self.isSkillFolder(entry) {
            if sets.contains(entry.lastPathComponent) {
                setFolders[entry.lastPathComponent] = entry
            } else {
                others.append(entry)
            }
        }
        add(in: folder, set: nil, flowFolder: folder)
        for other in others {
            problems.append(
                Problem(
                    path: other.lastPathComponent,
                    message:
                        "the folder has no \(FlowFile.skillFileName) and is not a set in \(FlowFile.manifestName), "
                        + "so nothing in it is read",
                    isSkipped: true
                )
            )
        }
        for set in sets {
            guard let setFolder = setFolders[set] else { continue }
            add(in: setFolder, set: set, flowFolder: folder)
        }
    }

    /// The item of line `id`.
    func item(_ id: String) -> Item? {
        items.first { $0.id == id }
    }

    /// Adds the lines of `folder`, the flow's root or the folder of `set`.
    private mutating func add(in folder: URL, set: String?, flowFolder: URL) {
        let entries = Self.visibleItems(in: folder)
        let prefix = set.map { "\($0)/" } ?? ""
        for entry in entries where Self.isFolder(entry) {
            let name = entry.lastPathComponent
            guard Self.isSkillFolder(entry) else {
                // At the root these are the set folders and the unknown ones, reported by the caller.
                if set != nil {
                    problems.append(
                        Problem(
                            path: prefix + name,
                            message: "the folder has no \(FlowFile.skillFileName), so nothing in it is read",
                            isSkipped: true
                        )
                    )
                }
                continue
            }
            guard FlowSlug.isValid(name) else {
                problems.append(
                    Problem(
                        path: prefix + name,
                        message: "the folder name is not kebab-case; rename it to \(FlowSlug.make(from: name))"
                    )
                )
                continue
            }
            place(Item(id: name, folder: set, isSkillFolder: true, in: flowFolder))
        }
        for entry in entries where !Self.isFolder(entry) && entry.pathExtension == FlowFile.lineExtension {
            let id = entry.deletingPathExtension().lastPathComponent
            guard FlowSlug.isValid(id) else {
                let suggestion = FlowFile.fileName(of: FlowSlug.make(from: id))
                problems.append(
                    Problem(
                        path: prefix + entry.lastPathComponent,
                        message: "the file name is not kebab-case; rename it to \(suggestion)"
                    )
                )
                continue
            }
            place(Item(id: id, folder: set, isSkillFolder: false, in: flowFolder))
        }
    }

    /// Adds `item`, or reports it when an item read before has its id: ids are unique in the flow.
    private mutating func place(_ item: Item) {
        guard let first = self.item(item.id) else {
            items.append(item)
            return
        }
        let holder = first.isSkillFolder ? "the folder \(first.path)/" : "the file \(first.path)"
        problems.append(Problem(path: item.filePath, message: "\(holder) holds this line too; remove one"))
    }

    // MARK: - Moving

    /// Why a line was not moved.
    struct MoveError: Error, Sendable, Hashable {
        var reason: String
    }

    /// Moves `item` into `folder` of the flow folder `flowFolder` (`nil` for its root) with one
    /// `rename`, so the line is never in two places or none; the set folder it leaves is removed
    /// once empty.
    ///
    /// A symlink stays where it is: a relative one would point elsewhere from another folder.
    ///
    /// - Returns: The item where it is now.
    /// - Throws: `MoveError` when it cannot move; it is then where it was.
    static func move(_ item: Item, to folder: String?, in flowFolder: URL) throws(MoveError) -> Item {
        guard item.folder != folder else { return item }
        let moved = Item(id: item.id, folder: folder, isSkillFolder: item.isSkillFolder, in: flowFolder)
        let source = item.url.path(percentEncoded: false)
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: source)) != nil {
            throw MoveError(reason: "\(item.path) is a symlink")
        }
        let parent = moved.url.deletingLastPathComponent()
        let created = !FileManager.default.fileExists(atPath: parent.path(percentEncoded: false))
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        } catch {
            throw MoveError(reason: error.localizedDescription)
        }
        // Never over a file or folder already there.
        guard renamex_np(source, moved.url.path(percentEncoded: false), UInt32(RENAME_EXCL)) == 0 else {
            let reason = String(cString: strerror(errno))
            if created { removeIfEmpty(parent) }
            throw MoveError(reason: reason)
        }
        if item.folder != nil {
            removeIfEmpty(item.url.deletingLastPathComponent())
        }
        return moved
    }

    /// Removes `folder` when nothing is left in it but Finder's `.DS_Store`.
    static func removeIfEmpty(_ folder: URL) {
        let path = folder.path(percentEncoded: false)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path),
            names.allSatisfy({ $0 == ".DS_Store" })
        else { return }
        try? FileManager.default.removeItem(at: folder)
    }

    // MARK: - Files

    /// Whether `url` is a folder with a `SKILL.md`, following symlinks.
    static func isSkillFolder(_ url: URL) -> Bool {
        isFolder(url)
            && FileManager.default.fileExists(
                atPath: url.appending(path: FlowFile.skillFileName, directoryHint: .notDirectory)
                    .path(percentEncoded: false)
            )
    }

    /// Whether `url` is a folder, following symlinks.
    static func isFolder(_ url: URL) -> Bool {
        var isFolder: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isFolder)
            && isFolder.boolValue
    }

    /// The items of `folder` but hidden ones, by name.
    static func visibleItems(in folder: URL) -> [URL] {
        let items =
            (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey]))
            ?? []
        return items.filter { !$0.lastPathComponent.hasPrefix(".") }.sorted {
            $0.lastPathComponent < $1.lastPathComponent
        }
    }
}
