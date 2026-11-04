import DrakkarCore
import Foundation

/// Why a command did not reach an SSH host, in words for the agent and the person.
package enum SSHExecError: Error, Sendable, Hashable, CustomStringConvertible {
    case refused(ConnectionRefusal)
    case notSSH(String)
    /// Nobody has confirmed the host's fingerprint, and nothing connects to a host unconfirmed.
    case hostNotConfirmed(connection: String, host: String)
    case failed(String)

    package var description: String {
        switch self {
        case .refused(let refusal):
            refusal.description
        case .notSSH(let name):
            "\(name) isn't an SSH connection."
        case .hostNotConfirmed(let connection, let host):
            "\(connection): the fingerprint of \(host) isn't confirmed yet. Confirm it in Settings > Connections."
        case .failed(let reason):
            reason
        }
    }
}

/// A host's public key, as a user confirms it.
package struct SSHHostKey: Sendable, Hashable {
    /// The line `known_hosts` holds.
    package var line: String
    /// What the user compares, such as `SHA256:…`.
    package var fingerprint: String

    package init(line: String, fingerprint: String) {
        self.line = line
        self.fingerprint = fingerprint
    }
}

/// The file of host keys SSH connections trust: Drakkar's own, not the user's `~/.ssh/known_hosts`.
///
/// Connecting uses `StrictHostKeyChecking=yes`, so a host gets in here only after the user confirmed what it showed.
package struct SSHKnownHosts: Sendable {
    private static let scanTimeout = Duration.seconds(15)

    /// The file.
    package let file: URL
    private let processes: any ProcessRunner

    /// Takes the file in `folder`.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder.
    ///   - processes: Runs `ssh-keyscan` and `ssh-keygen`.
    package init(folder: AppSupportFolder, processes: any ProcessRunner) {
        file = AutomationPlaces(folder: folder).ssh.appending(path: "known_hosts", directoryHint: .notDirectory)
        self.processes = processes
    }

    /// The first word of a key's line for `server`.
    static func hostField(of server: SSHServer) -> String {
        server.port == 22 ? server.host : "[\(server.host)]:\(server.port)"
    }

    /// Returns whether the host has a confirmed key.
    package func isConfirmed(_ server: SSHServer) -> Bool {
        let field = Self.hostField(of: server)
        let data = try? Data(contentsOf: file)
        let lines = data?.lossyUTF8.split(separator: "\n") ?? []
        return lines.contains { line in
            line.split(separator: " ").first?.split(separator: ",").contains { $0 == field } == true
        }
    }

    /// Asks the host for its keys, for the user to confirm one.
    ///
    /// Nothing is trusted yet.
    ///
    /// - Parameter server: The host.
    /// - Returns: The keys it showed; none when it did not answer.
    package func scan(_ server: SSHServer) async -> [SSHHostKey] {
        var request = ProcessRequest(
            executable: "/usr/bin/ssh-keyscan",
            arguments: ["-p", "\(server.port)", server.host],
            timeout: Self.scanTimeout
        )
        request.inheritsEnvironment = false
        guard let result = try? await processes.run(request), result.succeeded else { return [] }
        var keys: [SSHHostKey] = []
        for line in result.stdoutText.split(separator: "\n") where !line.hasPrefix("#") {
            var fingerprint = ProcessRequest(
                executable: "/usr/bin/ssh-keygen",
                arguments: ["-lf", "-"],
                input: Data("\(line)\n".utf8),
                timeout: Self.scanTimeout
            )
            fingerprint.inheritsEnvironment = false
            guard let printed = try? await processes.run(fingerprint), printed.succeeded else { continue }
            let words = printed.stdoutText.split(separator: " ")
            guard words.count > 1 else { continue }
            keys.append(SSHHostKey(line: String(line), fingerprint: String(words[1])))
        }
        return keys
    }

    /// Trusts what the user saw.
    ///
    /// - Parameter keys: The keys ``scan(_:)`` gave and the user confirmed.
    /// - Throws: `PersistenceError.writeFailed`.
    package func confirm(_ keys: [SSHHostKey]) throws(PersistenceError) {
        let existing = (try? Data(contentsOf: file))?.lossyUTF8 ?? ""
        let lines = keys.map(\.line).filter { !existing.contains($0) }
        let text = existing + lines.map { "\($0)\n" }.joined()
        try JSONFile.write(Data(text.utf8), to: file, permissions: 0o600)
    }
}

/// Runs one command on an SSH connection's host, with a key the agent never sees.
package struct SSHConnectionRunner: Sendable {
    /// The time a command may take.
    package static let commandLimit = Duration.seconds(600)
    /// The most of a command's output an agent gets back, its end.
    private static let outputLimit = 1 << 20

    private let places: AutomationPlaces
    private let connections: ConnectionsConfig
    private let processes: any ProcessRunner
    private let knownHosts: SSHKnownHosts

    /// Creates the runner.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder.
    ///   - connections: The connections, whose Keychain refuses dialogs: nobody may be at the Mac.
    ///   - processes: Runs `ssh`.
    package init(folder: AppSupportFolder, connections: ConnectionsConfig, processes: any ProcessRunner) {
        places = AutomationPlaces(folder: folder)
        self.connections = connections
        self.processes = processes
        knownHosts = SSHKnownHosts(folder: folder, processes: processes)
    }

    /// The folder of the private keys of calls under way.
    static func keysFolder(in places: AutomationPlaces) -> URL {
        places.ssh.appending(path: "keys", directoryHint: .isDirectory)
    }

    /// Runs `command` on the host, with its key in a file of its own for this call.
    ///
    /// - Parameters:
    ///   - connection: The connection's name.
    ///   - command: The command, as one text for the remote shell.
    /// - Returns: What it printed and its status.
    /// - Throws: `SSHExecError`.
    package func exec(connection: String, command: String) async throws(SSHExecError) -> ProcessResult {
        let resolved: ResolvedConnection
        do throws(ConnectionRefusal) {
            resolved = try await connections.resolved(named: connection)
        } catch {
            throw .refused(error)
        }
        guard case .ssh(let server) = resolved.connection.kind else { throw .notSSH(connection) }
        guard knownHosts.isConfirmed(server) else {
            throw .hostNotConfirmed(connection: connection, host: server.host)
        }
        let keyFile = try writeKey(of: resolved, server: server)
        defer {
            if case .stored = server.key { try? FileManager.default.removeItem(at: keyFile) }
        }
        let request = Self.request(
            server: server,
            keyFile: keyFile,
            knownHosts: knownHosts.file,
            command: command
        )
        do {
            return try await processes.run(request)
        } catch ProcessError.timedOut {
            throw .failed("The command took longer than \(Self.commandLimit.components.seconds) seconds.")
        } catch {
            throw .failed("ssh could not run: \(error)")
        }
    }

    private func writeKey(of resolved: ResolvedConnection, server: SSHServer) throws(SSHExecError) -> URL {
        switch server.key {
        case .file(let path):
            return URL(filePath: (path as NSString).expandingTildeInPath, directoryHint: .notDirectory)
        case .stored:
            guard var key = resolved.sshPrivateKey else {
                throw .refused(
                    .secretMissing(connection: resolved.connection.name, secret: ConnectionSecrets.sshKeyName)
                )
            }
            if !key.hasSuffix("\n") { key += "\n" }
            let folder = Self.keysFolder(in: places)
            let file = folder.appending(path: UUID().uuidString, directoryHint: .notDirectory)
            do {
                try FileManager.default.createDirectory(
                    at: folder,
                    withIntermediateDirectories: true,
                    attributes: [.posixPermissions: 0o700]
                )
                try JSONFile.write(Data(key.utf8), to: file, permissions: 0o600)
            } catch {
                throw .failed("The key could not be written for this call.")
            }
            return file
        }
    }

    /// Returns the `ssh` command line: the user's config and agent stay out, so only this key and these hosts count.
    static func request(server: SSHServer, keyFile: URL, knownHosts: URL, command: String) -> ProcessRequest {
        // Quoted: `ssh` splits an option's value on spaces, and the data folder has one.
        let hosts = "\"\(knownHosts.path(percentEncoded: false))\""
        var request = ProcessRequest(
            executable: "/usr/bin/ssh",
            arguments: [
                "-F", "/dev/null",
                "-i", keyFile.path(percentEncoded: false),
                "-o", "IdentitiesOnly=yes",
                "-o", "IdentityAgent=none",
                "-o", "BatchMode=yes",
                "-o", "PasswordAuthentication=no",
                "-o", "StrictHostKeyChecking=yes",
                "-o", "UserKnownHostsFile=\(hosts)",
                "-o", "GlobalKnownHostsFile=/dev/null",
                "-o", "ConnectTimeout=15",
                "-p", "\(server.port)",
                "-l", server.user,
                "--", server.host, command,
            ],
            environment: ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()],
            timeout: commandLimit
        )
        request.inheritsEnvironment = false
        request.stopsProcessGroup = true
        return request
    }

    /// The text an agent gets from a command: its output, cut to the end when long, and its status when not 0.
    static func answer(to result: ProcessResult) -> MCPToolResult {
        var output = (result.stdout + result.stderr)
        if output.count > outputLimit { output = Data(output.suffix(outputLimit)) }
        let text = output.lossyUTF8
        guard result.succeeded else {
            return .error(text.isEmpty ? "Exit status \(result.status)." : "\(text)\nExit status \(result.status).")
        }
        return MCPToolResult(text: text)
    }

    /// Returns the MCP server of one connection, `Drakkar mcp:ssh <connection>`: one tool, `exec`.
    ///
    /// - Parameters:
    ///   - connection: The connection's name.
    ///   - serverVersion: Drakkar's version.
    /// - Returns: The responder to serve.
    package func responder(connection: String, serverVersion: String) -> MCPStdioResponder {
        let tool = MCPTool(
            name: "exec",
            description: "Run a command on \(connection) over SSH and get what it prints.",
            inputSchema: [
                "type": "object",
                "properties": ["command": ["type": "string", "description": "The command for the remote shell."]],
                "required": ["command"],
            ]
        )
        return MCPStdioResponder(
            knownTools: [tool.name],
            serverVersion: serverVersion,
            tools: { [tool] },
            instructions: { nil },
            call: { _, arguments in
                guard let command = arguments["command"]?.stringValue, !command.isEmpty else {
                    return .error("command is required.")
                }
                do throws(SSHExecError) {
                    return Self.answer(to: try await exec(connection: connection, command: command))
                } catch {
                    return .error(error.description)
                }
            }
        )
    }
}

/// The `ssh` a script finds first in its PATH: `ssh <connection> <command>` through Drakkar, which keeps the key.
enum SSHScriptWrapper {
    /// The variable that carries the folder to put first in a script's PATH until it starts.
    static let pathPrefixVariable = "DRAKKAR_SSH_BIN"

    /// Writes the wrapper for the connections a script may reach.
    ///
    /// - Parameters:
    ///   - folder: The folder of the wrapper.
    ///   - connections: Their names, which can't hold anything a shell would read.
    ///   - program: The path of Drakkar's binary.
    ///   - supportFolder: The data folder the subcommand works on.
    /// - Throws: `PersistenceError.writeFailed`.
    static func write(
        in folder: URL,
        connections: [String],
        program: String,
        supportFolder: AppSupportFolder
    ) throws(PersistenceError) {
        let names = connections.map(ShellQuote.word)
        let script = """
            #!/bin/sh
            case "$1" in
              \(names.joined(separator: "|"))) ;;
              *) echo "ssh: use a connection of this automation: \(connections.joined(separator: " "))" >&2; exit 64 ;;
            esac
            name=$1
            shift
            \(DrakkarEnvironment.supportFolder)=\(ShellQuote.word(FilePaths.plainPath(of: supportFolder.url))) \
            exec \(ShellQuote.word(program)) \(ConnectionCommand.ssh) "$name" --exec "$*"

            """
        try JSONFile.write(
            Data(script.utf8),
            to: folder.appending(path: "ssh", directoryHint: .notDirectory),
            permissions: 0o700
        )
    }
}
