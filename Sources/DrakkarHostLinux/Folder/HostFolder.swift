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
    package func hostID() throws(HostFolderError) -> HostID {
        let state = try subfolder("state")
        let file = state + "/host-id"
        let machine = Self.machineID()
        // Processes that start at once take turns: the first makes the id, the others read it.
        let lock = try Self.lock(state + "/host-id.lock")
        defer { POSIX.closeDescriptor(lock) }
        if let kept = try Self.readID(file), kept.machine == machine { return kept.id }
        let id = HostID(rawValue: UUID().uuidString.lowercased())
        let draft = state + "/host-id.\(UUID().uuidString.lowercased()).tmp"
        let descriptor = POSIX.openDescriptor(draft, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw .unwritable(SystemError("open", path: draft)) }
        let written = POSIX.writeAll(descriptor, Array("\(id.rawValue)\n\(machine)\n".utf8))
        let failure = written && fsync(descriptor) == 0 ? nil : SystemError("write", path: draft)
        POSIX.closeDescriptor(descriptor)
        if failure == nil, rename(draft, file) == 0 { return id }
        let error = failure ?? SystemError("rename", path: file)
        unlink(draft)
        throw .unwritable(error)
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
        let descriptor = POSIX.openDescriptor(file, O_RDONLY | O_CLOEXEC | O_NOFOLLOW, 0)
        guard descriptor >= 0 else {
            if errno == ENOENT { return nil }
            throw .unreadable(SystemError("open", path: file))
        }
        defer { POSIX.closeDescriptor(descriptor) }
        let bytes: [UInt8]
        do {
            try POSIX.requireOwnFile(descriptor, path: file)
            bytes = try POSIX.readAll(descriptor, path: file)
        } catch {
            throw .unreadable(error)
        }
        let text = String(validating: bytes, as: UTF8.self) ?? ""
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        let id = lines.first.map(String.init) ?? ""
        guard id.utf8.count == 36, id == id.lowercased(), UUID(uuidString: id) != nil else {
            throw .unreadable(SystemError("read", path: file, reason: "not a host id"))
        }
        let machine = lines.dropFirst().first.map { String($0).trimming(.whitespacesAndNewlines) } ?? ""
        return (HostID(rawValue: id), machine)
    }

    /// Takes the lock at `path`, a file of its own; closing the descriptor lets it go.
    private static func lock(_ path: String) throws(HostFolderError) -> Int32 {
        let descriptor = POSIX.openDescriptor(path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard descriptor >= 0 else { throw .unwritable(SystemError("open", path: path)) }
        do {
            try POSIX.requireOwnFile(descriptor, path: path)
        } catch {
            POSIX.closeDescriptor(descriptor)
            throw .unwritable(error)
        }
        while flock(descriptor, LOCK_EX) != 0 {
            guard errno == EINTR else {
                let error = SystemError("flock", path: path)
                POSIX.closeDescriptor(descriptor)
                throw .unwritable(error)
            }
        }
        return descriptor
    }

    /// Creates `path` 0700, or takes the folder there if it is this user's own.
    private static func makeDirectory(_ path: String) throws(HostFolderError) {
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

    package var description: String {
        switch self {
        case .noHome: "No home folder: neither $HOME nor the password database names one."
        case .unwritable(let error), .unreadable(let error): error.description
        }
    }
}
