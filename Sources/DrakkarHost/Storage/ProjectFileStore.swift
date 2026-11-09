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
        let content = read(project) ?? Content(root: project)
        contents[project] = content
        return content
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

    private func write(_ content: Content, of project: String) {
        guard let file = file(of: project), !keptFiles.contains(project) else { return }
        do throws(StoredFile.Failure) {
            if content.isEmpty { return try StoredFile.remove(file) }
            let data: Data
            do {
                data = try StoredFile.encode(content)
            } catch {
                return log.error("\(Content.name) not written: it does not encode")
            }
            try StoredFile.write(data, to: file)
        } catch {
            log.error("\(Content.name) not written", detail: error.reason)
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

/// What a project's file in `backlog/` holds.
struct BacklogFile: ProjectFileContent {
    static let currentVersion = 1
    static let name = "Backlog"
    /// The folder the files go in, in the host's data folder.
    static let folderName = "backlog"

    var version = Self.currentVersion
    /// The project's root, for whoever opens the file.
    var root: String
    var nextNumber: Int
    var tasks: [BacklogTask]

    private enum CodingKeys: String, CodingKey {
        case version, root, nextNumber, tasks
    }

    init(root: String) {
        self.init(root: root, backlog: Backlog())
    }

    init(root: String, backlog: Backlog) {
        self.root = root
        nextNumber = backlog.nextNumber
        tasks = backlog.tasks
    }

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        root = try container.decodeIfPresent(String.self, forKey: .root) ?? ""
        nextNumber = try container.decodeIfPresent(Int.self, forKey: .nextNumber) ?? 1
        // A task this Drakkar cannot read costs only itself; its number is still never given again.
        tasks = try container.decodeEach(BacklogTask.self, forKey: .tasks)
    }

    var backlog: Backlog {
        Backlog(tasks: tasks, nextNumber: nextNumber)
    }

    var isEmpty: Bool { backlog.isUnused }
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
