import DrakkarModel
import Foundation

/// Keeps the backlogs of projects between launches, one file per project.
package protocol BacklogStorage: Sendable {
    /// Reads the backlog kept for a project.
    ///
    /// - Parameter project: The project's root, normalized (`PathKey.normalized`).
    /// - Returns: The backlog; empty when nothing is kept or it cannot be read.
    func load(project: String) async -> Backlog

    /// Keeps `backlog` as the backlog of `project`, in place of what was kept before.
    ///
    /// Takes effect at once for ``load(project:)``; the file is written a moment later, off the caller's actor.
    func keep(_ backlog: Backlog, project: String)

    /// Writes what waits to be written and returns once it is on disk.
    func flush() async
}

/// ``BacklogStorage`` in Drakkar's data folder: `backlog/<hash of the project root>.json`, 0600: tasks quote
/// code and paths.
///
/// How it writes and what it does with a broken file: ``ProjectFileStore``.
package final class FileBacklogStore: BacklogStorage {
    package static let folderName = "backlog"
    /// Version of the file layout; a file from a newer Drakkar is not read.
    package static let currentVersion = 1

    /// What a project's file holds.
    private struct Content: Codable {
        var version = FileBacklogStore.currentVersion
        /// The project's root, for whoever opens the file.
        var root: String
        var nextNumber: Int
        var tasks: [BacklogTask]

        private enum CodingKeys: String, CodingKey {
            case version, root, nextNumber, tasks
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
    }

    private let store: ProjectFileStore<Content>

    /// Creates the store on `folder`, writing changes `delay` after the first of them.
    package init(folder: URL, delay: Duration = .seconds(1)) {
        store = ProjectFileStore(
            folder: folder,
            delay: delay,
            currentVersion: Self.currentVersion,
            isEmpty: \.backlog.isUnused,
            texts: .init(
                category: "backlog",
                notRead: "Backlog not read",
                notWritten: "Backlog not written",
                broken: "Backlog file is broken; set aside",
                fromNewer: { "Backlog comes from a newer Drakkar (version \($0)); left as it is" }
            )
        )
    }

    /// Creates the store in Drakkar's data folder `folder`.
    package convenience init(folder: AppSupportFolder) {
        self.init(folder: folder.url.appending(path: Self.folderName, directoryHint: .isDirectory))
    }

    @concurrent
    package func load(project: String) async -> Backlog {
        await store.load(project: project)?.backlog ?? Backlog()
    }

    package func keep(_ backlog: Backlog, project: String) {
        store.keep(Content(root: project, backlog: backlog), project: project)
    }

    package func flush() async {
        await store.flush()
    }
}
