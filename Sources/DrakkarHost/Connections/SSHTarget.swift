import DrakkarModel

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// An SSH connection's host as a server reaches it: with the key at the path the server has for it, and only the host
/// keys the user confirmed on the Mac.
struct SSHTarget: Sendable, Hashable {
    var host: String
    var port: Int
    var user: String
    /// The path of the key on this server, `~/` its home; `nil` when it has none.
    var keyPath: String?
    /// This server's name as the Mac shows it.
    var machine: String?
    /// The lines of `known_hosts` the user confirmed on the Mac.
    var knownHosts: [String]

    /// How long the host has to answer before `ssh` gives up.
    static let answerSeconds = 15

    /// The `ssh` that runs `command` on the host: the user's config and agent stay out, so only this key and these
    /// hosts count, and nothing asks, as no one is there to answer.
    ///
    /// - Parameters:
    ///   - key: The key's file, its path whole.
    ///   - knownHosts: The file of the confirmed host keys.
    ///   - command: The command for the remote shell.
    ///   - timeout: The time it may take.
    /// - Returns: The process to run.
    func request(key: String, knownHosts: String, command: String, timeout: Duration) -> ProcessRequest {
        var request = ProcessRequest(
            executable: "/usr/bin/env",
            arguments: [
                "ssh", "-F", "/dev/null", "-i", key,
                "-o", "IdentitiesOnly=yes",
                "-o", "IdentityAgent=none",
                "-o", "BatchMode=yes",
                "-o", "PasswordAuthentication=no",
                "-o", "StrictHostKeyChecking=yes",
                // Quoted: `ssh` splits an option's value on spaces.
                "-o", "UserKnownHostsFile=\"\(knownHosts)\"",
                "-o", "GlobalKnownHostsFile=/dev/null",
                "-o", "ConnectTimeout=\(Self.answerSeconds)",
            ]
                + SSHExecTool.keepAliveOptions
                + [
                    "-p", "\(port)",
                    "-l", user,
                    "--", host, command,
                ],
            environment: [
                "PATH": "/usr/local/bin:/usr/bin:/bin",
                "HOME": ProcessInfo.processInfo.environment["HOME"] ?? "/",
            ],
            timeout: timeout
        )
        request.inheritsEnvironment = false
        request.stopsProcessGroup = true
        return request
    }

    /// Writes the `ssh` a script finds first in its PATH: `ssh <connection> <command>` through `drakkar-host`, which
    /// keeps the key.
    ///
    /// - Parameters:
    ///   - names: The connections a script may reach; their names hold nothing a shell would read.
    ///   - program: The path of `drakkar-host`.
    ///   - folder: The folder of the command.
    /// - Throws: When it can't be written.
    static func writeScriptCommand(for names: [String], program: String, in folder: URL) throws {
        let script = """
            #!/bin/sh
            case "$1" in
              \(names.map(ShellQuote.word).joined(separator: "|"))) ;;
              *) echo "ssh: use a connection of this automation: \(names.joined(separator: " "))" >&2; exit 64 ;;
            esac
            name=$1
            shift
            exec \(ShellQuote.word(program)) \(ServerAutomationConnections.sshCommand) "$name" --exec "$*"

            """
        try FileManager.default.createDirectory(
            at: folder,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try StoredFile.write(
            Data(script.utf8),
            to: folder.appending(path: "ssh", directoryHint: .notDirectory),
            mode: 0o700
        )
    }
}
