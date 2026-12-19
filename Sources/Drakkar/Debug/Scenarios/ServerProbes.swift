#if DEBUG
import DrakkarCore
import DrakkarModel
import DrakkarRemote
import DrakkarServices
import Foundation

/// The Linux server `Scripts/scenarios.sh` starts for a scenario that needs one (`Scripts/scenario_server.sh`): a
/// container of its own, whose ssh config the app reads instead of `~/.ssh/config` (`DRAKKAR_SSH_CONFIG`).
///
/// The scenario looks at the server over an ssh of its own, with that config and a known_hosts file of its own: the
/// host key the app trusts stays the app's to trust.
struct ScenarioServer {
    /// The config, the key pair the server knows, the server's host key and the known_hosts the app's ssh writes.
    let folder: URL
    /// The config's `Host`: the name Connect a server offers, and the machine's.
    let name: String
    /// The config's `Port`: the one of the container's sshd, never 22.
    let port: Int
    private let config: URL

    /// The server of this run, from `DRAKKAR_SSH_CONFIG`.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when the run has no server.
    static func ofThisRun(
        environment: [String: String] = ProcessInfo.processInfo.environment
    ) throws(ScenarioCheckFailure) -> ScenarioServer {
        guard let path = environment["DRAKKAR_SSH_CONFIG"], !path.isEmpty,
            let text = try? String(contentsOfFile: path, encoding: .utf8)
        else {
            throw ScenarioCheckFailure(
                expected: "the server's ssh config in DRAKKAR_SSH_CONFIG",
                actual: "none: Scripts/scenarios.sh starts the server of a scenario that needs one"
            )
        }
        guard let name = SSHConfigHosts.names(in: text).first else {
            throw ScenarioCheckFailure(expected: "a Host in \(path)", actual: "none")
        }
        guard let port = port(in: text) else {
            throw ScenarioCheckFailure(expected: "a Port in \(path)", actual: "none")
        }
        let config = URL(filePath: path)
        return ScenarioServer(folder: config.deletingLastPathComponent(), name: name, port: port, config: config)
    }

    /// The `Port` of the config `Scripts/scenario_server.sh` writes: one `Port <number>` line.
    private static func port(in config: String) -> Int? {
        for line in config.split(whereSeparator: \.isNewline) {
            let words = line.split(separator: " ")
            if words.count == 2, words[0] == "Port" { return Int(words[1]) }
        }
        return nil
    }

    /// Runs `command` on the server as its user, through its login shell.
    ///
    /// - Returns: What it printed, without the last line break.
    /// - Throws: ``ScenarioCheckFailure`` when ssh or the command fails.
    func run(_ command: String) async throws -> String {
        // One token of the config's language: quoted, its `%` kept literal.
        let probeHosts =
            "\"" + folder.appending(path: "probe_known_hosts").path(percentEncoded: false).replacing("%", with: "%%")
            + "\""
        let result = try await SystemProcessRunner().run(
            ProcessRequest(
                executable: "/usr/bin/ssh",
                arguments: [
                    "-F", config.path(percentEncoded: false),
                    "-o", "BatchMode=yes",
                    "-o", "UserKnownHostsFile=\(probeHosts)",
                    "-o", "StrictHostKeyChecking=accept-new",
                    "-o", "ControlMaster=no", "-o", "ControlPath=none",
                    "--", name, command,
                ],
                timeout: .seconds(20)
            )
        )
        let output = String(bytes: result.stdout, encoding: .utf8) ?? ""
        guard result.status == 0 else {
            let errors = String(bytes: result.stderr, encoding: .utf8) ?? ""
            throw ScenarioCheckFailure(
                expected: "`\(command)` on \(name)",
                actual: "exit \(result.status): \(errors.trimmingCharacters(in: .whitespacesAndNewlines))"
            )
        }
        return output.hasSuffix("\n") ? String(output.dropLast()) : output
    }

    /// The fingerprint of the server's host key as ssh shows it, `SHA256:…`.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when the key the script kept does not read.
    func hostKeyFingerprint() async throws -> String {
        let key = folder.appending(path: "host_key.pub").path(percentEncoded: false)
        let result = try await SystemProcessRunner().run(
            ProcessRequest(executable: "/usr/bin/ssh-keygen", arguments: ["-l", "-f", key], timeout: .seconds(10))
        )
        // `256 SHA256:… root@host (ED25519)`.
        let words = (String(bytes: result.stdout, encoding: .utf8) ?? "").split(separator: " ")
        guard result.status == 0, words.count > 1, words[1].hasPrefix("SHA256:") else {
            throw ScenarioCheckFailure(expected: "the fingerprint of \(key)", actual: "exit \(result.status)")
        }
        return String(words[1])
    }

    /// Takes the server offline for the app: its key is refused from now on and its connections end.
    ///
    /// The app's reconnect fails and the machine waits for Reconnect; its sessions and `drakkar-host` go on.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when Docker does not run the command.
    func goOffline() async throws {
        // `sshd[-:]` matches the connections' processes, not the listener nor this shell's own command line.
        try await asRoot(
            "mv /home/drakkar/.ssh/authorized_keys /home/drakkar/.ssh/authorized_keys.off"
                + " && pkill -f 'sshd[-:].*drakkar'; true"
        )
    }

    /// Lets the app's key in again; the app connects on Reconnect.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when Docker does not run the command.
    func comeBack() async throws {
        try await asRoot("mv /home/drakkar/.ssh/authorized_keys.off /home/drakkar/.ssh/authorized_keys")
    }

    /// Ends `drakkar-host` and all it runs, as a restart of the machine does: the app connects again and starts a new
    /// one, which knows none of the sessions.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when Docker does not run the command.
    func restartHost() async throws {
        // The bracket keeps the pattern from matching this shell's own command line.
        try await asRoot("pkill -9 -f '[d]rakkar-host'; true")
    }

    /// Has the server come back reinstalled, with Drakkar installed there again by another build.
    ///
    /// Its host folder goes with this build's binary, a new host id stays in its state, then its host ends. The app's
    /// reconnect finds no host of its build and reads the folder before it sends one.
    ///
    /// - Returns: The new host id.
    /// - Throws: ``ScenarioCheckFailure`` when Docker or ssh does not run the commands.
    func reinstallHost() async throws -> String {
        let id = UUID().uuidString.lowercased()
        // Apart from the kill: a command line that names the folder would match its pattern and end itself.
        try await asRoot("rm -rf /home/drakkar/.drakkar-host")
        // As the host keeps it, its own file: the id, then the machine it was made on.
        _ = try await run(
            "umask 077 && mkdir -p ~/.drakkar-host/state && m=$(cat /etc/machine-id 2>/dev/null);"
                + " [ -n \"$m\" ] || m=$(cat /var/lib/dbus/machine-id 2>/dev/null);"
                + " printf '%s\\n%s\\n' \(id) \"$m\" >~/.drakkar-host/state/host-id"
        )
        try await restartHost()
        return id
    }

    /// Installs Alpine's `packages` on the server, as its admin does with apk.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when Docker or apk fails.
    func addPackages(_ packages: [String]) async throws {
        try await asRoot("apk add --no-cache --quiet " + packages.joined(separator: " "), timeout: .seconds(240))
    }

    /// Makes `shell` the login shell of the server's user, as its admin does with `chsh`: the one its terminals run.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when Docker or the change fails.
    func useLoginShell(_ shell: String) async throws {
        try await asRoot("sed -i 's#^\\(drakkar:.*:\\)[^:]*$#\\1\(shell)#' /etc/passwd")
    }

    /// Runs `command` as root in the server's container, past its ssh (`docker exec`).
    private func asRoot(_ command: String, timeout: Duration = .seconds(20)) async throws {
        let container = try String(contentsOf: folder.appending(path: "container"), encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let docker = Self.dockerPaths.first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let docker, !container.isEmpty else {
            throw ScenarioCheckFailure(expected: "docker and the server's container", actual: "none")
        }
        let result = try await SystemProcessRunner().run(
            ProcessRequest(
                executable: docker,
                arguments: ["exec", container, "sh", "-c", command],
                timeout: timeout
            )
        )
        guard result.status == 0 else {
            let errors = String(bytes: result.stderr, encoding: .utf8) ?? ""
            throw ScenarioCheckFailure(
                expected: "`\(command)` in the server's container",
                actual: "exit \(result.status): \(errors.trimmingCharacters(in: .whitespacesAndNewlines))"
            )
        }
    }

    /// Where Docker's command line is, as `Scripts/scenario_server.sh` finds it: the app's own PATH is short.
    private static let dockerPaths = [
        "/usr/local/bin/docker", "/opt/homebrew/bin/docker", "/Applications/Docker.app/Contents/Resources/bin/docker",
    ]

    /// Whether the app's ssh trusted the server's host key: its known_hosts holds it.
    var hostKeyTrusted: Bool {
        let file = folder.appending(path: "known_hosts")
        return ((try? String(contentsOf: file, encoding: .utf8)) ?? "").contains("ssh-ed25519")
    }
}

/// The machine list as this Mac keeps it, `machines.json` in the data folder, read as the next launch reads it.
enum SavedMachines {
    /// The list in the scenario's data folder; an empty one while there is no file.
    ///
    /// - Throws: ``ScenarioCheckFailure`` when the file does not read.
    static func read(in root: ScenarioRoot) throws(ScenarioCheckFailure) -> MachineList {
        let file = root.url.appending(path: "support/machines.json")
        guard FileManager.default.fileExists(atPath: file.path(percentEncoded: false)) else {
            return MachineList(client: "", servers: [])
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        do {
            return try decoder.decode(MachineList.self, from: try Data(contentsOf: file))
        } catch {
            throw ScenarioCheckFailure(expected: "machines.json that reads", actual: ErrorText.of(error))
        }
    }
}
#endif
