import DrakkarModel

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

/// Starts the daemon for a proxy that finds none of its build: as a systemd user unit where the user's systemd
/// answers, else in the background on its own.
enum DaemonLauncher {
    /// Starts the daemon of `program`, which then takes over from a daemon of another build.
    ///
    /// - Parameters:
    ///   - program: This binary, `bin/<build>/drakkar-host`.
    ///   - build: Its build.
    ///   - folder: The host's folder, whose path the unit names.
    ///   - log: Where what fails is told.
    static func start(program: String, build: String, folder: HostFolder, log: DrakkarLog) async {
        // A user manager that does not answer, as over ssh without a login session of systemd's, leaves the
        // background.
        if let systemctl = Executables.find("systemctl"),
            await run([systemctl, "--user", "show-environment"], log: nil)
        {
            if await startUnit(systemctl: systemctl, build: build, folder: folder, log: log) { return }
            log.error("The systemd unit did not start; the daemon starts in the background.")
        }
        await startInBackground(program: program, log: log)
    }

    /// Moves a daemon of this build that runs outside its systemd unit under it, when the user's systemd answers.
    ///
    /// Such a daemon started in the background before systemd did. The unit's daemon takes over by handover.
    ///
    /// - Parameters:
    ///   - daemon: The running daemon's process.
    ///   - build: Its build, this binary's.
    ///   - folder: The host's folder, whose path the unit names.
    ///   - log: Where what fails is told.
    /// - Returns: Whether the unit started, and its daemon takes over.
    static func moveUnderSystemd(daemon: Int32, build: String, folder: HostFolder, log: DrakkarLog) async -> Bool {
        guard !runsInUnit(daemon, build: build), let systemctl = Executables.find("systemctl"),
            await run([systemctl, "--user", "show-environment"], log: nil)
        else { return false }
        log.notice("The daemon, process \(daemon), runs outside its systemd unit; the unit takes over.")
        return await startUnit(systemctl: systemctl, build: build, folder: folder, log: log)
    }

    /// Disables the instances of the host's systemd unit, so the host does not start with the machine again.
    ///
    /// For a daemon that stops for good: the one that runs in an instance ends with status 0, which systemd does not
    /// restart.
    ///
    /// - Parameters:
    ///   - folder: The host's folder, whose home has the units.
    ///   - log: Where what fails is told.
    static func disableUnits(folder: HostFolder, log: DrakkarLog) async {
        guard let systemctl = Executables.find("systemctl") else { return }
        let wants = unitFolder(home: folder.home) + "/default.target.wants"
        let shared = !folder.otherMachineKeys().isEmpty
        for instance in unitsToDisable(enabled: POSIX.names(in: wants), sharedHome: shared) {
            await run([systemctl, "--user", "disable", instance], log: log)
        }
    }

    /// The instances a daemon that stops for good disables, of those enabled: every build's, or none on a shared home.
    ///
    /// On a home other machines share, `default.target.wants` lies in the shared `~/.config` and the others run the
    /// same builds, so a disable would end their start with the machine; this daemon only stops.
    static func unitsToDisable(enabled: [String], sharedHome: Bool) -> [String] {
        sharedHome ? [] : enabled.filter(SystemdUnit.isInstance)
    }

    /// Whether the process runs in the unit of `build`, as its cgroup, `/proc/<pid>/cgroup`, tells.
    static func runsInUnit(_ pid: Int32, build: String) -> Bool {
        guard let bytes = try? POSIX.readAll("/proc/\(pid)/cgroup"),
            let cgroup = String(validating: bytes, as: UTF8.self)
        else { return false }
        return cgroup.split(separator: "\n").contains { $0.hasSuffix("/" + SystemdUnit.instance(build)) }
    }

    /// Starts the daemon in a session of its own, through a process between that ends at once.
    ///
    /// The daemon is then nobody's child and has no terminal to take. It does not outlive the machine's restart.
    private static func startInBackground(program: String, log: DrakkarLog) async {
        await run([program, "daemon", "--detach"], log: log)
    }

    /// Writes the template unit when it differs, enables and starts this build's instance, and disables the
    /// instances of other builds, so only this build starts with the machine.
    ///
    /// - Returns: Whether systemd started the instance.
    private static func startUnit(systemctl: String, build: String, folder: HostFolder, log: DrakkarLog) async -> Bool {
        guard let template = SystemdUnit.template(hostFolder: folder.path) else { return false }
        let units = unitFolder(home: folder.home)
        let file = units + "/" + SystemdUnit.templateName
        let written = try? HostFolder.readOwnFile(file)
        if written != Array(template.utf8) {
            do {
                try makeFolders(units)
                try HostFolder.replaceFile(file, with: Array(template.utf8))
            } catch {
                log.error("The systemd unit cannot be written", error: error)
                return false
            }
            guard await run([systemctl, "--user", "daemon-reload"], log: log) else { return false }
        }
        let instance = SystemdUnit.instance(build)
        guard await run([systemctl, "--user", "enable", "--now", instance], log: log) else { return false }
        for other in POSIX.names(in: units + "/default.target.wants")
        where SystemdUnit.isInstance(other) && other != instance {
            await run([systemctl, "--user", "disable", other], log: log)
        }
        await keepAfterLogout(log: log)
        return true
    }

    /// Asks logind to keep the user's systemd running after the user's last session ends.
    ///
    /// Without it the daemon and its sessions stop at logout. Only the user's own request, which logind may refuse; then
    /// `check` reports `noLinger` and the Mac shows the command with sudo.
    private static func keepAfterLogout(log: DrakkarLog) async {
        guard !Linger.isEnabled, let loginctl = Executables.find("loginctl") else { return }
        // logind refusing is the usual answer: the line below says what it means.
        await run([loginctl, "--no-ask-password", "enable-linger"], log: nil)
        if !Linger.isEnabled { log.error("Lingering is off: the daemon and its sessions stop at logout.") }
    }

    /// Runs a program to its end.
    ///
    /// - Parameters:
    ///   - arguments: The program and its arguments.
    ///   - log: Where a failure is told; `nil` for a program whose failure is an answer.
    /// - Returns: Whether it exited 0.
    @discardableResult
    private static func run(_ arguments: [String], log: DrakkarLog?) async -> Bool {
        do {
            let status = try await Spawn.run(arguments)
            if status != 0 { log?.error("\(arguments.joined(separator: " ")) exited \(status)") }
            return status == 0
        } catch {
            log?.error("A program cannot be started", error: error, context: arguments[0])
            return false
        }
    }

    /// `$XDG_CONFIG_HOME/systemd/user`, else `~/.config/systemd/user`.
    private static func unitFolder(home: String) -> String {
        let config = ProcessInfo.processInfo.environment["XDG_CONFIG_HOME"].flatMap { $0.hasPrefix("/") ? $0 : nil }
        return (config ?? home + "/.config") + "/systemd/user"
    }

    /// Creates the folders of `path` that are missing, 0700.
    private static func makeFolders(_ path: String) throws(HostFolderError) {
        var folder = ""
        for part in path.split(separator: "/") {
            folder += "/" + part
            if mkdir(folder, 0o700) != 0, errno != EEXIST { throw .unwritable(SystemError("mkdir", path: folder)) }
        }
    }
}

/// Whether logind keeps this user's systemd after logout.
enum Linger {
    static var isEnabled: Bool {
        guard let entry = getpwuid(getuid()), let name = entry.pointee.pw_name else { return false }
        return access("/var/lib/systemd/linger/" + String(cString: name), F_OK) == 0
    }
}

/// Programs looked up on `PATH`.
enum Executables {
    /// The first executable named `name` in the folders of `PATH`.
    static func find(_ name: String) -> String? {
        find(name, in: getenv("PATH").map { String(cString: $0) })
    }

    /// The first executable named `name` in the folders of `path`, the system's own when it is `nil`.
    static func find(_ name: String, in path: String?) -> String? {
        let path = path ?? "/usr/local/bin:/usr/bin:/bin"
        for directory in path.split(separator: ":") where directory.hasPrefix("/") {
            let candidate = directory + "/" + name
            var status = stat()
            if stat(candidate, &status) == 0, status.st_mode & S_IFMT == S_IFREG, access(candidate, X_OK) == 0 {
                return candidate
            }
        }
        return nil
    }
}
