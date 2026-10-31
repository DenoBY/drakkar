import CryptoKit
import DrakkarCore
import Foundation
import Synchronization
import os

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
/// Changes in a row are written once, ``delay`` after the first, each write after the one before. A broken
/// file is moved aside (`<name>.broken.json`) and the project starts with an empty backlog; a file from a
/// newer Drakkar, or one that cannot be read, stays as it is and is not written over in this run.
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

    private struct Header: Decodable {
        var version: Int
    }

    private struct Waiting {
        /// Backlogs not written yet, by project.
        var contents: [String: Content] = [:]
        var timer: Task<Void, Never>?
        var lastWrite: Task<Void, Never>?
        /// Projects whose file this run must not replace: unreadable, or from a newer Drakkar.
        var keptFiles: Set<String> = []
    }

    private let folder: URL
    private let delay: Duration
    private let waiting = Mutex(Waiting())

    /// Creates the store on `folder`, writing changes `delay` after the first of them.
    package init(folder: URL, delay: Duration = .seconds(1)) {
        self.folder = folder
        self.delay = delay
    }

    /// Creates the store in Drakkar's data folder `folder`.
    package convenience init(folder: AppSupportFolder) {
        self.init(folder: folder.url.appending(path: Self.folderName, directoryHint: .isDirectory))
    }

    @concurrent
    package func load(project: String) async -> Backlog {
        if let waiting = waiting.withLock({ $0.contents[project] }) { return waiting.backlog }
        await waiting.withLock { $0.lastWrite }?.value
        let file = file(of: project)
        let data: Data
        do {
            guard let read = try JSONFile.read(file) else { return Backlog() }
            data = read
        } catch {
            Self.log.error("Backlog not read: \(String(describing: error), privacy: .private)")
            keepFile(of: project)
            return Backlog()
        }
        guard let version = try? JSONDecoder().decode(Header.self, from: data).version else {
            setAside(file, of: project)
            return Backlog()
        }
        // Reading a newer layout could drop what this version does not know, and the next write would
        // erase it for the newer Drakkar too.
        guard version <= Self.currentVersion else {
            Self.log.error("Backlog comes from a newer Drakkar (version \(version)); left as it is")
            keepFile(of: project)
            return Backlog()
        }
        guard let content = try? JSONDecoder().decode(Content.self, from: data) else {
            setAside(file, of: project)
            return Backlog()
        }
        return content.backlog
    }

    package func keep(_ backlog: Backlog, project: String) {
        waiting.withLock { waiting in
            waiting.contents[project] = Content(root: project, backlog: backlog)
            guard waiting.timer == nil else { return }
            let delay = delay
            // Holds the store until then: what was kept is written even if nothing else holds it.
            waiting.timer = Task { [self] in
                try? await Task.sleep(for: delay)
                guard !Task.isCancelled else { return }
                _ = writeWaiting()
            }
        }
    }

    package func flush() async {
        await writeWaiting().value
    }

    /// Starts writing what waits, after the write before it.
    ///
    /// - Returns: The write, done once every file is on disk.
    private func writeWaiting() -> Task<Void, Never> {
        waiting.withLock { waiting in
            waiting.timer?.cancel()
            waiting.timer = nil
            let contents = waiting.contents.filter { !waiting.keptFiles.contains($0.key) }
            waiting.contents = [:]
            let previous = waiting.lastWrite
            let files = contents.map { (file(of: $0.key), $0.value) }
            let write = Task {
                await previous?.value
                for (file, content) in files { Self.write(content, to: file) }
            }
            waiting.lastWrite = write
            return write
        }
    }

    /// Writes a project's file, or removes it for a backlog that never had a task.
    private static func write(_ content: Content, to file: URL) {
        do {
            if content.backlog.isUnused {
                try FileManager.default.removeItem(at: file)
                return
            }
            try JSONFile.write(JSONFile.encode(content, for: file), to: file, permissions: 0o600)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Nothing was kept for the project.
        } catch {
            log.error("Backlog not written: \(String(describing: error), privacy: .private)")
        }
    }

    private func file(of project: String) -> URL {
        let digest = SHA256.hash(data: Data(project.utf8)).prefix(8).map { String(format: "%02x", $0) }.joined()
        return folder.appending(path: "\(digest).json", directoryHint: .notDirectory)
    }

    private func keepFile(of project: String) {
        waiting.withLock { _ = $0.keptFiles.insert(project) }
    }

    /// Moves a broken file aside, or keeps it in place when it cannot be moved.
    private func setAside(_ file: URL, of project: String) {
        Self.log.error("Backlog file is broken; set aside")
        if JSONFile.setAside(file) == nil { keepFile(of: project) }
    }

    private static let log = Logger(subsystem: "dev.drakkar", category: "backlog")
}
