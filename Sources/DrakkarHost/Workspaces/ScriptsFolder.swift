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

/// A project's `.drakkar/workspace/` on the host's disk: the scripts that setup and teardown call, next to
/// `workspace.json`.
enum ScriptsFolder {
    /// The fingerprint of a file that could not be read.
    static let unreadable = DrakkarFolder.unreadable
    /// Most files read under `.drakkar/workspace/`: a link to a big folder must not make the host hash a disk.
    static let fileLimit = 1000

    /// SHA-256 of every file under `.drakkar/workspace/` except `workspace.json`, by path from the root.
    ///
    /// Links are followed, files and folders alike, so a script kept elsewhere and linked in is covered by its
    /// content. A file that cannot be read, or a folder past ``fileLimit`` files, gets ``unreadable``: nobody saw
    /// what would run.
    static func fingerprints(in project: URL) -> [String: String] {
        var result = contents(in: project)
        result[WorkspaceConfig.relativePath] = nil
        return result
    }

    /// The files under `.drakkar/workspace/`, by path from the root, `workspace.json` too, sorted, without Finder's
    /// `.DS_Store`: it alone neither makes scripts nor hides the folder.
    static func files(in project: URL) -> [String] {
        walk(project).files.keys.filter { !$0.hasSuffix("/.DS_Store") }.sorted()
    }

    /// What goes when the folder of `workspace` goes: the folder, or `.drakkar` when that is a link, since going
    /// through the link would change what it leads to.
    static func entry(in workspace: URL) -> URL {
        let holder = workspace.appending(path: PlainRootCopies.drakkarName)
        let isLink = DiskFiles.linkDestination(holder.path(percentEncoded: false)) != nil
        return isLink ? holder : workspace.appending(path: WorkspaceConfig.folderPath)
    }

    /// SHA-256 of every file under `.drakkar/workspace/`, `workspace.json` too.
    static func contents(in root: URL) -> [String: String] {
        let files = walk(root)
        var result = contents(of: files)
        if !files.complete { result[WorkspaceConfig.folderPath] = unreadable }
        return result
    }

    private static func contents(of files: Walk) -> [String: String] {
        files.files.mapValues { file in
            guard let data = FileManager.default.contents(atPath: file) else { return unreadable }
            return SHA256Digest.hex(of: data)
        }
    }

    /// The files under `.drakkar/workspace/` of a root.
    struct Walk {
        /// The file with links resolved, by path from the root.
        var files: [String: String] = [:]
        /// False when ``fileLimit`` stopped the walk.
        var complete = true
    }

    static func walk(_ root: URL) -> Walk {
        var result = Walk()
        let folder = root.appending(path: WorkspaceConfig.folderPath, directoryHint: .isDirectory)
        visit(folder.path(percentEncoded: false), as: WorkspaceConfig.folderPath, ancestors: [], into: &result)
        return result
    }

    /// Adds the files of `folder`, following links.
    ///
    /// A folder that holds one already on the way down is skipped: a link to a parent, such as the repository root,
    /// would loop or take in the whole repository with its `.git`.
    private static func visit(_ folder: String, as relative: String, ancestors: [[Substring]], into result: inout Walk)
    {
        let real = DiskFiles.realPath(folder)
        let components = real.split(separator: "/")
        guard !ancestors.contains(where: { $0.starts(with: components) }),
            let entries = try? FileManager.default.contentsOfDirectory(atPath: real)
        else { return }
        let ancestors = ancestors + [components]
        for entry in entries.sorted() {
            guard result.complete else { return }
            let item = real.hasSuffix("/") ? real + entry : real + "/" + entry
            let path = "\(relative)/\(entry)"
            var info = stat()
            // A dangling link is no file: nothing could run it.
            guard stat(item, &info) == 0 else { continue }
            if info.st_mode & S_IFMT == S_IFDIR {
                visit(item, as: path, ancestors: ancestors, into: &result)
            } else if result.files.count >= fileLimit {
                result.complete = false
            } else {
                result.files[path] = DiskFiles.realPath(item)
            }
        }
    }
}
