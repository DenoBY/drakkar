import DrakkarCore
import Foundation

/// The files of one working copy, as the Files tree and Open file list them.
package struct FileListing: Sendable, Hashable {
    /// Tracked files and new files git does not ignore, relative to the copy's root.
    package var files: [String]
    /// Ignored entries git reports; a folder ends with `/` and its contents are not listed.
    package var ignored: [String]

    package init(files: [String], ignored: [String] = []) {
        self.files = files
        self.ignored = ignored
    }
}

/// One entry of a folder read directly from disk.
package struct FolderEntry: Sendable, Hashable {
    package var name: String
    package var isFolder: Bool

    package init(name: String, isFolder: Bool) {
        self.name = name
        self.isFolder = isFolder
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

    package init(
        pattern: String,
        matchCase: Bool = false,
        wholeWords: Bool = false,
        isRegex: Bool = false,
        folder: String? = nil,
        mask: String? = nil
    ) {
        self.pattern = pattern
        self.matchCase = matchCase
        self.wholeWords = wholeWords
        self.isRegex = isRegex
        self.folder = folder
        self.mask = mask
    }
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
    /// Reads the entries of one folder from disk, such as an ignored folder git does not list.
    func entries(of folder: URL) async throws -> [FolderEntry]
    /// Reads a whole file.
    func read(_ file: URL) async throws -> Data
    /// Replaces a file's bytes atomically, keeping its permissions.
    func write(_ data: Data, to file: URL) async throws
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
    /// Finds the lines that match in a copy's files (`git grep`, also outside a repository).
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
    package func entries(of folder: URL) async throws -> [FolderEntry] {
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(
                at: folder,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: []
            )
        } catch {
            throw ProjectFilesError.failed(error.localizedDescription)
        }
        return urls.map { url in
            let isFolder = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) ?? false
            return FolderEntry(name: url.lastPathComponent, isFolder: isFolder)
        }
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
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
    package func write(_ data: Data, to file: URL) async throws {
        let path = file.path(percentEncoded: false)
        let permissions = try? FileManager.default.attributesOfItem(atPath: path)[.posixPermissions]
        do {
            try data.write(to: file, options: .atomic)
            // An atomic write replaces the file, so an executable script would lose its mode.
            if let permissions {
                try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: path)
            }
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
        guard manager.createFile(atPath: path, contents: Data()) else {
            throw ProjectFilesError.failed("Could not create \(file.lastPathComponent)")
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
        // Outside a repository git greps the folder's files with --no-index.
        var arguments = GitParser.grepArguments + [isRepository ? "--untracked" : "--no-index"]
        if !request.matchCase { arguments.append("-i") }
        if request.wholeWords { arguments.append("-w") }
        if request.isRegex {
            arguments.append("-P")
        } else {
            arguments.append("-F")
        }
        arguments += ["-e", request.pattern, "--"]
        arguments += Self.pathspecs(folder: request.folder, mask: request.mask)
        var result = try await runGrep(arguments, in: root)
        if result.status > 1, request.isRegex, result.stderrText.contains("PCRE") {
            // A git built without PCRE: extended regular expressions cover the common cases.
            arguments[arguments.firstIndex(of: "-P") ?? 0] = "-E"
            result = try await runGrep(arguments, in: root)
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
        case (let folder?, let mask?): return [":(top,glob)\(folder)/**/\(mask)"]
        }
    }

    private func runGrep(_ arguments: [String], in root: URL) async throws -> ProcessResult {
        return try await runner.run(
            ProcessRequest(
                executable: "git",
                arguments: ["-c", "core.quotepath=off"] + arguments,
                currentDirectory: root,
                environment: ["GIT_TERMINAL_PROMPT": "0", "GIT_OPTIONAL_LOCKS": "0"],
                timeout: .seconds(20)
            )
        )
    }

    private func git(_ arguments: [String], in root: URL) async throws -> String {
        let result = try await runner.run(
            ProcessRequest(
                executable: "git",
                arguments: ["-c", "core.quotepath=off"] + arguments,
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

    /// Lists a plain folder, skipping hidden noise folders such as `node_modules`.
    private static func walk(_ root: URL) throws -> FileListing {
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
            if isFolder {
                if NoisePaths.isNoiseDirectory(named: url.lastPathComponent) {
                    ignored.append(relative + "/")
                    enumerator.skipDescendants()
                }
                continue
            }
            if url.lastPathComponent == ".DS_Store" { continue }
            files.append(relative)
        }
        return FileListing(files: files.sorted(), ignored: ignored.sorted())
    }
}
