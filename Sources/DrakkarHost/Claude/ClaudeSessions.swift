import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// `SessionStore` on the files of Claude Code in ``ClaudeFolders``, on the host's own disk.
///
/// Summaries are cached by file size and modification date. A transcript that only grew is not
/// read again from the start: the message count resumes where it stopped, and only the head and
/// the tail are read anew. Calls at once share the reading of a transcript they list with the same
/// size and date; one that lists it changed reads it again.
///
/// With a `SessionIndexFile`, the cache outlives the launch: it starts from the file, read as the
/// store is made, and changes are written to it after a pause and by `saveIndex()`.
package actor ClaudeSessions: SessionStore {
    private static let watchLatency = Duration.milliseconds(300)
    /// Transcripts read at once while indexing.
    private static let parallelReads = 4
    /// How old the date a folder was last listed gets before a listing writes it to the index anew.
    private static let listedDateStep: TimeInterval = 24 * 60 * 60

    private let home: ClaudeFolders
    private let watcher: any FolderWatcher
    private let follower: any FileFollower
    private let log: DrakkarLog
    private let isRunning: @Sendable (LiveSession) -> Bool
    private let willRead: @Sendable (URL) async -> Void
    /// True on a server, whose agents keep a moved workspace's sessions in a folder named after its id.
    private let byWorkspaceID: Bool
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
    ///   - follower: Follows a live session's transcript.
    ///   - log: Where what went wrong is written.
    ///   - index: Where the cache of summaries is kept between launches; `nil` keeps it in memory only.
    ///   - byWorkspaceID: True on a server: a workspace's sessions are also in the folder named after its id
    ///     (``ProjectFolderName/workspace(_:)``), where a move lays them.
    ///   - isRunning: Tells whether the process of a registry file still runs: by its pid and when it started;
    ///     by its pid alone unless given.
    ///   - willRead: Runs before a transcript is read for the index; tests count and hold reads.
    package init(
        home: ClaudeFolders,
        watcher: any FolderWatcher,
        follower: any FileFollower,
        log: DrakkarLog = .silent,
        index: SessionIndexFile? = nil,
        byWorkspaceID: Bool = false,
        isRunning: @escaping @Sendable (LiveSession) -> Bool = { ClaudeSessions.isRunning($0) { _ in .unknown } },
        willRead: @escaping @Sendable (URL) async -> Void = { _ in }
    ) {
        self.home = home
        self.watcher = watcher
        self.follower = follower
        self.log = log
        indexFile = index
        indexWriter = index.map { SessionIndexWriter(file: $0, log: log) }
        // Read while the host starts, before the first call lists the transcripts.
        // swiftlint:disable:next unowned_task - its handle is kept in `indexLoad`
        indexLoad = index.map { file in Task { file.load(log: log) } }
        self.isRunning = isRunning
        self.byWorkspaceID = byWorkspaceID
        self.willRead = willRead
    }

    // MARK: - Index

    package func sessions(in scope: SessionScope) async -> [SessionSummary] {
        var summaries: [SessionSummary] = []
        var stale: [(FileStamp, SessionIndexEntry?)] = []
        var batches: [Int: Task<[URL: SessionIndexEntry], Never>] = [:]
        // Transcripts read by this call or one it joined, and how their folder was found.
        var awaited: [(url: URL, origin: FolderOrigin)] = []
        let direct = directFolders(for: scope.directories)
        // By name: a home behind a symlink lists the same folder under another path, and its sessions would come twice.
        var names = Set(direct.map(\.lastPathComponent))
        let ofWorkspaces = workspaceIDFolders(for: scope.directories).filter {
            names.insert($0.folder.lastPathComponent).inserted
        }
        let byPrefix = workspaceFolders(inside: scope.workspacesFolders).filter {
            !names.contains($0.lastPathComponent)
        }
        let found: [(folder: URL, origin: FolderOrigin)] =
            direct.map { ($0, .direct) } + ofWorkspaces.map { ($0.folder, .workspace($0.directory)) }
            + byPrefix.map { ($0, .byPrefix) }
        let filter = WorkspaceFilter(
            workspacesFolders: scope.workspacesFolders.flatMap(ClaudeFolders.spellings(ofFolder:))
        )
        let listed = found.map { (origin: $0.origin, stamps: Self.transcripts(in: $0.folder)) }
        await loadIndex()
        forgetRemoved(
            present: Set(listed.flatMap { $0.stamps.map(\.url) }),
            in: Set(found.map(\.folder.lastPathComponent))
        )
        for folder in listed {
            for stamp in folder.stamps {
                let cached = cache[stamp.url]
                if let cached, cached.size == stamp.size, cached.modified == stamp.modified {
                    summaries.append(contentsOf: filter.kept(cached.summaries, from: folder.origin))
                } else if let shared = reading[stamp.url], shared.stamp == stamp {
                    batches[shared.batch] = shared.task
                    awaited.append((stamp.url, folder.origin))
                } else {
                    stale.append((stamp, cached))
                    awaited.append((stamp.url, folder.origin))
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
        for (url, origin) in awaited {
            // A transcript that could not be read is left out, whatever the cache holds.
            guard var entry = read[url] else { continue }
            // A concurrent call may have stored a newer entry while this one was waiting.
            if let current = cache[url], current.isNewer(than: entry) {
                entry = current
            }
            summaries.append(contentsOf: filter.kept(entry.summaries, from: origin))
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
        let log = log
        let task = Task {
            let entries = Dictionary(await Self.read(stale, log: log, willRead: willRead)) { first, _ in first }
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
        let soonest = lastWrite.map { $0 + SessionIndexFile.minimumInterval } ?? .now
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
        guard indexFile != nil else { return false }
        let cutoff = Date.now - SessionIndexFile.forgetUnlisted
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

    /// How a transcript folder of a listing was found.
    private enum FolderOrigin {
        /// Named after one of the listed directories' paths.
        case direct
        /// Named after the id of the workspace at this directory: its sessions moved there with it.
        case workspace(URL)
        /// Named as a copy inside the workspaces folder, removed ones included.
        case byPrefix
    }

    /// Keeps sessions found by folder prefix only when they ran inside the workspaces folder.
    ///
    /// The encoded name loses the difference between `/`, `.`, `-` and `_`, so `<root>--worktrees-x`
    /// may as well be `<root>/.worktrees-old/x` or `<root>/_worktrees/x`.
    private struct WorkspaceFilter {
        /// Spellings of the workspaces folder, without a trailing slash.
        var workspacesFolders: [String]

        /// Keeps all `summaries` of an exact folder, and those that ran in a workspace of one found by prefix; those
        /// of a workspace's own folder run in it now, wherever they ran before it moved.
        func kept(_ summaries: [SessionSummary], from origin: FolderOrigin) -> [SessionSummary] {
            switch origin {
            case .direct:
                return summaries
            case .workspace(let directory):
                return summaries.map { summary in
                    var moved = summary
                    moved.cwd = directory
                    return moved
                }
            case .byPrefix:
                return summaries.filter { summary in
                    let cwd = PathKey.plain(summary.cwd)
                    return workspacesFolders.contains { PathKey.isWithin(cwd, $0) }
                }
            }
        }
    }

    package nonisolated func sessionUpdates(in scope: SessionScope) -> AsyncStream<[SessionSummary]> {
        // Exact names need no directory listing, so this stays cheap on the caller's thread; folders
        // of removed workspaces match by prefix and are listed later, inside the actor.
        let exact = FolderNames(
            names: Set(scope.directories.flatMap(home.projectFolders).map(\.lastPathComponent)),
            prefixes: scope.workspacesFolders.flatMap(home.projectFolderPrefixes)
        )
        let root = Self.existingFolder(home.projects) ?? home.root
        let watcher = self.watcher
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let updates = Task {
                let changes = watcher.changes(under: root, latency: Self.watchLatency)
                // A workspace's id names its folder before any session of it moves there; reading markers is the
                // actor's work.
                var names = exact
                names.names.formUnion(
                    await self.workspaceIDFolders(for: scope.directories).map(\.folder.lastPathComponent)
                )
                // Read once the watch is on: a transcript written before it is told by no event.
                continuation.yield(await self.sessions(in: scope))
                for await batch in changes {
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

    /// The transcript folders named after the ids of the workspaces among `directories`, with the directory of each,
    /// on a host whose agents keep a moved workspace's sessions so (``ProjectFolderName/workspace(_:)``); none
    /// elsewhere.
    ///
    /// Reads each directory's marker, so it runs inside the actor, never on the caller's thread.
    private func workspaceIDFolders(for directories: [URL]) -> [(folder: URL, directory: URL)] {
        guard byWorkspaceID else { return [] }
        var folders: [(folder: URL, directory: URL)] = []
        for directory in directories {
            guard let gitdir = AgentFilesSync.linkedGitdir(of: directory),
                let marker = WorktreeMarkers.read(gitdir: gitdir, log: log)
            else { continue }
            let folder = home.projects.appending(
                path: ProjectFolderName.workspace(marker.id),
                directoryHint: .isDirectory
            )
            if !folders.contains(where: { $0.folder == folder }) { folders.append((folder, directory)) }
        }
        return folders
    }

    /// Transcript folders of sessions that ran in any copy inside `workspacesFolders`, removed ones included.
    ///
    /// Lists `~/.claude/projects`, so it runs inside the actor, never on the caller's thread.
    private func workspaceFolders(inside workspacesFolders: [URL]) -> [URL] {
        guard !workspacesFolders.isEmpty else { return [] }
        let prefixes = workspacesFolders.flatMap(home.projectFolderPrefixes(inside:))
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: home.projects.path(percentEncoded: false))
        } catch {
            // No projects folder means no session ever ran; that is not an error.
            return []
        }
        return names.filter { name in prefixes.contains { name.hasPrefix($0) } }
            .sorted()
            .map { home.projects.appending(path: $0, directoryHint: .isDirectory) }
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
    struct FileStamp: Sendable, Equatable {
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
    static func transcripts(in folder: URL) -> [FileStamp] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))
        } catch {
            // No folder means no session ever ran there; that is not an error.
            return []
        }
        return names.compactMap { name in
            guard name.hasSuffix(".jsonl") else { return nil }
            let url = folder.appending(path: name, directoryHint: .notDirectory)
            var info = stat()
            // A link is not a transcript: the listing by resource values saw the link itself, not what it names.
            guard lstat(url.path(percentEncoded: false), &info) == 0, info.st_mode & S_IFMT == S_IFREG else {
                return nil
            }
            return FileStamp(url: url, size: UInt64(info.st_size), modified: modificationDate(of: info))
        }
    }

    /// The modification date of a file as `stat` gives it, to the nanosecond as Foundation reads it.
    private static func modificationDate(of info: stat) -> Date {
        #if canImport(Darwin)
            let time = info.st_mtimespec
        #else
            let time = info.st_mtim
        #endif
        return Date(timeIntervalSince1970: Double(time.tv_sec) + Double(time.tv_nsec) / 1_000_000_000)
    }

    /// Reads the stale transcripts a few at a time.
    @concurrent
    private static func read(
        _ stale: [(FileStamp, SessionIndexEntry?)],
        log: DrakkarLog,
        willRead: @escaping @Sendable (URL) async -> Void
    ) async -> [(URL, SessionIndexEntry)] {
        await withTaskGroup(of: (URL, SessionIndexEntry)?.self) { group in
            var results: [(URL, SessionIndexEntry)] = []
            var pending = stale.makeIterator()
            for _ in 0..<parallelReads {
                guard let (stamp, previous) = pending.next() else { break }
                group.addTask {
                    await willRead(stamp.url)
                    return readEntry(stamp, previous: previous, log: log)
                }
            }
            for await result in group {
                if let result {
                    results.append(result)
                }
                if let (stamp, previous) = pending.next() {
                    group.addTask {
                        await willRead(stamp.url)
                        return readEntry(stamp, previous: previous, log: log)
                    }
                }
            }
            return results
        }
    }

    private static func readEntry(
        _ stamp: FileStamp,
        previous: SessionIndexEntry?,
        log: DrakkarLog
    ) -> (URL, SessionIndexEntry)? {
        do {
            let file = try TranscriptFile(stamp.url)
            // An append-only transcript keeps its earlier bytes; a smaller one, or one whose bytes
            // before the old end changed, was rewritten.
            var resume = previous.flatMap { $0.size <= stamp.size ? $0 : nil }
            if let kept = resume, try edge(of: file, before: kept.size) != kept.edge {
                resume = nil
            }
            var counter = resume?.counter ?? MessageCounter()
            var offset = resume?.size ?? 0
            // Up to the listed size only: a live session may be writing past it.
            while offset < stamp.size {
                let chunk = try file.read(at: offset, count: Int(min(stamp.size - offset, 1 << 20)))
                guard !chunk.isEmpty else { break }
                counter.append(chunk)
                offset += UInt64(chunk.count)
            }
            var finished = counter
            finished.finish()

            let (head, tail) = try headAndTail(of: file, size: stamp.size)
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
                edge: try edge(of: file, before: stamp.size),
                summary: summary
            )
            return (stamp.url, entry)
        } catch {
            log.error("Cannot index a transcript", detail: "\(stamp.url.path(percentEncoded: false)): \(error.reason)")
            return nil
        }
    }

    /// The bytes ``SessionSummaryReader`` reads of a transcript of `size` bytes: its start, and its end unless the start
    /// is all of it.
    private static func headAndTail(
        of file: TranscriptFile,
        size: UInt64
    ) throws(TranscriptFile.Failure) -> (head: Data, tail: Data?) {
        let headBytes = UInt64(SessionSummaryReader.headBytes)
        let head = try file.read(at: 0, count: Int(min(size, headBytes)))
        guard size > headBytes else { return (head, nil) }
        // A file between the head and the tail size has no bytes before its tail.
        let start = max(headBytes, size - min(size, UInt64(SessionSummaryReader.tailBytes)))
        return (head, try file.read(at: start, count: Int(size - start)))
    }

    /// The last `SessionIndexEntry.edgeBytes` bytes before `offset`.
    private static func edge(of file: TranscriptFile, before offset: UInt64) throws(TranscriptFile.Failure) -> Data {
        let count = min(offset, UInt64(SessionIndexEntry.edgeBytes))
        return try file.read(at: offset - count, count: Int(count))
    }

    // MARK: - Transcripts

    @concurrent
    package nonisolated func transcript(at file: URL, of agent: AgentKind) async throws(SessionStoreError)
        -> [TranscriptItem]
    {
        var parser = TranscriptParser()
        _ = try Self.feed(&parser, from: file)
        parser.finish()
        return parser.items()
    }

    package nonisolated func followTranscript(at file: URL, of agent: AgentKind) -> AsyncThrowingStream<
        [TranscriptItem], any Error
    > {
        let follower = follower
        return AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let follow = Task {
                do {
                    // The existing part is parsed in one go: building items after each 1 MB chunk
                    // of a long transcript would redo the whole transcript dozens of times.
                    var parser = TranscriptParser()
                    let offset = try Self.feed(&parser, from: file)
                    continuation.yield(parser.items())
                    for try await append in follower.appends(to: file, from: offset) {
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

    package nonisolated func followFromEnd(at file: URL, of agent: AgentKind) -> AsyncThrowingStream<
        TranscriptReading, any Error
    > {
        LongTranscriptFollow(file: file, follower: follower).readings()
    }

    @discardableResult
    static func feed(
        _ parser: inout TranscriptParser,
        from file: URL,
        start: UInt64 = 0,
        end: UInt64 = .max
    ) throws(SessionStoreError) -> UInt64 {
        let path = file.path(percentEncoded: false)
        do throws(TranscriptFile.Failure) {
            let transcript = try TranscriptFile(file)
            var offset = start
            while true {
                guard !Task.isCancelled else { throw TranscriptFile.Failure(reason: "cancelled") }
                let chunk = try transcript.read(at: offset, count: Int(min(1 << 20, end - offset)))
                guard !chunk.isEmpty else { return offset }
                parser.append(chunk)
                offset += UInt64(chunk.count)
            }
        } catch {
            throw .readFailed(path: path, reason: error.reason)
        }
    }

    // MARK: - Live registry

    @concurrent
    package nonisolated func liveSessions() async -> [AgentPresence] {
        await registry().map(\.presence)
    }

    /// The running processes from their registry files `~/.claude/sessions/<pid>.json`, newest first.
    @concurrent
    private nonisolated func registry() async -> [LiveSession] {
        let names: [String]
        do {
            names = try FileManager.default.contentsOfDirectory(atPath: home.sessions.path(percentEncoded: false))
        } catch {
            // The folder appears with the first running session.
            return []
        }
        let files = names.filter { $0.hasSuffix(".json") }.map {
            home.sessions.appending(path: $0, directoryHint: .notDirectory)
        }
        return files.compactMap { file in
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

    package nonisolated func liveSessionUpdates() -> AsyncStream<[AgentPresence]> {
        let folder = home.sessions
        let watcher = self.watcher
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let updates = Task {
                let home = self.home
                var told = false
                while !Task.isCancelled {
                    if Self.existingFolder(folder) != nil {
                        let changes = watcher.changes(under: folder, latency: Self.watchLatency)
                        // Read once the watch is on: a registry file written before it is told by no event.
                        continuation.yield(await self.liveSessions())
                        for await batch in changes {
                            guard batch.contains(where: { Self.touchesRegistry($0, folder: folder) }) else { continue }
                            continuation.yield(await self.liveSessions())
                        }
                        break
                    }
                    // No registry yet: what runs, nothing, is told once.
                    if !told {
                        continuation.yield(await self.liveSessions())
                        told = true
                    }
                    // Until the registry exists, the closest folder above it is watched only for it to
                    // appear, not for the whole run.
                    guard let above = Self.closestExistingFolder(in: home) else { break }
                    let appearing = watcher.changes(under: above, latency: Self.watchLatency)
                    // Looked at again once the watch is on: what came before it is told by no event.
                    var appeared = Self.closestExistingFolder(in: home) != above || Self.existingFolder(folder) != nil
                    if !appeared {
                        for await _ in appearing
                        where Self.closestExistingFolder(in: home) != above
                            || Self.existingFolder(folder) != nil
                        {
                            appeared = true
                            break
                        }
                    }
                    guard appeared else { break }
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in updates.cancel() }
        }
    }

    /// The closest folder above the registry that exists: Claude Code's folder, or its parent.
    ///
    /// Each is looked at once: `first` of a lazy `compactMap` reads its match twice, and a folder removed between the
    /// two reads stops the process.
    private static func closestExistingFolder(in home: ClaudeFolders) -> URL? {
        existingFolder(home.root) ?? existingFolder(home.root.deletingLastPathComponent())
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
    ///
    /// - Parameters:
    ///   - session: The registry file's session.
    ///   - processStart: When a process started, as the machine tells it.
    /// - Returns: Whether the file's process is the agent that wrote it and still runs.
    package static func isRunning(_ session: LiveSession, processStart: (Int32) -> ProcessStart) -> Bool {
        guard session.pid > 0, kill(session.pid, 0) == 0 else { return false }
        guard session.processStart != nil || session.startedAt != nil else { return true }
        let started: Date
        switch processStart(session.pid) {
        case .at(let date): started = date
        case .gone: return false
        // A machine that does not tell trusts the pid.
        case .unknown: return true
        }
        if let written = session.processStart {
            return abs(started.timeIntervalSince(written)) < startSlack
        }
        return started.timeIntervalSince(session.startedAt ?? started) < startSlack
    }

    /// How far two readings of one start may be apart: `procStart` has whole seconds.
    private static let startSlack: TimeInterval = 1.5

    // MARK: - Rename

    package nonisolated func rename(_ session: SessionSummary, to title: String) async throws(SessionStoreError) {
        guard let record = CustomTitleRecord.line(title: title, sessionID: session.id) else { throw .emptyTitle }
        guard let path = Self.transcriptPath(of: session, in: home.projects) else {
            throw .writeFailed(path: session.transcript.path(percentEncoded: false), reason: "it is no transcript")
        }
        // O_APPEND makes the write land at the real end even while Claude Code appends to a live session.
        let descriptor = open(path, O_RDWR | O_APPEND | O_CLOEXEC | O_NOFOLLOW)
        guard descriptor >= 0 else { throw .writeFailed(path: path, reason: ErrorText.of(errno: errno)) }
        let file = Descriptor(descriptor)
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
            throw .writeFailed(path: path, reason: written < 0 ? ErrorText.of(errno: errno) : "short write")
        }
        withExtendedLifetime(file) {}
    }

    /// The path of the transcript of `session` when it is `<projects>/<folder>/<id>.jsonl`, its id a UUID and its
    /// folder no link; `nil` otherwise: the client names the file, and a rename writes to no other.
    static func transcriptPath(of session: SessionSummary, in projects: URL) -> String? {
        guard UUID(uuidString: session.id) != nil else { return nil }
        let path = session.transcript.path(percentEncoded: false)
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count > 3, parts[parts.count - 1] == "\(session.id).jsonl" else { return nil }
        let folder = parts[parts.count - 2]
        guard !folder.isEmpty, folder != ".", folder != ".." else { return nil }
        let above = parts.dropLast(2).joined(separator: "/")
        let aboveURL = URL(filePath: above, directoryHint: .isDirectory)
        guard PathKey.real(aboveURL) == PathKey.real(projects) else { return nil }
        var info = stat()
        guard lstat(above + "/" + folder, &info) == 0, info.st_mode & S_IFMT == S_IFDIR else { return nil }
        return path
    }

    // MARK: - Lookup

    package nonisolated func hasTranscript(ofSession sessionID: String) async -> Bool? {
        await Self.hasTranscript(sessionID, in: home.projects)
    }

    /// True when a folder of `projects` holds `<id>.jsonl`.
    @concurrent
    private nonisolated static func hasTranscript(_ sessionID: String, in projects: URL) async -> Bool {
        // The id names a file: anything but a UUID could reach outside the transcript folders.
        guard UUID(uuidString: sessionID) != nil else { return false }
        let manager = FileManager.default
        // By path: FoundationEssentials lists a folder only so.
        let root = projects.path(percentEncoded: false)
        let folders = (try? manager.contentsOfDirectory(atPath: root)) ?? []
        return folders.contains { folder in
            manager.fileExists(atPath: root + "/" + folder + "/\(sessionID).jsonl")
        }
    }

    /// The newest where a moved or copied session left it in several folders.
    @concurrent
    nonisolated func transcript(ofSession sessionID: String) async -> URL? {
        // The id names a file: anything but a UUID could reach outside the transcript folders.
        guard UUID(uuidString: sessionID) != nil else { return nil }
        let root = home.projects.path(percentEncoded: false)
        let folders = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
        return folders.compactMap { folder in
            let path = root + "/" + folder + "/\(sessionID).jsonl"
            let attributes = try? FileManager.default.attributesOfItem(atPath: path)
            guard let written = attributes?[.modificationDate] as? Date else { return nil }
            return (URL(filePath: path, directoryHint: .notDirectory), written)
        }
        .max { (one: (URL, Date), other) in one.1 < other.1 }?.0
    }

    package nonisolated func title(of session: AgentSession, in directory: URL) async -> SessionTitle? {
        await Self.title(ofSession: session.id, in: directory, projects: home.projects)
    }

    /// Reads the title of the session from `<id>.jsonl` in the folder of `directory`, else in any folder of `projects`.
    @concurrent
    private nonisolated static func title(
        ofSession sessionID: String,
        in directory: URL,
        projects: URL
    ) async -> SessionTitle? {
        // The id names a file: anything but a UUID could reach outside the transcript folders.
        guard UUID(uuidString: sessionID) != nil else { return nil }
        let name = "\(sessionID).jsonl"
        // By path: FoundationEssentials lists a folder only so.
        let root = projects.path(percentEncoded: false)
        var info = stat()
        let own = root + "/" + ProjectFolderName.encode(directory.path(percentEncoded: false)) + "/" + name
        var path: String? = stat(own, &info) == 0 ? own : nil
        if path == nil {
            // A session that moved into a worktree keeps its transcript in the folder it moved to.
            let folders = (try? FileManager.default.contentsOfDirectory(atPath: root)) ?? []
            path = folders.lazy.map { root + "/" + $0 + "/" + name }.first { stat($0, &info) == 0 }
        }
        guard let path, info.st_mode & S_IFMT == S_IFREG else { return nil }
        do {
            let file = try TranscriptFile(URL(filePath: path))
            let (head, tail) = try headAndTail(of: file, size: UInt64(info.st_size))
            return SessionSummaryReader.title(head: head, tail: tail)
        } catch {
            return nil
        }
    }

    // MARK: - Helpers

    private static func existingFolder(_ url: URL) -> URL? {
        var info = stat()
        return stat(url.path(percentEncoded: false), &info) == 0 && info.st_mode & S_IFMT == S_IFDIR ? url : nil
    }
}

/// A transcript open for reading at offsets.
struct TranscriptFile {
    /// Why a transcript could not be read.
    struct Failure: Error {
        var reason: String
    }

    private let file: Descriptor

    init(_ url: URL) throws(Failure) {
        let descriptor = open(url.path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { throw Failure(reason: ErrorText.of(errno: errno)) }
        file = Descriptor(descriptor)
    }

    func size() throws(Failure) -> UInt64 {
        var info = stat()
        guard fstat(file.descriptor, &info) == 0 else { throw Failure(reason: ErrorText.of(errno: errno)) }
        return UInt64(info.st_size)
    }

    /// Reads up to `count` bytes at `offset`; fewer at the end of the file.
    func read(at offset: UInt64, count: Int) throws(Failure) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        var taken = 0
        while taken < count {
            let read = bytes.withUnsafeMutableBytes { buffer in
                pread(
                    file.descriptor,
                    buffer.baseAddress.map { $0 + taken },
                    count - taken,
                    off_t(offset) + off_t(taken)
                )
            }
            if read < 0 {
                guard errno == EINTR else { throw Failure(reason: ErrorText.of(errno: errno)) }
                continue
            }
            guard read > 0 else { break }
            taken += read
        }
        return Data(bytes.prefix(taken))
    }
}
