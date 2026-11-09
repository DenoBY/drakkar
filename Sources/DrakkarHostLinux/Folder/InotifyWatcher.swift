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
/// and comes back as a `mustRescan` of it.
package final class InotifyWatcher: FolderWatcher {
    private let state: Mutex<Watches>
    private let log: any HostLog

    /// Creates a watcher that writes to `log` when the system's limits keep it from watching.
    package init(log: any HostLog) {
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

    package func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        let rootPath = Self.plain(root.path(percentEncoded: false))
        let (signals, signal) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
        return AsyncStream { continuation in
            let id: Int? = state.withLock { watches in
                guard open(&watches) else { return nil }
                return watches.subscribe(root: rootPath, signal: signal, log: log)
            }
            guard let id else {
                // A refusal of the call is the caller's to give: this stream tells of nothing and ends.
                continuation.finish()
                return
            }
            // Changes gather for `latency` after the first of them, then go as one batch.
            let forwarder = Task {
                for await _ in signals {
                    try? await Task.sleep(for: latency)
                    guard !Task.isCancelled else { break }
                    let batch = self.state.withLock { $0.take(id) }
                    if !batch.isEmpty { continuation.yield(batch) }
                }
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
                log.error("No inotify instance for watching folders: \(String(cString: strerror(errno)))")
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
                self.state.withLock { $0.handle(events) }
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
                state.withLock { watches in
                    // The instance failed: every stream lost what it had, and watches again on a new one.
                    watches.lostInstance()
                    POSIX.closeDescriptor(descriptor)
                    if open(&watches) { watches.watchAgain() }
                }
                return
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
    /// The name in the watched folder; empty for the folder itself.
    var name: String

    func has(_ flag: some BinaryInteger) -> Bool { mask & UInt32(truncatingIfNeeded: flag) != 0 }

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
                    InotifyEvent(watch: event.wd, mask: event.mask, name: String(decoding: name, as: UTF8.self))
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
/// both own: it is removed when the last of them lets it go.
struct Watches {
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
        let signal: AsyncStream<Void>.Continuation
        let log: any HostLog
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

    /// Starts a stream of the tree at `root`: watched before this returns, or waited for while it is missing.
    ///
    /// - Returns: The stream's id.
    mutating func subscribe(root: String, signal: AsyncStream<Void>.Continuation, log: any HostLog) -> Int {
        let id = nextID
        nextID += 1
        streams[id] = Stream(root: root, signal: signal, log: log)
        establish(id, telling: false)
        return id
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
    mutating func watchAgain() {
        for id in streams.keys { establish(id, telling: false) }
    }

    /// Hands each event to the streams that own its watch.
    mutating func handle(_ events: [InotifyEvent]) {
        for event in events {
            if event.has(IN_Q_OVERFLOW) {
                overflowed()
                continue
            }
            for id in owners[event.watch] ?? [] { handle(event, for: id) }
            if event.has(IN_IGNORED) {
                for id in owners[event.watch] ?? [] { forget(event.watch, of: id) }
                owners[event.watch] = nil
            }
        }
    }

    /// The kernel's queue overflowed: every stream reads its tree again, and its folders made meanwhile get
    /// their watches.
    private mutating func overflowed() {
        for id in streams.keys {
            guard let stream = streams[id] else { continue }
            streams[id]?.tell(stream.root, .mustRescan)
            // The root's watch is there: the folders under it made meanwhile get theirs.
            if stream.rootWatch != nil { watchContents(of: stream.root, of: id, telling: false) }
        }
    }

    private mutating func handle(_ event: InotifyEvent, for id: Int) {
        guard let stream = streams[id] else { return }
        if stream.waiting?.watch == event.watch {
            establish(id, telling: true)
            return
        }
        guard let folder = stream.folders[event.watch] else { return }
        if event.name.isEmpty {
            // A folder of the tree that goes is told by the folder above it; the root has none in the tree.
            let gone = event.has(IN_DELETE_SELF) || event.has(IN_MOVE_SELF) || event.has(IN_UNMOUNT)
                || event.has(IN_IGNORED)
            if gone, event.watch == stream.rootWatch { rootWent(id) }
            return
        }
        let path = folder + "/" + event.name
        let isFolder = event.has(IN_ISDIR)
        var flags: FileEvent.Flags = isFolder ? .isDirectory : []
        if event.has(IN_CREATE) { flags.insert(.created) }
        if event.has(IN_DELETE) { flags.insert(.removed) }
        if event.has(IN_MOVED_FROM) || event.has(IN_MOVED_TO) { flags.insert(.renamed) }
        if event.has(IN_MODIFY) || event.has(IN_ATTRIB) || event.has(IN_CLOSE_WRITE) { flags.insert(.modified) }
        guard flags.subtracting(.isDirectory) != [] else { return }
        streams[id]?.tell(path, flags)
        guard isFolder else { return }
        if event.has(IN_MOVED_FROM) {
            // Its watches stay on the folder, wherever it went: they no longer name folders of this tree.
            unwatch(under: path, of: id)
        }
        if event.has(IN_CREATE) || event.has(IN_MOVED_TO) {
            // What a new folder got before its watch was there would be lost: it is told as made.
            watchTree(path, of: id, telling: event.has(IN_CREATE))
        }
    }

    /// The root of the stream `id` went: it reads its tree again once the root is back.
    private mutating func rootWent(_ id: Int) {
        guard let stream = streams[id] else { return }
        for watch in stream.folders.keys { release(watch, of: id) }
        streams[id]?.folders = [:]
        streams[id]?.rootWatch = nil
        streams[id]?.tell(stream.root, .mustRescan)
        establish(id, telling: false)
    }

    /// Watches the root of the stream `id` when it is there, with `mustRescan` of it when `telling`; otherwise
    /// waits for it at the closest folder above it.
    private mutating func establish(_ id: Int, telling: Bool) {
        var telling = telling
        while let stream = streams[id], stream.rootWatch == nil, let descriptor {
            if Self.isFolder(stream.root) {
                stopWaiting(id)
                // The root may be a link to the folder: it alone is followed.
                let watch = inotify_add_watch(descriptor, stream.root, Self.mask)
                guard watch >= 0 else {
                    if errno == ENOSPC { overLimit(id) }
                    return
                }
                own(watch, folder: stream.root, of: id)
                streams[id]?.rootWatch = watch
                watchContents(of: stream.root, of: id, telling: false)
                if telling { streams[id]?.tell(stream.root, .mustRescan) }
                return
            }
            let above = Self.closestFolder(above: stream.root)
            if stream.waiting?.folder != above {
                stopWaiting(id)
                let watch = inotify_add_watch(descriptor, above, Self.mask)
                guard watch >= 0 else {
                    if errno == ENOSPC { overLimit(id) }
                    return
                }
                owners[watch, default: []].insert(id)
                streams[id]?.waiting = (watch, above)
            }
            // What was made between the look and the watch is not told by the watch: looked at again.
            guard Self.isFolder(stream.root) || Self.closestFolder(above: stream.root) != above else { return }
            telling = true
        }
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

    /// Watches the folder at `path` of the stream `id` and every folder in it; with `telling`, what they hold is
    /// told as made.
    private mutating func watchTree(_ path: String, of id: Int, telling: Bool) {
        guard let descriptor else { return }
        let watch = inotify_add_watch(descriptor, path, Self.mask | Self.notFollowing)
        guard watch >= 0 else {
            if errno == ENOSPC { overLimit(id) }
            return
        }
        own(watch, folder: path, of: id)
        watchContents(of: path, of: id, telling: telling)
    }

    private mutating func watchContents(of folder: String, of id: Int, telling: Bool) {
        for name in POSIX.names(in: folder) {
            let path = folder + "/" + name
            var status = stat()
            guard lstat(path, &status) == 0 else { continue }
            let isFolder = status.st_mode & S_IFMT == S_IFDIR
            if telling { streams[id]?.tell(path, isFolder ? [.created, .isDirectory] : .created) }
            if isFolder { watchTree(path, of: id, telling: telling) }
        }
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
