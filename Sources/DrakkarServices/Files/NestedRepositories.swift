import Foundation

/// Finds git checkouts inside a folder from their `.git` entries, without running git.
package enum NestedRepositories {
    /// True when `folder` has a `.git` file, folder or link: a checkout of its own, not the files of the
    /// folder around it.
    package static func holdsRepository(_ folder: URL) -> Bool {
        holdsRepository(atPath: folder.path(percentEncoded: false))
    }

    /// True when the folder at `path` has a `.git` file, folder or link.
    package static func holdsRepository(atPath path: String) -> Bool {
        var info = stat()
        let folder = path.hasSuffix("/") ? String(path.dropLast()) : path
        return lstat(folder + "/.git", &info) == 0
    }

    /// Returns the repositories on the first level of `folder`, by name.
    ///
    /// A repository is a real folder (not a link) with a `.git` folder, or a `.git` file pointing to a git
    /// directory of its own. A submodule is not one: its `.git` file points into a `modules` folder of
    /// another repository, or `.gitmodules` of `folder` names it. Nor is a linked worktree: its `.git` file
    /// points into `worktrees` of another repository's git directory.
    package static func firstLevel(in folder: URL) -> [URL] {
        let root = folder.path(percentEncoded: false)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: root) else { return [] }
        let submodules = submodulePaths(in: folder)
        var found: [URL] = []
        for name in names where name != ".git" && !submodules.contains(name) {
            let item = folder.appending(path: name, directoryHint: .isDirectory)
            var info = stat()
            // Without the trailing `/`, which would follow a link.
            let path = folder.appending(path: name, directoryHint: .notDirectory).path(percentEncoded: false)
            guard lstat(path, &info) == 0, (info.st_mode & S_IFMT) == S_IFDIR else {
                continue
            }
            if isOwnRepository(item) { found.append(item) }
        }
        return found.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
    }

    /// Whether `folder` holds a repository with a git directory of its own: not a submodule or a linked worktree.
    private static func isOwnRepository(_ folder: URL) -> Bool {
        let entry = folder.appending(path: ".git").path(percentEncoded: false)
        var info = stat()
        guard lstat(entry, &info) == 0 else { return false }
        switch info.st_mode & S_IFMT {
        case S_IFDIR:
            return true
        case S_IFREG:
            guard let gitdir = gitdir(in: entry, of: folder) else { return false }
            let components = gitdir.standardizedFileURL.pathComponents
            if components.contains("modules") { return false }
            return components.dropLast().last != "worktrees"
        default:
            return false
        }
    }

    /// The git directory a `.git` file names (`gitdir: <path>`), relative paths taken from `folder`.
    private static func gitdir(in file: String, of folder: URL) -> URL? {
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return nil }
        let prefix = "gitdir:"
        guard let line = text.split(whereSeparator: \.isNewline).first, line.hasPrefix(prefix) else { return nil }
        let path = line.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
        guard !path.isEmpty else { return nil }
        return path.hasPrefix("/")
            ? URL(filePath: path, directoryHint: .isDirectory)
            : folder.appending(path: path, directoryHint: .isDirectory)
    }

    /// The first-level folders `.gitmodules` of `folder` names as submodules.
    private static func submodulePaths(in folder: URL) -> Set<String> {
        let file = folder.appending(path: ".gitmodules").path(percentEncoded: false)
        guard let text = try? String(contentsOfFile: file, encoding: .utf8) else { return [] }
        var paths = Set<String>()
        for line in text.split(whereSeparator: \.isNewline) {
            let parts = line.split(separator: "=", maxSplits: 1)
            guard parts.count == 2, parts[0].trimmingCharacters(in: .whitespaces) == "path" else { continue }
            var path = parts[1].trimmingCharacters(in: .whitespaces)
            if path.hasPrefix("\""), path.hasSuffix("\""), path.count >= 2 {
                path = String(path.dropFirst().dropLast())
            }
            if path.hasSuffix("/") { path.removeLast() }
            if !path.isEmpty, !path.contains("/") { paths.insert(path) }
        }
        return paths
    }
}
