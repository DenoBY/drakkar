import DrakkarModel
import DrakkarProtocol

/// What a server has and lacks for Drakkar, found by shell commands before `drakkar-host` is there: the setup's
/// first look at a machine.
///
/// The server prints facts only; nothing it prints is run or opened on the Mac.
package struct ServerCheck: Sendable, Hashable {
    /// What a server lacks.
    package enum Problem: String, Sendable, Hashable, CaseIterable {
        /// Not Linux, or a CPU the app carries no host for.
        case unsupportedSystem
        /// No home folder, or `HOME` is not one.
        case noHome
        /// `~/.drakkar-host` cannot be created or written.
        case hostFolderUnwritable
        /// No `gzip` or `sha256sum`, which the install runs.
        case noInstallTools
        /// Less free space in the home than Claude Code, the host and a project take.
        case notEnoughDisk
        /// No `ssh` client: git cannot reach a repository by ssh. Alpine has none by default.
        case noSSH
        /// No `git`.
        case noGit
        /// Less memory than Claude Code needs.
        case tooLittleMemory
        /// systemd runs the system but stops the user's daemon and sessions at logout: lingering is off, and
        /// turning it on needs `sudo loginctl enable-linger <user>`.
        case noLinger
        case noRootCertificates

        /// Whether the host cannot be installed until it is fixed.
        package var blocksInstall: Bool {
            switch self {
            case .unsupportedSystem, .noHome, .hostFolderUnwritable, .noInstallTools: true
            case .notEnoughDisk, .noSSH, .noGit, .tooLittleMemory, .noLinger, .noRootCertificates: false
            }
        }
    }

    /// The C library the system's programs use, for the commands that install what is missing; the host itself
    /// is static and runs with either.
    package enum CLibrary: String, Sendable, Hashable {
        case glibc
        case musl
    }

    /// The free space Claude Code, the host and a project need.
    package static let minimumDiskBytes: UInt64 = 1 << 30
    /// The memory Claude Code needs.
    package static let minimumMemoryBytes: UInt64 = 4 << 30
    /// The programs looked up on the server's `PATH`.
    package static let tools = ["bash", "bwrap", "curl", "git", "gzip", "rg", "sha256sum", "socat", "ssh"]

    /// `uname -s`, such as `Linux`.
    package var os = ""
    /// `uname -m`, such as `aarch64`.
    package var architecture = ""
    /// `uname -r`.
    package var kernel = ""
    /// The distribution's own name, `PRETTY_NAME` of `/etc/os-release`, such as `Ubuntu 24.04.1 LTS`; empty without
    /// one.
    package var systemName = ""
    /// The user signed in, `id -un`, such as `deploy`.
    package var user = ""
    package var cLibrary: CLibrary?
    /// `HOME` on the server; empty without one.
    package var home = ""
    /// Whether `HOME` is a folder.
    package var homeExists = false
    /// `~/.drakkar-host` as a path on the server.
    package var hostFolder = ""
    package var hostFolderWritable = false
    /// Bytes free to the user where the host folder is.
    package var diskFreeBytes: UInt64?
    package var memoryBytes: UInt64?
    /// Whether systemd runs the system, so a user unit can keep the daemon.
    package var systemd = false
    /// Whether logind keeps the user's systemd after logout.
    package var linger = false
    package var rootCertificates: Bool?
    /// Each program of ``tools`` found, with its path.
    package var tools: [String: String] = [:]
    /// The system's settings about user namespaces, as `/proc/sys` holds them.
    package var userNamespaceSettings = SandboxCheck.Settings()
    /// Whether `bwrap` started with the namespaces of Claude Code's sandbox; `nil` without `bwrap`.
    package var bwrapRuns: Bool?
    /// The builds of the host in `bin/`.
    package var installedBuilds: [String] = []
    package var runningBuilds: [String] = []
    /// SHA-256 of this build's binary when it is there.
    package var installedDigest: String?
    /// SHA-256 of Ghostty's terminfo the install put in the host's folder, when it is there.
    package var installedTerminfoDigest: String?

    /// What the server lacks, in the order of ``Problem``.
    package var problems: [Problem] {
        var problems: [Problem] = []
        if os != "Linux" || HostBinaries.architecture(of: architecture) == nil { problems.append(.unsupportedSystem) }
        if home.isEmpty || !homeExists { problems.append(.noHome) }
        if !hostFolderWritable { problems.append(.hostFolderUnwritable) }
        if tools["gzip"] == nil || tools["sha256sum"] == nil { problems.append(.noInstallTools) }
        if let diskFreeBytes, diskFreeBytes < Self.minimumDiskBytes { problems.append(.notEnoughDisk) }
        if tools["ssh"] == nil { problems.append(.noSSH) }
        if tools["git"] == nil { problems.append(.noGit) }
        if let memoryBytes, memoryBytes < Self.minimumMemoryBytes { problems.append(.tooLittleMemory) }
        if systemd, !linger { problems.append(.noLinger) }
        if rootCertificates == false { problems.append(.noRootCertificates) }
        return problems
    }

    func newerServer(than build: String) -> NewerServer? {
        NewerServer(among: runningBuilds.isEmpty ? installedBuilds : runningBuilds, than: build)
    }

    /// Whether automations whose agent runs commands can run there: Claude Code's sandbox.
    package var sandbox: SandboxCheck {
        SandboxCheck(
            bwrap: tools["bwrap"] != nil,
            socat: tools["socat"] != nil,
            bwrapRan: tools["bwrap"] == nil ? nil : bwrapRuns,
            settings: userNamespaceSettings
        )
    }

    package init() {}

    // MARK: - On the server

    /// The first line of the facts: what the user's shell startup files print comes before it.
    static let marker = "drakkar-check 1"

    /// The command that prints the facts, `key=value` lines after ``marker``.
    ///
    /// - Parameter build: This Mac's build, whose binary's digest the facts include.
    /// - Returns: The command.
    static func command(build: String) -> RemoteCommand {
        RemoteCommand(["/bin/sh", "-c", RemoteCommand.oneLine(script), "sh", build])
    }

    // The user's login shell runs the line, fish and csh too: no backslash, which fish reads inside single quotes,
    // and a whole statement on each line (`RemoteCommand.oneLine`). `/proc/<pid>/cmdline` parts arguments with zeros a
    // shell's variable drops: `drakkar-host daemon` reads as `drakkar-hostdaemon`.
    static let script = """
        b=$1
        root=$HOME/.drakkar-host
        echo "\(marker)"
        echo "os=$(uname -s)"
        echo "arch=$(uname -m)"
        echo "kernel=$(uname -r)"
        [ -r /etc/os-release ] && echo "system=$(. /etc/os-release 2>/dev/null; echo "$PRETTY_NAME")"
        echo "user=$(id -un)"
        if ls /lib/ld-musl-* >/dev/null 2>&1; then echo libc=musl
        elif getconf GNU_LIBC_VERSION >/dev/null 2>&1; then echo libc=glibc; fi
        echo "home=$HOME"
        [ -n "$HOME" ] && [ -d "$HOME" ] && echo home-exists=1
        echo "folder=$root"
        [ -n "$HOME" ] && mkdir -p "$root" 2>/dev/null && chmod 700 "$root" && [ -w "$root" ] && echo writable=1
        d=$root; [ -d "$d" ] || d=$HOME; [ -d "$d" ] || d=/
        echo "free=$(df -Pk "$d" 2>/dev/null | awk 'NR==2 {print $4}')"
        echo "memory=$(awk '/^MemTotal:/ {print $2}' /proc/meminfo 2>/dev/null)"
        [ -d /run/systemd/system ] && echo systemd=1
        [ -e "/var/lib/systemd/linger/$(id -un)" ] && echo linger=1
        c=0; for f in "$\(RootCertificateFiles.variable)" \(RootCertificateFiles.known.joined(separator: " ")); do [ -f "$f" ] && [ -s "$f" ] && [ -r "$f" ] && c=1; done; echo "certificates=$c"
        for t in \(tools.joined(separator: " ")); do p=$(command -v "$t" 2>/dev/null) && echo "tool=$t:$p"; done
        for s in \(SandboxCheck.Settings.files.joined(separator: " ")); do v=$(cat "/proc/sys/$s" 2>/dev/null) && echo "sysctl=$s:$v"; done
        if command -v bwrap >/dev/null 2>&1; then if bwrap \(SandboxCheck.probeArguments.joined(separator: " ")) >/dev/null 2>&1 </dev/null; then echo bwrap-runs=1; else echo bwrap-runs=0; fi; fi
        for v in "$root"/bin/*/drakkar-host; do [ -f "$v" ] && echo "build=$(basename "$(dirname "$v")")"; done
        for p in /proc/[0-9]*; do [ -O "$p" ] || continue; v=$(readlink "$p/exe"); case $v in */.drakkar-host/bin/*) case $(tr -d "[:cntrl:]" <"$p/cmdline") in */drakkar-hostdaemon*) v=${v##*/.drakkar-host/bin/}; echo "running=${v%%/*}" ;; esac ;; esac; done 2>/dev/null
        f=$root/bin/$b/drakkar-host
        [ -f "$f" ] && echo "digest=$(sha256sum "$f" 2>/dev/null | cut -d " " -f 1)"
        f=$root/\(HostInstaller.terminfoPath)
        [ -f "$f" ] && echo "terminfo=$(sha256sum "$f" 2>/dev/null | cut -d " " -f 1)"
        exit 0
        """

    /// Reads the facts the command printed.
    ///
    /// Without the marker, as when the command did not run, there is no check.
    ///
    /// - Parameter output: Its stdout.
    init?(parsing output: String) {
        let lines = output.split(whereSeparator: \.isNewline)
        guard let start = lines.lastIndex(where: { $0 == Self.marker }) else { return nil }
        for line in lines[lines.index(after: start)...] {
            guard let equals = line.firstIndex(of: "=") else { continue }
            let value = String(line[line.index(after: equals)...])
            read(key: line[..<equals], value: value)
        }
    }

    /// The facts the server prints as they are.
    private static var texts: [Substring: WritableKeyPath<ServerCheck, String>] {
        [
            "os": \.os, "arch": \.architecture, "kernel": \.kernel, "system": \.systemName, "user": \.user,
            "home": \.home, "folder": \.hostFolder,
        ]
    }

    private mutating func read(key: Substring, value: String) {
        if let text = Self.texts[key] {
            self[keyPath: text] = value
            return
        }
        switch key {
        case "libc": cLibrary = CLibrary(rawValue: value)
        // In KiB, as `df -k` and `/proc/meminfo` print them.
        case "free": diskFreeBytes = UInt64(value).map { $0 * 1024 }
        case "memory": memoryBytes = UInt64(value).map { $0 * 1024 }
        default: readFlagOrList(key: key, value: value)
        }
    }

    private mutating func readFlagOrList(key: Substring, value: String) {
        switch key {
        case "home-exists": homeExists = value == "1"
        case "writable": hostFolderWritable = value == "1"
        case "systemd": systemd = value == "1"
        case "linger": linger = value == "1"
        case "certificates": rootCertificates = value == "1"
        case "tool":
            guard let colon = value.firstIndex(of: ":") else { return }
            tools[String(value[..<colon])] = String(value[value.index(after: colon)...])
        default: readHost(key: key, value: value)
        }
    }

    private mutating func readHost(key: Substring, value: String) {
        switch key {
        case "build": installedBuilds.append(value)
        case "running": runningBuilds.append(value)
        case "digest": installedDigest = value.isEmpty ? nil : value
        case "terminfo": installedTerminfoDigest = value.isEmpty ? nil : value
        default: readSandbox(key: key, value: value)
        }
    }

    /// Reads a fact about Claude Code's sandbox: a setting of `/proc/sys` or the try of `bwrap`.
    private mutating func readSandbox(key: Substring, value: String) {
        switch key {
        case "sysctl":
            guard let colon = value.firstIndex(of: ":") else { return }
            userNamespaceSettings.set(value[..<colon], to: String(value[value.index(after: colon)...]))
        case "bwrap-runs": bwrapRuns = value == "1"
        default: break
        }
    }
}
