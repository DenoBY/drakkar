import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The content of a project's file in a ``ProjectFileStore``.
protocol ProjectFileContent: Codable, Sendable {
    /// Version of the file layout; a file from a newer Drakkar is not read.
    static var currentVersion: Int { get }
    /// What the store logs, such as `Backlog`.
    static var name: String { get }

    /// A content with nothing in it, for the project at `root`.
    init(root: String)

    /// True for a content that is kept as no file at all.
    var isEmpty: Bool { get }
}

/// One JSON file per project in `folder` (or none, to keep them in memory), named by a hash of the project's root,
/// 0600: what these files hold quotes code.
///
/// The store holds each project's content once read, and writes a change at once. A broken file is moved aside
/// (`<name>.broken.json`) and the project starts empty; a file from a newer Drakkar, or one that cannot be read,
/// stays as it is and is not written over in this run. A content that tests empty is written as no file at all.
actor ProjectFileStore<Content: ProjectFileContent> {
    private let folder: URL?
    private let log: any HostLog
    private var contents: [String: Content] = [:]
    /// Projects whose file this run must not replace: unreadable, or from a newer Drakkar.
    private var keptFiles: Set<String> = []

    /// Creates the store on `folder`; `nil` keeps every project only while the host runs.
    init(folder: URL?, log: any HostLog) {
        self.folder = folder
        self.log = log
    }

    /// Returns what is kept for `project`.
    func content(of project: String) -> Content {
        if let content = contents[project] { return content }
        let (read, older) = read(project)
        let content = read ?? Content(root: project)
        contents[project] = content
        // What an older layout became is written at once: read again, it could become something else, such as a
        // replica of another id. The older file stays beside it.
        // One not written stays as it is for this run.
        if let older, !keep(older, of: project) || !write(content, of: project) { keptFiles.insert(project) }
        return content
    }

    /// True when what is kept for `project` goes to its file, or the store keeps everything in memory: false for a
    /// file this run does not write, unreadable, of a newer Drakkar or of an older layout not kept.
    func writes(_ project: String) -> Bool {
        _ = content(of: project)
        return folder == nil || !keptFiles.contains(project)
    }

    /// Changes what is kept for `project` and writes it.
    ///
    /// - Parameters:
    ///   - project: The project's root, normalized.
    ///   - body: Turns what is kept into the new content.
    /// - Returns: The new content.
    @discardableResult
    func change(_ project: String, _ body: @Sendable (Content) throws -> Content) rethrows -> Content {
        let content = try body(content(of: project))
        contents[project] = content
        write(content, of: project)
        return content
    }

    /// Reads the project's file.
    ///
    /// - Returns: The content, `nil` when there is none to read; the file of an older layout, its version and bytes.
    private func read(_ project: String) -> (content: Content?, older: OlderFile?) {
        guard let file = file(of: project) else { return (nil, nil) }
        let data: Data
        do {
            guard let read = try StoredFile.read(file) else { return (nil, nil) }
            data = read
        } catch {
            log.error("\(Content.name) not read", detail: error.reason)
            keptFiles.insert(project)
            return (nil, nil)
        }
        guard let version = StoredFile.version(of: data) else {
            setAside(file, of: project)
            return (nil, nil)
        }
        // Reading a newer layout could drop what this version does not know, and the next write would erase it
        // for the newer Drakkar too.
        guard version <= Content.currentVersion else {
            log.error("\(Content.name) comes from a newer Drakkar (version \(version)); left as it is")
            keptFiles.insert(project)
            return (nil, nil)
        }
        guard let content = try? JSONDecoder().decode(Content.self, from: data) else {
            setAside(file, of: project)
            return (nil, nil)
        }
        return (content, version < Content.currentVersion ? OlderFile(version: version, data: data) : nil)
    }

    /// A project's file in a layout older than this Drakkar's.
    private struct OlderFile {
        var version: Int
        var data: Data
    }

    /// Keeps a file of an older layout beside the project's, as `<name>.v<version>.json`, before its upgrade replaces
    /// it; one that cannot be kept leaves the file as it is for this run.
    ///
    /// - Returns: True when the upgrade may replace the file.
    private func keep(_ older: OlderFile, of project: String) -> Bool {
        guard let file = file(of: project), !keptFiles.contains(project) else { return false }
        let name = file.deletingPathExtension().lastPathComponent
        let kept = file.deletingLastPathComponent().appending(path: "\(name).v\(older.version).json")
        do throws(StoredFile.Failure) {
            try StoredFile.write(older.data, to: kept)
            return true
        } catch {
            log.error("\(Content.name) of version \(older.version) not kept", detail: error.reason)
            keptFiles.insert(project)
            return false
        }
    }

    /// Writes what is kept for `project` to its file.
    ///
    /// - Returns: False when it was not written.
    @discardableResult
    private func write(_ content: Content, of project: String) -> Bool {
        guard let file = file(of: project), !keptFiles.contains(project) else { return false }
        do throws(StoredFile.Failure) {
            if content.isEmpty {
                try StoredFile.remove(file)
                return true
            }
            let data: Data
            do {
                data = try StoredFile.encode(content)
            } catch {
                log.error("\(Content.name) not written: it does not encode")
                return false
            }
            try StoredFile.write(data, to: file)
            return true
        } catch {
            log.error("\(Content.name) not written", detail: error.reason)
            return false
        }
    }

    private func file(of project: String) -> URL? {
        guard let folder else { return nil }
        let digest = SHA256Digest.digest(of: Data(project.utf8)).prefix(8)
        let name = digest.map { byte in
            let hex = String(byte, radix: 16)
            return hex.count == 1 ? "0" + hex : hex
        }.joined()
        return folder.appending(path: "\(name).json", directoryHint: .notDirectory)
    }

    /// Moves a broken file aside, or keeps it in place when it cannot be moved.
    private func setAside(_ file: URL, of project: String) {
        log.error("\(Content.name) file is broken; set aside")
        if !StoredFile.setAside(file) { keptFiles.insert(project) }
    }
}

/// What a project's file in `backlog/` holds: the machine's replica of the project's backlog.
///
/// A file of version 1 held the backlog alone; read, it becomes the tasks of a new replica, written as version 2 at
/// once, the old file kept beside it as `<name>.v1.json`.
struct BacklogFile: ProjectFileContent {
    static let currentVersion = 2
    static let name = "Backlog"
    /// The folder the files go in, in the host's data folder.
    static let folderName = "backlog"

    var version = Self.currentVersion
    /// The project's root, for whoever opens the file.
    var root: String
    var replica: BacklogReplica

    private enum CodingKeys: String, CodingKey {
        case version, root, replica, nextNumber, tasks
    }

    init(root: String) {
        self.root = root
        replica = BacklogReplica(id: Self.newReplicaID())
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .version)
        root = try container.decodeIfPresent(String.self, forKey: .root) ?? ""
        if version >= 2 {
            replica = try container.decode(BacklogReplica.self, forKey: .replica)
        } else {
            let nextNumber = try container.decodeIfPresent(Int.self, forKey: .nextNumber) ?? 1
            // A task this Drakkar cannot read costs only itself; its number is still never given again.
            let tasks = try container.decodeEach(BacklogTask.self, forKey: .tasks)
            replica = BacklogReplica(
                id: Self.newReplicaID(),
                holding: Backlog(tasks: tasks, nextNumber: nextNumber),
                now: HybridClock.millis(of: Date())
            )
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(version, forKey: .version)
        try container.encode(root, forKey: .root)
        try container.encode(replica, forKey: .replica)
    }

    var backlog: Backlog { replica.backlog }

    var isEmpty: Bool { replica.isUnused }

    /// The id of a replica made on this machine: each file its own, so one that starts again is a new replica.
    static func newReplicaID() -> String {
        UUID().uuidString.lowercased()
    }
}

/// What a project's file in `review-notes/` holds.
struct ReviewNotesFile: ProjectFileContent {
    static let currentVersion = 1
    static let name = "Review notes"
    /// The folder the files go in, in the host's data folder.
    static let folderName = "review-notes"

    var version = Self.currentVersion
    /// The project's root, for whoever opens the file.
    var root: String
    var copies: [String: CopyReviewNotes]

    private enum CodingKeys: String, CodingKey {
        case version, root, copies
    }

    init(root: String) {
        self.init(root: root, copies: [:])
    }

    init(root: String, copies: [String: CopyReviewNotes]) {
        self.root = root
        self.copies = copies.filter { !$0.value.isEmpty }
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        root = try container.decode(String.self, forKey: .root)
        copies = try container.decode([String: CopyReviewNotes].self, forKey: .copies).filter { !$0.value.isEmpty }
    }

    var isEmpty: Bool { copies.isEmpty }
}
