#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The files of one working copy, as the Files tree and Open file list them.
package struct FileListing: Codable, Sendable, Hashable {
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
package struct FolderEntry: Codable, Sendable, Hashable {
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

/// Which files of a repository a search reads: Find in files reads the files git knows first, the ignored ones after.
package enum SearchPass: String, Codable, Sendable, Hashable {
    /// Every file at once, ignored ones too.
    case all
    /// The tracked files and the new ones git does not ignore: quick, as git skips what it ignores without walking it.
    case visible
    /// Only the files git ignores, outside ``TextSearchRequest/excluded`` unless ``TextSearchRequest/includesExcluded``.
    ///
    /// Empty outside a repository, where ``visible`` reads every file.
    case ignored
}

/// What Find in files looks for.
package struct TextSearchRequest: Codable, Sendable, Hashable {
    /// The text, or a regular expression with ``isRegex``.
    package var pattern: String
    package var matchCase: Bool
    package var wholeWords: Bool
    package var isRegex: Bool
    /// Folder to search in, relative to the copy's root; `nil` for all of it.
    package var folder: String?
    /// File name pattern such as `*.py`; `nil` for every file.
    package var mask: String?
    /// Also searches ``excluded`` and the generated and service files of ``SearchFileTable`` such as lock files and
    /// logs; other files git ignores are searched either way.
    package var includesExcluded: Bool
    /// The folders left out unless ``includesExcluded``: the project's own list.
    package var excluded: ExcludedFolders
    /// Folders relative to the copy's root the search leaves out: the repositories of a folder of several,
    /// which are searched one by one, and the hidden worktrees.
    package var leftOut: [String]
    /// Which files it reads.
    package var pass: SearchPass

    package init(
        pattern: String,
        matchCase: Bool = false,
        wholeWords: Bool = false,
        isRegex: Bool = false,
        folder: String? = nil,
        mask: String? = nil,
        includesExcluded: Bool = false,
        excluded: ExcludedFolders = .standard,
        leftOut: [String] = [],
        pass: SearchPass = .all
    ) {
        self.pattern = pattern
        self.matchCase = matchCase
        self.wholeWords = wholeWords
        self.isRegex = isRegex
        self.folder = folder
        self.mask = mask
        self.includesExcluded = includesExcluded
        self.excluded = excluded
        self.leftOut = leftOut
        self.pass = pass
    }
}

/// What is on disk at a path.
package enum DiskSnapshot: Codable, Sendable, Hashable {
    case missing
    case bytes(Data)
    /// The file is larger than the reader takes: only its size was looked at, its bytes were not read.
    case tooLarge(bytes: Int)

    /// Bytes a snapshot reads at most by default: the editor opens nothing larger.
    package static let largestRead = TextReadLimit.bytes
}

/// What a conditional write expects on disk, without the bytes themselves: a write over the network
/// sends their hash, not a second copy of the file.
package enum DiskExpectation: Codable, Sendable, Hashable {
    /// No file.
    case missing
    /// A file of `count` bytes with this SHA-256, in lowercase hex.
    case bytes(count: Int, sha256: String)
    /// A file only measured: it never matches, so it is never written over.
    case tooLarge(bytes: Int)

    /// What `snapshot` holds.
    package init(_ snapshot: DiskSnapshot) {
        switch snapshot {
        case .missing: self = .missing
        case .bytes(let data): self = .bytes(count: data.count, sha256: SHA256Digest.hex(of: data))
        case .tooLarge(let bytes): self = .tooLarge(bytes: bytes)
        }
    }

    /// Bytes a reader takes to compare a file with this expectation.
    package var bytesToRead: Int {
        if case .bytes(let count, _) = self { count } else { 0 }
    }

    /// Whether `snapshot` is what was expected; a file only measured never is.
    package func matches(_ snapshot: DiskSnapshot) -> Bool {
        switch (self, snapshot) {
        case (.missing, .missing):
            true
        case (.bytes(let count, let hash), .bytes(let data)):
            data.count == count && SHA256Digest.hex(of: data) == hash
        default:
            false
        }
    }
}

/// How a conditional write ended.
package enum WriteOutcome: Codable, Sendable, Hashable {
    case written
    /// Nothing was written: the disk no longer holds what the caller expected.
    case changed(DiskSnapshot)
}

/// Why a file operation failed.
package enum ProjectFilesError: Error, Codable, Sendable, Hashable {
    /// Something is already at the path a new file or a rename wants.
    case alreadyExists(String)
    /// The file system refused; the message is its own.
    case failed(String)
    /// `git grep` stopped with an error, such as a broken regular expression.
    case searchFailed(String)
    /// Nothing is at the path, the folder's own or one above it: ``ProjectFiles/entries(of:)`` of a folder that
    /// does not exist.
    case notFound(String)
    /// The host's user may not read the folder at the path: ``ProjectFiles/entries(of:)`` without permission.
    case permissionDenied(String)
}

extension ProjectFilesError {
    /// A path a call named that lies outside the project it serves.
    package static func outsideProject(_ path: String) -> Self {
        .failed("\(path) is outside the project")
    }
}

extension ProjectFilesError: UserFacingError {
    package var sentence: String {
        switch self {
        case .failed(let message), .searchFailed(let message): message
        case .alreadyExists(let name): "\(name) already exists"
        case .notFound: "No such file or directory"
        case .permissionDenied: "Permission denied"
        }
    }
}

/// Reads, writes and searches the files of a working copy; the tree's and the editor's only way to the disk.
///
/// The machine's host runs it on its own disk; its clients reach it through `files.*` and `search.text`.
package protocol ProjectFiles: ProjectScoped {
    /// Lists the files of a copy: from git in a repository, from the disk in a plain folder, where the folders of
    /// `excluded` stand for ignored ones and are not entered.
    func list(in root: URL, isRepository: Bool, excluded: ExcludedFolders) async throws -> FileListing
    /// Lists the files of a plain folder from the disk without some of its first-level folders: the
    /// repositories of a folder of several, which git lists one by one.
    ///
    /// - Parameters:
    ///   - root: The folder.
    ///   - folders: Names of the first-level folders left out.
    ///   - excluded: The folders that stand for ignored ones and are not entered.
    /// - Returns: The files, and the excluded folders that stand for ignored ones.
    /// - Throws: ``ProjectFilesError/failed(_:)`` when the folder cannot be read.
    func list(in root: URL, leavingOut folders: Set<String>, excluded: ExcludedFolders) async throws -> FileListing
    /// Reads the entries of one folder from disk for the Files tree, without `.git` and `.DS_Store`.
    ///
    /// The entries come in no particular order: the client sorts them as the user's locale does.
    /// - Throws: ``ProjectFilesError/notFound(_:)`` when the folder does not exist,
    ///   ``ProjectFilesError/permissionDenied(_:)`` without permission, ``ProjectFilesError/failed(_:)`` when it
    ///   cannot be read otherwise.
    func entries(of folder: URL) async throws -> [FolderEntry]
    /// Lists the files inside ignored entries of a copy, for Open file and Expand all.
    ///
    /// Symbolic links to folders are not followed; `.git` and `.DS_Store` are skipped.
    /// - Parameters:
    ///   - entries: Ignored entries relative to `root`; a folder ends with `/`.
    ///   - root: The copy's root.
    ///   - limit: Files to return at most.
    ///   - excluded: The folders skipped, `tmp/node_modules` inside an ignored one too, so they do not use up
    ///     `limit`; `nil` skips none.
    /// - Returns: Paths relative to `root`.
    /// - Throws: `CancellationError` when the task is cancelled, as a newer list replaces this one.
    func ignoredFiles(_ entries: [String], in root: URL, limit: Int, excluded: ExcludedFolders?) async throws
        -> [String]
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
    /// Moves a file or folder to the machine's trash.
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

/// Reads the start of a file, for showing files git does not track yet.
package protocol FileReader: ProjectScoped {
    /// Returns at most `limit` bytes of `file`, `nil` when it cannot be read.
    func read(_ file: URL, limit: Int) async -> Data?
}
