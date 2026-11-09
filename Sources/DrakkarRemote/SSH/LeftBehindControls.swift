import Darwin
import Foundation
import os

/// Drakkar's own ssh masters that outlived the app which started them, still signed in to their servers.
///
/// A master is the app's child, so one whose app crashed or was killed has launchd for a parent. Each master has a
/// watcher that closes it when the app goes (`SSHConnection`); these are the ones whose watcher went too.
package enum LeftBehindControls {
    private static let log = Logger(subsystem: "dev.drakkar", category: "ssh")

    /// Closes each master in the private folder whose app is gone, with `ssh -O exit`; the user's masters live
    /// elsewhere and are never touched.
    ///
    /// The app calls it at launch, before it connects to any machine.
    ///
    /// - Parameters:
    ///   - directory: The private folder of the app's control sockets.
    ///   - ssh: The ssh program.
    /// - Returns: The control sockets whose masters were closed.
    @discardableResult
    package static func close(in directory: PrivateDirectory, ssh: String = SSHOptions().executable) async -> [String] {
        var closed: [String] = []
        for path in controlSockets(in: directory) {
            guard let pid = await SSHConnection.controlProcess(at: path, ssh: ssh), pid > 0,
                isLeftBehind(pid)
            else { continue }
            let exit = try? await SSHConnection.run(ssh, SSHArguments.control("exit", controlPath: path))
            guard exit?.status == 0 else {
                let reason = exit?.errors ?? "no answer"
                log.error("ssh control connection \(pid, privacy: .public) left behind did not exit: \(reason)")
                continue
            }
            log.notice("Closed ssh control connection \(pid, privacy: .public) that an earlier Drakkar left running")
            closed.append(path)
        }
        return closed
    }

    /// The sockets of the folder named as `ControlSocketName` names them, this user's own.
    private static func controlSockets(in directory: PrivateDirectory) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        return names.filter { $0.hasPrefix("cm") && $0.utf8.count == ControlSocketName.length }.map(directory.file)
            .filter { path in
                var info = stat()
                return lstat(path, &info) == 0 && info.st_mode & S_IFMT == S_IFSOCK && info.st_uid == getuid()
            }
    }

    /// Whether process `pid` lost the app that started it: launchd took it over, or its parent is gone.
    static func isLeftBehind(_ pid: pid_t) -> Bool {
        guard let parent = parent(of: pid) else { return false }
        return parent == 1 || kill(parent, 0) != 0 && errno == ESRCH
    }

    /// The parent of process `pid`; `nil` when it is gone.
    static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(bitPattern: info.pbsi_ppid)
    }
}
