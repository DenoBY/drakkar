import DrakkarLocalFiles
import DrakkarModel
import Foundation

extension MacAutomationFiles {
    /// The file the one background program holds its lock on.
    var backgroundLock: URL {
        folder.file("automations-background.lock")
    }

    /// Where SSH connections keep their host keys and, for the length of one call, their private key.
    var ssh: URL {
        folder.url.appending(path: "ssh", directoryHint: .isDirectory)
    }
}

/// Which version of each automation the user was already told changed, for the app's stores, which reach
/// `DrakkarLocalFiles` only through this module.
package typealias AutomationChangeLog = DrakkarLocalFiles.AutomationChangeLog

extension AutomationChangeLog {
    /// Takes the files in `folder`, telling the automations' log of a file that does not read or write.
    package init(folder: AppSupportFolder) {
        self.init(folder: folder.url, log: DrakkarLog(.automations))
    }
}

/// The lock that keeps one background program per data folder.
///
/// launchd starts no second copy while the first lives, but the app starts the subcommand too. The `flock` goes
/// with the process however it ends, so a crashed copy leaves nothing held.
package final class AutomationBackgroundLock: Sendable {
    private let descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit {
        // Unlocked before the close: a process being started shares the descriptor until its exec.
        flock(descriptor, LOCK_UN)
        close(descriptor)
    }

    /// Takes the lock of `folder`, creating the folder when needed.
    ///
    /// - Returns: The lock, held while it lives; `nil` when another copy holds it.
    /// - Throws: `InstanceError.lockFailed` when the file cannot be opened.
    package static func claim(_ folder: AppSupportFolder) throws(InstanceError) -> AutomationBackgroundLock? {
        let path = MacAutomationFiles(folder: folder).backgroundLock.path(percentEncoded: false)
        do {
            try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
        } catch {
            throw .lockFailed(path: path, reason: error.localizedDescription)
        }
        // Close-on-exec: an agent or a script started by this copy must not keep the folder held after it is gone.
        let descriptor = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw .lockFailed(path: path, reason: InstanceLock.lastError()) }
        guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
            let code = errno
            close(descriptor)
            guard code == EWOULDBLOCK else { throw .lockFailed(path: path, reason: String(cString: strerror(code))) }
            return nil
        }
        return AutomationBackgroundLock(descriptor: descriptor)
    }

    /// Returns whether a copy lives on `folder`, for whoever only needs to know: a record left `running` by a copy
    /// that crashed says nothing once no copy lives.
    ///
    /// A copy that starts in the very moment of this read leaves at once, and the next wake starts another.
    package static func isHeld(_ folder: AppSupportFolder) -> Bool {
        let path = MacAutomationFiles(folder: folder).backgroundLock.path(percentEncoded: false)
        let descriptor = open(path, O_RDONLY | O_CLOEXEC)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        guard flock(descriptor, LOCK_SH | LOCK_NB) == 0 else { return errno == EWOULDBLOCK }
        flock(descriptor, LOCK_UN)
        return false
    }
}
