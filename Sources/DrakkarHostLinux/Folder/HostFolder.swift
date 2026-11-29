import DrakkarModel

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

/// The host's folder in the user's home, `~/.drakkar-host`, and what the host keeps in it.
///
/// The folder and its subfolders are 0700, its files 0600, all the user's own: only the user the host runs as
/// reads them, and a link or another user's file there is refused.
package struct HostFolder: Sendable {
    /// The user's home folder.
    package let home: String
    /// The folder.
    package var path: String { home + "/.drakkar-host" }

    /// The folder in `home`.
    package init(home: String) {
        self.home = home
    }

    /// The folder of the user the host runs as: in `$HOME`, else the home the password database names.
    ///
    /// - Throws: `HostFolderError.noHome` when neither names a home.
    package static func ofCurrentUser() throws(HostFolderError) -> HostFolder {
        if let home = getenv("HOME").map({ String(cString: $0) }), home.hasPrefix("/") {
            return HostFolder(home: home)
        }
        if let entry = getpwuid(getuid()), let directory = entry.pointee.pw_dir {
            let home = String(cString: directory)
            if home.hasPrefix("/") { return HostFolder(home: home) }
        }
        throw .noHome
    }

    /// The log file, in `logs/`, which this creates.
    ///
    /// - Returns: The file's path.
    /// - Throws: `HostFolderError.unwritable` when the folder cannot be created.
    package func logFile() throws(HostFolderError) -> String {
        try subfolder("logs") + "/drakkar-host.log"
    }

    /// Creates the folder and its subfolder `name`.
    ///
    /// - Parameter name: The subfolder.
    /// - Returns: The subfolder's path.
    /// - Throws: `HostFolderError.unwritable` when either cannot be created or is not the user's own folder.
    @discardableResult
    package func subfolder(_ name: String) throws(HostFolderError) -> String {
        try Self.makeDirectory(path)
        let subfolder = path + "/" + name
        try Self.makeDirectory(subfolder)
        return subfolder
    }

    /// The id of this host: the same for every process of it on this machine, made once on first use.
    ///
    /// The id is kept with the machine's own id, `/etc/machine-id`: a home that several servers share, over
    /// NFS say, gives each of them an id of its own rather than one host for all.
    ///
    /// - Returns: The id kept in `state/host-id`.
    /// - Throws: `HostFolderError` when the id can be neither read nor made, or the file holds something else.
    package func hostID() async throws(HostFolderError) -> HostID {
        let state = try subfolder("state")
        let file = state + "/host-id"
        let machine = Self.machineID()
        // Processes that start at once take turns: the first makes the id, the others read it.
        let lock = try await Self.lockWithoutBlocking(state + "/host-id.lock")
        defer { POSIX.closeDescriptor(lock) }
        if let kept = try Self.readID(file), kept.machine == machine { return kept.id }
        let id = HostID(rawValue: UUID().uuidString.lowercased())
        try Self.replaceFile(file, with: Array("\(id.rawValue)\n\(machine)\n".utf8))
        return id
    }

    /// The folder of the binaries, `bin/<build>/drakkar-host`; not created here, the Mac installs into it.
    package var binFolder: String { path + "/bin" }

    /// The longest socket path: SwiftNIO takes 103 bytes on every system, below the 107 of Linux's `sun_path`.
    static let socketPathLimit = 103
    /// The longest socket name in the run folder, a session's: `sessions/<36-character id>.sock`.
    static let longestSocketName = "sessions/".utf8.count + SessionID.maximumLength + ".sock".utf8.count

    /// The key of this machine among those that may share the home, over NFS say: its `/etc/machine-id`, or a
    /// short hash of it, or of the host name where there is none, as in many containers.
    ///
    /// The id itself only when the sockets under it fit their path limit.
    package var machineKey: String {
        let id = Self.machineID()
        let hex = !id.isEmpty && id.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
        if hex, Self.socketsFit(in: machinesFolder + "/" + id) { return id }
        return Self.shortHash(id.isEmpty ? "host " + Self.hostName() : id)
    }

    /// The folders of the machines, each holding what is that machine's own: sockets and hook endpoint.
    var machinesFolder: String { path + "/machines" }

    /// How long a mark of another machine, in `marks/` or `claude/marks/`, tells that the machine shares the home.
    static let markLifetime: Duration = .seconds(24 * 60 * 60)

    /// The keys of the other machines that share the home: the folders in `machines/` and the marks of the last
    /// ``markLifetime``, `<version>@<key>`, other than this machine's.
    ///
    /// Remove machine's script on the server counts them the same way (`HostCommands.removeFolder`).
    package func otherMachineKeys(now: Date = .now) -> Set<String> {
        var keys = Set(POSIX.names(in: machinesFolder))
        let lifetime = Double(Self.markLifetime.components.seconds)
        for marks in [path + "/marks", path + "/claude/marks"] {
            for name in POSIX.names(in: marks) {
                guard let at = name.lastIndex(of: "@"), name.index(after: at) != name.endIndex else { continue }
                var status = stat()
                guard lstat(marks + "/" + name, &status) == 0, status.st_mode & S_IFMT == S_IFREG,
                    now.timeIntervalSince1970 - Double(status.st_mtim.tv_sec) < lifetime
                else { continue }
                keys.insert(String(name[name.index(after: at)...]))
            }
        }
        keys.remove(machineKey)
        return keys
    }

    /// The folder of what is this machine's own, `machines/<machineKey>/`, which this creates.
    ///
    /// - Throws: `HostFolderError.unwritable` when it cannot be created or is not the user's own.
    package func machineFolder() throws(HostFolderError) -> String {
        let folder = machinesFolder + "/" + machineKey
        try Self.makeDirectory(path)
        try Self.makeDirectory(machinesFolder)
        try Self.makeDirectory(folder)
        return folder
    }

    /// This machine's `support/`, the files its agents start with; created here.
    ///
    /// They name its hook port, so each machine of a shared home has its own.
    ///
    /// - Throws: `HostFolderError.unwritable` when it cannot be created or is not the user's own.
    package func machineSupportFolder() throws(HostFolderError) -> String {
        let support = try machineFolder() + "/support"
        try Self.makeDirectory(support)
        return support
    }

    /// This machine's `state/`, for what changes with its daemon, such as the hook endpoint; created here.
    ///
    /// - Throws: `HostFolderError.unwritable` when it cannot be created or is not the user's own.
    package func machineStateFolder() throws(HostFolderError) -> String {
        let state = try machineFolder() + "/state"
        try Self.makeDirectory(state)
        return state
    }

    /// This machine's folder of what its sessions are given, `machines/<machineKey>/sessions/`, which holds a
    /// folder per session, such as for the files a client pastes; created here.
    ///
    /// - Throws: `HostFolderError.unwritable` when it cannot be created or is not the user's own.
    package func sessionFilesFolder() throws(HostFolderError) -> String {
        let sessions = try machineFolder() + "/sessions"
        try Self.makeDirectory(sessions)
        return sessions
    }

    /// The folder of this machine's sockets and their lock, which this creates with its `sessions` subfolder.
    ///
    /// It is `run/` in the machine's folder, unless the home is too long for socket paths there: then the user's
    /// runtime folder `/run/user/<uid>/drakkar-host`, else `/tmp/drakkar-host-<uid>`, each the user's own and
    /// 0700.
    ///
    /// - Returns: The folder's path.
    /// - Throws: `HostFolderError.unwritable` when the folder cannot be created or is not the user's own.
    package func runFolder() throws(HostFolderError) -> String {
        let machine = try machineFolder()
        let run: String
        if Self.socketsFit(in: machine) {
            run = machine + "/run"
        } else {
            let runtime = "/run/user/\(getuid())"
            var status = stat()
            let ownRuntime =
                lstat(runtime, &status) == 0 && status.st_mode & S_IFMT == S_IFDIR && status.st_uid == geteuid()
            run = ownRuntime ? runtime + "/drakkar-host" : "/tmp/drakkar-host-\(getuid())"
        }
        try Self.makeDirectory(run)
        try Self.makeDirectory(run + "/sessions")
        return run
    }

    /// Whether the longest socket path under `<machine>/run/` fits a socket address.
    private static func socketsFit(in machine: String) -> Bool {
        (machine + "/run/").utf8.count + longestSocketName <= socketPathLimit
    }

    /// Eight hex digits of FNV-1a over `text`: room is short in a socket path, and a home holds few machines.
    static func shortHash(_ text: String) -> String {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325
        for byte in text.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x0000_0100_0000_01b3
        }
        let digits = String(UInt32(truncatingIfNeeded: hash ^ (hash >> 32)), radix: 16)
        return String(repeating: "0", count: 8 - digits.count) + digits
    }

    private static func hostName() -> String {
        var name = [CChar](repeating: 0, count: 256)
        guard gethostname(&name, name.count - 1) == 0 else { return "" }
        return String(validating: name.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) ?? ""
    }

    /// Replaces `path` with a file of `bytes`, 0600, whole or not at all: a reader sees the old file or the new.
    ///
    /// - Throws: `HostFolderError.unwritable` when the file cannot be written.
    static func replaceFile(_ path: String, with bytes: [UInt8]) throws(HostFolderError) {
        let draft = path + ".\(UUID().uuidString.lowercased()).tmp"
        let descriptor = POSIX.openDescriptor(draft, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw .unwritable(SystemError("open", path: draft)) }
        let written = POSIX.writeAll(descriptor, bytes)
        let failure = written && fsync(descriptor) == 0 ? nil : SystemError("write", path: draft)
        POSIX.closeDescriptor(descriptor)
        if failure == nil, rename(draft, path) == 0 { return }
        let error = failure ?? SystemError("rename", path: path)
        unlink(draft)
        throw .unwritable(error)
    }

    /// Reads a small file of this user's that may be missing.
    ///
    /// - Returns: Its bytes, `nil` when there is no file.
    /// - Throws: `HostFolderError.unreadable` when it cannot be read, is a link or another user's.
    static func readOwnFile(_ path: String) throws(HostFolderError) -> [UInt8]? {
        let descriptor = POSIX.openDescriptor(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW, 0)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw .unreadable(SystemError("open", path: path))
        }
        defer { POSIX.closeDescriptor(descriptor) }
        do {
            try POSIX.requireOwnFile(descriptor, path: path)
            return try POSIX.readAll(descriptor, path: path)
        } catch {
            throw .unreadable(error)
        }
    }

    /// The id systemd or D-Bus gave this machine; empty where there is none, as in many containers.
    static func machineID() -> String {
        for file in ["/etc/machine-id", "/var/lib/dbus/machine-id"] {
            guard let bytes = try? POSIX.readAll(file), let text = String(validating: bytes, as: UTF8.self) else {
                continue
            }
            let id = text.trimming(.whitespacesAndNewlines)
            if !id.isEmpty { return id }
        }
        return ""
    }

    /// The kept id and the machine it was made on: a lowercase UUID, then the machine's id, a line each.
    private static func readID(_ file: String) throws(HostFolderError) -> (id: HostID, machine: String)? {
        guard let bytes = try readOwnFile(file) else { return nil }
        let text = String(validating: bytes, as: UTF8.self) ?? ""
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let id = lines.first.map(String.init) ?? ""
        guard id.utf8.count == 36, id == id.lowercased(), UUID(uuidString: id) != nil else {
            throw .unreadable(SystemError("read", path: file, reason: "not a host id"))
        }
        let machine = lines.dropFirst().first.map { String($0).trimming(.whitespacesAndNewlines) } ?? ""
        return (HostID(rawValue: id), machine)
    }

    /// Takes the lock at `path`, a file of its own, in an async context: tries it without waiting, and again after a
    /// pause, so the task does not hold a thread of the cooperative pool while another process holds the lock; closing
    /// the descriptor lets it go.
    ///
    /// - Throws: ``HostFolderError/cancelled`` when the task is cancelled while another process holds the lock: a
    ///   cancelled task's pause ends at once, and it would try again without one for as long as the lock is held.
    static func lockWithoutBlocking(_ path: String) async throws(HostFolderError) -> Int32 {
        while true {
            if let descriptor = try tryLock(path) { return descriptor }
            do {
                try await Task.sleep(for: .milliseconds(20))
            } catch {
                throw .cancelled
            }
        }
    }

    /// - Returns: The lock's descriptor; `nil` when another process holds it.
    static func tryLock(_ path: String) throws(HostFolderError) -> Int32? {
        let descriptor = POSIX.openDescriptor(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw .unwritable(SystemError("open", path: path)) }
        do {
            try POSIX.requireOwnFile(descriptor, path: path)
        } catch {
            POSIX.closeDescriptor(descriptor)
            throw .unwritable(error)
        }
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            let code = errno
            if code == EINTR { continue }
            POSIX.closeDescriptor(descriptor)
            // EWOULDBLOCK, which is EAGAIN on Linux.
            if code == EAGAIN { return nil }
            throw .unwritable(SystemError("flock", path: path, code: code))
        }
        return descriptor
    }

    /// Creates `path` 0700, or takes the folder there if it is this user's own.
    static func makeDirectory(_ path: String) throws(HostFolderError) {
        if mkdir(path, 0o700) != 0, errno != EEXIST { throw .unwritable(SystemError("mkdir", path: path)) }
        var status = stat()
        guard lstat(path, &status) == 0 else { throw .unwritable(SystemError("lstat", path: path)) }
        guard status.st_mode & S_IFMT == S_IFDIR else {
            throw .unwritable(SystemError("mkdir", path: path, reason: "not a folder"))
        }
        guard status.st_uid == geteuid() else {
            throw .unwritable(SystemError("mkdir", path: path, reason: "owned by uid \(status.st_uid)"))
        }
        if status.st_mode & 0o777 != 0o700, chmod(path, 0o700) != 0 {
            throw .unwritable(SystemError("chmod", path: path))
        }
    }
}

/// The host's folder cannot be used.
package enum HostFolderError: Error, Hashable, Sendable, CustomStringConvertible {
    /// Neither `$HOME` nor the password database names a home folder.
    case noHome
    /// A folder or file cannot be created or written, or is not the user's own.
    case unwritable(SystemError)
    /// A file exists but cannot be read, or holds something else.
    case unreadable(SystemError)
    /// The task was cancelled while it waited for a lock another process holds.
    case cancelled

    package var description: String {
        switch self {
        case .noHome: "No home folder: neither $HOME nor the password database names one."
        case .unwritable(let error), .unreadable(let error): error.description
        case .cancelled: "Stopped while waiting for a lock another process holds."
        }
    }
}
