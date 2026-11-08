import DrakkarModel
import Foundation

/// The files of one working copy, as the Files tree and Open file list them.
package struct FileListing: Sendable, Hashable {
    /// Tracked files and new files git does not ignore, relative to the copy's root.
    package var files: [String]
    /// Ignored entries git reports, noise folders outside a repository; a folder ends with `/` and its
    /// contents are not listed.
    package var ignored: [String]

    package init(files: [String], ignored: [String] = []) {
        self.files = files
        self.ignored = ignored
    }
}

/// One entry of a folder read directly from disk.
package struct FolderEntry: Sendable, Hashable {
    package var name: String
    /// True for a folder, and for a symbolic link to one.
    package var isFolder: Bool
    /// Where a symbolic link points, as it was written (`../shared`); `nil` for anything else.
    package var link: String?
    /// A link to a folder that holds it (`loop → ..`): opening it would never end.
    package var isLoop: Bool
    /// False for a folder that holds nothing the tree shows, not even `.DS_Store`; true for anything else.
    package var hasEntries: Bool

    package init(name: String, isFolder: Bool, link: String? = nil, isLoop: Bool = false, hasEntries: Bool = true) {
        self.name = name
        self.isFolder = isFolder
        self.link = link
        self.isLoop = isLoop
        self.hasEntries = hasEntries
    }
}

/// What Find in files looks for.
package struct TextSearchRequest: Sendable, Hashable {
    /// The text, or a regular expression with ``isRegex``.
    package var pattern: String
    package var matchCase: Bool
    package var wholeWords: Bool
    package var isRegex: Bool
    /// Folder to search in, relative to the copy's root; `nil` for all of it.
    package var folder: String?
    /// File name pattern such as `*.py`; `nil` for every file.
    package var mask: String?
    /// Also searches the excluded folders such as `node_modules`; files git ignores are searched either way.
    package var includesExcluded: Bool
    /// Folders relative to the copy's root the search leaves out: the repositories of a folder of several,
    /// which are searched one by one, and the hidden worktrees.
    package var leftOut: [String]

    package init(
        pattern: String,
        matchCase: Bool = false,
        wholeWords: Bool = false,
        isRegex: Bool = false,
        folder: String? = nil,
        mask: String? = nil,
        includesExcluded: Bool = false,
        leftOut: [String] = []
    ) {
        self.pattern = pattern
        self.matchCase = matchCase
        self.wholeWords = wholeWords
        self.isRegex = isRegex
        self.folder = folder
        self.mask = mask
        self.includesExcluded = includesExcluded
        self.leftOut = leftOut
    }
}

/// What is on disk at a path.
package enum DiskSnapshot: Sendable, Hashable {
    case missing
    case bytes(Data)
    /// The file is larger than the reader takes: only its size was looked at, its bytes were not read.
    case tooLarge(bytes: Int)

    /// Bytes a snapshot reads at most by default: the editor opens nothing larger.
    package static let largestRead = TextReadLimit.bytes
}

/// How a conditional write ended.
package enum WriteOutcome: Sendable, Hashable {
    case written
    /// Nothing was written: the disk no longer holds what the caller expected.
    case changed(DiskSnapshot)
}

/// Why a file operation failed.
package enum ProjectFilesError: Error, Sendable, Hashable {
    /// Something is already at the path a new file or a rename wants.
    case alreadyExists(String)
    /// The file system refused; the message is its own.
    case failed(String)
    /// `git grep` stopped with an error, such as a broken regular expression.
    case searchFailed(String)
}

/// Reads, writes and searches the files of a working copy; the Files mode's only way to the disk.
package protocol ProjectFiles: Sendable {
    /// Lists the files of a copy: from git in a repository, from the disk in a plain folder.
    func list(in root: URL, isRepository: Bool) async throws -> FileListing
    /// Lists the files of a plain folder from the disk without some of its first-level folders: the
    /// repositories of a folder of several, which git lists one by one.
    ///
    /// - Parameters:
    ///   - root: The folder.
    ///   - folders: Names of the first-level folders left out.
    /// - Returns: The files, and the noise folders that stand for ignored ones.
    /// - Throws: ``ProjectFilesError/failed(_:)`` when the folder cannot be read.
    func list(in root: URL, leavingOut folders: Set<String>) async throws -> FileListing
    /// Reads the entries of one folder from disk for the Files tree, sorted, without `.git` and `.DS_Store`.
    ///
    /// - Throws: ``ProjectFilesError/failed(_:)`` when the folder cannot be read, such as without permission.
    func entries(of folder: URL) async throws -> [FolderEntry]
    /// Lists the files inside ignored entries of a copy, for Open file and Expand all.
    ///
    /// Symbolic links to folders are not followed; `.git` and `.DS_Store` are skipped.
    /// - Parameters:
    ///   - entries: Ignored entries relative to `root`; a folder ends with `/`.
    ///   - root: The copy's root.
    ///   - limit: Files to return at most.
    ///   - includingExcluded: False to skip excluded folders, `tmp/node_modules` inside an ignored one too,
    ///     so they do not use up `limit`.
    /// - Returns: Paths relative to `root`.
    /// - Throws: `CancellationError` when the task is cancelled, as a newer list replaces this one.
    func ignoredFiles(_ entries: [String], in root: URL, limit: Int, includingExcluded: Bool) async throws -> [String]
    /// Reads a whole file.
    func read(_ file: URL) async throws -> Data
    /// Returns the size of a file in bytes, its links followed, without reading it; `nil` when there
    /// is no file.
    ///
    /// - Throws: ``ProjectFilesError/failed(_:)`` when the file is there but its size cannot be read.
    func size(of file: URL) async throws -> Int?
    /// Returns when a file last changed, its links followed; `nil` when there is no file.
    ///
    /// - Throws: ``ProjectFilesError/failed(_:)`` when the file is there but its date cannot be read.
    func modificationDate(of file: URL) async throws -> Date?
    /// Reads what is on disk now: the bytes, that the file is missing, or only its size when it is
    /// larger than `limit`, as a dump of gigabytes would be.
    ///
    /// - Throws: ``ProjectFilesError/failed(_:)`` when the file is there but cannot be read.
    func snapshot(_ file: URL, readingAtMost limit: Int) async throws -> DiskSnapshot
    /// Replaces a file's bytes atomically if the disk still holds what the caller last saw.
    ///
    /// Reading, comparing and replacing run together, so another program's write between the
    /// caller's read and this call is reported instead of overwritten. A symlink is followed:
    /// its target is replaced and keeps its permissions. A file grown past what was expected and
    /// past ``DiskSnapshot/largestRead`` is reported by its size, never read and never replaced.
    /// - Parameters:
    ///   - data: The new bytes.
    ///   - file: The file.
    ///   - expected: What the caller last read or wrote there.
    /// - Returns: `.written`, or what is on disk instead of `expected`.
    /// - Throws: ``ProjectFilesError/failed(_:)`` when reading or writing fails.
    func write(_ data: Data, to file: URL, ifUnchangedFrom expected: DiskSnapshot) async throws -> WriteOutcome
    /// Creates an empty file, and its folders when needed.
    ///
    /// - Throws: ``ProjectFilesError/alreadyExists(_:)`` when something is there.
    func createFile(_ file: URL) async throws
    /// Renames or moves a file or folder.
    ///
    /// - Throws: ``ProjectFilesError/alreadyExists(_:)`` when the destination is taken.
    func move(_ source: URL, to destination: URL) async throws
    /// Moves a file or folder to the Trash.
    func trash(_ item: URL) async throws
    /// Finds the lines that match in a copy's files, ignored ones too (`git grep`, also outside a repository).
    ///
    /// Lines are found by git; callers locate the matches inside each line themselves.
    /// - Parameters:
    ///   - request: What to look for and where.
    ///   - root: The copy's root.
    ///   - isRepository: False for a plain folder, searched without git's index.
    ///   - limit: Lines to return at most.
    /// - Returns: Matching lines, grouped by file in git's order.
    /// - Throws: ``ProjectFilesError/searchFailed(_:)`` when git stops with an error.
    func search(_ request: TextSearchRequest, in root: URL, isRepository: Bool, limit: Int) async throws -> [GrepLine]
}

/// ``ProjectFiles`` on the real disk and the `git` command line.
package struct SystemProjectFiles: ProjectFiles {
    private let runner: any ProcessRunner

    /// Creates the service; `git` runs through `runner`.
    package init(runner: any ProcessRunner) {
        self.runner = runner
    }

    @concurrent
    package func list(in root: URL, isRepository: Bool) async throws -> FileListing {
        guard isRepository else { return try Self.walk(root) }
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

    @concurrent
    package func list(in root: URL, leavingOut folders: Set<String>) async throws -> FileListing {
        try Self.walk(root, leavingOut: folders)
    }

    @concurrent
    package func entries(of folder: URL) async throws -> [FolderEntry] {
        let manager = FileManager.default
        let urls: [URL]
        do {
            urls = try manager.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.isDirectoryKey, .isSymbolicLinkKey],
                options: []
            )
        } catch {
            throw ProjectFilesError.failed(error.localizedDescription)
        }
        let home = folder.resolvingSymlinksInPath().path(percentEncoded: false)
        return urls.compactMap { url -> FolderEntry? in
            let name = url.lastPathComponent
            guard !NoisePaths.alwaysHidden.contains(name) else { return nil }
            let values = try? url.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
            guard values?.isSymbolicLink == true else {
                let isFolder = values?.isDirectory ?? false
                return FolderEntry(name: name, isFolder: isFolder, hasEntries: !isFolder || Self.hasEntries(url))
            }
            let target = url.resolvingSymlinksInPath()
            let isFolder = (try? target.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            let resolved = target.path(percentEncoded: false)
            let written = try? manager.destinationOfSymbolicLink(atPath: url.path(percentEncoded: false))
            // Loops are found by resolved path: a link to the folder itself or to one above it.
            let isLoop = isFolder && Self.isSameOrAbove(resolved, home)
            return FolderEntry(
                name: name,
                isFolder: isFolder,
                link: written ?? resolved,
                isLoop: isLoop,
                hasEntries: !isFolder || isLoop || Self.hasEntries(target)
            )
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    /// Whether `folder` holds an entry the tree shows; it stops at the first, so a large folder costs no more.
    ///
    /// A folder that cannot be read counts as full: the tree shows it, and says why when it opens.
    static func hasEntries(_ folder: URL) -> Bool {
        guard let stream = opendir(folder.path(percentEncoded: false)) else { return true }
        defer { closedir(stream) }
        while let entry = readdir(stream) {
            let length = Int(entry.pointee.d_namlen)
            let name = withUnsafeBytes(of: entry.pointee.d_name) { String(bytes: $0.prefix(length), encoding: .utf8) }
            guard let name else { return true }
            if name != ".", name != "..", !NoisePaths.alwaysHidden.contains(name) { return true }
        }
        return false
    }

    /// Whether `folder` is `inner` or one of the folders above it; both are resolved absolute paths.
    static func isSameOrAbove(_ folder: String, _ inner: String) -> Bool {
        let folder = folder.hasSuffix("/") ? String(folder.dropLast()) : folder
        let inner = inner.hasSuffix("/") ? String(inner.dropLast()) : inner
        return inner == folder || inner.hasPrefix(folder + "/")
    }

    @concurrent
    package func ignoredFiles(
        _ entries: [String],
        in root: URL,
        limit: Int,
        includingExcluded: Bool
    ) async throws -> [String] {
        try Self.walkIgnored(entries, in: root, limit: limit, includingExcluded: includingExcluded)
    }

    /// Lists the files of the ignored `entries` one level at a time across all of them, so a file near the
    /// root comes before the deep contents of a big folder, such as build output, use up `limit`.
    private static func walkIgnored(
        _ entries: [String],
        in root: URL,
        limit: Int,
        includingExcluded: Bool
    ) throws -> [String] {
        var files: [String] = []
        var folders: [String] = []
        for entry in entries where includingExcluded || !NoisePaths.isExcluded(entry) {
            if entry.hasSuffix("/") {
                if !NestedRepositories.holdsRepository(root.appending(path: entry, directoryHint: .isDirectory)) {
                    folders.append(entry)
                }
            } else if !NoisePaths.alwaysHidden.contains((entry as NSString).lastPathComponent) {
                files.append(entry)
            }
        }
        var next = 0
        while next < folders.count, files.count < limit {
            try Task.checkCancellation()
            readFolder(folders[next], in: root, includingExcluded: includingExcluded, files: &files, folders: &folders)
            next += 1
        }
        return Array(files.prefix(limit))
    }

    /// Appends the regular files of the ignored folder `folder` to `files`, and its folders to `folders`;
    /// excluded folders only when `includingExcluded`.
    private static func readFolder(
        _ folder: String,
        in root: URL,
        includingExcluded: Bool,
        files: inout [String],
        folders: inout [String]
    ) {
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isDirectoryKey]
        guard
            let items = try? FileManager.default.contentsOfDirectory(
                at: root.appending(path: folder, directoryHint: .isDirectory),
                includingPropertiesForKeys: Array(keys)
            )
        else { return }
        for item in items.sorted(by: { $0.lastPathComponent < $1.lastPathComponent }) {
            let values = try? item.resourceValues(forKeys: keys)
            let isFolder = values?.isDirectory == true
            if isLeftOut(item, isFolder: isFolder) { continue }
            if isFolder {
                let path = folder + item.lastPathComponent + "/"
                if includingExcluded || !NoisePaths.isExcluded(path) { folders.append(path) }
            } else if values?.isRegularFile == true {
                files.append(folder + item.lastPathComponent)
            }
        }
    }

    /// Whether the walk leaves `url` out: always-hidden names, and a folder with its own `.git`, which is
    /// a nested worktree or repository whoever made it.
    private static func isLeftOut(_ url: URL, isFolder: Bool) -> Bool {
        NoisePaths.alwaysHidden.contains(url.lastPathComponent)
            || (isFolder && NestedRepositories.holdsRepository(url))
    }

    @concurrent
    package func read(_ file: URL) async throws -> Data {
        do {
            return try Data(contentsOf: file)
        } catch {
            throw ProjectFilesError.failed(error.localizedDescription)
        }
    }

    @concurrent
    package func size(of file: URL) async throws -> Int? {
        (try Self.attributes(of: file)?[.size] as? NSNumber)?.intValue
    }

    @concurrent
    package func modificationDate(of file: URL) async throws -> Date? {
        try Self.attributes(of: file)?[.modificationDate] as? Date
    }

    /// The attributes of the file a path stands for; `nil` when there is no file.
    private static func attributes(of file: URL) throws -> [FileAttributeKey: Any]? {
        let target = try target(of: file)
        do {
            return try FileManager.default.attributesOfItem(atPath: target.path(percentEncoded: false))
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return nil
        } catch {
            throw ProjectFilesError.failed(error.localizedDescription)
        }
    }

    @concurrent
    package func snapshot(_ file: URL, readingAtMost limit: Int) async throws -> DiskSnapshot {
        try Self.snapshot(Self.target(of: file), readingAtMost: limit)
    }

    @concurrent
    package func write(_ data: Data, to file: URL, ifUnchangedFrom expected: DiskSnapshot) async throws
        -> WriteOutcome
    {
        // Writing to the link's own path would replace the link with a regular file.
        let target = try Self.target(of: file)
        let expectedBytes = if case .bytes(let data) = expected { data.count } else { 0 }
        let current = try Self.snapshot(target, readingAtMost: max(DiskSnapshot.largestRead, expectedBytes))
        // A file only measured cannot be compared, so it is never written over.
        if case .tooLarge = current { return .changed(current) }
        guard current == expected else { return .changed(current) }
        let path = target.path(percentEncoded: false)
        let permissions = try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]
        do {
            try data.write(to: target, options: .atomic)
            // An atomic write replaces the file, so an executable script would lose its mode.
            if let permissions {
                try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: path)
            }
        } catch {
            throw ProjectFilesError.failed(Self.writeFailure(error))
        }
        return .written
    }

    /// Says why a write failed in the few words the editor's banner puts after the file name.
    ///
    /// `Couldn't save conn.py: permission denied.`
    static func writeFailure(_ error: any Error) -> String {
        let cocoa = error as NSError
        let posix = [cocoa, cocoa.userInfo[NSUnderlyingErrorKey] as? NSError]
            .compactMap(\.self)
            .first { $0.domain == NSPOSIXErrorDomain }
        if let posix, let reason = posixReasons[Int32(posix.code)] { return reason }
        if cocoa.domain == NSCocoaErrorDomain, let reason = cocoaReasons[cocoa.code] { return reason }
        return error.localizedDescription
    }

    private static let posixReasons: [Int32: String] = [
        EACCES: "permission denied", EPERM: "permission denied", ENOSPC: "the disk is full",
        EROFS: "the disk is read-only", ENOENT: "its folder is gone",
    ]

    private static let cocoaReasons: [Int: String] = [
        CocoaError.fileWriteNoPermission.rawValue: "permission denied",
        CocoaError.fileWriteOutOfSpace.rawValue: "the disk is full",
        CocoaError.fileWriteVolumeReadOnly.rawValue: "the disk is read-only",
        CocoaError.fileNoSuchFile.rawValue: "its folder is gone",
    ]

    /// Links followed at most, against a loop of links.
    static let maximumLinks = 32

    /// The file a path stands for: its folders resolved, then every symlink of the file itself
    /// followed, also to a target that does not exist yet (a broken link is written through,
    /// never replaced).
    ///
    /// - Throws: ``ProjectFilesError/failed(_:)`` for a loop of links.
    static func target(of file: URL) throws -> URL {
        let manager = FileManager.default
        var url = file.deletingLastPathComponent().resolvingSymlinksInPath()
            .appending(path: file.lastPathComponent, directoryHint: .notDirectory)
        for _ in 0..<maximumLinks {
            guard let destination = try? manager.destinationOfSymbolicLink(atPath: url.path(percentEncoded: false))
            else { return url }
            let next =
                destination.hasPrefix("/")
                ? URL(filePath: destination, directoryHint: .notDirectory)
                : url.deletingLastPathComponent().appending(path: destination, directoryHint: .notDirectory)
            url = next.standardizedFileURL
        }
        throw ProjectFilesError.failed("\(file.lastPathComponent) is a loop of symbolic links")
    }

    private static func snapshot(_ file: URL, readingAtMost limit: Int) throws -> DiskSnapshot {
        do {
            let attributes = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))
            if let size = (attributes[.size] as? NSNumber)?.intValue, size > limit { return .tooLarge(bytes: size) }
            let data = try Data(contentsOf: file)
            // The file may have grown between the look at its size and the read.
            return data.count > limit ? .tooLarge(bytes: data.count) : .bytes(data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            return .missing
        } catch {
            throw ProjectFilesError.failed(error.localizedDescription)
        }
    }

    @concurrent
    package func createFile(_ file: URL) async throws {
        let manager = FileManager.default
        let path = file.path(percentEncoded: false)
        guard !manager.fileExists(atPath: path) else { throw ProjectFilesError.alreadyExists(file.lastPathComponent) }
        do {
            try manager.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        } catch {
            throw ProjectFilesError.failed(error.localizedDescription)
        }
        // Created only if still absent: an agent may write the file since the look above, and
        // `FileManager.createFile` would empty it.
        do {
            try Data().write(to: file, options: .withoutOverwriting)
        } catch let error as CocoaError where error.code == .fileWriteFileExists {
            throw ProjectFilesError.alreadyExists(file.lastPathComponent)
        } catch {
            throw ProjectFilesError.failed(error.localizedDescription)
        }
    }

    @concurrent
    package func move(_ source: URL, to destination: URL) async throws {
        let manager = FileManager.default
        // A case-only rename on a case-insensitive disk finds the source at the destination.
        let caseOnly =
            source.path(percentEncoded: false).lowercased()
            == destination.path(percentEncoded: false)
            .lowercased()
        guard caseOnly || !manager.fileExists(atPath: destination.path(percentEncoded: false)) else {
            throw ProjectFilesError.alreadyExists(destination.lastPathComponent)
        }
        do {
            try manager.moveItem(at: source, to: destination)
        } catch {
            throw ProjectFilesError.failed(error.localizedDescription)
        }
    }

    @concurrent
    package func trash(_ item: URL) async throws {
        do {
            try FileManager.default.trashItem(at: item, resultingItemURL: nil)
        } catch {
            throw ProjectFilesError.failed(error.localizedDescription)
        }
    }

    package func search(
        _ request: TextSearchRequest,
        in root: URL,
        isRepository: Bool,
        limit: Int
    ) async throws -> [GrepLine] {
        // Outside a repository git greps the folder's files with --no-index; in one, ignored files too.
        var arguments =
            GitParser.grepArguments + (isRepository ? ["--untracked", "--no-exclude-standard"] : ["--no-index"])
        if !request.matchCase { arguments.append("-i") }
        if request.wholeWords { arguments.append("-w") }
        if request.isRegex {
            arguments.append("-P")
        } else {
            arguments.append("-F")
        }
        arguments += ["-e", request.pattern, "--"]
        arguments += Self.pathspecs(folder: request.folder, mask: request.mask)
        arguments += request.leftOut.map { ":(exclude,top,literal)\($0)" }
        if !request.includesExcluded { arguments += Self.noiseExclusions }
        var result = try await runGrep(arguments, in: root, limit: limit)
        if result.status > 1, request.isRegex, result.stderrText.contains("PCRE") {
            // A git built without PCRE: extended regular expressions cover the common cases.
            arguments[arguments.firstIndex(of: "-P") ?? 0] = "-E"
            result = try await runGrep(arguments, in: root, limit: limit)
        }
        // Status 1 means nothing matched; above it git failed.
        guard result.status <= 1 else {
            throw ProjectFilesError.searchFailed(Self.firstLine(result.stderrText))
        }
        return Array(GitParser.grep(result.stdoutText).prefix(limit))
    }

    // MARK: - Helpers

    /// Pathspecs for a folder and a file mask: `daemon/*.py` style globs with git's `:(glob)` magic.
    static func pathspecs(folder: String?, mask: String?) -> [String] {
        let folder = folder.map { $0.hasSuffix("/") ? String($0.dropLast()) : $0 }.flatMap { $0.isEmpty ? nil : $0 }
        switch (folder, mask) {
        case (nil, nil): return []
        case (let folder?, nil): return [":(top,literal)\(folder)"]
        case (nil, let mask?): return [":(top,glob)**/\(mask)"]
        case (let folder?, let mask?): return [":(top,glob)\(escapingGlob(folder))/**/\(mask)"]
        }
    }

    /// Pathspecs that leave the excluded folders out of a search, whatever their case.
    static let noiseExclusions: [String] =
        NoisePaths.excludedAnywhere.sorted().map { ":(exclude,top,glob,icase)**/\($0)/**" }
        + NoisePaths.rootOnly.sorted().map { ":(exclude,top,glob,icase)\($0)/**" }

    /// A folder name inside a glob pathspec: `*`, `?`, `[` and `\` match themselves.
    static func escapingGlob(_ text: String) -> String {
        var escaped = ""
        for character in text {
            if "*?[]\\".contains(character) { escaped.append("\\") }
            escaped.append(character)
        }
        return escaped
    }

    /// Runs `git grep` and stops reading once `limit` lines arrived: ending the stream
    /// terminates git, so a search for `e` in a large repository does not read it all.
    private func runGrep(_ arguments: [String], in root: URL, limit: Int) async throws -> ProcessResult {
        let request = ProcessRequest(
            executable: "git",
            arguments: GitOptions.config + arguments,
            currentDirectory: root,
            environment: ["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"],
            timeout: .seconds(20)
        )
        var result = ProcessResult(status: -1)
        var lines = 0
        for try await event in runner.stream(request) {
            switch event {
            case .stdout(let data):
                result.stdout.append(data)
                lines += data.count { $0 == UInt8(ascii: "\n") }
                if lines >= limit {
                    // Enough: the whole lines so far stand, as if git had finished.
                    if let last = result.stdout.lastIndex(of: UInt8(ascii: "\n")) {
                        result.stdout = Data(result.stdout[...last])
                    }
                    result.status = 0
                    return result
                }
            case .stderr(let data):
                result.stderr.append(data)
            case .exited(let status):
                result.status = status
            }
        }
        try Task.checkCancellation()
        return result
    }

    private func git(_ arguments: [String], in root: URL) async throws -> String {
        let result = try await runner.run(
            ProcessRequest(
                executable: "git",
                arguments: GitOptions.config + arguments,
                currentDirectory: root,
                environment: ["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"],
                timeout: .seconds(20)
            )
        )
        guard result.succeeded else {
            throw ProjectFilesError.failed(Self.firstLine(result.stderrText))
        }
        return result.stdoutText
    }

    private static func firstLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
    }

    /// Lists a plain folder: excluded folders such as `node_modules` stand for ignored ones and are not entered,
    /// nor are the first-level `folders` left out.
    private static func walk(_ root: URL, leavingOut folders: Set<String> = []) throws -> FileListing {
        let manager = FileManager.default
        guard
            let enumerator = manager.enumerator(
                at: root,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.producesRelativePathURLs]
            )
        else { throw ProjectFilesError.failed("Cannot read \(root.lastPathComponent)") }
        var files: [String] = []
        var ignored: [String] = []
        for case let url as URL in enumerator {
            let relative = url.relativePath
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            if NoisePaths.alwaysHidden.contains(url.lastPathComponent) {
                // Skipping on a file would skip the rest of its folder.
                if isFolder { enumerator.skipDescendants() }
                continue
            }
            if isFolder {
                if folders.contains(relative) {
                    enumerator.skipDescendants()
                } else if NoisePaths.isExcluded(relative + "/") {
                    ignored.append(relative + "/")
                    enumerator.skipDescendants()
                }
                continue
            }
            files.append(relative)
        }
        return FileListing(files: files.sorted(), ignored: ignored.sorted())
    }
}
