import DrakkarModel
import DrakkarProtocol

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

/// What `drakkar-host check` finds on a server: the facts the Mac's setup needs and what of them falls
/// short.
package struct SystemReport: Encodable, Sendable {
    /// What a server needs and lacks.
    package enum Problem: String, Encodable, Sendable {
        /// `~/.drakkar-host` cannot be created or written.
        case hostFolderUnwritable
        /// Less memory than Claude Code needs.
        case tooLittleMemory
        /// No `git` on `PATH`.
        case noGit
        /// No `ssh` on `PATH`: git cannot reach a repository by ssh. Alpine has none by default.
        case noSSH
        /// Less free space in the home than Claude Code, the host and a project take.
        case notEnoughDisk
        /// systemd runs the system but stops the user's daemon and sessions at logout: lingering is off, and
        /// turning it on needs `sudo loginctl enable-linger <user>`.
        case noLinger
        /// Claude Code's sandbox cannot start: automations whose agent runs commands do not run.
        case noSandbox
        case noRootCertificates
    }

    /// The memory Claude Code needs.
    package static let minimumMemoryBytes: UInt64 = 4 * 1024 * 1024 * 1024
    /// The free space Claude Code, the host and a project need, as the Mac's check before the install asks.
    package static let minimumDiskBytes: UInt64 = 1024 * 1024 * 1024
    /// The programs looked up on `PATH`.
    package static let tools = ["bash", "bwrap", "curl", "git", "rg", "socat", "ssh"]

    package var os: String
    package var arch: String
    package var kernel: String
    package var hostFolder: String
    package var hostFolderWritable: Bool
    /// Bytes free to the user on the home folder's file system.
    package var diskFreeBytes: UInt64?
    package var memoryBytes: UInt64?
    /// Whether systemd runs the system, so a user unit can keep the daemon.
    package var systemd: Bool
    /// Whether logind keeps the user's systemd after logout; `nil` without systemd.
    package var linger: Bool?
    /// Each program of ``tools`` found on `PATH`, with its path.
    package var tools: [String: String]
    /// Whether the commands of automations can run.
    package var sandbox: SandboxCheck
    package var problems: [Problem]

    /// Looks at this machine.
    ///
    /// - Parameters:
    ///   - folder: The host's folder, which the check creates if it can.
    ///   - processes: Runs the try of the sandbox.
    /// - Returns: The report.
    package static func current(folder: HostFolder, processes: any ProcessRunner) async -> SystemReport {
        let uname = Uname.current
        let writable = (try? folder.subfolder("state")) != nil
        let found = Dictionary(
            uniqueKeysWithValues: tools.compactMap { tool in Executables.find(tool).map { (tool, $0) } }
        )
        let systemd = access("/run/systemd/system", F_OK) == 0
        let linger = systemd ? Linger.isEnabled : nil
        let memory = memoryBytes()
        let disk = freeBytes(folder.home)
        let sandbox = await SandboxProbe.current(processes: processes)
        var problems: [Problem] = []
        if !writable { problems.append(.hostFolderUnwritable) }
        if let memory, memory < minimumMemoryBytes { problems.append(.tooLittleMemory) }
        if found["git"] == nil { problems.append(.noGit) }
        if found["ssh"] == nil { problems.append(.noSSH) }
        if let disk, disk < minimumDiskBytes { problems.append(.notEnoughDisk) }
        if linger == false { problems.append(.noLinger) }
        if !sandbox.isReady { problems.append(.noSandbox) }
        if RootCertificates.file() == nil { problems.append(.noRootCertificates) }
        return SystemReport(
            os: "linux",
            arch: uname.machine,
            kernel: uname.release,
            hostFolder: folder.path,
            hostFolderWritable: writable,
            diskFreeBytes: disk,
            memoryBytes: memory,
            systemd: systemd,
            linger: linger,
            tools: found,
            sandbox: sandbox,
            problems: problems
        )
    }

    private static func freeBytes(_ path: String) -> UInt64? {
        var status = statvfs()
        guard statvfs(path, &status) == 0 else { return nil }
        return UInt64(status.f_bavail) * UInt64(status.f_frsize)
    }

    /// The machine's memory, from the `MemTotal:  <n> kB` line of `/proc/meminfo`: Glibc's module has no
    /// `sysinfo`.
    private static func memoryBytes() -> UInt64? {
        guard let bytes = try? POSIX.readAll("/proc/meminfo"), let text = String(validating: bytes, as: UTF8.self)
        else { return nil }
        let line = text.split(separator: "\n").first { $0.hasPrefix("MemTotal:") }
        let kibibytes = line?.split(separator: " ").dropFirst().first.flatMap { UInt64($0) }
        return kibibytes.map { $0 * 1024 }
    }
}
