import Logging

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
    static func start(program: String, build: String, folder: HostFolder, logger: Logger) async {
        if let systemctl = Executables.find("systemctl"),
            await Spawn.run([systemctl, "--user", "show-environment"]) == 0
        {
            if await startUnit(systemctl: systemctl, build: build, folder: folder, logger: logger) { return }
            logger.error("The systemd unit did not start; the daemon starts in the background.")
        }
        await startInBackground(program: program, logger: logger)
    }

    /// Starts the daemon in a session of its own, through a process between that ends at once: the daemon is
    /// nobody's child and has no terminal to take. It does not outlive the machine's restart.
    private static func startInBackground(program: String, logger: Logger) async {
        guard let pid = try? Spawn.start([program, "daemon", "--detach"]) else {
            logger.error("The daemon cannot be started.")
            return
        }
        let status = await Spawn.exit(of: pid)
        if status != 0 { logger.error("The daemon did not start in the background: \(status)") }
    }

    /// Writes the template unit when it differs, enables and starts this build's instance, and disables the
    /// instances of other builds, so only this build starts with the machine.
    ///
    /// - Returns: Whether systemd started the instance.
    private static func startUnit(systemctl: String, build: String, folder: HostFolder, logger: Logger) async -> Bool {
        guard let template = SystemdUnit.template(hostFolder: folder.path) else { return false }
        let units = unitFolder(home: folder.home)
        let file = units + "/" + SystemdUnit.templateName
        let written = try? HostFolder.readOwnFile(file)
        if written != Array(template.utf8) {
            do {
                try makeFolders(units)
                try HostFolder.replaceFile(file, with: Array(template.utf8))
            } catch {
                logger.error("The systemd unit cannot be written: \(error)")
                return false
            }
            guard await Spawn.run([systemctl, "--user", "daemon-reload"]) == 0 else { return false }
        }
        let instance = SystemdUnit.instance(build)
        guard await Spawn.run([systemctl, "--user", "enable", "--now", instance]) == 0 else { return false }
        for other in POSIX.names(in: units + "/default.target.wants")
        where SystemdUnit.isInstance(other) && other != instance {
            _ = await Spawn.run([systemctl, "--user", "disable", other])
        }
        await keepAfterLogout(logger: logger)
        return true
    }

    /// Asks logind to keep the user's systemd running after the user's last session ends: without it the
    /// daemon and its sessions stop at logout. Only the user's own request, which logind may refuse; then
    /// `check` reports `noLinger` and the Mac shows the command with sudo.
    private static func keepAfterLogout(logger: Logger) async {
        guard !Linger.isEnabled, let loginctl = Executables.find("loginctl") else { return }
        _ = await Spawn.run([loginctl, "--no-ask-password", "enable-linger"])
        if !Linger.isEnabled { logger.error("Lingering is off: the daemon and its sessions stop at logout.") }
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
        let path = getenv("PATH").map { String(cString: $0) } ?? "/usr/local/bin:/usr/bin:/bin"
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
