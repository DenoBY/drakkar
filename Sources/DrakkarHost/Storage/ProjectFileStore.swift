import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The content of a project's file in a ``ProjectFileStore``.
protocol ProjectFileContent: Codable, Sendable {
    associatedtype Versions: DataFileVersions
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
/// (`<name>.broken.json`) and the project starts empty, and so does one older than the oldest layout read
/// (`<name>.v<N>.old.json`); a newer file, an older one that could not be moved, or one that cannot be read, stays as
/// it is and is not written over in this run. A content that tests empty is written as no file at all.
actor ProjectFileStore<Content: ProjectFileContent> {
    private let folder: URL?
    private let log: DrakkarLog
    private var contents: [String: Content] = [:]
    /// Projects whose file this run must not replace: unreadable, or of another layout.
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
        let content = read(project) ?? Content(root: project)
        contents[project] = content
        return content
    }

    /// Readies what is kept for `project` to go to other machines: on disk, as the next run reads it.
    ///
    /// - Returns: True when it is on disk, or the store keeps everything in memory: false for a file this run does not
    ///   write, unreadable or of another layout, and a write that failed, which the next call tries again.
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
    /// - Returns: The content, `nil` when there is none to read.
    private func read(_ project: String) -> Content? {
        guard let file = file(of: project) else { return nil }
        let found = file.read()
        switch found {
        case .missing:
            return nil
        case .content(let content, _):
            return content
        case .unreadable(let reason):
            log.error("\(Content.name) not read", detail: reason)
        case .newer(let version), .older(let version):
            // A newer layout could hold what this version does not know, and the next write would erase it; an older
            // one is here only when it could not be set aside.
            log.error("\(Content.name) is of version \(version), not \(file.version); left as it is")
        case .broken:
            log.error("\(Content.name) file is broken; set aside")
            if file.setAside() == nil { keptFiles.insert(project) }
            return nil
        }
        if found.keepsFile { keptFiles.insert(project) }
        return nil
    }

    /// Writes what is kept for `project` to its file; one that fails leaves the project ``unsaved`` until one goes
    /// through.
    ///
    /// - Returns: False when it was not written.
    @discardableResult
    private func write(_ content: Content, of project: String) -> Bool {
        guard let file = file(of: project), !keptFiles.contains(project) else { return false }
        do throws(VersionedFileError) {
            if content.isEmpty {
                try file.remove()
            } else {
                try file.write(content)
            }
            unsaved.remove(project)
            return true
        } catch {
            log.error("\(Content.name) not written", detail: error.sentence)
            unsaved.insert(project)
            return false
        }
    }

    func file(of project: String) -> VersionedFile<Content>? {
        guard let folder else { return nil }
        let digest = SHA256Digest.digest(of: Data(project.utf8)).prefix(8)
        let name = digest.map { byte in
            let hex = String(byte, radix: 16)
            return hex.count == 1 ? "0" + hex : hex
        }.joined()
        return VersionedFile(
            url: folder.appending(path: "\(name).json", directoryHint: .notDirectory),
            versions: Content.Versions.self,
            mode: 0o600
        )
    }
}

/// What a project's file in `backlog/` holds: the machine's replica of the project's backlog.
struct BacklogFile: ProjectFileContent {
    enum Versions: Int, DataFileVersions {
        case v2 = 2

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v2: nil
            }
        }
    }

    static let name = "Backlog"
    /// The folder the files go in, in the host's data folder.
    static let folderName = "backlog"

    /// The project's root, for whoever opens the file.
    var root: String
    var replica: BacklogReplica

    init(root: String) {
        self.root = root
        replica = BacklogReplica(id: Self.newReplicaID())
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
    enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    static let name = "Review notes"
    /// The folder the files go in, in the host's data folder.
    static let folderName = "review-notes"

    /// The project's root, for whoever opens the file.
    var root: String
    var copies: [String: CopyReviewNotes]

    private enum CodingKeys: String, CodingKey {
        case root, copies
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
        root = try container.decode(String.self, forKey: .root)
        copies = try container.decode([String: CopyReviewNotes].self, forKey: .copies).filter { !$0.value.isEmpty }
    }

    var isEmpty: Bool { copies.isEmpty }
}
