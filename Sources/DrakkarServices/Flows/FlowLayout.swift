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
        ///
        /// `url` never ends in `/`, a skill folder's neither: with the slash a path names a
        /// symlink's target, and a move or a removal would take the user's real folder.
        init(id: String, folder: String?, isSkillFolder: Bool, in flowFolder: URL) {
            self.id = id
            self.folder = folder
            self.isSkillFolder = isSkillFolder
            let parent = folder.map { flowFolder.appending(path: $0, directoryHint: .isDirectory) } ?? flowFolder
            let name = isSkillFolder ? id : FlowFile.fileName(of: id)
            url = parent.appending(path: name, directoryHint: .notDirectory)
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
    /// Where each line's item is in `items`, by id.
    private var index: [String: Int] = [:]
    /// The words no line name may start with.
    private let reserved: [String]

    /// Reads where the lines of the flow folder `folder` are.
    ///
    /// - Parameters:
    ///   - folder: The flow's folder.
    ///   - sets: The set ids of its `flow.json`, in order.
    ///   - reserved: The words no line name may start with (``FlowSlug/isValid(_:reserved:)``).
    init(folder: URL, sets: [String], reserved: [String]) {
        self.reserved = reserved
        var setFolders: [String: URL] = [:]
        var others: [URL] = []
        for entry in Self.visibleItems(in: folder) where Self.isFolder(entry) {
            let name = entry.lastPathComponent
            if Self.isSkillFolder(entry) {
                // A SKILL.md put into a set's folder hides the set's lines in it; other files of a
                // skill are no lines of the set.
                let lines = sets.contains(name) ? Self.lineCount(in: entry, naming: name, reserved: reserved) : 0
                if lines > 0 {
                    problems.append(
                        Problem(
                            path: "\(name)/\(FlowFile.skillFileName)",
                            message: "this \(FlowFile.skillFileName) makes \(name)/ a skill, so the "
                                + "\(Self.count(lines)) of the set \(name) in it \(lines == 1 ? "is" : "are") not read",
                            isSkipped: true
                        )
                    )
                }
            } else if sets.contains(name) {
                setFolders[name] = entry
            } else {
                others.append(entry)
            }
        }
        add(in: folder, set: nil, flowFolder: folder)
        for other in others {
            problems.append(Self.unknownFolder(other, sets: sets, reserved: reserved))
        }
        for set in sets {
            guard let setFolder = setFolders[set] else { continue }
            add(in: setFolder, set: set, flowFolder: folder)
        }
    }

    /// The problem of a folder at the root that is neither a skill folder nor a set's.
    private static func unknownFolder(_ folder: URL, sets: [String], reserved: [String]) -> Problem {
        let name = folder.lastPathComponent
        let lines = lineCount(in: folder, reserved: reserved)
        let message: String
        if let set = sets.first(where: { $0.lowercased() == name.lowercased() }) {
            // On a case-insensitive disk Planning/ is where planning/ would be; it is not read.
            message =
                "the folder is named unlike the set \(set) in \(FlowFile.manifestName), so nothing in it is read; "
                + "rename it to \(set)"
        } else if lines > 0 {
            message =
                "the folder is not a set in \(FlowFile.manifestName), so its \(count(lines)) "
                + "\(lines == 1 ? "is" : "are") not read; \(lines == 1 ? "it is" : "they are") still on disk — "
                + "add the set back or move \(lines == 1 ? "it" : "them") out"
        } else {
            message =
                "the folder has no \(FlowFile.skillFileName) and is not a set in \(FlowFile.manifestName), "
                + "so nothing in it is read"
        }
        return Problem(path: name, message: message, isSkipped: true)
    }

    /// How many lines `folder` holds: files and skill folders with kebab-case names whose header
    /// reads as a line, never `SKILL.md`; with `set`, only those naming it.
    ///
    /// A note or a reference file that is no line is not counted, so no issue says one is hidden.
    private static func lineCount(in folder: URL, naming set: String? = nil, reserved: [String]) -> Int {
        visibleItems(in: folder).count { entry in
            let id: String
            let file: URL
            if isFolder(entry) {
                guard isSkillFolder(entry) else { return false }
                id = entry.lastPathComponent
                file = entry.appending(path: FlowFile.skillFileName, directoryHint: .notDirectory)
            } else {
                guard entry.pathExtension == FlowFile.lineExtension else { return false }
                id = entry.deletingPathExtension().lastPathComponent
                file = entry
            }
            guard FlowSlug.isValid(id, reserved: reserved), let data = try? Data(contentsOf: file),
                let line = try? FlowFile.parseLine(data, id: id, reserved: reserved)
            else { return false }
            return set.map { line.set == $0 } ?? true
        }
    }

    /// `1 line`, `2 lines`.
    private static func count(_ lines: Int) -> String {
        lines == 1 ? "1 line" : "\(lines) lines"
    }

    /// The item of line `id`.
    func item(_ id: String) -> Item? {
        index[id].map { items[$0] }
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
            guard FlowSlug.isValid(name, reserved: reserved) else {
                problems.append(
                    Problem(
                        path: prefix + name,
                        message:
                            "the folder name is not kebab-case; rename it to \(FlowSlug.make(from: name, reserved: reserved))"
                    )
                )
                continue
            }
            place(Item(id: name, folder: set, isSkillFolder: true, in: flowFolder))
        }
        for entry in entries where !Self.isFolder(entry) && entry.pathExtension == FlowFile.lineExtension {
            let id = entry.deletingPathExtension().lastPathComponent
            guard FlowSlug.isValid(id, reserved: reserved) else {
                let suggestion = FlowFile.fileName(of: FlowSlug.make(from: id, reserved: reserved))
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
            index[item.id] = items.count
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
    /// A symlink stays where it is, and so does a line in or for a set folder that is a symlink: a
    /// relative link would point elsewhere from another folder, and a linked set folder (kept in
    /// dotfiles) is the user's to arrange.
    /// ``moveProblem(_:to:in:)`` says what else keeps a line where it is.
    ///
    /// - Returns: The item where it is now.
    /// - Throws: `MoveError` when it cannot move; it is then where it was.
    static func move(_ item: Item, to folder: String?, in flowFolder: URL) throws(MoveError) -> Item {
        guard item.folder != folder else { return item }
        if let reason = moveProblem(item, to: folder, in: flowFolder) {
            throw MoveError(reason: reason)
        }
        let moved = Item(id: item.id, folder: folder, isSkillFolder: item.isSkillFolder, in: flowFolder)
        let source = plainPath(item.url)
        let from = item.url.deletingLastPathComponent()
        let parent = moved.url.deletingLastPathComponent()
        let created = !FileManager.default.fileExists(atPath: plainPath(parent))
        do {
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
        } catch {
            throw MoveError(reason: error.localizedDescription)
        }
        // Never over a file or folder already there.
        guard renamex_np(source, plainPath(moved.url), UInt32(RENAME_EXCL)) == 0 else {
            let reason = String(cString: strerror(errno))
            if created { removeIfEmpty(parent) }
            throw MoveError(reason: reason)
        }
        if item.folder != nil {
            removeIfEmpty(from)
        }
        return moved
    }

    /// Why `item` cannot move into `folder` of the flow folder `flowFolder` (`nil` for its root),
    /// `nil` when it can: `planning/plan is a symlink`.
    ///
    /// It refuses a symlink, a move into or out of a symlinked set folder, a destination that is a
    /// skill folder (whatever a caller read before, a line never lands inside a skill), and a name
    /// already taken there, in any case, as a case-insensitive disk sees it.
    static func moveProblem(_ item: Item, to folder: String?, in flowFolder: URL) -> String? {
        guard item.folder != folder else { return nil }
        guard !isSymlink(item.url) else { return "\(item.path) is a symlink" }
        let moved = Item(id: item.id, folder: folder, isSkillFolder: item.isSkillFolder, in: flowFolder)
        let from = item.url.deletingLastPathComponent()
        let parent = moved.url.deletingLastPathComponent()
        let root = flowFolder.standardizedFileURL
        for set in [from, parent] where set.standardizedFileURL != root && isSymlink(set) {
            return "\(item.path) is in or for a symlinked folder, \(set.lastPathComponent)/"
        }
        if parent.standardizedFileURL != root, isSkillFolder(parent) {
            return "\(parent.lastPathComponent)/ is a skill folder"
        }
        let name = moved.url.lastPathComponent.lowercased()
        let names = (try? FileManager.default.contentsOfDirectory(atPath: plainPath(parent))) ?? []
        if let taken = names.first(where: { $0.lowercased() == name }) {
            return "\(moved.folder.map { "\($0)/" } ?? "")\(taken) is already there"
        }
        return nil
    }

    /// The path of `url` without a trailing `/`, so it names a symlink itself, not its target.
    static func plainPath(_ url: URL) -> String {
        var path = url.path(percentEncoded: false)
        while path.count > 1, path.hasSuffix("/") {
            path.removeLast()
        }
        return path
    }

    /// Whether `url` itself is a symlink, not following it.
    static func isSymlink(_ url: URL) -> Bool {
        let type = (try? FileManager.default.attributesOfItem(atPath: plainPath(url)))?[.type] as? FileAttributeType
        return type == .typeSymbolicLink
    }

    /// Removes `folder` when nothing is left in it but Finder's `.DS_Store`; never a symlink.
    static func removeIfEmpty(_ folder: URL) {
        let path = plainPath(folder)
        guard !isSymlink(folder), let names = try? FileManager.default.contentsOfDirectory(atPath: path),
            names.allSatisfy({ $0 == ".DS_Store" })
        else { return }
        try? FileManager.default.removeItem(atPath: path)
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
    ///
    /// A symlinked `folder` is listed at its target, the items named inside `folder` as it is.
    static func visibleItems(in folder: URL) -> [URL] {
        let target = folder.resolvingSymlinksInPath().path(percentEncoded: false)
        let names = (try? FileManager.default.contentsOfDirectory(atPath: target)) ?? []
        return names.filter { !$0.hasPrefix(".") }.sorted().map {
            folder.appending(path: $0, directoryHint: .notDirectory)
        }
    }
}
