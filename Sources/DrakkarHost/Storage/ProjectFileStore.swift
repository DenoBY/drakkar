import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The content of a project's file in a ``ProjectFileStore``.
protocol ProjectFileContent: Codable, Sendable {
    /// Version of the file layout. A file from a newer Drakkar is not read; an older one the content's decoder reads,
    /// and the store writes it in this layout.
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
/// The store holds each project's content once read, and writes a change at once. A file of an older layout is
/// written in this one as soon as it is read. A broken file is moved aside (`<name>.broken.json`) and the project
/// starts empty; a file from a newer Drakkar, or one that cannot be read, stays as it is and is not written over in
/// this run. A content that tests empty is written as no file at all.
actor ProjectFileStore<Content: ProjectFileContent> {
    private let folder: URL?
    private let log: DrakkarLog
    private var contents: [String: Content] = [:]
    /// Projects whose file this run must not replace: unreadable, or from a newer Drakkar.
    private var keptFiles: Set<String> = []
    /// Projects whose last write failed: what is kept for them is not on disk until a write goes through.
    private var unsaved: Set<String> = []

    /// Creates the store on `folder`; `nil` keeps every project only while the host runs.
    init(folder: URL?, log: DrakkarLog) {
        self.folder = folder
        self.log = log
    }

    /// Returns what is kept for `project`.
    func content(of project: String) -> Content {
        if let content = contents[project] { return content }
        let read = read(project)
        let content = read?.content ?? Content(root: project)
        contents[project] = content
        // Read again, an older layout could become another content, such as a replica of another id.
        if read?.isOlder == true { write(content, of: project) }
        return content
    }

    /// Readies what is kept for `project` to go to other machines: on disk, as the next run reads it.
    ///
    /// - Returns: True when it is on disk, or the store keeps everything in memory: false for a file this run does not
    ///   write, unreadable or from a newer Drakkar, and a write that failed, which the next call tries again.
    func readyToSync(_ project: String) -> Bool {
        let content = content(of: project)
        guard folder != nil else { return true }
        guard !keptFiles.contains(project) else { return false }
        return !unsaved.contains(project) || write(content, of: project)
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
    /// - Returns: The content and whether its file is of an older layout, `nil` when there is none to read.
    private func read(_ project: String) -> (content: Content, isOlder: Bool)? {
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
        // A newer layout could hold what this version does not know, and the next write would erase it.
        guard version <= Content.currentVersion else {
            log.error("\(Content.name) comes from a newer Drakkar (version \(version)); left as it is")
            keptFiles.insert(project)
            return nil
        }
        guard let content = try? JSONDecoder().decode(Content.self, from: data) else {
            setAside(file, of: project)
            return nil
        }
        return (content, version < Content.currentVersion)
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
        case version, root, replica
    }

    /// The keys of version 1, which held the backlog alone.
    private enum BacklogKeys: String, CodingKey {
        case nextNumber, tasks
    }

    init(root: String) {
        self.root = root
        replica = BacklogReplica(id: Self.newReplicaID())
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard try container.decode(Int.self, forKey: .version) == 1 else {
            root = try container.decode(String.self, forKey: .root)
            replica = try container.decode(BacklogReplica.self, forKey: .replica)
            return
        }
        root = try container.decodeIfPresent(String.self, forKey: .root) ?? ""
        let backlog = try decoder.container(keyedBy: BacklogKeys.self)
        let nextNumber = try backlog.decodeIfPresent(Int.self, forKey: .nextNumber) ?? 1
        // A task this Drakkar cannot read costs only itself; its number is still never given again.
        let tasks = try backlog.decodeEach(BacklogTask.self, forKey: .tasks)
        replica = BacklogReplica(
            id: Self.newReplicaID(),
            holding: Backlog(tasks: tasks, nextNumber: nextNumber),
            now: HybridClock.millis(of: Date())
        )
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
