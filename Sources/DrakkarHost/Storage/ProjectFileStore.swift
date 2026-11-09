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

    /// The version of the layout the content is written in.
    var version: Int { get }

    /// The content written in this Drakkar's layout, ``currentVersion``.
    func upgraded() -> Self
}

extension ProjectFileContent {
    /// A content of one layout is written in it already.
    func upgraded() -> Self { self }
}

/// One JSON file per project in `folder` (or none, to keep them in memory), named by a hash of the project's root,
/// 0600: what these files hold quotes code.
///
/// The store holds each project's content once read, and writes a change at once, in the layout it was read in: a
/// file of an older layout stays readable by an older Drakkar until ``readyToSync(_:)`` upgrades it, the old file
/// kept beside it. A broken file is moved aside (`<name>.broken.json`) and the project starts empty; a file from a
/// newer Drakkar, or one that cannot be read, stays as it is and is not written over in this run. A content that
/// tests empty is written as no file at all.
actor ProjectFileStore<Content: ProjectFileContent> {
    private let folder: URL?
    private let log: any HostLog
    private var contents: [String: Content] = [:]
    /// Projects whose file this run must not replace: unreadable, or from a newer Drakkar.
    private var keptFiles: Set<String> = []
    /// Projects whose last write failed: what is kept for them is not on disk until a write goes through.
    private var unsaved: Set<String> = []

    /// Creates the store on `folder`; `nil` keeps every project only while the host runs.
    init(folder: URL?, log: any HostLog) {
        self.folder = folder
        self.log = log
    }

    /// Returns what is kept for `project`.
    func content(of project: String) -> Content {
        if let content = contents[project] { return content }
        let content = read(project) ?? Content(root: project)
        contents[project] = content
        return content
    }

    /// Readies what is kept for `project` to go to other machines.
    ///
    /// It is upgraded to this Drakkar's layout and on disk, the file of the older layout kept beside it: read again,
    /// an older layout could become something else, such as a replica of another id.
    ///
    /// - Returns: True when it is on disk in this Drakkar's layout, or the store keeps everything in memory: false
    ///   for a file this run does not write, unreadable or of a newer Drakkar, an older file that could not be kept
    ///   and a write that failed, which the next call tries again.
    func readyToSync(_ project: String) -> Bool {
        let content = content(of: project)
        guard folder != nil else {
            contents[project] = content.upgraded()
            return true
        }
        guard !keptFiles.contains(project) else { return false }
        guard content.version < Content.currentVersion else {
            return !unsaved.contains(project) || write(content, of: project)
        }
        if let older = olderFile(of: project), !keep(older, of: project) { return false }
        let upgraded = content.upgraded()
        contents[project] = upgraded
        return write(upgraded, of: project)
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
    /// - Returns: The content, `nil` when there is none to read.
    private func read(_ project: String) -> Content? {
        guard let file = file(of: project) else { return nil }
        let data: Data
        do {
            guard let read = try StoredFile.read(file) else { return nil }
            data = read
        } catch {
            log.error("\(Content.name) not read", detail: error.reason)
            keptFiles.insert(project)
            return nil
        }
        guard let version = StoredFile.version(of: data) else {
            setAside(file, of: project)
            return nil
        }
        // Reading a newer layout could drop what this version does not know, and the next write would erase it
        // for the newer Drakkar too.
        guard version <= Content.currentVersion else {
            log.error("\(Content.name) comes from a newer Drakkar (version \(version)); left as it is")
            keptFiles.insert(project)
            return nil
        }
        guard let content = try? JSONDecoder().decode(Content.self, from: data) else {
            setAside(file, of: project)
            return nil
        }
        return content
    }

    /// The project's file as it is on disk when it is of an older layout, `nil` for any other.
    private func olderFile(of project: String) -> OlderFile? {
        guard let file = file(of: project), let data = try? StoredFile.read(file),
            let version = StoredFile.version(of: data), version < Content.currentVersion
        else { return nil }
        return OlderFile(version: version, data: data)
    }

    /// A project's file in a layout older than this Drakkar's.
    private struct OlderFile {
        var version: Int
        var data: Data
    }

    /// Keeps a file of an older layout beside the project's, as `<name>.v<version>.json`, before its upgrade replaces
    /// it; one that cannot be kept leaves the file as it is, in its layout, until the next upgrade.
    ///
    /// - Returns: True when the upgrade may replace the file.
    private func keep(_ older: OlderFile, of project: String) -> Bool {
        guard let file = file(of: project) else { return false }
        let name = file.deletingPathExtension().lastPathComponent
        let kept = file.deletingLastPathComponent().appending(path: "\(name).v\(older.version).json")
        do throws(StoredFile.Failure) {
            try StoredFile.write(older.data, to: kept)
            return true
        } catch {
            log.error("\(Content.name) of version \(older.version) not kept", detail: error.reason)
            return false
        }
    }

    /// Writes what is kept for `project` to its file; one that fails leaves the project ``unsaved`` until one goes
    /// through.
    ///
    /// - Returns: False when it was not written.
    @discardableResult
    private func write(_ content: Content, of project: String) -> Bool {
        guard let file = file(of: project), !keptFiles.contains(project) else { return false }
        do throws(StoredFile.Failure) {
            if content.isEmpty {
                try StoredFile.remove(file)
            } else {
                let data: Data
                do {
                    data = try StoredFile.encode(content)
                } catch {
                    log.error("\(Content.name) not written: it does not encode")
                    unsaved.insert(project)
                    return false
                }
                try StoredFile.write(data, to: file)
            }
            unsaved.remove(project)
            return true
        } catch {
            log.error("\(Content.name) not written", detail: error.reason)
            unsaved.insert(project)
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
/// A file of version 1 holds the backlog alone, as an older Drakkar reads and writes it; read, it becomes the tasks
/// of a new replica, and it stays version 1, written as such, until the machine first syncs the backlog: then it is
/// written as version 2 with the replica, the old file kept beside it as `<name>.v1.json`. A new project's file
/// starts as version 1 too.
struct BacklogFile: ProjectFileContent {
    static let currentVersion = 2
    /// The layout of a backlog the machine has not synced: the backlog alone.
    static let unsyncedVersion = 1
    static let name = "Backlog"
    /// The folder the files go in, in the host's data folder.
    static let folderName = "backlog"

    var version = Self.unsyncedVersion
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
        version = try container.decode(Int.self, forKey: .version)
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
        guard version >= Self.currentVersion else {
            let backlog = backlog
            try container.encode(backlog.nextNumber, forKey: .nextNumber)
            try container.encode(backlog.tasks, forKey: .tasks)
            return
        }
        try container.encode(replica, forKey: .replica)
    }

    var backlog: Backlog { replica.backlog }

    var isEmpty: Bool { replica.isUnused }

    func upgraded() -> BacklogFile {
        var upgraded = self
        upgraded.version = Self.currentVersion
        return upgraded
    }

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
