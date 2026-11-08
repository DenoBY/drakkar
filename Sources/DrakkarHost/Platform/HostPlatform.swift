import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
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
    /// Follows folders for `files.watch`: FSEvents on macOS, inotify on Linux.
    var watcher: any FolderWatcher { get }

    /// Moves an item to the machine's trash, from which the user can take it back.
    ///
    /// - Parameter item: A file, folder or link.
    /// - Throws: When the item stays where it is, as on a volume without a trash.
    func trash(_ item: URL) throws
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
}

/// A log that drops what it is given: for git run outside a host, as in tests.
package struct SilentLog: HostLog {
    package init() {}

    package func error(_ message: String) {}
}
