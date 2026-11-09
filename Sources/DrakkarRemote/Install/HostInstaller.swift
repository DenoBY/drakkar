import Foundation

/// Puts this Mac's build of the host on a machine; `RemoteHostClient` calls it when the machine has none.
package protocol HostInstalling: Sendable {
    /// Installs this build's `drakkar-host` on the machine, unless the same binary is there already.
    ///
    /// - Throws: `HostInstallFailure` when it cannot.
    func install() async throws(HostInstallFailure)
}

/// Installs and updates `drakkar-host` on a server over ssh: from the binaries the app carries into
/// `~/.drakkar-host/bin/<build>/drakkar-host`.
///
/// - The binary goes in gzip over a channel of the machine's control connection, into a folder of its own in
///   `~/.drakkar-host/incoming/`; the server checks its SHA-256 and that it runs and reports this build, and only
///   then renames it into the build's folder. A copy cut off or damaged on the way never takes that name, and its
///   folder goes with the command or with a later install.
/// - Installing does not start anything: the next connect runs the proxy of this build, which starts a daemon of
///   it, and that daemon takes over from the one of the old build by handover; the old version's folder goes once
///   nothing runs from it (the daemon's cleanup).
package actor HostInstaller: HostInstalling {
    private let shell: any RemoteShell
    private let binaries: HostBinaries
    /// What went to a server of each CPU: decompressed and digested once for all of them.
    private var payloads: [String: HostPayload] = [:]

    /// Room left beside the binary, for the host's logs and state.
    static let headroomBytes: UInt64 = 32 << 20
    /// How long the check may take: it reads a few files and runs `df`, which a dead network mount can hang.
    static let checkLimit: Duration = .seconds(30)

    /// Creates the installer of one machine.
    ///
    /// - Parameters:
    ///   - shell: The machine's ssh, signed in.
    ///   - binaries: The binaries the app carries.
    package init(shell: any RemoteShell, binaries: HostBinaries) {
        self.shell = shell
        self.binaries = binaries
    }

    /// Looks at what the machine has and lacks.
    ///
    /// - Returns: The facts and problems, for the setup.
    /// - Throws: `HostInstallFailure.ssh` when the machine cannot be reached; `.invalidBuild` for a build that
    ///   cannot name a folder; `.failed` when the check did not run there.
    package func check() async throws(HostInstallFailure) -> ServerCheck {
        // The build names the folders the scripts make on the server.
        guard HostBuildName.isValid(binaries.build) else { throw .invalidBuild(binaries.build) }
        let run: RemoteRun
        do {
            run = try await shell.run(ServerCheck.command(build: binaries.build), input: [], limit: Self.checkLimit)
        } catch {
            throw .ssh(error)
        }
        guard let check = ServerCheck(parsing: run.output) else { throw .failed(Self.lastLines(run.errors)) }
        return check
    }

    package func install() async throws(HostInstallFailure) {
        let check = try await check()
        if let failure = Self.blockingFailure(of: check) { throw failure }
        guard let architecture = HostBinaries.architecture(of: check.architecture) else {
            throw .unsupportedSystem(os: check.os, architecture: check.architecture)
        }
        let payload = try await payload(for: architecture)
        if check.installedDigest == payload.sha256 { return }
        let needed = payload.size + Self.headroomBytes
        if let free = check.diskFreeBytes, free < needed { throw .notEnoughSpace(free: free, needed: needed) }
        let run: RemoteRun
        do {
            run = try await shell.run(
                Self.installCommand(build: binaries.build, digest: payload.sha256),
                input: payload.compressed,
                limit: nil
            )
        } catch {
            throw .ssh(error)
        }
        try Self.outcome(of: run, needed: needed)
    }

    private func payload(for architecture: String) async throws(HostInstallFailure) -> HostPayload {
        if let payload = payloads[architecture] { return payload }
        let payload = try await Self.prepare(binaries, for: architecture)
        // Another install may have prepared it meanwhile: the same bytes.
        payloads[architecture] = payload
        return payload
    }

    /// Reads, unpacks, digests and compresses the binary off the actor: a second of work for 22 MB.
    @concurrent
    private static func prepare(_ binaries: HostBinaries, for architecture: String) async throws(HostInstallFailure)
        -> HostPayload
    {
        try binaries.payload(for: architecture)
    }

    /// The first of the check's problems that stops the install, as the failure it is.
    static func blockingFailure(of check: ServerCheck) -> HostInstallFailure? {
        let problems = check.problems
        if problems.contains(.unsupportedSystem) {
            return .unsupportedSystem(os: check.os, architecture: check.architecture)
        }
        if problems.contains(.noHome) { return .noHome }
        if problems.contains(.hostFolderUnwritable) { return .hostFolderUnwritable(check.hostFolder) }
        if problems.contains(.noInstallTools) {
            return .missingTools(["gzip", "sha256sum"].filter { check.tools[$0] == nil })
        }
        return nil
    }

    // MARK: - On the server

    /// The command that installs the binary it reads on stdin, in gzip.
    ///
    /// - Parameters:
    ///   - build: The build, its folder's name.
    ///   - digest: The binary's SHA-256.
    /// - Returns: The command.
    static func installCommand(build: String, digest: String) -> RemoteCommand {
        RemoteCommand([
            "/bin/sh", "-c", RemoteCommand.oneLine(installScript), "sh", build, digest, "\"build\":\"\(build)\"",
        ])
    }

    static let doneLine = "drakkar-install done"
    static let failedPrefix = "drakkar-install failed "
    static let reportedPrefix = "drakkar-install reported "

    // The user's login shell runs the line, fish and csh too: no backslash, which fish reads inside single quotes,
    // and a whole statement on each line (`RemoteCommand.oneLine`). `incoming/` holds each upload until it checks out; one older than a day was cut off with its connection.
    static let installScript = """
        b=$1 want=$2 needle=$3
        root=$HOME/.drakkar-host
        t=
        fail() { echo "\(failedPrefix)$1 $(df -Pk "$root" 2>/dev/null | awk 'NR==2 {print $4}')"; exit 3; }
        clean() { [ -z "$t" ] || rm -rf "$t"; }
        trap clean EXIT
        trap 'exit 4' HUP INT TERM PIPE
        mkdir -p "$root/bin" "$root/incoming" && chmod 700 "$root" || fail folder
        find "$root/incoming" -mindepth 1 -maxdepth 1 -mmin +1440 -exec rm -rf {} ";" 2>/dev/null
        t=$(mktemp -d "$root/incoming/$b.XXXXXX") || fail folder
        gzip -dc >"$t/drakkar-host" || fail write
        set -- $(sha256sum "$t/drakkar-host")
        [ "${1:-}" = "$want" ] || fail checksum
        chmod 755 "$t/drakkar-host" || fail folder
        v=$("$t/drakkar-host" version) || fail run
        case $v in *"$needle"*) ;; *) echo "\(reportedPrefix)$v"; fail build ;; esac
        mkdir -p "$root/bin/$b" && chmod 700 "$root/bin/$b" || fail folder
        mv -f "$t/drakkar-host" "$root/bin/$b/drakkar-host" || fail move
        echo "\(doneLine)"
        """

    /// Reads how the install command ended.
    ///
    /// - Parameters:
    ///   - run: The command's run.
    ///   - needed: The bytes the binary takes with its headroom.
    /// - Throws: The failure it tells.
    static func outcome(of run: RemoteRun, needed: UInt64) throws(HostInstallFailure) {
        let lines = run.output.split(whereSeparator: \.isNewline)
        if lines.contains(where: { $0 == doneLine }) { return }
        guard let failed = lines.last(where: { $0.hasPrefix(failedPrefix) }) else {
            throw .failed(lastLines(run.errors))
        }
        let words = failed.dropFirst(failedPrefix.count).split(separator: " ")
        let free = words.dropFirst().first.flatMap { UInt64($0) }.map { $0 * 1024 }
        switch words.first {
        case "write":
            // gzip stops alike on a full disk and on a cut-off copy: the free space tells them apart.
            if let free, free < needed { throw .notEnoughSpace(free: free, needed: needed) }
            throw .damagedOnTheWay
        case "checksum":
            throw .damagedOnTheWay
        case "run":
            throw .doesNotRun(lastLines(run.errors))
        case "build":
            let reported = lines.last { $0.hasPrefix(reportedPrefix) }.map {
                String($0.dropFirst(reportedPrefix.count))
            }
            throw .wrongBuild(reported.flatMap(Self.build(fromVersion:)) ?? reported ?? "")
        case "folder", "move":
            if let free, free < needed { throw .notEnoughSpace(free: free, needed: needed) }
            throw .failed(lastLines(run.errors))
        default:
            throw .failed(lastLines(run.errors))
        }
    }

    /// The build in what `drakkar-host version` printed.
    private static func build(fromVersion line: String) -> String? {
        struct Version: Decodable { var build: String }
        return (try? JSONDecoder().decode(Version.self, from: Data(line.utf8)))?.build
    }

    private static func lastLines(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).suffix(3).joined(separator: "\n")
    }
}
