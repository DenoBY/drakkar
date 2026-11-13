import Darwin
import Foundation

/// A folder only this user can enter: control sockets of ssh masters, the askpass socket and its
/// helper live here.
///
/// A socket path is limited to `sun_path` (104 bytes), so the folder sits in the short per-user
/// temporary folder rather than the data folder. It is one per data folder, which one Drakkar holds
/// at a time: two Drakkars of one user never share a socket name.
package struct PrivateDirectory: Sendable, Hashable {
    /// The longest socket path: `sun_path` less its NUL, less the `.XXXXXXXXXXXXXXXX` ssh appends
    /// while it creates a control socket.
    static let socketPathLimit = 103 - 17

    /// The folder, without a trailing `/`.
    package let path: String

    /// The folder of a data folder: `dks-` and a hash of its path in the per-user temporary folder.
    ///
    /// - Parameter dataFolder: The data folder's path.
    /// - Returns: The folder's path.
    package static func defaultPath(forDataFolder dataFolder: String) -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        let length = confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        let name = "dks-" + String(fnv1a([dataFolder]).prefix(8))
        guard length > 0 else { return "/tmp/\(name)-\(getuid())" }
        let temporary = String(printed: buffer.prefix(length - 1).map { UInt8(bitPattern: $0) })
        return (temporary.hasSuffix("/") ? temporary : temporary + "/") + name
    }

    /// Creates the folder with mode 0700, or checks the one that is there.
    ///
    /// - Parameter path: The folder.
    /// - Returns: The folder.
    /// - Throws: `SSHError.unsafeDirectory` when the path is a link, not a folder, someone else's
    ///   or open to others; `.socketPathTooLong` when a socket in it would not fit `sun_path`.
    package static func prepare(_ path: String) throws(SSHError) -> PrivateDirectory {
        let path = path.hasSuffix("/") && path.count > 1 ? String(path.dropLast()) : path
        // The longest name placed here is a control socket's.
        guard path.utf8.count + 1 + ControlSocketName.length <= socketPathLimit else {
            throw .socketPathTooLong(path)
        }
        if mkdir(path, 0o700) != 0, errno != EEXIST {
            throw .unsafeDirectory(path)
        }
        var info = stat()
        // lstat: a link to a folder someone else controls must not pass.
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, info.st_uid == getuid() else {
            throw .unsafeDirectory(path)
        }
        if info.st_mode & 0o077 != 0 {
            guard chmod(path, 0o700) == 0 else { throw .unsafeDirectory(path) }
        }
        return PrivateDirectory(path: path)
    }

    /// The path of a file in the folder.
    package func file(_ name: String) -> String {
        path + "/" + name
    }

    /// Removes the folder when nothing is left in it: the app calls it as it quits, once its masters and askpass are
    /// gone; a master that did not exit keeps its socket, and the folder, for the next launch to close.
    ///
    /// - Returns: Whether the folder is gone.
    @discardableResult
    package func removeIfEmpty() -> Bool {
        rmdir(path) == 0
    }
}

/// The name of a machine's control socket: short and stable for the same way to the machine.
enum ControlSocketName {
    static let length = 2 + 16

    /// `cm` and an FNV-1a hash of the target, its key file and the ssh config: a master signed in
    /// with another key or config is another master.
    static func of(_ target: SSHTarget, _ options: SSHOptions) -> String {
        "cm"
            + fnv1a([
                target.user ?? "", target.host, target.port.map(String.init) ?? "", target.identityFile ?? "",
                options.configFile ?? "",
            ])
    }
}

/// 16 hex digits of an FNV-1a hash of `parts`, NUL between them.
func fnv1a(_ parts: [String]) -> String {
    var hash: UInt64 = 0xcbf2_9ce4_8422_2325
    for byte in parts.joined(separator: "\u{0}").utf8 {
        hash ^= UInt64(byte)
        hash = hash &* 0x0000_0100_0000_01B3
    }
    let hex = String(hash, radix: 16)
    return String(repeating: "0", count: 16 - hex.count) + hex
}
