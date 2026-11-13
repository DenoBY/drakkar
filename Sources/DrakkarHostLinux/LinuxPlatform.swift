import CDrakkarPTY
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import Logging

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

/// The engine's platform on Linux.
package struct LinuxPlatform: HostPlatform {
    package let system: HostSystem
    package let log: any HostLog
    /// The same log, for what the host's processes tell besides the engine's failures: starts, handovers, stops.
    package let logger: Logger
    package let processes: any ProcessRunner = SpawnRunner()
    /// inotify, its instance made on the first watch: a process that watches nothing, such as `proxy`, has none.
    package let watcher: (any FolderWatcher)?
    /// The daemon's sessions; a process that runs none refuses terminals.
    package private(set) var terminals: any HostTerminals = NoTerminals()
    private let freedesktopTrash = FreedesktopTrash()

    /// The user's login shell from the password database, as `login` finds it: the daemon's own environment need
    /// not carry the user's `SHELL`.
    package var shell: String { TerminalEnvironment.loginShell }

    /// Moves the item to the user's trash, as the file managers of Linux do: the home's, or its volume's.
    package func trash(_ item: URL) throws {
        try freedesktopTrash.trash(item.path(percentEncoded: false))
    }

    /// Moves the item to the user's trash as ``trash(_:)`` does, and tells where it went: an automation's folder or
    /// an Inbox item comes back from there on Undo.
    package func moveToTrash(_ item: URL) throws -> URL {
        URL(filePath: try freedesktopTrash.trash(item.path(percentEncoded: false)))
    }

    /// A server's user does not go to its trash: what it does not take is removed.
    package var removesWhatTrashRefuses: Bool { true }

    package func processStart(of pid: Int32) -> ProcessStart {
        ProcessStartTime.of(pid)
    }

    /// The date FileManager tells, else the birth time statx tells, which ext4, XFS, Btrfs and tmpfs keep.
    package func creationDate(ofPath path: String) -> Date? {
        if let date = FileCreationDate.of(path) { return date }
        var seconds: CLongLong = 0
        var nanoseconds: CUnsignedInt = 0
        guard drakkar_birth_time(path, &seconds, &nanoseconds) == 0 else { return nil }
        return Date(timeIntervalSince1970: Double(seconds) + Double(nanoseconds) / 1_000_000_000)
    }

    package func runningPrograms() -> Set<String>? {
        Set(VersionCleanup.runningPrograms())
    }

    package func exchange(_ first: String, _ second: String) -> Int32? {
        Self.exchange(first, second)
    }

    /// Swaps two items with `renameat2(RENAME_EXCHANGE)`.
    ///
    /// - Returns: `nil`, or the `errno`.
    package static func exchange(_ first: String, _ second: String) -> Int32? {
        let error = drakkar_rename_exchange(first, second)
        return error == 0 ? nil : error
    }

    /// Copies by the engine's walk (``FileTreeCopy``), each file's bytes by ``copyRange(_:_:)``.
    package func copy(_ source: String, to destination: String, event: (FileCopyEvent) -> FileCopyStep) -> Int32? {
        FileTreeCopy.copy(source, to: destination, event: event, contents: Self.copyRange)
    }

    /// Copies a file's bytes with `copy_file_range`, in the kernel and as shared blocks where the file system can;
    /// a kernel or file system that cannot copy the pair this way gets the rest by reads and writes.
    ///
    /// - Returns: `nil`, or the `errno` that stopped the copy.
    package static func copyRange(_ source: Int32, _ destination: Int32) -> Int32? {
        switch drakkar_copy_file_range(source, destination) {
        case 0:
            nil
        case EXDEV, ENOSYS, EINVAL, EOPNOTSUPP:
            FileTreeCopy.readWrite(source, destination)
        case let error:
            error
        }
    }

    /// The platform with the terminals of the daemon's sessions.
    func with(terminals: any HostTerminals) -> LinuxPlatform {
        var platform = self
        platform.terminals = terminals
        return platform
    }

    /// Creates the platform of this machine.
    ///
    /// A log file that cannot be written leaves the log to stderr and says so there.
    ///
    /// - Parameters:
    ///   - logFile: The file the log also goes to, besides stderr; `nil` for stderr alone.
    ///   - process: The command of this process, `proxy`, `daemon` or `session`: every process of the host
    ///     writes to the same file, and each line names its own.
    package init(logFile: String?, process: String) {
        system = Self.currentSystem
        let sink = LogSink(file: logFile)
        var logger = Logger(label: "drakkar-host") { label in JSONLinesLogHandler(label: label, sink: sink) }
        logger[metadataKey: "process"] = "\(process)"
        logger[metadataKey: "pid"] = "\(getpid())"
        self.logger = logger
        log = LinuxLog(logger: logger)
        watcher = InotifyWatcher(log: log)
        if let failure = sink.failure { log.error("The log file cannot be written: \(failure)") }
    }

    /// The operating system and CPU of this machine.
    package static var currentSystem: HostSystem {
        HostSystem(os: "linux", arch: Uname.current.machine)
    }
}

/// The terminals of a host process that runs no sessions, such as `proxy`.
private struct NoTerminals: HostTerminals {
    func open(_ params: TerminalOpenParams) async throws(HostError) -> TerminalLaunch {
        throw .refused(.notOnThisMachine)
    }

    func attach(_ params: TerminalAttachParams, input: InboundStream) async throws(HostError) -> any TerminalFeed {
        throw .notFound
    }

    func resize(_ params: TerminalResizeParams) async throws(HostError) {
        throw .notFound
    }

    func close(_ session: TerminalSessionID) async throws(HostError) {
        throw .notFound
    }

    func list() async -> [TerminalSessionInfo] {
        []
    }

    func signal(_ params: TerminalSignalParams) async throws(HostError) {
        throw .notFound
    }

    func foreground(of session: TerminalSessionID) async throws(HostError) -> TerminalForeground {
        throw .notFound
    }

    func paste(_ bytes: [UInt8], named name: String, into session: TerminalSessionID) async throws(HostError)
        -> String
    {
        throw .notFound
    }
}

private struct LinuxLog: HostLog {
    let logger: Logger

    func error(_ message: String) {
        logger.error("\(message)")
    }

    func info(_ message: String) {
        logger.info("\(message)")
    }

    /// The note alone: the log file keeps nothing of the user's words.
    func info(_ message: String, detail: String) {
        info(message)
    }
}

/// What `uname` tells about the system.
struct Uname {
    /// The CPU as Linux names it: `aarch64` or `x86_64`.
    var machine: String
    /// The kernel release.
    var release: String

    static var current: Uname {
        var name = utsname()
        guard uname(&name) == 0 else { return Uname(machine: "unknown", release: "unknown") }
        return Uname(machine: field(name.machine), release: field(name.release))
    }

    private static func field<T>(_ value: T) -> String {
        withUnsafeBytes(of: value) { bytes in
            String(validating: bytes.prefix { $0 != 0 }, as: UTF8.self) ?? "unknown"
        }
    }
}
