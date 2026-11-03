import CryptoKit
import Foundation
import Synchronization
import os

/// One JSON file per project in `folder`, named by a hash of the project's root, 0600: what these files hold
/// quotes code.
///
/// Changes in a row are written once, a delay after the first, each write after the one before. A broken file
/// is moved aside (`<name>.broken.json`) and the project starts empty; a file from a newer Drakkar, or one that
/// cannot be read, stays as it is and is not written over in this run. A content that tests empty is written
/// as no file at all.
final class ProjectFileStore<Content: Codable & Sendable>: Sendable {
    /// What the store logs, in words of what it keeps.
    struct LogTexts: Sendable {
        var category: String
        var notRead: String
        var notWritten: String
        var broken: String
        var fromNewer: @Sendable (_ version: Int) -> String
    }

    private struct Header: Decodable {
        var version: Int
    }

    private struct Waiting {
        /// Contents not written yet, by project.
        var contents: [String: Content] = [:]
        var timer: Task<Void, Never>?
        var lastWrite: Task<Void, Never>?
        /// Projects whose file this run must not replace: unreadable, or from a newer Drakkar.
        var keptFiles: Set<String> = []
    }

    private let folder: URL
    private let delay: Duration
    private let currentVersion: Int
    private let isEmpty: @Sendable (Content) -> Bool
    private let texts: LogTexts
    private let log: Logger
    private let waiting = Mutex(Waiting())

    /// Creates the store on `folder`.
    ///
    /// - Parameters:
    ///   - folder: Where the files go.
    ///   - delay: How long after the first of several changes they are written.
    ///   - currentVersion: Version of the file layout; a file from a newer Drakkar is not read.
    ///   - isEmpty: True for a content that is written as no file at all.
    ///   - texts: What the store logs.
    init(
        folder: URL,
        delay: Duration,
        currentVersion: Int,
        isEmpty: @escaping @Sendable (Content) -> Bool,
        texts: LogTexts
    ) {
        self.folder = folder
        self.delay = delay
        self.currentVersion = currentVersion
        self.isEmpty = isEmpty
        self.texts = texts
        log = Logger(subsystem: "dev.drakkar", category: texts.category)
    }

    /// Reads what is kept for `project`, waiting to be written or on disk.
    ///
    /// - Returns: The content; `nil` when nothing is kept or it cannot be read.
    @concurrent
    func load(project: String) async -> Content? {
        if let waiting = waiting.withLock({ $0.contents[project] }) { return waiting }
        await waiting.withLock { $0.lastWrite }?.value
        let file = file(of: project)
        let data: Data
        do {
            guard let read = try JSONFile.read(file) else { return nil }
            data = read
        } catch {
            log.error("\(self.texts.notRead, privacy: .public): \(String(describing: error), privacy: .private)")
            keepFile(of: project)
            return nil
        }
        guard let version = try? JSONDecoder().decode(Header.self, from: data).version else {
            setAside(file, of: project)
            return nil
        }
        // Reading a newer layout could drop what this version does not know, and the next write would
        // erase it for the newer Drakkar too.
        guard version <= currentVersion else {
            log.error("\(self.texts.fromNewer(version), privacy: .public)")
            keepFile(of: project)
            return nil
        }
        guard let content = try? JSONDecoder().decode(Content.self, from: data) else {
            setAside(file, of: project)
            return nil
        }
        return content
    }

    /// Keeps `content` for `project`, in place of what was kept before.
    ///
    /// Takes effect at once for ``load(project:)``; the file is written a moment later, off the caller's actor.
    func keep(_ content: Content, project: String) {
        waiting.withLock { waiting in
            waiting.contents[project] = content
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

    /// Writes what waits to be written and returns once it is on disk.
    func flush() async {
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
            let write = Task { [self] in
                await previous?.value
                for (file, content) in files { self.write(content, to: file) }
            }
            waiting.lastWrite = write
            return write
        }
    }

    /// Writes a project's file, or removes it for an empty content.
    private func write(_ content: Content, to file: URL) {
        do {
            if isEmpty(content) {
                try FileManager.default.removeItem(at: file)
                return
            }
            try JSONFile.write(JSONFile.encode(content, for: file), to: file, permissions: 0o600)
        } catch let error as CocoaError where error.code == .fileNoSuchFile {
            // Nothing was kept for the project.
        } catch {
            log.error("\(self.texts.notWritten, privacy: .public): \(String(describing: error), privacy: .private)")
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
        log.error("\(self.texts.broken, privacy: .public)")
        if JSONFile.setAside(file) == nil { keepFile(of: project) }
    }
}
