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
    private struct Note: Codable {
        var text: String
    }

    /// The file of the note of `session`, `nil` for a session id that is no UUID, which names no file here.
    private func file(of session: String) -> URL? {
        guard let id = UUID(uuidString: session) else { return nil }
        return folder.appending(path: "\(id.uuidString.lowercased()).json", directoryHint: .notDirectory)
    }

    /// Keeps `text` for each of `sessions`, replacing a note one of them waits with.
    func write(_ text: String, for sessions: [String]) throws {
        let files = sessions.compactMap(file(of:))
        guard !files.isEmpty else { return }
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let data = try JSONEncoder().encode(Note(text: text))
        for file in files { try AtomicFile.write(data, to: file) }
    }

    /// The note `session` waits with, which it no longer waits with then; `nil` for none.
    ///
    /// A note the disk does not let go goes to `log`: the agent would read it with each prompt.
    func take(_ session: String, log: DrakkarLog) -> String? {
        guard let file = file(of: session), let data = try? Data(contentsOf: file) else { return nil }
        do {
            try FileManager.default.removeItem(at: file)
        } catch {
            log.error("The note of a move stays after its agent read it", detail: String(describing: error))
        }
        return (try? JSONDecoder().decode(Note.self, from: data))?.text
    }

    /// Forgets the notes of `sessions`, which left the machine.
    func remove(_ sessions: [String]) {
        for file in sessions.compactMap(file(of:)) { try? FileManager.default.removeItem(at: file) }
    }
}

extension MoveFolders {
    /// The notes the moved sessions' agents read here: beside the moves, in a folder no move's id names.
    var notes: MoveNotes {
        MoveNotes(folder: root.appending(path: "notes", directoryHint: .isDirectory))
    }
}
