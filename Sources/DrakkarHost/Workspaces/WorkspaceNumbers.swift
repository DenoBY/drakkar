import DrakkarLocalFiles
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

    struct Saved: Codable, Sendable {
        var highest: Int
    }

    private enum Versions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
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

    /// Keeps the number of `name` in `folder` when that `ws-N` is above the one kept; a broken file is set aside
    /// first, and an unreadable one is not written over.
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
                detail: Self.file(in: folder).url.path(percentEncoded: false)
            )
            return
        }
        let file = Self.file(in: folder)
        do throws(VersionedFileError) {
            _ = try file.contentToChange()
            try file.write(Saved(highest: number))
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
        let path = file.url.path(percentEncoded: false)
        switch file.read() {
        case .missing:
            return Kept()
        case .content(let saved, _):
            return Kept(highest: saved.highest)
        case .newer, .older:
            // A newer layout's number still counts while it still says one.
            let highest = (try? Data(contentsOf: file.url))
                .flatMap { try? JSONDecoder().decode(Saved.self, from: $0) }?.highest
            return Kept(highest: highest ?? 0, writable: false)
        case .unreadable(let reason):
            log.error("The workspace numbers were not read", detail: "\(path): \(reason)")
            return Kept()
        case .broken:
            log.error("The workspace numbers were not read", detail: path)
            return Kept()
        }
    }

    static func file(in folder: URL) -> VersionedFile<Saved> {
        VersionedFile(
            url: folder.appending(path: fileName),
            versions: Versions.self,
            mode: 0o600
        )
    }
}
