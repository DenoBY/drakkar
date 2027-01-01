import DrakkarModel
import Foundation

/// Why the data folder could not be held or reached.
package enum InstanceError: Error, Sendable, Hashable {
    case lockFailed(path: String, reason: String)
    case listenFailed(path: String, reason: String)
    /// A Unix socket path holds at most 103 bytes; a long `DRAKKAR_SUPPORT_DIR` does not fit.
    case pathTooLong(path: String)
    case sendFailed(path: String, reason: String)
}

/// The hold of one running Drakkar on its Application Support folder.
///
/// Two Drakkars on one folder write their hook server's address over each other's in the hook
/// files, and overwrite each other's settings and saved windows. The `flock` goes with the process
/// however it ends, so a crashed Drakkar never leaves the folder held; the file it leaves behind only
/// names the holder's pid.
package final class InstanceLock: Sendable {
    /// What ``claim(_:)`` found.
    package enum Claim: Sendable {
        /// This process holds the folder while it keeps the lock.
        case owner(InstanceLock)
        /// Another process holds it: its pid, `nil` while it has not written it yet.
        case taken(by: pid_t?)
    }

    /// The lock file's name in the data folder.
    package static let fileName = "instance.lock"

    private let descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit {
        // Unlocked before the close: a process this one is spawning shares the descriptor until its exec
        // drops it, and a close alone leaves the folder held until then.
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }

    /// Takes `folder` for this process, creating it when needed.
    ///
    /// - Throws: `InstanceError.lockFailed` when the folder or the lock file cannot be opened.
    package static func claim(_ folder: AppSupportFolder) throws(InstanceError) -> Claim {
        let path = folder.file(fileName).path(percentEncoded: false)
        do {
            try FileManager.default.createDirectory(
                at: folder.url,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            throw .lockFailed(path: path, reason: ErrorText.of(error))
        }
        // Close-on-exec: a terminal or claude started by this process must not keep the folder held
        // after Drakkar is gone.
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw .lockFailed(path: path, reason: Self.lastError()) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            defer { close(descriptor) }
            guard code == EWOULDBLOCK else { throw .lockFailed(path: path, reason: String(cString: strerror(code))) }
            return .taken(by: holder(in: descriptor))
        }
        // Without the pid a second launch cannot bring this one forward, but the lock holds either way.
        let pid = Array("\(getpid())\n".utf8)
        _ = ftruncate(descriptor, 0)
        _ = pwrite(descriptor, pid, pid.count, 0)
        return .owner(InstanceLock(descriptor: descriptor))
    }

    /// Returns whether a running Drakkar holds `folder`, for a program that only needs to know.
    ///
    /// It never calls ``claim(_:)``, which empties the file. The lock is only tried when the file names a live
    /// process: a Drakkar starting that very moment would take a held lock for another Drakkar and quit.
    package static func isHeld(_ folder: AppSupportFolder) -> Bool {
        let descriptor = open(folder.file(fileName).path(percentEncoded: false), O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        guard let pid = holder(in: descriptor), kill(pid, 0) == 0 || errno == EPERM else { return false }
        guard flock(descriptor, LOCK_SH | LOCK_NB) == 0 else { return errno == EWOULDBLOCK }
        flock(descriptor, LOCK_UN)
        return false
    }

    /// Whether the descriptor is closed when this process starts another program.
    var closesOnExec: Bool {
        fcntl(descriptor, F_GETFD) & FD_CLOEXEC != 0
    }

    private static func holder(in descriptor: Int32) -> pid_t? {
        var bytes = [UInt8](repeating: 0, count: 16)
        let count = pread(descriptor, &bytes, bytes.count, 0)
        guard count > 0, let text = String(bytes: bytes.prefix(count), encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0 > 0 ? $0 : nil }
    }

    static func lastError() -> String {
        String(cString: strerror(errno))
    }
}
