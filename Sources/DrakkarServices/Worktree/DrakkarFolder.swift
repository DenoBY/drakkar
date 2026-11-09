import DrakkarModel
import Foundation

/// The repository's `.drakkar/workspace/` folder: scripts that setup and teardown call, next to `workspace.json`.
///
/// Only this folder goes to workspaces; the rest of `.drakkar/` is neither read nor changed.
package enum DrakkarFolder {
    /// The top-level entry that holds the folder, for what compares the entries of a workspace's folder.
    package static let name = PlainRootCopies.drakkarName
    /// The folder, relative to the repository root.
    package static let workspacePath = WorkspaceConfig.folderPath
    /// The fingerprint of a file that could not be read; no SHA-256 looks like it.
    static let unreadable = "unreadable"
    /// Most files read under `.drakkar/workspace/`: a link to a big folder must not make Drakkar hash a disk.
    static let fileLimit = 1000

    /// SHA-256 of every file under `.drakkar/workspace/` except `workspace.json`, by path from the root.
    ///
    /// Links are followed, files and folders alike, so a script kept elsewhere and linked in is covered
    /// by its content. A file that cannot be read, or a folder past ``fileLimit`` files, gets
    /// ``unreadable``: ``problem(in:)`` then stops the commands, since nobody saw what would run.
    package static func fingerprints(in project: URL) -> [String: String] {
        var result = contents(in: project)
        result[WorkspaceConfig.relativePath] = nil
        return result
    }

    /// The files under `.drakkar/workspace/`, by path from the root (`.drakkar/workspace/lib.sh`), `workspace.json`
    /// too, sorted.
    ///
    /// Links are followed as ``fingerprints(in:)`` follows them; the list stops at ``fileLimit`` files.
    /// Finder's `.DS_Store` is no file of the folder's: it alone neither makes scripts nor hides the folder.
    static func files(in project: URL) -> [String] {
        walk(project).files.keys.filter { !$0.hasSuffix("/.DS_Store") }.sorted()
    }

    /// Where a teardown moves a workspace's own `.drakkar/workspace/` before the approved copy takes its place;
    /// `-2`, `-3`… follow when it is taken.
    static let keptName = ".drakkar.kept"

    /// Returns true for the folder or a path inside it, relative to the repository root as git prints it, or
    /// for `.drakkar` itself: a link there is what ``entry(in:)`` replaces with the folder.
    static func contains(_ path: String) -> Bool {
        path == name || path == workspacePath || path.hasPrefix(workspacePath + "/")
    }

    /// What goes when the folder of `workspace` goes: the folder, or `.drakkar` when that is a link, since going
    /// through the link would change what it leads to.
    static func entry(in workspace: URL) -> URL {
        let holder = workspace.appending(path: name)
        let isLink =
            (try? FileManager.default.destinationOfSymbolicLink(atPath: holder.path(percentEncoded: false))) != nil
        return isLink ? holder : workspace.appending(path: workspacePath)
    }

    /// Removes `.drakkar` of `workspace` when nothing but Finder's file is left in it.
    ///
    /// - Throws: The error of removing it.
    static func removeHolderIfEmpty(in workspace: URL) throws {
        let holder = workspace.appending(path: name)
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: holder.path(percentEncoded: false)),
            entries.allSatisfy({ $0 == ".DS_Store" })
        else { return }
        try FileManager.default.removeItem(at: holder)
    }

    /// Returns true for a folder a teardown moved aside, `.drakkar.kept` or `.drakkar.kept-<n>`, or a path
    /// inside one, as git prints it.
    static func isSetAside(_ path: String) -> Bool {
        guard let first = path.split(separator: "/").first, first.hasPrefix(keptName) else { return false }
        let rest = first.dropFirst(keptName.count)
        guard !rest.isEmpty else { return true }
        let number = rest.dropFirst()
        return rest.first == "-" && !number.isEmpty && number.allSatisfy { $0.isASCII && $0.isNumber }
    }

    /// Why commands with these fingerprints must not run, `nil` when every file was read.
    package static func problem(in fingerprints: [String: String]) -> String? {
        let unread = fingerprints.filter { $0.value == unreadable }.keys.sorted()
        guard let first = unread.first else { return nil }
        return "Drakkar could not read \(first) to check it against what you approved."
    }

    /// Makes a workspace's `.drakkar/workspace/` the main checkout's, so the approved scripts are the ones that run.
    ///
    /// A folder that already matches is left alone, links and all, so a clean workspace shows no change.
    /// Otherwise it is replaced by a copy of the main checkout's files with links resolved: a file only
    /// the workspace's branch has could be called by an approved script, and a link would read the
    /// branch's target. Nothing happens when the main checkout has no `.drakkar/workspace/` or the workspace
    /// folder is gone.
    ///
    /// - Returns: The files that could not be copied.
    @concurrent
    static func mirror(from project: URL, to workspace: URL) async -> [FailedCopy] {
        let fileManager = FileManager.default
        let source = project.appending(path: workspacePath, directoryHint: .isDirectory)
        let destination = workspace.appending(path: workspacePath, directoryHint: .isDirectory)
        var isFolder: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path(percentEncoded: false), isDirectory: &isFolder),
            isFolder.boolValue, fileManager.fileExists(atPath: workspace.path(percentEncoded: false))
        else { return [] }
        let files = walk(project)
        guard files.complete, contents(of: files) != contents(in: workspace) else { return [] }
        do {
            let replaced = entry(in: workspace)
            if (try? fileManager.destinationOfSymbolicLink(atPath: replaced.path(percentEncoded: false))) != nil
                || fileManager.fileExists(atPath: replaced.path(percentEncoded: false))
            {
                try fileManager.removeItem(at: replaced)
            }
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            return [FailedCopy(path: workspacePath, reason: error.localizedDescription)]
        }
        var failures: [FailedCopy] = []
        for (path, file) in files.files.sorted(by: { $0.key < $1.key }) {
            let to = workspace.appending(path: path)
            do {
                try fileManager.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                // The resolved file, so a link's target is copied as a plain file with its mode.
                try fileManager.copyItem(at: file, to: to)
            } catch {
                failures.append(FailedCopy(path: path, reason: error.localizedDescription))
            }
        }
        return failures
    }

    /// SHA-256 of every file under `.drakkar/workspace/`, `workspace.json` too.
    static func contents(in root: URL) -> [String: String] {
        let files = walk(root)
        var result = contents(of: files)
        if !files.complete { result[workspacePath] = unreadable }
        return result
    }

    private static func contents(of files: Walk) -> [String: String] {
        files.files.mapValues { file in
            guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else {
                return unreadable
            }
            return data.sha256Hex
        }
    }

    /// The files under `.drakkar/workspace/` of `root`.
    private struct Walk {
        /// The file with links resolved, by path from `root`.
        var files: [String: URL] = [:]
        /// False when ``fileLimit`` stopped the walk.
        var complete = true
    }

    private static func walk(_ root: URL) -> Walk {
        var result = Walk()
        let folder = root.appending(path: workspacePath, directoryHint: .isDirectory)
        visit(folder, as: workspacePath, ancestors: [], into: &result)
        return result
    }

    /// Adds the files of `folder`, following links.
    ///
    /// A folder that holds one already on the way down is skipped: a link to a parent, such as the
    /// repository root, would loop or take in the whole repository with its `.git`.
    private static func visit(_ folder: URL, as relative: String, ancestors: [[String]], into result: inout Walk) {
        let fileManager = FileManager.default
        let real = folder.resolvingSymlinksInPath().standardizedFileURL
        let components = real.pathComponents
        guard !ancestors.contains(where: { $0.starts(with: components) }),
            let entries = try? fileManager.contentsOfDirectory(atPath: real.path(percentEncoded: false))
        else { return }
        let ancestors = ancestors + [components]
        for entry in entries.sorted() {
            guard result.complete else { return }
            let item = real.appending(path: entry)
            let path = "\(relative)/\(entry)"
            var isFolder: ObjCBool = false
            // A dangling link is no file: nothing could run it.
            guard fileManager.fileExists(atPath: item.path(percentEncoded: false), isDirectory: &isFolder) else {
                continue
            }
            if isFolder.boolValue {
                visit(item, as: path, ancestors: ancestors, into: &result)
            } else if result.files.count >= fileLimit {
                result.complete = false
            } else {
                result.files[path] = item.resolvingSymlinksInPath()
            }
        }
    }
}
