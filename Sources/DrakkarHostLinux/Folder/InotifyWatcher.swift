import DrakkarHost
import DrakkarModel
import Synchronization

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// ``FolderWatcher`` on inotify: how a Linux host follows folders.
///
/// inotify watches one folder, not a tree: every folder of a tree gets a watch of its own, and a folder made in it
/// gets one at once, its contents read then and told as made. Every stream shares one inotify instance, read on a
/// thread of its own while something is watched: an instance per stream would run into the user's limit of
/// instances, 128 on most systems, which other programs share. Events lost to the kernel, when its queue
/// overflowed or the user's limit of watches leaves part of a tree unwatched, come as one event for the root with
/// ``FileEvent/Flags/mustRescan``. A root that is missing, or goes, is waited for at the closest folder above it,
/// and comes back as a `mustRescan` of it. A stream that can watch nothing at all, not even a folder above its root,
/// tells `mustRescan` and ends. A stream of a few levels watches only the folders whose entries are within them:
/// a list of workspaces follows their folder, not what each holds.
///
/// The lock is held for a watch at a time, never for reading a tree: a tree is read outside it, a folder's watch
/// added before its contents are read, so what is made meanwhile comes as an event.
package final class InotifyWatcher: FolderWatcher {
    private let state: Mutex<Watches>
    private let log: DrakkarLog

    /// Creates a watcher that writes to `log` when the system's limits keep it from watching.
    package init(log: DrakkarLog) {
        self.log = log
        state = Mutex(Watches())
    }

    /// Whether the instance is there or can be made now: one more than the user's limit of instances is not.
    package var canWatch: Bool {
        state.withLock { open(&$0) }
    }

    /// Whether the instance is open: while a stream is, and up to a second after the last one ends.
    var hasInstance: Bool {
        state.withLock { $0.descriptor != nil }
    }

    /// How many streams are open.
    var streamCount: Int {
        state.withLock { $0.streamCount }
    }

    /// How many watches the instance holds, for every stream.
    var watchCount: Int {
        state.withLock { $0.watchCount }
    }

    package func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        changes(under: root, latency: latency, depth: .tree)
    }

    /// Watches the folders of the tree no deeper than `depth`: a folder at its last level is told of, not watched.
    package func changes(under root: URL, latency: Duration, depth: WatchDepth) -> AsyncStream<[FileEvent]> {
        let rootPath = Self.plain(root.path(percentEncoded: false))
        let levels: Int? =
            switch depth {
            case .tree: nil
            case .levels(let levels): max(levels, 1)
            }
        let (signals, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        return AsyncStream { continuation in
            let subscribed: (id: Int, walks: [Watches.Walk])? = state.withLock { watches in
                guard open(&watches) else { return nil }
                return watches.subscribe(root: rootPath, levels: levels, signal: signal, log: log)
            }
            guard let subscribed else {
                // A refusal of the call is the caller's to give: this stream tells of nothing and ends.
                continuation.finish()
                return
            }
            let id = subscribed.id
            walk(subscribed.walks)
            // Changes gather for `latency` after the first of them, then go as one batch.
            let forwarder = Task {
                for await _ in signals {
                    try? await Task.sleep(for: latency)
                    guard !Task.isCancelled else { break }
                    let batch = self.state.withLock { $0.take(id) }
                    if !batch.isEmpty { continuation.yield(batch) }
                }
                // A stream that can no longer watch tells what it had last.
                let last = self.state.withLock { $0.take(id) }
                if !last.isEmpty, !Task.isCancelled { continuation.yield(last) }
                continuation.finish()
            }
            continuation.onTermination = { _ in
                forwarder.cancel()
                signal.finish()
                self.state.withLock { $0.unsubscribe(id) }
            }
        }
    }

    /// Makes the instance and starts its reader, unless they are there.
    ///
    /// - Returns: Whether there is an instance.
    private func open(_ watches: inout Watches) -> Bool {
        if watches.descriptor != nil { return true }
        // Blocking reads: the reader has a thread of its own, and polls so that it can leave once nothing is watched.
        let descriptor = inotify_init1(Int32(truncatingIfNeeded: IN_CLOEXEC))
        guard descriptor >= 0 else {
            if !watches.toldOfNoInstance {
                watches.toldOfNoInstance = true
                log.error("No inotify instance for watching folders", detail: String(cString: strerror(errno)))
            }
            return false
        }
        watches.toldOfNoInstance = false
        watches.descriptor = descriptor
        BlockingThread.start { self.read(descriptor) }
        return true
    }

    /// Reads the events of the instance until nothing is watched, then closes it.
    private func read(_ descriptor: Int32) {
        while true {
            switch POSIX.readAvailable(descriptor, waitingAtMost: .seconds(1)) {
            case .bytes(let bytes):
                let events = InotifyEvent.parse(bytes)
                walk(state.withLock { $0.handle(events) })
            case .idle:
                let done = state.withLock { watches in
                    guard watches.isIdle else { return false }
                    // Closed under the lock: a stream that comes now makes a new instance and a new reader.
                    watches.descriptor = nil
                    POSIX.closeDescriptor(descriptor)
                    return true
                }
                if done { return }
            case .closed:
                let walks = state.withLock { watches in
                    // The instance failed: every stream lost what it had, and watches again on a new one or ends.
                    watches.lostInstance()
                    POSIX.closeDescriptor(descriptor)
                    guard open(&watches) else {
                        watches.endAll()
                        return [Watches.Walk]()
                    }
                    return watches.watchAgain()
                }
                walk(walks)
                return
            }
        }
    }

    /// Reads each folder of `walks` and what is under it outside the lock, taking it only to watch a folder found
    /// and to tell what was made.
    private func walk(_ walks: [Watches.Walk]) {
        for walk in walks {
            for name in POSIX.names(in: walk.folder) {
                let path = walk.folder + "/" + name
                var status = stat()
                guard lstat(path, &status) == 0 else { continue }
                let isFolder = status.st_mode & S_IFMT == S_IFDIR
                // A file of a tree read only to watch it needs nothing of the lock.
                guard isFolder || walk.telling else { continue }
                let next: Watches.Walk? = state.withLock { watches in
                    if walk.telling {
                        watches.tell(path, isFolder ? [.created, .isDirectory] : .created, to: walk.stream)
                    }
                    guard isFolder, watches.watch(path, of: walk.stream) else { return nil }
                    return Watches.Walk(stream: walk.stream, folder: path, telling: walk.telling)
                }
                if let next { self.walk([next]) }
            }
        }
    }

    /// The path without a trailing `/`.
    static func plain(_ path: String) -> String {
        var path = path
        while path.count > 1, path.hasSuffix("/") { path.removeLast() }
        return path
    }
}

/// One event as inotify reads it.
struct InotifyEvent: Sendable, Hashable {
    var watch: Int32
    var mask: UInt32
    /// The name in the watched folder; empty for the folder itself, `nil` for one that is not UTF-8, which no path
    /// of a stream can name.
    var name: String?

    func has(_ flag: some BinaryInteger) -> Bool { mask & UInt32(truncatingIfNeeded: flag) != 0 }

    /// What happened to the named file or folder, as a stream tells it.
    var fileFlags: FileEvent.Flags {
        var flags: FileEvent.Flags = has(IN_ISDIR) ? .isDirectory : []
        if has(IN_CREATE) { flags.insert(.created) }
        if has(IN_DELETE) { flags.insert(.removed) }
        if has(IN_MOVED_FROM) || has(IN_MOVED_TO) { flags.insert(.renamed) }
        if has(IN_MODIFY) || has(IN_ATTRIB) || has(IN_CLOSE_WRITE) { flags.insert(.modified) }
        return flags
    }

    /// The events in what one read of the instance gave.
    static func parse(_ bytes: [UInt8]) -> [InotifyEvent] {
        let header = MemoryLayout<inotify_event>.size
        var events: [InotifyEvent] = []
        var offset = 0
        bytes.withUnsafeBytes { raw in
            while offset + header <= raw.count {
                let event = raw.loadUnaligned(fromByteOffset: offset, as: inotify_event.self)
                let start = offset + header
                let end = min(start + Int(event.len), raw.count)
                let name = raw[start..<end].prefix { $0 != 0 }
                events.append(
                    InotifyEvent(watch: event.wd, mask: event.mask, name: String(bytes: name, encoding: .utf8))
                )
                offset = start + Int(event.len)
            }
        }
        return events
    }
}

/// The watches of every stream on one instance.
///
/// inotify gives the same watch for a folder added twice, so a folder in two streams' trees has one watch that
/// both own: it is removed when the last of them lets it go. What reads a tree is handed back as a ``Walk``, to be
/// done outside the lock.
struct Watches {
    /// A folder whose watch is there and whose contents are still to be read and watched; with `telling`, what it
    /// holds is told as made.
    struct Walk: Sendable, Hashable {
        var stream: Int
        var folder: String
        var telling: Bool
    }

    /// The instance, `nil` while nothing has made one.
    var descriptor: Int32?
    /// Whether the log was told that no instance could be made, so it is told once until one is.
    var toldOfNoInstance = false
    private var streams: [Int: Stream] = [:]
    private var owners: [Int32: Set<Int>] = [:]
    private var nextID = 0

    /// What a folder watch wants told: everything that changes in it and whether it goes itself.
    private static let mask = [
        IN_CREATE, IN_DELETE, IN_MOVED_FROM, IN_MOVED_TO, IN_MODIFY, IN_ATTRIB, IN_CLOSE_WRITE, IN_DELETE_SELF,
        IN_MOVE_SELF, IN_ONLYDIR, IN_EXCL_UNLINK,
    ]
    .reduce(UInt32(0)) { $0 | UInt32(truncatingIfNeeded: $1) }
    /// Not following a link: a link in a tree is not watched as the folder it points to.
    private static let notFollowing = UInt32(truncatingIfNeeded: IN_DONT_FOLLOW)

    /// One stream's tree.
    private struct Stream {
        let root: String
        /// How many levels below the root it follows; `nil` for the whole tree.
        let levels: Int?
        let signal: AsyncStream<Void>.Continuation
        let log: DrakkarLog
        /// The folder each of its watches is on.
        var folders: [Int32: String] = [:]
        /// The root's watch, `nil` while the root is missing.
        var rootWatch: Int32?
        /// The closest folder above a missing root, watched for it to come.
        var waiting: (watch: Int32, folder: String)?
        var pending: [FileEvent] = []
        var pendingIndex: [String: Int] = [:]
        /// Whether a folder of the tree went unwatched, past the user's limit of watches.
        var overLimit = false

        mutating func tell(_ path: String, _ flags: FileEvent.Flags) {
            if let index = pendingIndex[path] {
                pending[index].flags.formUnion(flags)
            } else {
                pendingIndex[path] = pending.count
                pending.append(FileEvent(path: path, flags: flags))
            }
            signal.yield(())
        }
    }

    /// Whether nothing is watched and no stream is open.
    var isIdle: Bool { streams.isEmpty }

    var streamCount: Int { streams.count }

    /// How many watches are on the instance.
    var watchCount: Int { owners.count }

    /// Starts a stream of the tree at `root`, `levels` deep or whole: its root watched, or waited for while it is
    /// missing.
    ///
    /// - Returns: The stream's id, and the walk of its root that watches the rest of the tree.
    mutating func subscribe(
        root: String,
        levels: Int? = nil,
        signal: AsyncStream<Void>.Continuation,
        log: DrakkarLog
    ) -> (id: Int, walks: [Walk]) {
        let id = nextID
        nextID += 1
        streams[id] = Stream(root: root, levels: levels, signal: signal, log: log)
        return (id, establish(id, telling: false))
    }

    /// Ends the stream `id`, letting go of the watches only it owns.
    mutating func unsubscribe(_ id: Int) {
        guard let stream = streams[id] else { return }
        for watch in stream.folders.keys { release(watch, of: id) }
        if let waiting = stream.waiting { release(waiting.watch, of: id) }
        streams[id] = nil
    }

    /// Takes the changes gathered for the stream `id`.
    mutating func take(_ id: Int) -> [FileEvent] {
        guard var stream = streams[id] else { return [] }
        let batch = stream.pending
        stream.pending = []
        stream.pendingIndex = [:]
        streams[id] = stream
        return batch
    }

    /// Tells the stream `id` of a change at `path`.
    mutating func tell(_ path: String, _ flags: FileEvent.Flags, to id: Int) {
        streams[id]?.tell(path, flags)
    }

    /// Watches the folder at `path` for the stream `id`, a folder of its tree a walk found, unless it is as deep as
    /// the stream follows.
    ///
    /// - Returns: Whether it is watched, and its contents are to be walked.
    mutating func watch(_ path: String, of id: Int) -> Bool {
        guard let stream = streams[id], stream.rootWatch != nil, let descriptor else { return false }
        if let levels = stream.levels {
            // Its entries would be deeper than the stream follows.
            guard let level = WatchDepth.level(of: path, under: stream.root), level < levels else { return false }
        }
        let watch = inotify_add_watch(descriptor, path, Self.mask | Self.notFollowing)
        guard watch >= 0 else {
            if errno == ENOSPC { overLimit(id) }
            return false
        }
        own(watch, folder: path, of: id)
        return true
    }

    /// The instance failed: each stream is told to read its tree again, and has no watches left.
    mutating func lostInstance() {
        descriptor = nil
        owners = [:]
        for id in streams.keys {
            streams[id]?.folders = [:]
            streams[id]?.rootWatch = nil
            streams[id]?.waiting = nil
            if let root = streams[id]?.root { streams[id]?.tell(root, .mustRescan) }
        }
    }

    /// Watches every stream's tree on the instance made after ``lostInstance()``.
    mutating func watchAgain() -> [Walk] {
        streams.keys.flatMap { establish($0, telling: false) }
    }

    /// Ends every stream: no instance is left to watch with.
    mutating func endAll() {
        for stream in streams.values { stream.signal.finish() }
    }

    /// Hands each event to the streams that own its watch.
    ///
    /// - Returns: The folders that came, to be walked.
    mutating func handle(_ events: [InotifyEvent]) -> [Walk] {
        var walks: [Walk] = []
        for event in events {
            if event.has(IN_Q_OVERFLOW) {
                walks += overflowed()
                continue
            }
            for id in owners[event.watch] ?? [] { walks += handle(event, for: id) }
            if event.has(IN_IGNORED) {
                for id in owners[event.watch] ?? [] { forget(event.watch, of: id) }
                owners[event.watch] = nil
            }
        }
        return walks
    }

    /// The kernel's queue overflowed: every stream reads its tree again, and its folders made meanwhile get
    /// their watches.
    private mutating func overflowed() -> [Walk] {
        var walks: [Walk] = []
        for (id, stream) in streams {
            streams[id]?.tell(stream.root, .mustRescan)
            // The root's watch is there: the folders under it made meanwhile get theirs.
            if stream.rootWatch != nil { walks.append(Walk(stream: id, folder: stream.root, telling: false)) }
        }
        return walks
    }

    private mutating func handle(_ event: InotifyEvent, for id: Int) -> [Walk] {
        guard let stream = streams[id] else { return [] }
        if stream.waiting?.watch == event.watch { return establish(id, telling: true) }
        guard let folder = stream.folders[event.watch] else { return [] }
        guard let name = event.name else {
            // A name a path cannot carry: the folder is read again instead.
            streams[id]?.tell(folder, .mustRescan)
            return []
        }
        if name.isEmpty {
            // A folder of the tree that goes is told by the folder above it; the root has none in the tree.
            let gone =
                event.has(IN_DELETE_SELF) || event.has(IN_MOVE_SELF) || event.has(IN_UNMOUNT)
                || event.has(IN_IGNORED)
            return gone && event.watch == stream.rootWatch ? rootWent(id) : []
        }
        let path = folder + "/" + name
        let isFolder = event.has(IN_ISDIR)
        let flags = event.fileFlags
        guard flags.subtracting(.isDirectory) != [] else { return [] }
        streams[id]?.tell(path, flags)
        guard isFolder else { return [] }
        if event.has(IN_MOVED_FROM) {
            // Its watches stay on the folder, wherever it went: they no longer name folders of this tree.
            unwatch(under: path, of: id)
        }
        guard event.has(IN_CREATE) || event.has(IN_MOVED_TO), watch(path, of: id) else { return [] }
        // What a new folder got before its watch was there would be lost: it is told as made.
        return [Walk(stream: id, folder: path, telling: event.has(IN_CREATE))]
    }

    /// The root of the stream `id` went: it reads its tree again once the root is back.
    private mutating func rootWent(_ id: Int) -> [Walk] {
        guard let stream = streams[id] else { return [] }
        for watch in stream.folders.keys { release(watch, of: id) }
        streams[id]?.folders = [:]
        streams[id]?.rootWatch = nil
        streams[id]?.tell(stream.root, .mustRescan)
        return establish(id, telling: false)
    }

    /// Watches the root of the stream `id`, or waits for it at the closest folder above it.
    ///
    /// The root is watched when it is there, with `mustRescan` of it when `telling`; otherwise, or when it cannot be
    /// watched, the closest folder above it is. A stream that can watch neither ends.
    ///
    /// - Returns: The walk of the root, when it is watched.
    private mutating func establish(_ id: Int, telling: Bool) -> [Walk] {
        var telling = telling
        var triedRoot = false
        while let stream = streams[id], stream.rootWatch == nil, let descriptor {
            if !triedRoot, Self.isFolder(stream.root) {
                triedRoot = true
                // The root may be a link to the folder: it alone is followed.
                let watch = inotify_add_watch(descriptor, stream.root, Self.mask)
                if watch >= 0 {
                    stopWaiting(id)
                    own(watch, folder: stream.root, of: id)
                    streams[id]?.rootWatch = watch
                    if telling { streams[id]?.tell(stream.root, .mustRescan) }
                    return [Walk(stream: id, folder: stream.root, telling: false)]
                }
                if errno == ENOSPC { overLimit(id) }
            }
            let above = Self.closestFolder(above: stream.root)
            if stream.waiting?.folder != above {
                stopWaiting(id)
                let watch = inotify_add_watch(descriptor, above, Self.mask)
                guard watch >= 0 else {
                    if errno == ENOSPC { overLimit(id) }
                    end(id)
                    return []
                }
                owners[watch, default: []].insert(id)
                streams[id]?.waiting = (watch, above)
            }
            // What was made between the look and the watch is not told by the watch: looked at again.
            guard !triedRoot, Self.isFolder(stream.root) || Self.closestFolder(above: stream.root) != above else {
                return []
            }
            telling = true
        }
        return []
    }

    /// Ends the stream `id`, which can watch nothing: it is told to read its tree again, and its caller opens it
    /// again if it still wants it.
    private mutating func end(_ id: Int) {
        guard let stream = streams[id] else { return }
        streams[id]?.tell(stream.root, .mustRescan)
        stream.signal.finish()
    }

    private mutating func stopWaiting(_ id: Int) {
        guard let waiting = streams[id]?.waiting else { return }
        release(waiting.watch, of: id)
        streams[id]?.waiting = nil
    }

    /// The closest folder above `path` that is there.
    private static func closestFolder(above path: String) -> String {
        var above = parent(of: path)
        while above != "/", !isFolder(above) { above = parent(of: above) }
        return above
    }

    /// Part of the tree of the stream `id` goes unwatched: it is told to read the tree again, and the log once.
    private mutating func overLimit(_ id: Int) {
        guard let stream = streams[id] else { return }
        streams[id]?.tell(stream.root, .mustRescan)
        guard !stream.overLimit else { return }
        streams[id]?.overLimit = true
        stream.log.error(
            "The user's limit of inotify watches (fs.inotify.max_user_watches) leaves folders unwatched: "
                + "their changes come as rescans"
        )
    }

    private mutating func own(_ watch: Int32, folder: String, of id: Int) {
        owners[watch, default: []].insert(id)
        streams[id]?.folders[watch] = folder
    }

    /// Lets go of the watches of the stream `id` on `path` and the folders under it.
    private mutating func unwatch(under path: String, of id: Int) {
        guard let stream = streams[id] else { return }
        for (watch, folder) in stream.folders where folder == path || folder.hasPrefix(path + "/") {
            release(watch, of: id)
        }
    }

    /// The stream `id` no longer owns `watch`; the watch goes when no stream owns it.
    private mutating func release(_ watch: Int32, of id: Int) {
        forget(watch, of: id)
        owners[watch]?.remove(id)
        guard owners[watch]?.isEmpty == true else { return }
        owners[watch] = nil
        if let descriptor { inotify_rm_watch(descriptor, watch) }
    }

    /// The kernel removed `watch`: the stream `id` forgets it.
    private mutating func forget(_ watch: Int32, of id: Int) {
        streams[id]?.folders[watch] = nil
        if streams[id]?.waiting?.watch == watch { streams[id]?.waiting = nil }
    }

    private static func isFolder(_ path: String) -> Bool {
        var status = stat()
        return stat(path, &status) == 0 && status.st_mode & S_IFMT == S_IFDIR
    }

    private static func parent(of path: String) -> String {
        guard let slash = path.lastIndex(of: "/"), slash != path.startIndex else { return "/" }
        return String(path[..<slash])
    }
}
