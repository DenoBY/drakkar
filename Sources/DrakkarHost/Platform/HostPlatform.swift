/// What the engine needs of the machine it runs on: `DrakkarHostDarwin` gives it on macOS, a Linux host
/// gives its own.
package protocol HostPlatform: Sendable {
    /// The operating system and CPU the host reports in the handshake.
    var system: HostSystem { get }
    /// Where the engine writes what went wrong.
    var log: any HostLog { get }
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
