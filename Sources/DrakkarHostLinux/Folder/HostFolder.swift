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
/// The folder and its subfolders are 0700, its files 0600: only the user the host runs as reads them.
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
    /// - Throws: `HostFolderError.unwritable` when either cannot be created.
    @discardableResult
    package func subfolder(_ name: String) throws(HostFolderError) -> String {
        try Self.makeDirectory(path)
        let subfolder = path + "/" + name
        try Self.makeDirectory(subfolder)
        return subfolder
    }

    /// The id of this host: the same for every process of it, made once on first use.
    ///
    /// - Returns: The id kept in `state/host-id`.
    /// - Throws: `HostFolderError` when the id can be neither read nor made.
    package func hostID() throws(HostFolderError) -> HostID {
        let file = try subfolder("state") + "/host-id"
        if let id = try Self.readID(file) { return id }
        // Two processes may start at once: each writes its own file and links it to the name, and the
        // one that loses reads the winner's id.
        let draft = file + ".\(getpid())"
        let descriptor = open(draft, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw .unwritable(SystemError("open", path: draft)) }
        defer { unlink(draft) }
        let written = POSIX.writeAll(descriptor, Array((UUID().uuidString.lowercased() + "\n").utf8))
        let failure = written && fsync(descriptor) == 0 ? nil : SystemError("write", path: draft)
        close(descriptor)
        if let failure { throw .unwritable(failure) }
        if link(draft, file) != 0, errno != EEXIST { throw .unwritable(SystemError("link", path: file)) }
        guard let id = try Self.readID(file) else { throw .unreadable(SystemError("read", path: file)) }
        return id
    }

    private static func readID(_ file: String) throws(HostFolderError) -> HostID? {
        let bytes: [UInt8]
        do {
            bytes = try POSIX.readAll(file)
        } catch {
            if error.code == ENOENT { return nil }
            throw .unreadable(error)
        }
        let id = String(validating: bytes, as: UTF8.self)?.trimming(.whitespacesAndNewlines) ?? ""
        guard !id.isEmpty else { throw .unreadable(SystemError("read", path: file)) }
        return HostID(rawValue: id)
    }

    private static func makeDirectory(_ path: String) throws(HostFolderError) {
        if mkdir(path, 0o700) != 0, errno != EEXIST { throw .unwritable(SystemError("mkdir", path: path)) }
        var status = stat()
        guard stat(path, &status) == 0, status.st_mode & S_IFMT == S_IFDIR else {
            throw .unwritable(SystemError("mkdir", path: path))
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
    /// A folder or file cannot be created or written.
    case unwritable(SystemError)
    /// A file exists but cannot be read, or holds nothing.
    case unreadable(SystemError)

    package var description: String {
        switch self {
        case .noHome: "No home folder: neither $HOME nor the password database names one."
        case .unwritable(let error), .unreadable(let error): error.description
        }
    }
}
