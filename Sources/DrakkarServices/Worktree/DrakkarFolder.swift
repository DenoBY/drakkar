import CryptoKit
import DrakkarCore
import Foundation

/// The repository's `.drakkar/` folder: scripts that setup and teardown call, next to `workspace.json`.
package enum DrakkarFolder {
    /// The folder, relative to the repository root.
    package static let name = ".drakkar"
    /// The fingerprint of a file that could not be read; no SHA-256 looks like it.
    static let unreadable = "unreadable"
    /// Most files read under `.drakkar/`: a link to a big folder must not make Drakkar hash a disk.
    static let fileLimit = 1000

    /// SHA-256 of every file under `.drakkar/` except `workspace.json`, by path from the root.
    ///
    /// Links are followed, files and folders alike, so a script kept elsewhere and linked in is covered
    /// by its content. A file that cannot be read, or a folder past ``fileLimit`` files, gets
    /// ``unreadable``: ``problem(in:)`` then stops the commands, since nobody saw what would run.
    package static func fingerprints(in project: URL) -> [String: String] {
        var result = contents(in: project)
        result[WorkspaceConfig.relativePath] = nil
        return result
    }

    /// The files under `.drakkar/`, by path from the root (`.drakkar/lib.sh`), `workspace.json` too, sorted.
    ///
    /// Links are followed as ``fingerprints(in:)`` follows them; the list stops at ``fileLimit`` files.
    /// Finder's `.DS_Store` is no file of the folder's: it alone neither makes scripts nor hides the folder.
    static func files(in project: URL) -> [String] {
        walk(project).files.keys.filter { !$0.hasSuffix("/.DS_Store") }.sorted()
    }

    /// Where a teardown moves a workspace's own `.drakkar/` before the approved copy takes its place;
    /// `-2`, `-3`… follow when it is taken.
    static let keptName = ".drakkar.kept"

    /// Returns true for the folder or a path inside it, relative to the repository root as git prints it.
    static func contains(_ path: String) -> Bool {
        path == name || path.hasPrefix(name + "/")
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

    /// Makes a workspace's `.drakkar/` the main checkout's, so the approved scripts are the ones that run.
    ///
    /// A folder that already matches is left alone, links and all, so a clean workspace shows no change.
    /// Otherwise it is replaced by a copy of the main checkout's files with links resolved: a file only
    /// the workspace's branch has could be called by an approved script, and a link would read the
    /// branch's target. Nothing happens when the main checkout has no `.drakkar/` or the workspace
    /// folder is gone.
    ///
    /// - Returns: The files that could not be copied.
    @concurrent
    static func mirror(from project: URL, to workspace: URL) async -> [FailedCopy] {
        let fileManager = FileManager.default
        let source = project.appending(path: name, directoryHint: .isDirectory)
        let destination = workspace.appending(path: name, directoryHint: .isDirectory)
        var isFolder: ObjCBool = false
        guard fileManager.fileExists(atPath: source.path(percentEncoded: false), isDirectory: &isFolder),
            isFolder.boolValue, fileManager.fileExists(atPath: workspace.path(percentEncoded: false))
        else { return [] }
        let files = walk(project)
        guard files.complete, contents(of: files) != contents(in: workspace) else { return [] }
        do {
            if (try? fileManager.destinationOfSymbolicLink(atPath: destination.path(percentEncoded: false))) != nil
                || fileManager.fileExists(atPath: destination.path(percentEncoded: false))
            {
                try fileManager.removeItem(at: destination)
            }
            try fileManager.createDirectory(at: destination, withIntermediateDirectories: true)
        } catch {
            return [FailedCopy(path: name, reason: error.localizedDescription)]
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

    /// SHA-256 of every file under `.drakkar/`, `workspace.json` too.
    static func contents(in root: URL) -> [String: String] {
        let files = walk(root)
        var result = contents(of: files)
        if !files.complete { result[name] = unreadable }
        return result
    }

    private static func contents(of files: Walk) -> [String: String] {
        files.files.mapValues { file in
            guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else {
                return unreadable
            }
            return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        }
    }

    /// The files under `.drakkar/` of `root`.
    private struct Walk {
        /// The file with links resolved, by path from `root`.
        var files: [String: URL] = [:]
        /// False when ``fileLimit`` stopped the walk.
        var complete = true
    }

    private static func walk(_ root: URL) -> Walk {
        var result = Walk()
        visit(root.appending(path: name, directoryHint: .isDirectory), as: name, ancestors: [], into: &result)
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
