import DrakkarLocalFiles
import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The notes of moves that the agents of the sessions that came read with their next prompt on this machine
/// (``MoveNote``), one file per session in `<moves>/notes/`: a note outlives the journal of its move, which goes once
/// the move is done, and waits until the agent is resumed, however much later.
struct MoveNotes: Sendable {
    let folder: URL

    /// What a note's file holds.
    struct Note: Codable, Sendable {
        var text: String
    }

    private enum NoteVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    /// The file of the note of `session`, version 1 which it does not state, one line as `JSONEncoder` writes it;
    /// `nil` for a session id that is no UUID, which names no file here.
    func file(of session: String) -> VersionedFile<Note>? {
        guard let id = UUID(uuidString: session) else { return nil }
        return VersionedFile(
            url: folder.appending(path: "\(id.uuidString.lowercased()).json", directoryHint: .notDirectory),
            versions: NoteVersions.self,
            stamp: .implied,
            coding: .compact
        )
    }

    /// Keeps `text` for each of `sessions`, replacing a note one of them waits with; a broken note is set aside
    /// first.
    func write(_ text: String, for sessions: [String]) throws {
        let files = sessions.compactMap(file(of:))
        guard !files.isEmpty else { return }
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        for file in files {
            _ = try file.contentToChange()
            try file.write(Note(text: text))
        }
    }

    /// The note `session` waits with, which it no longer waits with then; `nil` for none. A broken note is set
    /// aside, for fixing by hand.
    ///
    /// A note the disk does not let go goes to `log`: the agent would read it with each prompt.
    func take(_ session: String, log: DrakkarLog) -> String? {
        guard let file = file(of: session) else { return nil }
        let found = file.read()
        switch found {
        case .content: break
        case .missing, .newer, .older, .unreadable: return nil
        case .broken:
            if file.setAside() == nil { log.error("A broken note of a move stays", detail: file.url.lastPathComponent) }
            return nil
        }
        do {
            try FileManager.default.removeItem(at: file.url)
        } catch {
            log.error("The note of a move stays after its agent read it", detail: String(describing: error))
        }
        return found.content?.text
    }

    /// Forgets the notes of `sessions`, which left the machine.
    func remove(_ sessions: [String]) {
        for file in sessions.compactMap(file(of:)) { try? FileManager.default.removeItem(at: file.url) }
    }
}

extension MoveFolders {
    /// The notes the moved sessions' agents read here: beside the moves, in a folder no move's id names.
    var notes: MoveNotes {
        MoveNotes(folder: root.appending(path: "notes", directoryHint: .isDirectory))
    }
}
