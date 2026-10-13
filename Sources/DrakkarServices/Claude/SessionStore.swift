import DrakkarCore
import Foundation
import os

/// Claude Code sessions on disk: transcripts, the registry of running processes, renames.
package protocol SessionStore: Sendable {
    /// Lists the sessions that ran in a project.
    ///
    /// - Parameter directories: A project root and its worktrees.
    /// - Returns: Summaries newest first; transcripts that say nothing about their folder are left out.
    func sessions(in directories: [URL]) async -> [SessionSummary]

    /// Streams the summaries of `directories` now and after every change to their transcripts.
    ///
    /// The stream ends when the iteration ends.
    func sessionUpdates(in directories: [URL]) -> AsyncStream<[SessionSummary]>

    /// Reads and parses a whole transcript.
    ///
    /// - Throws: `SessionStoreError.readFailed`.
    func transcript(at file: URL) async throws(SessionStoreError) -> [TranscriptItem]

    /// Streams the transcript of a live session: the whole of it first, then again after every append.
    ///
    /// The stream fails with `FileWatchError` when the file does not exist yet (a new session
    /// writes it on the first prompt), and ends when the file is deleted or the iteration ends.
    func followTranscript(at file: URL) -> AsyncThrowingStream<[TranscriptItem], any Error>

    /// Running Claude Code processes; registry files of dead processes are left out.
    func liveSessions() async -> [LiveSession]

    /// Streams the running processes now and after every change to the registry.
    ///
    /// A process that dies without removing its file shows up as gone at the next change.
    func liveSessionUpdates() -> AsyncStream<[LiveSession]>

    /// Renames a session the way `/rename` does: appends a `custom-title` record to its transcript.
    ///
    /// - Throws: `SessionStoreError.emptyTitle`, or `.writeFailed`.
    func rename(_ session: SessionSummary, to title: String) async throws(SessionStoreError)
}

/// A session file Drakkar could not read or write.
package enum SessionStoreError: Error, Sendable, Hashable {
    /// The title has nothing but whitespace.
    case emptyTitle
    case readFailed(path: String, reason: String)
    case writeFailed(path: String, reason: String)
}

/// `SessionStore` on the files of Claude Code in `ClaudeHome`.
///
/// Summaries are cached by file size and modification date. A transcript that only grew is not
/// read again from the start: the message count resumes where it stopped, and only the head and
/// the tail are read anew.
package actor ClaudeSessionStore: SessionStore {
    private static let log = Logger(subsystem: "dev.drakkar", category: "session")
    private static let watchLatency = Duration.milliseconds(300)
    /// Transcripts read at once while indexing.
    private static let parallelReads = 4

    private let home: ClaudeHome
    private let watcher: any FileWatcher
    private let isAlive: @Sendable (Int32) -> Bool
    private var cache: [URL: IndexEntry] = [:]

    /// Creates a store.
    ///
    /// - Parameters:
    ///   - home: Claude Code's folder.
    ///   - watcher: Watches transcripts and the registry.
    ///   - isAlive: Tells whether a process id is running; replaced in tests.
    package init(
        home: ClaudeHome,
        watcher: any FileWatcher,
        isAlive: @escaping @Sendable (Int32) -> Bool = ClaudeSessionStore.isProcessAlive
    ) {
        self.home = home
        self.watcher = watcher
        self.isAlive = isAlive
    }

    // MARK: - Index

    package func sessions(in directories: [URL]) async -> [SessionSummary] {
        var summaries: [SessionSummary] = []
        var stale: [(FileStamp, IndexEntry?)] = []
        let folders = projectFolders(for: directories)
        let files = folders.flatMap(Self.transcripts)
        let present = Set(files.map(\.url))
        let names = Set(folders.map(\.lastPathComponent))
        for url in cache.keys where names.contains(url.deletingLastPathComponent().lastPathComponent) {
            if !present.contains(url) {
                cache[url] = nil
            }
        }
        for stamp in files {
            let cached = cache[stamp.url]
            if let cached, cached.size == stamp.size, cached.modified == stamp.modified {
                summaries.append(contentsOf: cached.summaries)
            } else {
                stale.append((stamp, cached))
            }
        }
        for (url, entry) in await Self.read(stale) {
            // A concurrent call may have stored a newer entry while this one was reading.
            if let current = cache[url], current.modified > entry.modified {
                summaries.append(contentsOf: current.summaries)
                continue
            }
            cache[url] = entry
            summaries.append(contentsOf: entry.summaries)
        }
        return summaries.sorted { $0.updatedAt > $1.updatedAt }
    }

    package nonisolated func sessionUpdates(in directories: [URL]) -> AsyncStream<[SessionSummary]> {
        let names = Set(projectFolders(for: directories).map(\.lastPathComponent))
        let root = Self.existingFolder(home.projects) ?? home.root
        let watcher = self.watcher
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let updates = Task {
                continuation.yield(await self.sessions(in: directories))
                for await batch in watcher.changes(under: root, latency: Self.watchLatency) {
                    guard batch.contains(where: { Self.touchesTranscripts($0, in: names) }) else { continue }
                    continuation.yield(await self.sessions(in: directories))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in updates.cancel() }
        }
    }

    private nonisolated func projectFolders(for directories: [URL]) -> [URL] {
        var folders: [URL] = []
        for folder in directories.flatMap(home.projectFolders) where !folders.contains(folder) {
            folders.append(folder)
        }
        return folders
    }

    /// True when `event` is about a transcript in one of the folders `names`, or asks for a rescan.
    private static func touchesTranscripts(_ event: FileEvent, in names: Set<String>) -> Bool {
        if event.flags.contains(.mustRescan) {
            return true
        }
        let url = URL(filePath: event.path)
        return names.contains(url.lastPathComponent)
            || (url.pathExtension == "jsonl" && names.contains(url.deletingLastPathComponent().lastPathComponent))
    }

    /// Size and date of a transcript when it was listed.
    private struct FileStamp: Sendable {
        var url: URL
        var size: UInt64
        var modified: Date
    }

    /// The summary of a transcript and what is needed to update it after an append.
    private struct IndexEntry: Sendable {
        var size: UInt64
        var modified: Date
        /// Counter after exactly `size` bytes, before `finish()`, so it can resume.
        var counter: MessageCounter
        /// `nil` when no record says where the session ran.
        var summary: SessionSummary?

        var summaries: [SessionSummary] {
            summary.map { [$0] } ?? []
        }
    }

    /// The `.jsonl` files directly in `folder`; subfolders hold subagent transcripts.
    private static func transcripts(in folder: URL) -> [FileStamp] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let urls: [URL]
        do {
            urls = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)
        } catch {
            // No folder means no session ever ran there; that is not an error.
            return []
        }
        return urls.compactMap { url in
            guard url.pathExtension == "jsonl",
                let values = try? url.resourceValues(forKeys: Set(keys)),
                values.isRegularFile == true,
                let size = values.fileSize,
                let modified = values.contentModificationDate
            else { return nil }
            return FileStamp(url: url, size: UInt64(size), modified: modified)
        }
    }

    /// Reads the stale transcripts a few at a time.
    @concurrent
    private static func read(_ stale: [(FileStamp, IndexEntry?)]) async -> [(URL, IndexEntry)] {
        await withTaskGroup(of: (URL, IndexEntry)?.self) { group in
            var results: [(URL, IndexEntry)] = []
            var pending = stale.makeIterator()
            for _ in 0..<parallelReads {
                guard let (stamp, previous) = pending.next() else { break }
                group.addTask { readEntry(stamp, previous: previous) }
            }
            for await result in group {
                if let result {
                    results.append(result)
                }
                if let (stamp, previous) = pending.next() {
                    group.addTask { readEntry(stamp, previous: previous) }
                }
            }
            return results
        }
    }

    private static func readEntry(_ stamp: FileStamp, previous: IndexEntry?) -> (URL, IndexEntry)? {
        do {
            let handle = try FileHandle(forReadingFrom: stamp.url)
            defer { close(handle) }
            // An append-only transcript keeps its earlier bytes; a smaller one was rewritten.
            let resume = previous.flatMap { $0.size <= stamp.size ? $0 : nil }
            var counter = resume?.counter ?? MessageCounter()
            try handle.seek(toOffset: resume?.size ?? 0)
            var remaining = stamp.size - (resume?.size ?? 0)
            // Up to the listed size only: a live session may be writing past it.
            while remaining > 0, let chunk = try handle.read(upToCount: Int(min(remaining, 1 << 20))), !chunk.isEmpty {
                counter.append(chunk)
                remaining -= UInt64(chunk.count)
            }
            var finished = counter
            finished.finish()

            let headBytes = UInt64(SessionSummaryReader.headBytes)
            try handle.seek(toOffset: 0)
            let head = try handle.read(upToCount: Int(min(stamp.size, headBytes))) ?? Data()
            var tail: Data?
            if stamp.size > headBytes {
                let start = max(headBytes, stamp.size - UInt64(SessionSummaryReader.tailBytes))
                try handle.seek(toOffset: start)
                tail = try handle.read(upToCount: Int(stamp.size - start)) ?? Data()
            }
            let summary = SessionSummaryReader.summary(
                head: head,
                tail: tail,
                messageCount: finished.count,
                transcript: stamp.url,
                modifiedAt: stamp.modified
            )
            return (
                stamp.url, IndexEntry(size: stamp.size, modified: stamp.modified, counter: counter, summary: summary)
            )
        } catch {
            log.error(
                "Cannot index \(stamp.url.path(percentEncoded: false), privacy: .private): \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)"
            )
            return nil
        }
    }

    // MARK: - Transcripts

    @concurrent
    package nonisolated func transcript(at file: URL) async throws(SessionStoreError) -> [TranscriptItem] {
        var parser = TranscriptParser()
        _ = try Self.feed(&parser, from: file)
        parser.finish()
        return parser.items()
    }

    package nonisolated func followTranscript(at file: URL) -> AsyncThrowingStream<[TranscriptItem], any Error> {
        let watcher = self.watcher
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let follow = Task {
                do {
                    // The existing part is parsed in one go: building items after each 1 MB chunk
                    // of a long transcript would redo the whole transcript dozens of times.
                    var parser = TranscriptParser()
                    let offset = try Self.feed(&parser, from: file)
                    continuation.yield(parser.items())
                    for try await append in watcher.appends(to: file, from: offset) {
                        switch append {
                        case .appended(let data, _):
                            parser.append(data)
                        case .truncated:
                            parser = TranscriptParser()
                        }
                        continuation.yield(parser.items())
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in follow.cancel() }
        }
    }

    /// Feeds the whole file to `parser`, leaving a last line without `\n` pending.
    ///
    /// - Returns: The number of bytes read.
    private static func feed(_ parser: inout TranscriptParser, from file: URL) throws(SessionStoreError) -> UInt64 {
        do {
            let handle = try FileHandle(forReadingFrom: file)
            defer { close(handle) }
            var offset: UInt64 = 0
            while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty {
                try Task.checkCancellation()
                parser.append(chunk)
                offset += UInt64(chunk.count)
            }
            return offset
        } catch {
            throw .readFailed(path: file.path(percentEncoded: false), reason: error.localizedDescription)
        }
    }

    // MARK: - Live registry

    @concurrent
    package nonisolated func liveSessions() async -> [LiveSession] {
        let files: [URL]
        do {
            files = try FileManager.default.contentsOfDirectory(at: home.sessions, includingPropertiesForKeys: nil)
        } catch {
            // The folder appears with the first running session.
            return []
        }
        return files.filter { $0.pathExtension == "json" }.compactMap { file in
            do {
                let session = try LiveSession(json: Data(contentsOf: file))
                return isAlive(session.pid) ? session : nil
            } catch {
                // A file being rewritten or left by an old version; the next change reads it again.
                return nil
            }
        }
        .sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }
    }

    package nonisolated func liveSessionUpdates() -> AsyncStream<[LiveSession]> {
        let folder = home.sessions
        let root = Self.existingFolder(folder) ?? home.root
        let watcher = self.watcher
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let updates = Task {
                continuation.yield(await self.liveSessions())
                for await batch in watcher.changes(under: root, latency: Self.watchLatency) {
                    let touchesRegistry = batch.contains {
                        $0.flags.contains(.mustRescan)
                            || URL(filePath: $0.path).deletingLastPathComponent().lastPathComponent
                                == folder.lastPathComponent
                    }
                    guard touchesRegistry else { continue }
                    continuation.yield(await self.liveSessions())
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in updates.cancel() }
        }
    }

    /// True when a process with `pid` exists, ours or not.
    package static func isProcessAlive(_ pid: Int32) -> Bool {
        guard pid > 0 else { return false }
        return kill(pid, 0) == 0 || errno == EPERM
    }

    // MARK: - Rename

    package nonisolated func rename(_ session: SessionSummary, to title: String) async throws(SessionStoreError) {
        guard let record = CustomTitleRecord.line(title: title, sessionID: session.id) else { throw .emptyTitle }
        let path = session.transcript.path(percentEncoded: false)
        // O_APPEND makes the write land at the real end even while Claude Code appends to a live session.
        let descriptor = open(path, O_RDWR | O_APPEND)
        guard descriptor >= 0 else { throw .writeFailed(path: path, reason: String(cString: strerror(errno))) }
        defer { Darwin.close(descriptor) }
        var data = Data()
        var info = stat()
        if fstat(descriptor, &info) == 0, info.st_size > 0 {
            var last: UInt8 = 0
            if pread(descriptor, &last, 1, info.st_size - 1) == 1, last != UInt8(ascii: "\n") {
                // Without it the record glues onto the last line and both are lost.
                data.append(UInt8(ascii: "\n"))
            }
        }
        data.append(record)
        let written = data.withUnsafeBytes { write(descriptor, $0.baseAddress, $0.count) }
        guard written == data.count else {
            throw .writeFailed(path: path, reason: written < 0 ? String(cString: strerror(errno)) : "short write")
        }
    }

    // MARK: - Helpers

    private static func existingFolder(_ url: URL) -> URL? {
        var isDirectory: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isDirectory)
        return exists && isDirectory.boolValue ? url : nil
    }

    private static func close(_ handle: FileHandle) {
        do {
            try handle.close()
        } catch {
            // Closing a read-only handle has nothing to flush; the error carries no meaning.
            log.debug(
                "Closing a transcript failed: \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)"
            )
        }
    }
}
