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
///
/// A call that reads, writes or watches names the root of the project it serves (`project`): the host refuses a path
/// outside the project's places, and a call without a project. `entries`, `kind` and `nestedRepositories` tell names
/// and kinds only, and answer of any folder: a folder is picked and probed before it is any project's.
package enum FilesCall: Codable, Hashable, Sendable {
    case list(root: URL, isRepository: Bool, excluded: ExcludedFolders, project: String?)
    case listLeavingOut(root: URL, folders: Set<String>, excluded: ExcludedFolders, project: String?)
    case entries(folder: URL)
    /// The repositories on the first level of `folder`, in no order.
    case nestedRepositories(folder: URL)
    /// What is at `path`, links followed: a file, a folder, or `null` for nothing.
    case kind(path: URL)
    case ignoredFiles(entries: [String], root: URL, limit: Int, excluded: ExcludedFolders?, project: String?)
    case read(file: URL, project: String?)
    case readPrefix(file: URL, limit: Int, project: String?)
    case size(file: URL, project: String?)
    /// The bytes a folder and everything under it take on the disk, links not followed: `null` when nothing is there.
    case folderSize(folder: URL, project: String?)
    case modificationDate(file: URL, project: String?)
    case snapshot(file: URL, limit: Int, project: String?)
    /// The new bytes come up raw on stream `upload`.
    case write(file: URL, expected: DiskExpectation, upload: UInt32, project: String?)
    case createFile(file: URL, project: String?)
    case move(source: URL, destination: URL, project: String?)
    case trash(item: URL, project: String?)
    /// Opens a stream of batches of ``FileEvent`` under `root`, one JSON array per line, until `unwatch`
    /// with the same `id` or the end of the connection.
    case watch(root: URL, latencyMilliseconds: Int, id: UUID, project: String?)
    /// Ends the watch `id`: the host sends the `end` of its stream.
    case unwatch(id: UUID)
    /// The files Send to <machine> takes from `path`, a file or a folder from `root`: ``SentFile``s, by path;
    /// a link out of `root` and git's own folder stay out, and so does a link to a folder. Refused as
    /// `refused(.tooLarge)` past ``FileSendPath/fileLimit`` files or ``FileSendPath/byteLimit`` bytes.
    case sendList(root: URL, path: String, project: String?)
    /// What a send would write over: the ``SentFile`` of each of `paths` from `root` that is a file, links
    /// inside `root` followed.
    case sendFacts(root: URL, paths: [String], project: String?)
    /// Writes the file `path` from `root` as Send to <machine> brings it, its folders made, executable or not, if
    /// the disk still holds `expected` (``WriteOutcome``); the bytes come up raw on stream `upload`. Nothing is
    /// written out of `root`.
    case receive(
        root: URL,
        path: String,
        executable: Bool,
        expected: DiskExpectation,
        upload: UInt32,
        project: String?
    )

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
        case .folderSize: "files.folderSize"
        case .modificationDate: "files.modificationDate"
        case .snapshot: "files.snapshot"
        case .write: "files.write"
        case .createFile: "files.createFile"
        case .move: "files.move"
        case .trash: "files.trash"
        case .watch: "files.watch"
        case .unwatch: "files.unwatch"
        case .sendList: "files.sendList"
        case .sendFacts: "files.sendFacts"
        case .receive: "files.receive"
        }
    }

    /// Whether the call changes the disk: it carries a `requestKey`, and the host runs it once.
    package var changesState: Bool {
        switch self {
        case .write, .createFile, .move, .trash, .receive: true
        case .list, .listLeavingOut, .entries, .ignoredFiles, .read, .readPrefix, .size, .folderSize, .modificationDate,
            .snapshot, .watch, .unwatch, .nestedRepositories, .kind, .sendList, .sendFacts:
            false
        }
    }

    /// Whether the answer comes on a stream rather than in the RPC answer: it can outgrow an RPC frame.
    package var streamsAnswer: Bool {
        switch self {
        case .list, .listLeavingOut, .entries, .ignoredFiles, .read, .readPrefix, .snapshot, .write, .watch,
            .nestedRepositories, .sendList, .sendFacts, .receive:
            true
        case .size, .folderSize, .modificationDate, .kind, .createFile, .move, .trash, .unwatch: false
        }
    }
}

/// The call of `search.text`: Find in files on the host's disk, cancelled by `$/cancel`.
package struct TextSearchCall: Codable, Hashable, Sendable {
    package var request: TextSearchRequest
    package var root: URL
    package var isRepository: Bool
    package var limit: Int
    /// The root of the project the search serves, whose places `root` lies in; `nil` from a client that does not
    /// tell, which the host refuses.
    package var project: String?

    package init(request: TextSearchRequest, root: URL, isRepository: Bool, limit: Int, project: String?) {
        self.request = request
        self.root = root
        self.isRepository = isRepository
        self.limit = limit
        self.project = project
    }

    /// The method's name.
    package static let method = "search.text"
}

/// The call of `review.rollbackHunk`: Review's ↶ on the host of the file.
package enum ReviewCall {
    /// The method's name.
    package static let rollbackHunk = "review.rollbackHunk"
}
