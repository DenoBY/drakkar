import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// The highest `ws-N` a folder of workspaces has held, kept beside them: a new workspace always takes a higher
/// number.
///
/// The app remembers much by a workspace's folder (names, Backlog links, sessions, Review notes, layouts): a new
/// workspace in a deleted one's folder would inherit them. Read and raised inside the maker's add gate.
struct WorkspaceNumbers: Sendable {
    static let fileName = ".drakkar-workspace-numbers.json"

    private struct Saved: Codable {
        static let currentVersion = 1

        var version = currentVersion
        var highest: Int
    }

    private struct Kept {
        var highest = 0
        /// False for a file of a newer Drakkar: its number still counts, its layout is left as it is.
        var writable = true
    }

    let log: DrakkarLog

    /// Returns the highest number kept in `folder`, 0 when none is.
    func highest(in folder: URL) -> Int {
        kept(in: folder).highest
    }

    /// Keeps the number of `name` in `folder` when that `ws-N` is above the one kept.
    ///
    /// A failed write goes to the log: the next name still passes every folder, worktree and branch in use.
    func raise(to name: String, in folder: URL) {
        let kept = kept(in: folder)
        guard let number = WorkspaceEnvironment.number(of: name), number > kept.highest,
            number <= WorkspaceEnvironment.highestCountedNumber
        else { return }
        guard kept.writable else {
            log.error(
                "The workspace numbers come from a newer Drakkar; left as they are",
                detail: Self.file(in: folder).path(percentEncoded: false)
            )
            return
        }
        do {
            try StoredFile.write(try StoredFile.encode(Saved(highest: number)), to: Self.file(in: folder))
        } catch {
            log.error("The workspace numbers were not kept", error: error, context: folder.path(percentEncoded: false))
        }
    }

    /// Returns the next `ws-N`: above every number in `used` and every number `folders` kept.
    func next(after used: Set<String>, in folders: [URL]) -> String {
        WorkspaceEnvironment.name(above: used.compactMap(WorkspaceEnvironment.number(of:)) + folders.map(highest(in:)))
    }

    private func kept(in folder: URL) -> Kept {
        let file = Self.file(in: folder)
        let path = file.path(percentEncoded: false)
        let data: Data?
        do {
            data = try StoredFile.read(file)
        } catch {
            log.error("The workspace numbers were not read", error: error, context: path)
            return Kept()
        }
        guard let data else { return Kept() }
        let writable = (StoredFile.version(of: data) ?? 0) <= Saved.currentVersion
        guard let saved = try? JSONDecoder().decode(Saved.self, from: data) else {
            log.error("The workspace numbers were not read", detail: path)
            return Kept(writable: writable)
        }
        return Kept(highest: saved.highest, writable: writable)
    }

    private static func file(in folder: URL) -> URL {
        folder.appending(path: fileName)
    }
}
