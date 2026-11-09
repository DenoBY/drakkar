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
    /// Follows folders for `files.watch`: FSEvents on macOS; `nil` where the machine has none yet, which refuses
    /// the watch.
    var watcher: (any FolderWatcher)? { get }
    /// The machine's terminals: on a Mac the surface runs the program itself, a server runs sessions.
    var terminals: any HostTerminals { get }

    /// Moves an item to the machine's trash, from which the user can take it back.
    ///
    /// - Parameter item: A file, folder or link.
    /// - Throws: When the item stays where it is, as on a volume without a trash.
    func trash(_ item: URL) throws
}

extension HostPlatform {
    /// A Mac's: the surface runs the program itself.
    package var terminals: any HostTerminals { DirectTerminals() }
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
}

extension HostLog {
    /// Drops `detail`: a log without a private part keeps only the engine's words.
    package func error(_ message: String, detail: String) {
        error(message)
    }
}

/// A log that drops what it is given: for git run outside a host, as in tests.
package struct SilentLog: HostLog {
    package init() {}

    package func error(_ message: String) {}
}
