import DrakkarModel
import DrakkarProtocol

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

/// What the engine needs of the machine it runs on: `DrakkarHostDarwin` gives it on macOS, a Linux host
/// gives its own.
package protocol HostPlatform: Sendable {
    /// The operating system and CPU the host reports in the handshake.
    var system: HostSystem { get }
    /// Where the engine writes what went wrong.
    var log: any HostLog { get }
    /// Starts the programs the engine runs: git and the like.
    var processes: any ProcessRunner { get }
    /// Follows folders for `files.watch` and the live streams of `sessions.*`: FSEvents on macOS, inotify on
    /// Linux; `nil` where the machine has none, which refuses them, as one that cannot watch now does.
    var watcher: (any FolderWatcher)? { get }
    /// The user's login shell, which runs the workspaces' setup and teardown so they see the user's `PATH`.
    var shell: String { get }
    /// The machine's terminals: on a Mac the surface runs the program itself, a server runs sessions.
    var terminals: any HostTerminals { get }

    /// Follows files that grow, such as a live session's transcript.
    var follower: any FileFollower { get }

    /// Makes the SHA-256 hashers that fingerprint files and folders, such as synced files a carry compares.
    var sha256: SHA256Source { get }

    /// The machine's processes: what keeps worktrees busy and what an agent left running.
    var processTable: any ProcessTable { get }

    /// Tells when a process started, to know a process from a later one that took its pid.
    ///
    /// - Parameter pid: The process.
    /// - Returns: When it started, that no process runs with it, or that the machine does not tell.
    func processStart(of pid: Int32) -> ProcessStart

    /// Tells when an item was made, such as the gitdir of a worktree, which dates when git added it.
    ///
    /// - Parameter path: The item; its links are followed.
    /// - Returns: The date, `nil` when the item is gone or its file system keeps none.
    func creationDate(ofPath path: String) -> Date?

    /// Moves an item to the machine's trash, from which the user can take it back.
    ///
    /// - Parameter item: A file, folder or link.
    /// - Throws: When the item stays where it is, as on a volume without a trash.
    func trash(_ item: URL) throws

    /// Whether an item the trash did not take may be removed instead: on a server, whose user does not go to a
    /// trash; never on a Mac, whose user takes back from the trash what went there.
    var removesWhatTrashRefuses: Bool { get }

    /// The name of a folder, given its real path, as the machine's apps name it: macOS drops the `/private` its
    /// `/var`, `/tmp` and `/etc` link into.
    ///
    /// - Parameter realPath: A path with every link resolved.
    /// - Returns: The path as the machine's apps name it.
    func folderName(ofRealPath realPath: String) -> String

    /// Copies the file, link or folder at `source` to `destination`, which must not exist yet: a clone where the
    /// disk can make one, links copied as links.
    ///
    /// - Parameters:
    ///   - source: The path copied from.
    ///   - destination: The path copied to.
    ///   - event: Told of each folder before it is copied, each file once it is, and each file or folder inside
    ///     that could not be; its answer goes on, leaves that folder or failure out, or stops the copy.
    /// - Returns: `nil` when the copy went through, else the `errno` that stopped it: a stopped copy's is
    ///   `ECANCELED`.
    func copy(_ source: String, to destination: String, event: (FileCopyEvent) -> FileCopyStep) -> Int32?

    /// Puts the items at `first` and `second`, both there, in each other's place in one step: a reader finds the one
    /// or the other, never neither and never half of one.
    ///
    /// - Returns: `nil` when they swapped, else the `errno`: `ENOSYS`, `EINVAL` or `ENOTSUP` where the machine or the
    ///   file system cannot swap.
    func exchange(_ first: String, _ second: String) -> Int32?

    /// Keeps `folder` out of the machine's backups, such as Time Machine; a machine without them does nothing.
    ///
    /// - Throws: When the machine could not mark it.
    func excludeFromBackup(_ folder: URL) throws
    /// The programs the user's processes run, by path, `nil` when the machine does not tell: a program that may
    /// still run is not removed.
    func runningPrograms() -> Set<String>?
    /// Keeps the machine from sleeping on its own while its agents and automations work, `nil` for a machine with no
    /// sleep to hold off, such as a server.
    var sleepHold: (any SleepHold)? { get }
    /// Tells which background shells of an agent serve, `nil` for a machine that cannot tell: an agent there waits for
    /// a shell that serves until it wakes or the user prompts it.
    var serverProbe: (any ServerProbe)? { get }
    /// Whether the commands of the machine's automations can run in Claude Code's sandbox, looked at now; `nil` for a
    /// machine whose sandbox needs nothing it may lack, as a Mac.
    func sandboxCheck() async -> SandboxCheck?
    /// The machine's system, its time zone and whether systemd keeps the host there, looked at now.
    func machineFacts() async -> HostMachine
}

extension HostPlatform {
    /// The shell `SHELL` names, else `/bin/sh`.
    package var shell: String { ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/sh" }

    /// A Mac's: the surface runs the program itself.
    package var terminals: any HostTerminals { DirectTerminals() }

    /// The real path as it is.
    package func folderName(ofRealPath realPath: String) -> String { realPath }

    /// Follows a file through the platform's watcher of its folder; without one, it tells of nothing appended.
    package var follower: any FileFollower { WatchedFileFollower(watcher: watcher ?? NoFolderWatcher()) }

    /// Hashes with ``SHA256Digest``, which needs no system library.
    package var sha256: SHA256Source { { SHA256Digest.Hasher() } }

    /// Knows no processes.
    package var processTable: any ProcessTable { UnknownProcessTable() }

    /// A machine whose user may go to its trash keeps what the trash did not take.
    package var removesWhatTrashRefuses: Bool { false }

    /// Knows no start of a process.
    package func processStart(of pid: Int32) -> ProcessStart { .unknown }

    /// The creation date `FileManager` reads (``FileCreationDate``).
    package func creationDate(ofPath path: String) -> Date? {
        FileCreationDate.of(path)
    }

    /// Copies with plain reads and writes (``FileTreeCopy``).
    package func copy(_ source: String, to destination: String, event: (FileCopyEvent) -> FileCopyStep) -> Int32? {
        FileTreeCopy.copy(source, to: destination, event: event)
    }

    /// Cannot swap: the macOS and Linux platforms swap themselves.
    package func exchange(_ first: String, _ second: String) -> Int32? {
        ENOSYS
    }

    /// Knows no backups.
    package func excludeFromBackup(_ folder: URL) throws {}
    /// Does not tell what runs.
    package func runningPrograms() -> Set<String>? { nil }
    /// Has no sleep to hold off.
    package var sleepHold: (any SleepHold)? { nil }
    /// Cannot tell which shells serve.
    package var serverProbe: (any ServerProbe)? { nil }
    /// A Mac's sandbox is the system's own.
    package func sandboxCheck() async -> SandboxCheck? { nil }

    /// A Mac's: `macOS 27`, its zone, and launchd rather than systemd.
    package func machineFacts() async -> HostMachine {
        #if os(macOS)
            let system = "macOS \(ProcessInfo.processInfo.operatingSystemVersion.majorVersion)"
        #else
            let system: String? = nil
        #endif
        return HostMachine(system: system, systemd: nil, timeZone: TimeZone.current.identifier)
    }
}

/// Keeps a machine from sleeping on its own: its display may still turn off and its screen lock.
package protocol SleepHold: Sendable {
    /// Holds the machine awake until ``release()``; holding again only names the new reason.
    ///
    /// - Parameter reason: Why, in the engine's words, as the machine's list of what keeps it awake shows it.
    /// - Returns: False when the machine refused the hold: it may sleep.
    func hold(reason: String) -> Bool

    /// Lets the machine sleep again; releasing when not held does nothing.
    func release()
}

/// The creation date of an item as `FileManager` reads it: on a Mac the file system's; on Linux Foundation may tell
/// none, and the Linux platform reads the birth time itself.
package enum FileCreationDate {
    /// When the item at `path` was made, `nil` when it is gone or no date is told.
    package static func of(_ path: String) -> Date? {
        (try? FileManager.default.attributesOfItem(atPath: path))?[.creationDate] as? Date
    }
}

/// When a process started, as the machine tells it.
package enum ProcessStart: Sendable, Hashable {
    case at(Date)
    /// No process runs with the pid.
    case gone
    /// The machine does not tell.
    case unknown
}

/// The watcher of a machine that cannot watch folders yet: it tells of no change, and its streams end only when
/// their iteration does.
package struct NoFolderWatcher: FolderWatcher {
    package init() {}

    package func changes(under root: URL, latency: Duration) -> AsyncStream<[FileEvent]> {
        AsyncStream { _ in }
    }

    package var canWatch: Bool { false }
}

/// The operating system and CPU of a host, as the handshake names them.
package struct HostSystem: Sendable, Hashable {
    /// `macos` or `linux`.
    package var os: String
    /// The CPU as Linux names it: `aarch64` or `x86_64`.
    package var arch: String

    package init(os: String, arch: String) {
        self.os = os
        self.arch = arch
    }
}

/// The log of a host.
package protocol HostLog: Sendable {
    /// Writes what went wrong.
    ///
    /// - Parameter message: The failure in the engine's terms, with no user data (paths, names, contents):
    ///   it is logged in the clear.
    func error(_ message: String)

    /// Writes what went wrong with the words of a program it ran, such as git's stderr.
    ///
    /// - Parameters:
    ///   - message: The failure in the engine's terms, logged in the clear.
    ///   - detail: The program's words, which may name paths and contents: a log keeps them private.
    func error(_ message: String, detail: String)

    /// Writes what the engine did that tells later what happened, such as how many files a carry moved.
    ///
    /// - Parameter message: What happened in the engine's terms, with no user data: it is logged in the clear.
    func info(_ message: String)

    /// Writes what the engine did or noted with what it concerns, such as a folder or the background work an
    /// agent's hook lists.
    ///
    /// - Parameters:
    ///   - message: What happened in the engine's terms, logged in the clear.
    ///   - detail: What it concerns, which may name paths or hold the user's words: a log keeps it private.
    func info(_ message: String, detail: String)
}

extension HostLog {
    /// Drops `detail`: a log without a private part keeps only the engine's words.
    package func error(_ message: String, detail: String) {
        error(message)
    }

    /// Keeps nothing: a log may keep only what went wrong.
    package func info(_ message: String) {}

    /// Drops `detail`, as ``error(_:detail:)`` does.
    package func info(_ message: String, detail: String) {
        info(message)
    }
}

/// A log that drops what it is given: for git run outside a host, as in tests.
package struct SilentLog: HostLog {
    package init() {}

    package func error(_ message: String) {}
}
