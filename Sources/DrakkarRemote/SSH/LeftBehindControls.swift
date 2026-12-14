import Darwin
import DrakkarModel
import Foundation

/// Drakkar's own ssh masters that outlived the app which started them, still signed in to their servers.
///
/// A master is the app's child, so one whose app crashed or was killed has launchd for a parent. Each master has a
/// watcher that closes it when the app goes (`SSHConnection`); these are the ones whose watcher went too.
package enum LeftBehindControls {
    private static let log = DrakkarLog(.remote)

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
                log.error("ssh control connection \(pid) left behind did not exit", detail: reason)
                continue
            }
            log.notice("Closed ssh control connection \(pid) that an earlier Drakkar left running")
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

    /// When process `pid` started, in microseconds; `nil` when it is gone.
    ///
    /// With the pid, it names one process: one the system gave the same pid since started later.
    static func start(of pid: pid_t) -> UInt64? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec
    }

    /// Stops a master left behind that did not exit when asked: SIGTERM, then SIGKILL once `grace` passed if it is
    /// still there, each only while `pid` is still the process that started at `start`.
    static func stop(_ pid: pid_t, start: UInt64, grace: Duration = .seconds(2)) {
        guard Self.start(of: pid) == start, isLeftBehind(pid) else { return }
        kill(pid, SIGTERM)
        Task {
            guard (try? await Task.sleep(for: grace)) != nil, Self.start(of: pid) == start else { return }
            log.notice("ssh control connection \(pid) left behind ignored SIGTERM, killing it")
            kill(pid, SIGKILL)
        }
    }

    /// The parent of process `pid`; `nil` when it is gone.
    static func parent(of pid: pid_t) -> pid_t? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        return pid_t(bitPattern: info.pbsi_ppid)
    }
}
