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

extension DiskFiles {
    package func list(in root: URL, isRepository: Bool, excluded: ExcludedFolders) async throws -> FileListing {
        guard isRepository else { return try Self.walk(root, excluded: excluded) }
        let files = try await git(["ls-files", "-z", "--cached", "--others", "--exclude-standard"], in: root)
        let ignored = try await git(
            ["ls-files", "-z", "--others", "--ignored", "--exclude-standard", "--directory"],
            in: root
        )
        // A file deleted from disk but still in the index is listed by --cached; the tree shows disk.
        let existing = GitParser.paths(files).filter { path in
            FileManager.default.fileExists(atPath: root.appending(path: path).path(percentEncoded: false))
        }
        return FileListing(files: Array(Set(existing)).sorted(), ignored: GitParser.paths(ignored))
    }

    package func list(in root: URL, leavingOut folders: Set<String>, excluded: ExcludedFolders) async throws
        -> FileListing
    {
        try Self.walk(root, leavingOut: folders, excluded: excluded)
    }

    package func entries(of folder: URL) async throws -> [FolderEntry] {
        let path = folder.path(percentEncoded: false)
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: path)
        } catch {
            switch FileFailure.code(of: error) {
            case ENOENT: throw ProjectFilesError.notFound(path)
            case EACCES, EPERM: throw ProjectFilesError.permissionDenied(path)
            default: throw ProjectFilesError.failed(FileFailure.text(of: error))
            }
        }
        let base = path.hasSuffix("/") ? path : path + "/"
        let home = Self.realPath(path)
        return names.compactMap { name -> FolderEntry? in
            guard !NoisePaths.alwaysHidden.contains(name) else { return nil }
            let item = base + name
            var info = stat()
            guard lstat(item, &info) == 0, info.st_mode & S_IFMT == S_IFLNK else {
                let isFolder = info.st_mode & S_IFMT == S_IFDIR
                return FolderEntry(name: name, isFolder: isFolder, hasEntries: !isFolder || Self.hasEntries(item))
            }
            let isFolder = stat(item, &info) == 0 && info.st_mode & S_IFMT == S_IFDIR
            let resolved = Self.realPath(item)
            // Loops are found by resolved path: a link to the folder itself or to one above it.
            let isLoop = isFolder && Self.isSameOrAbove(resolved, home)
            return FolderEntry(
                name: name,
                isFolder: isFolder,
                link: Self.linkDestination(item) ?? resolved,
                isLoop: isLoop,
                hasEntries: !isFolder || isLoop || Self.hasEntries(resolved)
            )
        }
    }

    /// Whether the folder at `path` holds an entry the tree shows; it stops at the first, so a large folder
    /// costs no more.
    ///
    /// A folder that cannot be read counts as full: the tree shows it, and says why when it opens.
    static func hasEntries(_ path: String) -> Bool {
        guard let stream = opendir(path) else { return true }
        defer { closedir(stream) }
        while let entry = readdir(stream) {
            guard let name = entryName(entry) else { return true }
            if name != ".", name != "..", !NoisePaths.alwaysHidden.contains(name) { return true }
        }
        return false
    }

    /// Returns the bytes `folder` and everything under it take on the disk, links not followed.
    ///
    /// What cannot be read counts as nothing; `nil` when nothing is at `folder`.
    func folderSize(of folder: URL) -> Int64? {
        var info = stat()
        let path = folder.path(percentEncoded: false)
        guard lstat(path, &info) == 0 else { return nil }
        return Self.diskBytes(at: path, info)
    }

    private static func diskBytes(at path: String, _ info: stat) -> Int64 {
        var total = Int64(info.st_blocks) * 512
        guard info.st_mode & S_IFMT == S_IFDIR, let stream = opendir(path) else { return total }
        defer { closedir(stream) }
        let folder = path.hasSuffix("/") ? path : path + "/"
        while let entry = readdir(stream) {
            guard let name = entryName(entry), name != ".", name != ".." else { continue }
            var inner = stat()
            guard lstat(folder + name, &inner) == 0 else { continue }
            total += diskBytes(at: folder + name, inner)
        }
        return total
    }

    /// The name of a folder entry `readdir` gave; `nil` when it is not UTF-8.
    private static func entryName(_ entry: UnsafeMutablePointer<dirent>) -> String? {
        withUnsafeBytes(of: entry.pointee.d_name) { bytes in
            String(validating: bytes.prefix { $0 != 0 }, as: UTF8.self)
        }
    }

    /// Whether `folder` is `inner` or one of the folders above it; both are resolved absolute paths.
    static func isSameOrAbove(_ folder: String, _ inner: String) -> Bool {
        let folder = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        let inner = inner.hasSuffix("/") ? String(inner.dropLast()) : inner
        return inner == folder || inner.hasPrefix(folder + "/")
    }

    package func ignoredFiles(
        _ entries: [String],
        in root: URL,
        limit: Int,
        excluded: ExcludedFolders?
    ) async throws -> [String] {
        try Self.walkIgnored(entries, in: root.path(percentEncoded: false), limit: limit, excluded: excluded)
    }

    /// Lists the files of the ignored `entries` one level at a time across all of them, so a file near the
    /// root comes before the deep contents of a big folder, such as build output, use up `limit`.
    private static func walkIgnored(
        _ entries: [String],
        in root: String,
        limit: Int,
        excluded: ExcludedFolders?
    ) throws -> [String] {
        let base = root.hasSuffix("/") ? root : root + "/"
        var files: [String] = []
        var folders: [String] = []
        for entry in entries where !(excluded?.isExcluded(entry) ?? false) {
            if entry.hasSuffix("/") {
                if !holdsRepository(base + entry) { folders.append(entry) }
            } else if !NoisePaths.alwaysHidden.contains(lastComponent(of: entry)) {
                files.append(entry)
            }
        }
        var next = 0
        while next < folders.count, files.count < limit {
            try Task.checkCancellation()
            readFolder(folders[next], in: base, excluded: excluded, files: &files, folders: &folders)
            next += 1
        }
        return Array(files.prefix(limit))
    }

    /// Appends the regular files and folders of the ignored folder `folder` to `files` and `folders`.
    ///
    /// Folders of `excluded` are not appended. Links are neither: they are not followed.
    private static func readFolder(
        _ folder: String,
        in base: String,
        excluded: ExcludedFolders?,
        files: inout [String],
        folders: inout [String]
    ) {
        let path = base + folder
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return }
        for name in names.sorted() where !NoisePaths.alwaysHidden.contains(name) {
            var info = stat()
            guard lstat(path + name, &info) == 0 else { continue }
            switch info.st_mode & S_IFMT {
            case S_IFDIR:
                // A folder with its own `.git` is a nested worktree or repository, whoever made it.
                guard !holdsRepository(path + name) else { continue }
                let folder = folder + name + "/"
                if !(excluded?.isExcluded(folder) ?? false) { folders.append(folder) }
            case S_IFREG:
                files.append(folder + name)
            default:
                continue
            }
        }
    }

    /// True when the folder at `path` has a `.git` file, folder or link: a checkout of its own.
    static func holdsRepository(_ path: String) -> Bool {
        var info = stat()
        let folder = path.hasSuffix("/") ? String(path.dropLast()) : path
        return lstat(folder + "/.git", &info) == 0
    }

    private static func lastComponent(of path: String) -> String {
        path.split(separator: "/").last.map(String.init) ?? path
    }

    /// Lists a plain folder: the folders of `excluded`, such as `node_modules`, stand for ignored ones and are not
    /// entered, nor are the first-level `folders` left out; links are listed as files and not followed.
    static func walk(
        _ root: URL,
        leavingOut folders: Set<String> = [],
        excluded: ExcludedFolders = .standard
    ) throws -> FileListing {
        let path = root.path(percentEncoded: false)
        guard let stream = opendir(path) else {
            throw ProjectFilesError.failed("Cannot read \(root.lastPathComponent)")
        }
        closedir(stream)
        var listing = FileListing(files: [], ignored: [])
        let base = path.hasSuffix("/") ? path : path + "/"
        walk(base, relative: "", leavingOut: folders, excluded: excluded, into: &listing)
        listing.files.sort()
        listing.ignored.sort()
        return listing
    }

    private static func walk(
        _ base: String,
        relative: String,
        leavingOut folders: Set<String>,
        excluded: ExcludedFolders,
        into listing: inout FileListing
    ) {
        guard let stream = opendir(base + relative) else { return }
        defer { closedir(stream) }
        while let entry = readdir(stream) {
            guard let name = entryName(entry), name != ".", name != "..",
                !NoisePaths.alwaysHidden.contains(name)
            else { continue }
            let item = relative + name
            var info = stat()
            guard lstat(base + item, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else {
                listing.files.append(item)
                continue
            }
            if folders.contains(item) { continue }
            if excluded.isExcluded(item + "/") {
                listing.ignored.append(item + "/")
                continue
            }
            walk(base, relative: item + "/", leavingOut: folders, excluded: excluded, into: &listing)
        }
    }
}
