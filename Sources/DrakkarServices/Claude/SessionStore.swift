import DrakkarCore
import Foundation
import os

/// The folders whose Claude Code sessions a project lists.
package struct SessionScope: Sendable, Hashable {
    /// A project root and its worktrees.
    package var directories: [URL]
    /// Folders that hold the project's copies.
    ///
    /// Such as `~/.drakkar/worktrees/<repoKey>`, `<root>/.worktrees` and `<root>/.claude/worktrees`;
    /// sessions of copies removed from them are listed too. Empty lists `directories` only.
    package var workspacesFolders: [URL]

    package init(directories: [URL], workspacesFolders: [URL] = []) {
        self.directories = directories
        self.workspacesFolders = workspacesFolders
    }
}

/// Claude Code sessions on disk: transcripts, the registry of running processes, renames.
package protocol SessionStore: Sendable {
    /// Lists the sessions that ran in a project.
    ///
    /// - Parameter scope: A project root, its worktrees and the folder of its workspaces.
    /// - Returns: Summaries newest first; transcripts that say nothing about their folder are left out.
    func sessions(in scope: SessionScope) async -> [SessionSummary]

    /// Streams the summaries of `scope` now and after every change to their transcripts.
    ///
    /// The stream ends when the iteration ends.
    func sessionUpdates(in scope: SessionScope) -> AsyncStream<[SessionSummary]>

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

    /// Tells whether the transcript of a session is anywhere among the agent's sessions, whatever folder
    /// it ran in: `--resume` finds it in any of them. Reads only.
    func hasTranscript(ofSession sessionID: String) async -> Bool

    /// Writes what the store keeps between launches now, not after its usual pause; called before quitting.
    func saveIndex() async
}

extension SessionStore {
    package func saveIndex() async {}

    /// Lists the sessions that ran in `directories`, without those of removed workspaces.
    package func sessions(in directories: [URL]) async -> [SessionSummary] {
        await sessions(in: SessionScope(directories: directories))
    }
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
/// the tail are read anew. Calls at once share the reading of a transcript they list with the same
/// size and date; one that lists it changed reads it again.
///
/// With a `SessionIndexFile`, the cache outlives the launch: it starts from the file, read as the
/// store is made, and changes are written to it after a pause and by `saveIndex()`.
package actor ClaudeSessionStore: SessionStore {
    private static let log = Logger(subsystem: "dev.drakkar", category: "session")
    private static let watchLatency = Duration.milliseconds(300)
    /// Transcripts read at once while indexing.
    private static let parallelReads = 4
    /// How old the date a folder was last listed gets before a listing writes it to the index anew.
    private static let listedDateStep: TimeInterval = 24 * 60 * 60

    private let home: ClaudeHome
    private let watcher: any FileWatcher
    private let isRunning: @Sendable (LiveSession) -> Bool
    private let willRead: @Sendable (URL) async -> Void
    private var cache: [URL: SessionIndexEntry] = [:]
    /// Transcripts being read, with the size and date they are read at.
    private var reading: [URL: Reading] = [:]
    private var nextBatch = 0
    private let indexFile: SessionIndexFile?
    private let indexWriter: SessionIndexWriter?
    /// Reads the index file from the store's creation on; `nil` once the cache has it.
    private var indexLoad: Task<SessionIndexContents, Never>?
    /// When each transcript folder, by name, was last listed; kept in the index file.
    private var listedFolders: [String: Date] = [:]
    /// True when the cache changed since the last write.
    private var unsaved = false
    private var lastWrite: ContinuousClock.Instant?
    private var saveTask: Task<Void, Never>?
    private var snapshots = 0

    /// Creates a store.
    ///
    /// - Parameters:
    ///   - home: Claude Code's folder.
    ///   - watcher: Watches transcripts and the registry.
    ///   - index: Where the cache of summaries is kept between launches; `nil` keeps it in memory only.
    ///   - isRunning: Tells whether the process of a registry file still runs; replaced in tests.
    ///   - willRead: Runs before a transcript is read for the index; tests count and hold reads.
    package init(
        home: ClaudeHome,
        watcher: any FileWatcher,
        index: SessionIndexFile? = nil,
        isRunning: @escaping @Sendable (LiveSession) -> Bool = ClaudeSessionStore.isRunning,
        willRead: @escaping @Sendable (URL) async -> Void = { _ in }
    ) {
        self.home = home
        self.watcher = watcher
        indexFile = index
        indexWriter = index.map(SessionIndexWriter.init)
        // Read while the app starts, before the first call lists the transcripts.
        indexLoad = index.map { file in Task { file.load() } }
        self.isRunning = isRunning
        self.willRead = willRead
    }

    // MARK: - Index

    package func sessions(in scope: SessionScope) async -> [SessionSummary] {
        var summaries: [SessionSummary] = []
        var stale: [(FileStamp, SessionIndexEntry?)] = []
        var batches: [Int: Task<[URL: SessionIndexEntry], Never>] = [:]
        // Transcripts read by this call or one it joined, and whether their folder needs `filter`.
        var awaited: [(url: URL, byPrefix: Bool)] = []
        let direct = directFolders(for: scope.directories)
        let byPrefix = workspaceFolders(inside: scope.workspacesFolders).filter { !direct.contains($0) }
        let folders = direct + byPrefix
        let filter = WorkspaceFilter(
            workspacesFolders: scope.workspacesFolders.flatMap(ClaudeHome.spellings(ofFolder:))
        )
        let prefixed = Set(byPrefix)
        let listed = folders.map { (byPrefix: prefixed.contains($0), stamps: Self.transcripts(in: $0)) }
        await loadIndex()
        forgetRemoved(present: Set(listed.flatMap { $0.stamps.map(\.url) }), in: Set(folders.map(\.lastPathComponent)))
        for folder in listed {
            for stamp in folder.stamps {
                let cached = cache[stamp.url]
                if let cached, cached.size == stamp.size, cached.modified == stamp.modified {
                    summaries.append(contentsOf: filter.kept(cached.summaries, byPrefix: folder.byPrefix))
                } else if let shared = reading[stamp.url], shared.stamp == stamp {
                    batches[shared.batch] = shared.task
                    awaited.append((stamp.url, folder.byPrefix))
                } else {
                    stale.append((stamp, cached))
                    awaited.append((stamp.url, folder.byPrefix))
                }
            }
        }
        if !stale.isEmpty {
            let (batch, task) = startReading(stale)
            batches[batch] = task
        }
        var read: [URL: SessionIndexEntry] = [:]
        for task in batches.values {
            // The read is its own task: a caller cancelled while waiting leaves it to the others.
            read.merge(await task.value) { first, _ in first }
        }
        for (url, foundByPrefix) in awaited {
            // A transcript that could not be read is left out, whatever the cache holds.
            guard var entry = read[url] else { continue }
            // A concurrent call may have stored a newer entry while this one was waiting.
            if let current = cache[url], current.isNewer(than: entry) {
                entry = current
            }
            summaries.append(contentsOf: filter.kept(entry.summaries, byPrefix: foundByPrefix))
        }
        // Sorting indices moves integers, not summaries.
        let order = summaries.indices.sorted { summaries[$0].updatedAt > summaries[$1].updatedAt }
        return order.map { summaries[$0] }
    }

    /// Drops the entries of transcripts gone from the folders `names`, which hold those of `present`,
    /// and notes the folders as listed now.
    private func forgetRemoved(present: Set<URL>, in names: Set<String>) {
        // Cheap set lookups first: taking the folder of every cached URL costs more than listing.
        var changed = false
        for url in cache.keys where !present.contains(url) && names.contains(Self.folderName(of: url)) {
            cache[url] = nil
            changed = true
        }
        if indexFile != nil {
            let now = Date.now
            for name in names {
                // A date a day old goes to the file, so a folder listed often is not forgotten.
                if let previous = listedFolders[name], now.timeIntervalSince(previous) > Self.listedDateStep {
                    changed = true
                }
                listedFolders[name] = now
            }
        }
        if changed {
            indexChanged()
        }
    }

    private static func folderName(of transcript: URL) -> String {
        transcript.deletingLastPathComponent().lastPathComponent
    }

    /// Reads `stale` in a task of its own that later calls listing the same stamps wait for too.
    private func startReading(
        _ stale: [(FileStamp, SessionIndexEntry?)]
    ) -> (batch: Int, task: Task<[URL: SessionIndexEntry], Never>) {
        let batch = nextBatch
        nextBatch += 1
        let willRead = self.willRead
        let task = Task {
            let entries = Dictionary(await Self.read(stale, willRead: willRead)) { first, _ in first }
            finishReading(batch, entries)
            return entries
        }
        for (stamp, _) in stale {
            reading[stamp.url] = Reading(stamp: stamp, batch: batch, task: task)
        }
        return (batch, task)
    }

    /// Stores what `batch` read, unless a newer entry is there already, and stops sharing its reads.
    private func finishReading(_ batch: Int, _ entries: [URL: SessionIndexEntry]) {
        var stored = false
        for (url, entry) in entries {
            if let current = cache[url], current.isNewer(than: entry) {
                continue
            }
            cache[url] = entry
            stored = true
        }
        reading = reading.filter { $0.value.batch != batch }
        if stored {
            indexChanged()
        }
    }

    // MARK: - Index file

    /// Takes the index file into the cache, once, before any call touches the cache.
    private func loadIndex() async {
        guard let load = indexLoad else { return }
        let contents = await load.value
        // Re-check after await: a call waiting at the same time may have taken it in.
        guard indexLoad != nil else { return }
        indexLoad = nil
        cache.merge(contents.entries) { current, _ in current }
        listedFolders.merge(contents.listedFolders) { current, _ in current }
        // Entries of folders listed long ago leave at a write, which nothing else may ask for.
        if forgetUnlisted() {
            indexChanged()
        }
    }

    /// Schedules a write after a quiet time, but not sooner than the shortest time between writes.
    ///
    /// A write already scheduled keeps its time: a running agent changes its transcript all the time.
    private func indexChanged() {
        guard let indexFile else { return }
        unsaved = true
        guard saveTask == nil else { return }
        let soonest = lastWrite.map { $0 + indexFile.minimumInterval } ?? .now
        let deadline = max(ContinuousClock.now + indexFile.quiet, soonest)
        saveTask = Task {
            try? await Task.sleep(until: deadline)
            await writeScheduled()
        }
    }

    private func writeScheduled() async {
        // `saveIndex()` cancelled this task and wrote the index itself.
        guard !Task.isCancelled else { return }
        saveTask = nil
        await writeIndex()
    }

    package func saveIndex() async {
        saveTask?.cancel()
        saveTask = nil
        await writeIndex()
    }

    /// Drops the entries of transcript folders no call has listed for `forgetUnlisted`.
    ///
    /// - Returns: True when it dropped any.
    private func forgetUnlisted() -> Bool {
        guard let indexFile else { return false }
        let cutoff = Date.now - indexFile.forgetUnlisted
        let forgotten = Set(listedFolders.filter { $0.value < cutoff }.keys)
        guard !forgotten.isEmpty else { return false }
        listedFolders = listedFolders.filter { $0.value >= cutoff }
        let count = cache.count
        cache = cache.filter { url, _ in !forgotten.contains(Self.folderName(of: url)) }
        return cache.count != count
    }

    /// Writes the cache to the index file when it changed since the last write.
    private func writeIndex() async {
        guard let indexWriter else { return }
        if forgetUnlisted() {
            unsaved = true
        }
        guard unsaved else { return }
        unsaved = false
        lastWrite = .now
        snapshots += 1
        await indexWriter.write(SessionIndexContents(entries: cache, listedFolders: listedFolders), snapshot: snapshots)
    }

    /// Keeps sessions found by folder prefix only when they ran inside the workspaces folder.
    ///
    /// The encoded name loses the difference between `/`, `.`, `-` and `_`, so `<root>--worktrees-x`
    /// may as well be `<root>/.worktrees-old/x` or `<root>/_worktrees/x`.
    private struct WorkspaceFilter {
        /// Spellings of the workspaces folder, without a trailing slash.
        var workspacesFolders: [String]

        /// Keeps all `summaries` of an exact folder, and those that ran in a workspace of one found by prefix.
        func kept(_ summaries: [SessionSummary], byPrefix: Bool) -> [SessionSummary] {
            guard byPrefix else { return summaries }
            return summaries.filter { summary in
                let cwd = ClaudeHome.plainPath(of: summary.cwd) + "/"
                return workspacesFolders.contains { cwd.hasPrefix($0 + "/") }
            }
        }
    }

    package nonisolated func sessionUpdates(in scope: SessionScope) -> AsyncStream<[SessionSummary]> {
        // Exact names need no directory listing, so this stays cheap on the caller's thread; folders
        // of removed workspaces match by prefix and are listed later, inside the actor.
        let names = FolderNames(
            names: Set(scope.directories.flatMap(home.projectFolders).map(\.lastPathComponent)),
            prefixes: scope.workspacesFolders.flatMap(home.projectFolderPrefixes)
        )
        let root = Self.existingFolder(home.projects) ?? home.root
        let watcher = self.watcher
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let updates = Task {
                continuation.yield(await self.sessions(in: scope))
                for await batch in watcher.changes(under: root, latency: Self.watchLatency) {
                    guard batch.contains(where: { Self.touchesTranscripts($0, in: names) }) else { continue }
                    continuation.yield(await self.sessions(in: scope))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in updates.cancel() }
        }
    }

    /// The transcript folders of `directories`, without repeats.
    private func directFolders(for directories: [URL]) -> [URL] {
        var folders: [URL] = []
        for folder in directories.flatMap(home.projectFolders) where !folders.contains(folder) {
            folders.append(folder)
        }
        return folders
    }

    /// Transcript folders of sessions that ran in any copy inside `workspacesFolders`, removed ones included.
    ///
    /// Lists `~/.claude/projects`, so it runs inside the actor, never on the caller's thread.
    private func workspaceFolders(inside workspacesFolders: [URL]) -> [URL] {
        guard !workspacesFolders.isEmpty else { return [] }
        let prefixes = workspacesFolders.flatMap(home.projectFolderPrefixes(inside:))
        let folders: [URL]
        do {
            folders = try FileManager.default.contentsOfDirectory(
                at: home.projects,
                includingPropertiesForKeys: [.isDirectoryKey]
            )
        } catch {
            // No projects folder means no session ever ran; that is not an error.
            return []
        }
        return folders.filter { folder in
            let name = folder.lastPathComponent
            return prefixes.contains { name.hasPrefix($0) }
        }
        .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Names of the transcript folders a stream follows: exact ones, and those of workspaces by prefix.
    private struct FolderNames: Sendable {
        var names: Set<String>
        var prefixes: [String]

        func contains(_ name: String) -> Bool {
            names.contains(name) || prefixes.contains { name.hasPrefix($0) }
        }
    }

    /// True when `event` is about a transcript in one of the folders `names`, or asks for a rescan.
    private static func touchesTranscripts(_ event: FileEvent, in names: FolderNames) -> Bool {
        if event.flags.contains(.mustRescan) {
            return true
        }
        let url = URL(filePath: event.path)
        return names.contains(url.lastPathComponent)
            || (url.pathExtension == "jsonl" && names.contains(url.deletingLastPathComponent().lastPathComponent))
    }

    /// Size and date of a transcript when it was listed.
    private struct FileStamp: Sendable, Equatable {
        var url: URL
        var size: UInt64
        var modified: Date
    }

    /// A transcript being read for the index, shared by the calls that list it with the same stamp.
    private struct Reading: Sendable {
        var stamp: FileStamp
        var batch: Int
        var task: Task<[URL: SessionIndexEntry], Never>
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
    private static func read(
        _ stale: [(FileStamp, SessionIndexEntry?)],
        willRead: @escaping @Sendable (URL) async -> Void
    ) async -> [(URL, SessionIndexEntry)] {
        await withTaskGroup(of: (URL, SessionIndexEntry)?.self) { group in
            var results: [(URL, SessionIndexEntry)] = []
            var pending = stale.makeIterator()
            for _ in 0..<parallelReads {
                guard let (stamp, previous) = pending.next() else { break }
                group.addTask {
                    await willRead(stamp.url)
                    return readEntry(stamp, previous: previous)
                }
            }
            for await result in group {
                if let result {
                    results.append(result)
                }
                if let (stamp, previous) = pending.next() {
                    group.addTask {
                        await willRead(stamp.url)
                        return readEntry(stamp, previous: previous)
                    }
                }
            }
            return results
        }
    }

    private static func readEntry(_ stamp: FileStamp, previous: SessionIndexEntry?) -> (URL, SessionIndexEntry)? {
        do {
            let handle = try FileHandle(forReadingFrom: stamp.url)
            defer { close(handle) }
            // An append-only transcript keeps its earlier bytes; a smaller one, or one whose bytes
            // before the old end changed, was rewritten.
            var resume = previous.flatMap { $0.size <= stamp.size ? $0 : nil }
            if let kept = resume, try edge(of: handle, before: kept.size) != kept.edge {
                resume = nil
            }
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
                // A file between the head and the tail size has no bytes before its tail.
                let start = max(headBytes, stamp.size - min(stamp.size, UInt64(SessionSummaryReader.tailBytes)))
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
            let entry = SessionIndexEntry(
                size: stamp.size,
                modified: stamp.modified,
                counter: counter,
                edge: try edge(of: handle, before: stamp.size),
                summary: summary
            )
            return (stamp.url, entry)
        } catch {
            log.error(
                "Cannot index \(stamp.url.path(percentEncoded: false), privacy: .private): \(ErrorKind.of(error), privacy: .public) \(error, privacy: .private)"
            )
            return nil
        }
    }

    /// The last `SessionIndexEntry.edgeBytes` bytes before `offset`.
    private static func edge(of handle: FileHandle, before offset: UInt64) throws -> Data {
        let count = min(offset, UInt64(SessionIndexEntry.edgeBytes))
        try handle.seek(toOffset: offset - count)
        return try handle.read(upToCount: Int(count)) ?? Data()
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
                return isRunning(session) ? session : nil
            } catch {
                // A file being rewritten or left by an old version; the next change reads it again.
                return nil
            }
        }
        .sorted { ($0.startedAt ?? .distantPast) > ($1.startedAt ?? .distantPast) }
    }

    package nonisolated func liveSessionUpdates() -> AsyncStream<[LiveSession]> {
        let folder = home.sessions
        let watcher = self.watcher
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let updates = Task {
                continuation.yield(await self.liveSessions())
                let home = self.home
                while !Task.isCancelled {
                    if Self.existingFolder(folder) != nil {
                        for await batch in watcher.changes(under: folder, latency: Self.watchLatency) {
                            guard batch.contains(where: { Self.touchesRegistry($0, folder: folder) }) else { continue }
                            continuation.yield(await self.liveSessions())
                        }
                        break
                    }
                    // Until the registry exists, the closest folder above it is watched only for it to
                    // appear, not for the whole run.
                    guard let above = Self.closestExistingFolder(in: home) else { break }
                    var appeared = false
                    for await _ in watcher.changes(under: above, latency: Self.watchLatency)
                    where Self.closestExistingFolder(in: home) != above
                        || Self.existingFolder(folder) != nil
                    {
                        appeared = true
                        break
                    }
                    guard appeared else { break }
                    continuation.yield(await self.liveSessions())
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in updates.cancel() }
        }
    }

    /// The closest folder above the registry that exists: Claude Code's folder, or its parent.
    private static func closestExistingFolder(in home: ClaudeHome) -> URL? {
        [home.root, home.root.deletingLastPathComponent()].lazy.compactMap(existingFolder).first
    }

    private static func touchesRegistry(_ event: FileEvent, folder: URL) -> Bool {
        event.flags.contains(.mustRescan)
            || URL(filePath: event.path).deletingLastPathComponent().lastPathComponent == folder.lastPathComponent
    }

    /// True when the process of `session` runs and is the one that wrote the file.
    ///
    /// `kill` answering EPERM is someone else's process: claude runs as this user, so its pid was
    /// reused. A process that started at another time than `procStart` got the pid of one that ended.
    /// Without `procStart`, one that started after the session did got the pid later: Claude Code
    /// (2.1.302) writes `startedAt` as the time its process registers, and a `/resume` or `/clear`
    /// in that process changes the session id of the file, not that time, so it is never before
    /// the process's own start.
    package static func isRunning(_ session: LiveSession) -> Bool {
        guard session.pid > 0, kill(session.pid, 0) == 0 else { return false }
        guard session.processStart != nil || session.startedAt != nil else { return true }
        guard let started = processStart(of: session.pid) else { return false }
        if let written = session.processStart {
            return abs(started.timeIntervalSince(written)) < startSlack
        }
        return started.timeIntervalSince(session.startedAt ?? started) < startSlack
    }

    /// How far two readings of one start may be apart: `procStart` has whole seconds.
    private static let startSlack: TimeInterval = 1.5

    /// When the process `pid` started, from the kernel; `nil` when it is gone.
    static func processStart(of pid: Int32) -> Date? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return Date(timeIntervalSince1970: Double(info.pbi_start_tvsec) + Double(info.pbi_start_tvusec) / 1_000_000)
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

    // MARK: - Lookup

    package nonisolated func hasTranscript(ofSession sessionID: String) async -> Bool {
        await Self.hasTranscript(sessionID, in: home.projects)
    }

    /// True when a folder of `projects` holds `<id>.jsonl`.
    @concurrent
    private nonisolated static func hasTranscript(_ sessionID: String, in projects: URL) async -> Bool {
        // The id names a file: anything but a UUID could reach outside the transcript folders.
        guard UUID(uuidString: sessionID) != nil else { return false }
        let manager = FileManager.default
        let folders = (try? manager.contentsOfDirectory(at: projects, includingPropertiesForKeys: nil)) ?? []
        return folders.contains { folder in
            manager.fileExists(atPath: folder.appending(path: "\(sessionID).jsonl").path(percentEncoded: false))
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
