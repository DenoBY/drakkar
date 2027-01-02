#if canImport(Musl)
    import Musl
#elseif canImport(Glibc)
    import Glibc
#endif

/// Processes of `drakkar-host`, each known by a file where a command in an agent's sandbox cannot write.
///
/// Processes of different builds read each other's files and sockets: neither name may change.
package struct OwnProcesses: Sendable {
    private let folder: String
    private let run: String

    init(folder: String, run: String) {
        self.folder = folder
        self.run = run
    }

    func enroll() throws(HostFolderError) {
        let pid = getpid()
        guard let name = Self.name(of: pid) else {
            throw .unwritable(SystemError("read", path: "/proc/\(pid)/stat", reason: "does not read"))
        }
        removeEnded()
        let file = folder + "/" + name
        let descriptor = POSIX.openDescriptor(file, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC, 0o600)
        if descriptor >= 0 { return POSIX.closeDescriptor(descriptor) }
        let failure = SystemError("open", path: file)
        guard linkToAnother(file) else { throw .unwritable(failure) }
    }

    /// A disk with no room for another file, which the user has to reach the server to clean, still takes a name.
    private func linkToAnother(_ file: String) -> Bool {
        POSIX.names(in: folder).contains { link(folder + "/" + $0, file) == 0 }
    }

    func leave() {
        if let name = Self.name(of: getpid()) { unlink(folder + "/" + name) }
    }

    func includes(_ pid: Int32) -> Bool {
        guard let name = Self.name(of: pid) else { return false }
        var status = stat()
        return lstat(folder + "/" + name, &status) == 0 && status.st_mode & S_IFMT == S_IFREG
            && status.st_uid == geteuid()
    }

    /// A daemon of an earlier build leaves no file.
    func mayReachSessions(_ pid: Int32) -> Bool {
        includes(pid) || Self.listener(at: Self.daemonSocket(in: run)) == pid
    }

    func isTakingOver(_ pid: Int32) -> Bool {
        Self.listener(at: Self.draftSocket(of: pid, in: run)) == pid
    }

    private static func listener(at path: String) -> Int32? {
        guard let (descriptor, peer) = try? UnixSocket.dial(path) else { return nil }
        POSIX.closeDescriptor(descriptor)
        return peer.pid
    }

    static func daemonSocket(in run: String) -> String { run + "/daemon.sock" }

    static func draftSocket(of pid: Int32, in run: String) -> String { run + "/daemon.\(pid).sock" }

    private func removeEnded() {
        for file in POSIX.names(in: folder) {
            guard let pid = file.split(separator: "-").first.flatMap({ Int32($0) }), Self.name(of: pid) != file else {
                continue
            }
            unlink(folder + "/" + file)
        }
    }

    private static func name(of pid: Int32) -> String? {
        guard pid > 0, let stat = try? POSIX.readAll("/proc/\(pid)/stat"),
            let ticks = ProcessStartTime.startTicks(inStat: stat)
        else { return nil }
        return "\(pid)-\(ticks)"
    }
}
