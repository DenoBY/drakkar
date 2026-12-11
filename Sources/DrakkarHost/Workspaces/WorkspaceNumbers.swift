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

    let log: DrakkarLog

    /// Returns the highest number kept in `folder`, 0 when none is.
    func highest(in folder: URL) -> Int {
        let file = Self.file(in: folder)
        guard let data = FileManager.default.contents(atPath: file.path(percentEncoded: false)) else { return 0 }
        guard let saved = try? JSONDecoder().decode(Saved.self, from: data) else {
            log.error("The workspace numbers were not read", detail: file.path(percentEncoded: false))
            return 0
        }
        return saved.highest
    }

    /// Keeps `name`'s number in `folder` when it is a `ws-N` above the one kept.
    ///
    /// A failed write goes to the log: the next name still passes every folder, worktree and branch in use.
    func raise(to name: String, in folder: URL) {
        guard let number = WorkspaceEnvironment.number(of: name), number > highest(in: folder) else { return }
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try JSONEncoder().encode(Saved(highest: number)).write(to: Self.file(in: folder), options: .atomic)
        } catch {
            log.error("The workspace numbers were not kept", error: error, context: folder.path(percentEncoded: false))
        }
    }

    /// Returns the next `ws-N`: above every number in `used` and every number `folders` kept.
    func next(after used: Set<String>, in folders: [URL]) -> String {
        let highest = (used.compactMap(WorkspaceEnvironment.number(of:)) + folders.map(highest(in:))).max() ?? 0
        return "\(WorkspaceEnvironment.namePrefix)\(max(highest, 0) + 1)"
    }

    private static func file(in folder: URL) -> URL {
        folder.appending(path: fileName)
    }
}
