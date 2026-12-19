import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// What a host keeps of its side of a move, in `<moves>/<id>/journal.json`: each step is written once it is done,
/// so a step asked again after a drop, or by the next run of the host, goes on from there.
struct MoveJournal: Codable, Hashable, Sendable {
    var id: UUID
    var role: MoveStatus.Role
    var step: MoveStatus.Step
    /// Where the workspace is on the source, where it will be on the target.
    var workspace: URL
    /// What the source read of it, on both sides.
    var source: MoveSource
    /// The source's Copy lines, read again by `move.recheck`.
    var copyLines: [String] = []
    /// The source's pack of the workspace and the commits it left out.
    var package: MovePackage?
    var known: [String]?
    /// The target's project and where its workspaces live.
    var project: URL?
    var layout: WorktreeLayout?
    /// The target's draft folder.
    var draft: URL?
    /// True once the target's commit began to move the draft to the workspace's place, from which taking the move
    /// back removes it, or takes the move on when work was done in it since.
    var placing: Bool?
    /// The machines as the user names them, which the commit was asked with: an abort that takes the move on keeps
    /// the note of the move with them.
    var from: String?
    var to: String?
    /// True once the target made the branch, which taking the move back removes.
    var madeBranch = false
    /// What the target takes of each part, by the raw value of ``MovePart``.
    var expected: [String: MovePackage] = [:]
    /// What the target's commit made.
    var arrival: MoveArrival?
    /// True once the target kept the note of the move for the agents of its sessions (``MoveNotes``): a commit asked
    /// again does not bring back a note an agent already read.
    var noted: Bool?

    var status: MoveStatus {
        MoveStatus(id: id, role: role, step: step, workspace: workspace)
    }
}

/// The bytes of a part a client uploads to `move.import`, from `offset` of the part.
struct MoveUpload: Sendable {
    let part: MovePart
    let package: MovePackage
    let offset: UInt64
    let bytes: InboundStream
}

/// The folders of a host's moves: one per move, with its journal and the files of its parts.
struct MoveFolders: Sendable {
    let root: URL

    /// The folder of the moves in the host's data folder.
    static let folderName = "moves"

    func folder(of id: UUID) -> URL {
        root.appending(path: id.uuidString.lowercased(), directoryHint: .isDirectory)
    }

    func journalFile(of id: UUID) -> URL {
        folder(of: id).appending(path: "journal.json", directoryHint: .notDirectory)
    }

    /// The file of a part's bytes.
    func part(_ part: MovePart, of id: UUID) -> URL {
        folder(of: id).appending(path: "\(part.rawValue).pack", directoryHint: .notDirectory)
    }

    /// A folder for what a step lays out on the way, emptied before each use.
    func scratch(of id: UUID) throws -> URL {
        let folder = folder(of: id).appending(path: "scratch", directoryHint: .isDirectory)
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Makes the move's folder, 0700: its files hold the user's work.
    func make(_ id: UUID) throws {
        try FileManager.default.createDirectory(
            at: folder(of: id),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    func journal(of id: UUID) -> MoveJournal? {
        storedJournal(of: id).read().content
    }

    func write(_ journal: MoveJournal) throws {
        try make(journal.id)
        try storedJournal(of: journal.id).write(journal)
    }

    /// A move's journal, version 1 which it does not state, one line as `JSONEncoder` writes it.
    func storedJournal(of id: UUID) -> VersionedFile<MoveJournal> {
        VersionedFile(url: journalFile(of: id), versions: JournalVersions.self, stamp: .implied, coding: .compact)
    }

    private enum JournalVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.cache

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    /// Forgets a move and every file of it.
    func remove(_ id: UUID) {
        try? FileManager.default.removeItem(at: folder(of: id))
    }

    /// The journals of every move kept.
    func journals() -> [MoveJournal] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: root.path(percentEncoded: false))) ?? []
        return names.compactMap { UUID(uuidString: $0) }.compactMap(journal(of:))
    }

    /// How many bytes of a part are here.
    func received(_ part: MovePart, of id: UUID) -> UInt64 {
        var info = stat()
        guard stat(self.part(part, of: id).path(percentEncoded: false), &info) == 0 else { return 0 }
        return UInt64(info.st_size)
    }
}
