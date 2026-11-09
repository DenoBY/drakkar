import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// A call of the `files.*` group: one per operation of ``ProjectFiles`` and ``FileReader``, and the watch of
/// a folder, run by the host on its own disk.
///
/// The method is `files.<case>`; its params are the call itself. Paths are the host's.
package enum FilesCall: Codable, Hashable, Sendable {
    case list(root: URL, isRepository: Bool)
    case listLeavingOut(root: URL, folders: Set<String>)
    case entries(folder: URL)
    /// The repositories on the first level of `folder`, in no order.
    case nestedRepositories(folder: URL)
    /// What is at `path`, links followed: a file, a folder, or `null` for nothing.
    case kind(path: URL)
    case ignoredFiles(entries: [String], root: URL, limit: Int, includingExcluded: Bool)
    case read(file: URL)
    case readPrefix(file: URL, limit: Int)
    case size(file: URL)
    case modificationDate(file: URL)
    case snapshot(file: URL, limit: Int)
    /// The new bytes come up raw on stream `upload`.
    case write(file: URL, expected: DiskExpectation, upload: UInt32)
    case createFile(file: URL)
    case move(source: URL, destination: URL)
    case trash(item: URL)
    /// Opens a stream of batches of ``FileEvent`` under `root`, one JSON array per line, until `unwatch`
    /// with the same `id` or the end of the connection.
    case watch(root: URL, latencyMilliseconds: Int, id: UUID)
    /// Ends the watch `id`: the host sends the `end` of its stream.
    case unwatch(id: UUID)

    /// The method's name: `files.` and the case.
    package var method: String {
        switch self {
        case .list: "files.list"
        case .listLeavingOut: "files.listLeavingOut"
        case .entries: "files.entries"
        case .nestedRepositories: "files.nestedRepositories"
        case .kind: "files.kind"
        case .ignoredFiles: "files.ignoredFiles"
        case .read: "files.read"
        case .readPrefix: "files.readPrefix"
        case .size: "files.size"
        case .modificationDate: "files.modificationDate"
        case .snapshot: "files.snapshot"
        case .write: "files.write"
        case .createFile: "files.createFile"
        case .move: "files.move"
        case .trash: "files.trash"
        case .watch: "files.watch"
        case .unwatch: "files.unwatch"
        }
    }

    /// Whether the call changes the disk: it carries a `requestKey`, and the host runs it once.
    package var changesState: Bool {
        switch self {
        case .write, .createFile, .move, .trash: true
        case .list, .listLeavingOut, .entries, .ignoredFiles, .read, .readPrefix, .size, .modificationDate, .snapshot,
            .watch, .unwatch, .nestedRepositories, .kind:
            false
        }
    }

    /// Whether the answer comes on a stream rather than in the RPC answer: it can outgrow an RPC frame.
    package var streamsAnswer: Bool {
        switch self {
        case .list, .listLeavingOut, .entries, .ignoredFiles, .read, .readPrefix, .snapshot, .write, .watch,
            .nestedRepositories:
            true
        case .size, .modificationDate, .kind, .createFile, .move, .trash, .unwatch: false
        }
    }
}

/// The call of `search.text`: Find in files on the host's disk, cancelled by `$/cancel`.
package struct TextSearchCall: Codable, Hashable, Sendable {
    package var request: TextSearchRequest
    package var root: URL
    package var isRepository: Bool
    package var limit: Int

    package init(request: TextSearchRequest, root: URL, isRepository: Bool, limit: Int) {
        self.request = request
        self.root = root
        self.isRepository = isRepository
        self.limit = limit
    }

    /// The method's name.
    package static let method = "search.text"
}

/// The call of `review.rollbackHunk`: Review's ↶ on the host of the file.
package enum ReviewCall {
    /// The method's name.
    package static let rollbackHunk = "review.rollbackHunk"
}
