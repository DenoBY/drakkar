import DrakkarCore
import DrakkarLocalFiles
import DrakkarModel
import Foundation

/// Why a command did not reach an SSH host, in words for the agent and the person.
package enum SSHExecError: LocalCopyFailure, Sendable, Hashable, CustomStringConvertible {
    case refused(ConnectionRefusal)
    case notSSH(String)
    /// Nobody has confirmed the host's fingerprint, and nothing connects to a host unconfirmed.
    case hostNotConfirmed(connection: String, host: String)
    /// The command ran past the time it had and was stopped.
    case timedOut(Duration)
    /// The call was stopped before the command ended, as when its caller went away.
    case cancelled
    /// `ssh` did not run, for the reason the failure gives.
    case failed(ConnectionFailure)
    /// The local file of a copy could not be read or written, for the reason given.
    case local(String)

    package var description: String {
        switch self {
        case .refused(let refusal):
            refusal.description
        case .notSSH(let name):
            "\(name) isn't an SSH connection."
        case .hostNotConfirmed(let connection, let host):
            "\(connection): the fingerprint of \(host) isn't confirmed yet. Confirm it in Settings > Connections."
        case .timedOut(let timeout):
            SSHExecTool.timedOutWords(after: timeout)
        case .cancelled:
            "The call was stopped."
        case .failed(let failure):
            failure.detail
        case .local(let reason):
            reason
        }
    }
}

extension SSHExecError {
    /// A call that could not get `ssh` ready, for `reason`.
    static func notRun(_ reason: String) -> SSHExecError {
        .failed(ConnectionFailure(.other("Couldn't run ssh"), detail: reason))
    }
}

/// The file of host keys SSH connections trust: Drakkar's own, not the user's `~/.ssh/known_hosts`.
///
/// Connecting uses `StrictHostKeyChecking=yes`, so a host gets in here only after the user confirmed what it showed.
package struct SSHKnownHosts: Sendable {
    /// Seconds a host has to answer a scan of its keys and a sign-in: a slow server takes several.
    package static let answerSeconds = 15
    /// The scan's own limit, past `ssh-keyscan -T`, which ends it first.
    private static let scanTimeout = Duration.seconds(answerSeconds + 5)

    /// The file.
    package let file: URL
    private let processes: any ProcessRunner

    /// Takes the file in `folder`.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder.
    ///   - processes: Runs `ssh-keyscan` and `ssh-keygen`.
    package init(folder: AppSupportFolder, processes: any ProcessRunner) {
        file = MacAutomationFiles(folder: folder).ssh.appending(path: "known_hosts", directoryHint: .notDirectory)
        self.processes = processes
    }

    /// The first word of a key's line for `server`.
    static func hostField(of server: SSHServer) -> String {
        server.port == 22 ? server.host : "[\(server.host)]:\(server.port)"
    }

    /// Returns whether the host has a confirmed key.
    package func isConfirmed(_ server: SSHServer) -> Bool {
        !confirmedLines(of: server).isEmpty
    }

    /// Asks the host for its key, for the user to confirm it.
    ///
    /// Nothing is trusted yet.
    ///
    /// - Parameter server: The host.
    /// - Returns: The keys of the strongest type it showed; none when it did not answer.
    package func scan(_ server: SSHServer) async -> [SSHHostKey] {
        guard case .found(let key) = await scanByType(server, types: Self.scanOrder) else { return [] }
        return [key]
    }

    /// The key types `ssh-keyscan -t` asks a host for, strongest first.
    private static let scanOrder = ["ed25519", "ecdsa", "rsa"]

    /// What scans of a host found.
    private enum Scan {
        case found(SSHHostKey)
        /// The host answered as an SSH server, with no key of the types asked.
        case noKey
        /// The host refused, or is unknown.
        case refused
        /// The host never answered.
        case silent
    }

    /// Asks the host for one key type at a time, in the order of `types`, until one shows a key.
    ///
    /// `ssh-keyscan` without `-t` opens a connection per type at once, which some hosts or their networks hold back
    /// past its limit.
    private func scanByType(_ server: SSHServer, types: [String]) async -> Scan {
        for type in types {
            let scanned = await keyscan(server, type: type)
            if let key = await keys(in: scanned).first { return .found(key) }
            guard let scanned, !(scanned.stdoutText.isEmpty && scanned.stderrText.isEmpty) else { return .silent }
            // An SSH server names itself in a `#` line even with no key of the type; anything else is a refusal.
            let lines = (scanned.stdoutText + "\n" + scanned.stderrText).split(separator: "\n")
            guard lines.contains(where: { $0.hasPrefix("# ") }) else { return .refused }
        }
        return .noKey
    }

    /// Runs `ssh-keyscan -t type` on `server`.
    ///
    /// - Returns: What it printed; `nil` when it could not run or ran past its limit.
    private func keyscan(_ server: SSHServer, type: String) async -> ProcessResult? {
        // Its own limit is 5 s, which a slow server misses.
        var request = ProcessRequest(
            executable: "/usr/bin/ssh-keyscan",
            arguments: ["-T", "\(Self.answerSeconds)", "-p", "\(server.port)", "-t", type, server.host],
            timeout: Self.scanTimeout
        )
        request.inheritsEnvironment = false
        return try? await processes.run(request)
    }

    private func keys(in scanned: ProcessResult?) async -> [SSHHostKey] {
        guard let result = scanned, result.succeeded else { return [] }
        var keys: [SSHHostKey] = []
        for line in result.stdoutText.split(separator: "\n") where !line.hasPrefix("#") {
            guard let fingerprint = await fingerprint(of: String(line)) else { continue }
            keys.append(SSHHostKey(line: String(line), fingerprint: fingerprint))
        }
        return keys
    }

    private func fingerprint(of line: String) async -> String? {
        var request = ProcessRequest(
            executable: "/usr/bin/ssh-keygen",
            arguments: ["-lf", "-"],
            input: Data("\(line)\n".utf8),
            timeout: Self.scanTimeout
        )
        request.inheritsEnvironment = false
        guard let printed = try? await processes.run(request), printed.succeeded else { return nil }
        let words = printed.stdoutText.split(separator: " ")
        return words.count > 1 ? String(words[1]) : nil
    }

    /// Returns where the host stands before a sign-in.
    ///
    /// A host with a trusted key is not asked for its keys: `ssh` checks the key against this file as it signs in, in
    /// its one connection, and a key it refuses is shown by ``changedKey(of:)``.
    ///
    /// - Parameter server: The host.
    /// - Returns: The state; a host nobody trusted yet offers its key of the strongest type.
    package func state(of server: SSHServer) async -> SSHHostState {
        guard confirmedLines(of: server).isEmpty else { return .confirmed }
        switch await scanByType(server, types: Self.scanOrder) {
        case .found(let key): return .unconfirmed(key: key)
        case .silent: return .timedOut
        case .refused, .noKey: return .unreachable
        }
    }

    /// Asks a host whose key `ssh` refused for its key of a trusted type, for the user to look at.
    ///
    /// - Parameter server: The host.
    /// - Returns: The question about the new key; `nil` when the host shows no key of those types, or a trusted one.
    package func changedKey(of server: SSHServer) async -> SSHHostQuestion? {
        let trusted = confirmedLines(of: server)
        let types = Self.scanTypes(of: trusted)
        guard !trusted.isEmpty,
            case .found(let key) = await scanByType(server, types: Self.scanOrder.filter(types.contains)),
            !trusted.contains(key.line)
        else { return nil }
        let sameType = trusted.first { SSHHostKey(line: $0, fingerprint: "").typeName == key.typeName }
        let was = await fingerprint(of: sameType ?? trusted[0]) ?? ""
        return SSHHostQuestion(server: server, key: key, was: was)
    }

    /// The `ssh-keyscan -t` names of the key types in `lines` of `known_hosts`.
    private static func scanTypes(of lines: [String]) -> Set<String> {
        Set(
            lines.compactMap { line -> String? in
                let words = line.split(separator: " ")
                guard words.count > 1 else { return nil }
                let type = words[1]
                if type.hasPrefix("ecdsa") { return "ecdsa" }
                if type == "ssh-ed25519" { return "ed25519" }
                if type == "ssh-rsa" { return "rsa" }
                return nil
            }
        )
    }

    private func confirmedLines(of server: SSHServer) -> [String] {
        Self.confirmedLines(of: server, inFile: file)
    }

    /// The lines of the host of `server` the user confirmed, in the `known_hosts` of the data folder `folder`.
    package static func confirmedLines(of server: SSHServer, in folder: AppSupportFolder) -> [String] {
        confirmedLines(
            of: server,
            inFile: MacAutomationFiles(folder: folder).ssh.appending(path: "known_hosts", directoryHint: .notDirectory)
        )
    }

    private static func confirmedLines(of server: SSHServer, inFile file: URL) -> [String] {
        let field = Self.hostField(of: server)
        let data = try? Data(contentsOf: file)
        let lines = data?.lossyUTF8.split(separator: "\n") ?? []
        return lines.filter { line in
            line.split(separator: " ").first?.split(separator: ",").contains { $0 == field } == true
        }
        .map(String.init)
    }

    /// Trusts what the user saw.
    ///
    /// - Parameter keys: The keys ``scan(_:)`` gave and the user confirmed.
    /// - Throws: `PersistenceError.writeFailed`.
    package func confirm(_ keys: [SSHHostKey]) throws(PersistenceError) {
        let existing = (try? Data(contentsOf: file))?.lossyUTF8 ?? ""
        let have = Set(existing.split(separator: "\n").map(String.init))
        let lines = keys.map(\.line).filter { !have.contains($0) }
        let text = existing + lines.map { "\($0)\n" }.joined()
        try JSONFile.write(Data(text.utf8), to: file, permissions: 0o600)
    }

    /// Trusts only `key` for the host: a key that changed must not stay trusted beside the new one.
    ///
    /// - Parameters:
    ///   - server: The host.
    ///   - key: The key the user looked at.
    /// - Throws: `PersistenceError.writeFailed`.
    package func replaceKeys(of server: SSHServer, with key: SSHHostKey) throws(PersistenceError) {
        let old = Set(confirmedLines(of: server))
        let lines = ((try? Data(contentsOf: file))?.lossyUTF8 ?? "").split(separator: "\n").map(String.init)
        let kept = lines.filter { !old.contains($0) } + [key.line]
        let text = kept.map { "\($0)\n" }.joined()
        try JSONFile.write(Data(text.utf8), to: file, permissions: 0o600)
    }
}

/// The private keys in the user's `~/.ssh`, for choosing one.
package enum SSHKeyFiles {
    private static let maxDepth = 4
    /// The start of a key file is enough to tell what it is, and the rest stays unread.
    private static let headLength = 2048

    /// Lists the private keys of the user's SSH folder by their paths, leaving out its other files.
    ///
    /// - Parameter home: The home folder.
    /// - Returns: The keys, sorted, the ones directly in `.ssh` first.
    @concurrent
    package static func list(home: URL) async -> [SSHKeyFile] {
        let root = home.appending(path: ".ssh", directoryHint: .isDirectory)
        var found: [SSHKeyFile] = []
        collect(in: root, prefix: "", depth: 0, into: &found)
        return found.sorted { left, right in
            let leftDepth = left.relativePath.count { $0 == "/" }
            let rightDepth = right.relativePath.count { $0 == "/" }
            return leftDepth == rightDepth ? left.relativePath < right.relativePath : leftDepth < rightDepth
        }
    }

    private static func collect(in folder: URL, prefix: String, depth: Int, into found: inout [SSHKeyFile]) {
        guard depth < maxDepth else { return }
        let entries = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
        for name in entries where !name.hasPrefix(".") {
            let url = folder.appending(path: name)
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false), isDirectory: &isFolder)
            else { continue }
            if isFolder.boolValue {
                collect(in: url, prefix: "\(prefix)\(name)/", depth: depth + 1, into: &found)
            } else if let isEncrypted = encryption(of: url) {
                found.append(SSHKeyFile(relativePath: prefix + name, isEncrypted: isEncrypted))
            }
        }
    }

    /// Whether the file is an encrypted key, `nil` when it is no private key.
    private static func encryption(of file: URL) -> Bool? {
        guard let handle = try? FileHandle(forReadingFrom: file),
            let data = try? handle.read(upToCount: headLength)
        else { return nil }
        try? handle.close()
        return isEncrypted(head: data.lossyUTF8)
    }

    /// Reads whether the start of a key file says it is encrypted, `nil` when it is no private key.
    static func isEncrypted(head: String) -> Bool? {
        guard head.hasPrefix("-----BEGIN "), head.contains("PRIVATE KEY-----") else { return nil }
        if head.hasPrefix("-----BEGIN ENCRYPTED PRIVATE KEY-----") || head.contains("Proc-Type: 4,ENCRYPTED") {
            return true
        }
        guard head.hasPrefix("-----BEGIN OPENSSH PRIVATE KEY-----") else { return false }
        // The binary format names its cipher after the magic: `none` means no passphrase.
        let body = head.split(separator: "\n").dropFirst().prefix { !$0.hasPrefix("-----") }.joined()
        let usable = body.prefix(body.count - body.count % 4)
        guard let bytes = Data(base64Encoded: String(usable)) else { return false }
        return !bytes.prefix(64).lossyUTF8.contains("none")
    }
}

/// What gives `ssh` the passphrase of a key for one call: a 0600 file with the phrase beside the key's, and a script
/// that prints it.
///
/// The phrase stays out of arguments and environment values, where other processes of the user could read it. It lives
/// as long as the key's file, and a copy that crashed leaves it where the key's leftovers are removed. No subcommand of
/// Drakkar prints it: an agent with a shell could call one.
struct SSHAskpass {
    /// The variable that names the script.
    static let programVariable = "SSH_ASKPASS"
    /// The variable that makes `ssh` ask the script with no display and no terminal.
    static let requireVariable = "SSH_ASKPASS_REQUIRE"

    /// The script for `SSH_ASKPASS`.
    let script: URL
    private let phrase: URL

    /// Writes the files of one call.
    ///
    /// - Parameters:
    ///   - passphrase: The phrase.
    ///   - folder: The folder of the call's key.
    /// - Throws: Whatever writing them threw; nothing is left then.
    init(passphrase: String, in folder: URL) throws {
        let name = UUID().uuidString
        phrase = folder.appending(path: "\(name).phrase", directoryHint: .notDirectory)
        script = folder.appending(path: "\(name).askpass", directoryHint: .notDirectory)
        do {
            try JSONFile.write(Data(passphrase.utf8), to: phrase, permissions: 0o600)
            let text = "#!/bin/sh\nexec /bin/cat \(ShellQuote.word(FilePaths.plainPath(of: phrase)))\n"
            try JSONFile.write(Data(text.utf8), to: script, permissions: 0o700)
        } catch {
            remove()
            throw error
        }
    }

    /// Removes the files, as the call is over.
    func remove() {
        try? FileManager.default.removeItem(at: phrase)
        try? FileManager.default.removeItem(at: script)
    }
}

/// Runs one command on an SSH connection's host, with a key and a passphrase the agent never sees.
package struct SSHConnectionRunner: Sendable {
    /// The time a command may take when the agent gives it none.
    package static let commandLimit = SSHExecTool.commandLimit

    private let places: MacAutomationFiles
    private let connections: ConnectionsConfig
    private let processes: any ProcessRunner
    private let knownHosts: SSHKnownHosts
    private let runLabel: String?

    /// Creates the runner.
    ///
    /// - Parameters:
    ///   - folder: Drakkar's Application Support folder.
    ///   - connections: The connections, whose Keychain refuses dialogs: nobody may be at the Mac.
    ///   - processes: Runs `ssh`.
    ///   - runLabel: The id of the automation run this process belongs to, which `ssh` carries too.
    package init(
        folder: AppSupportFolder,
        connections: ConnectionsConfig,
        processes: any ProcessRunner,
        runLabel: String? = nil
    ) {
        places = MacAutomationFiles(folder: folder)
        self.connections = connections
        self.processes = processes
        knownHosts = SSHKnownHosts(folder: folder, processes: processes)
        self.runLabel = runLabel
    }

    /// The folder of the private keys of calls under way, and of what gives `ssh` their passphrases.
    static func keysFolder(in places: MacAutomationFiles) -> URL {
        places.ssh.appending(path: "keys", directoryHint: .isDirectory)
    }

    /// Runs `command` on the host, with its key in a file of its own for this call.
    ///
    /// - Parameters:
    ///   - connection: The connection's name.
    ///   - command: The command, as one text for the remote shell.
    ///   - timeout: The time the command may take.
    /// - Returns: What it printed and its status.
    /// - Throws: `SSHExecError`.
    package func exec(
        connection: String,
        command: String,
        timeout: Duration = commandLimit
    ) async throws(SSHExecError) -> ProcessResult {
        let host = try await signIn(of: connection)
        return try await run(
            host.server,
            pastedKey: host.pastedKey,
            passphrase: host.passphrase,
            command: command,
            timeout: timeout
        )
    }

    /// Copies a file to or from the host as `transfer` asks, the file streamed through `ssh`; the destination changes
    /// only once the whole file is there.
    ///
    /// - Parameters:
    ///   - connection: The connection's name.
    ///   - transfer: The copy, its local path allowed.
    /// - Returns: `ssh`'s status and stderr, and the bytes copied.
    /// - Throws: `SSHExecError`; `.local` for a local file that can't be read or written.
    package func transfer(connection: String, _ transfer: SSHFileTool.Transfer) async throws(SSHExecError)
        -> SSHFileTool.Copied
    {
        let host = try await signIn(of: connection)
        let local = SSHLocalCopy(transfer: transfer)
        let part = SSHFileTool.newPart()
        switch transfer.direction {
        case .upload:
            return try await local.upload { file, size throws(SSHExecError) in
                try await run(
                    host.server,
                    pastedKey: host.pastedKey,
                    passphrase: host.passphrase,
                    command: transfer.command(size: size, part: part),
                    timeout: transfer.timeout,
                    input: file
                )
            }
        case .download:
            return try await local.download(part: part) { file throws(SSHExecError) in
                try await run(
                    host.server,
                    pastedKey: host.pastedKey,
                    passphrase: host.passphrase,
                    command: transfer.command(size: 0, part: part),
                    timeout: transfer.timeout,
                    output: file
                )
            }
        }
    }

    /// The host of a saved connection, with what signs in to it.
    private struct SignIn {
        var server: SSHServer
        var pastedKey: String?
        var passphrase: String?
    }

    /// Reads what signs in to the host of `connection`: only a host the user confirmed.
    private func signIn(of connection: String) async throws(SSHExecError) -> SignIn {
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
        let passphrase: String?
        do throws(ConnectionRefusal) {
            passphrase = try await connections.secrets.sshPassphrase(of: connection)
        } catch {
            throw .refused(error)
        }
        var pasted: String?
        if case .stored = server.key {
            guard let key = resolved.sshPrivateKey else {
                throw .refused(.secretMissing(connection: connection, secret: ConnectionSecrets.sshKeyName))
            }
            pasted = key
        }
        return SignIn(server: server, pastedKey: pasted, passphrase: passphrase)
    }

    /// Runs `command` on a host nobody saved yet, as Add connection tests it: its key and passphrase as typed.
    ///
    /// - Parameters:
    ///   - server: The host, its user and its key.
    ///   - pastedKey: The private key pasted in the form, `nil` for a key in a file.
    ///   - passphrase: The key's passphrase; `nil` or empty when it has none.
    ///   - command: The command.
    ///   - timeout: The time it may take.
    /// - Returns: What it printed and its status.
    /// - Throws: `SSHExecError.hostNotConfirmed` for a host nobody trusted yet, `SSHExecError.timedOut`,
    ///   `SSHExecError.failed`.
    package func exec(
        draft server: SSHServer,
        pastedKey: String?,
        passphrase: String?,
        command: String,
        timeout: Duration
    ) async throws(SSHExecError) -> ProcessResult {
        guard knownHosts.isConfirmed(server) else {
            throw .hostNotConfirmed(connection: server.host, host: server.host)
        }
        let phrase = passphrase.flatMap { $0.isEmpty ? nil : $0 }
        return try await run(server, pastedKey: pastedKey, passphrase: phrase, command: command, timeout: timeout)
    }

    private func run(
        _ server: SSHServer,
        pastedKey: String?,
        passphrase: String?,
        command: String,
        timeout: Duration,
        input: Int32? = nil,
        output: Int32? = nil
    ) async throws(SSHExecError) -> ProcessResult {
        let keyFile = try writeKey(of: server, pasted: pastedKey)
        defer {
            if pastedKey != nil { try? FileManager.default.removeItem(at: keyFile) }
        }
        let askpass = try writeAskpass(passphrase)
        defer { askpass?.remove() }
        var request = Self.request(
            server: server,
            keyFile: keyFile,
            knownHosts: knownHosts.file,
            command: command,
            askpass: askpass?.script,
            timeout: timeout,
            runLabel: runLabel
        )
        request.inputDescriptor = input
        request.outputDescriptor = output
        do {
            return try await processes.run(request)
        } catch ProcessError.timedOut {
            throw .timedOut(timeout)
        } catch is CancellationError {
            throw .cancelled
        } catch {
            throw .failed(.sshNotStarted(error))
        }
    }

    /// Where `server` signs in, as a failure names it.
    package static func place(of server: SSHServer) -> ConnectionFailure.SSHPlace {
        let key =
            switch server.key {
            case .file(let path): path
            case .stored: "the pasted key"
            }
        return ConnectionFailure.SSHPlace(user: server.user, host: server.host, port: server.port, key: key)
    }

    /// The file of the call's key: the key's own file, or a file of this call for a pasted key.
    private func writeKey(of server: SSHServer, pasted: String?) throws(SSHExecError) -> URL {
        switch (server.key, pasted) {
        case (.file(let path), nil):
            return URL(filePath: (path as NSString).expandingTildeInPath, directoryHint: .notDirectory)
        case (_, let pasted?):
            var key = pasted
            if !key.hasSuffix("\n") { key += "\n" }
            let folder = Self.keysFolder(in: places)
            let file = folder.appending(path: UUID().uuidString, directoryHint: .notDirectory)
            do {
                try makeKeysFolder()
                try JSONFile.write(Data(key.utf8), to: file, permissions: 0o600)
            } catch {
                throw .notRun("The key could not be written for this call.")
            }
            return file
        case (.stored, nil):
            throw .notRun("There is no key for this call.")
        }
    }

    private func writeAskpass(_ passphrase: String?) throws(SSHExecError) -> SSHAskpass? {
        guard let passphrase else { return nil }
        do {
            try makeKeysFolder()
            return try SSHAskpass(passphrase: passphrase, in: Self.keysFolder(in: places))
        } catch {
            throw .notRun("The key's passphrase could not be written for this call.")
        }
    }

    private func makeKeysFolder() throws {
        try FileManager.default.createDirectory(
            at: Self.keysFolder(in: places),
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    /// Returns the `ssh` command line: the user's config and agent stay out, so only this key and these hosts count.
    ///
    /// `BatchMode` forbids asking for a passphrase, so a key with one goes without it. Then nothing but the key's own
    /// question may reach the script: a server's keyboard-interactive prompt would get the phrase as its answer.
    ///
    /// The run's label lets a stopped or failed run stop `ssh` too: `Drakkar mcp:ssh`, which would stop it at its
    /// limit, goes with the agent, and `ssh` lives in a process group of its own.
    static func request(
        server: SSHServer,
        keyFile: URL,
        knownHosts: URL,
        command: String,
        askpass: URL? = nil,
        timeout: Duration = commandLimit,
        runLabel: String? = nil
    ) -> ProcessRequest {
        // Quoted: `ssh` splits an option's value on spaces, and the data folder has one.
        let hosts = "\"\(knownHosts.path(percentEncoded: false))\""
        let asking =
            askpass == nil
            ? ["-o", "BatchMode=yes"]
            : [
                "-o", "PreferredAuthentications=publickey",
                "-o", "KbdInteractiveAuthentication=no",
                "-o", "NumberOfPasswordPrompts=1",
            ]
        var environment = ["PATH": "/usr/bin:/bin", "HOME": NSHomeDirectory()]
        if let askpass {
            environment[SSHAskpass.programVariable] = FilePaths.plainPath(of: askpass)
            environment[SSHAskpass.requireVariable] = "force"
        }
        environment[DrakkarEnvironment.automationRun] = runLabel
        var request = ProcessRequest(
            executable: "/usr/bin/ssh",
            arguments: [
                "-F", "/dev/null",
                "-i", keyFile.path(percentEncoded: false),
                "-o", "IdentitiesOnly=yes",
                "-o", "IdentityAgent=none",
            ]
                + asking
                + [
                    "-o", "PasswordAuthentication=no",
                    "-o", "StrictHostKeyChecking=yes",
                    "-o", "UserKnownHostsFile=\(hosts)",
                    "-o", "GlobalKnownHostsFile=/dev/null",
                    "-o", "ConnectTimeout=\(SSHKnownHosts.answerSeconds)",
                ]
                + SSHExecTool.keepAliveOptions
                + [
                    "-p", "\(server.port)",
                    "-l", server.user,
                    "--", server.host, command,
                ],
            environment: environment,
            timeout: timeout
        )
        request.inheritsEnvironment = false
        request.stopsProcessGroup = true
        return request
    }

    /// The text an agent gets from a command: its output, cut to the end when long, and its status when not 0.
    static func answer(to result: ProcessResult) -> MCPToolResult {
        SSHExecTool.answer(to: result)
    }

    /// Returns the most time an agent may give a command, when it drops a tool call silent for `agentIdleLimit`.
    static func maxCommandLimit(agentIdleLimit: Duration) -> Duration {
        SSHExecTool.maxCommandLimit(agentIdleLimit: agentIdleLimit)
    }

    /// Returns the MCP server of one connection, `Drakkar mcp:ssh <connection>`: `exec` alone.
    ///
    /// - Parameters:
    ///   - connection: The connection's name.
    ///   - serverVersion: Drakkar's version.
    ///   - agentIdleLimit: How long the agent waits on a tool call that sends nothing before it drops the call.
    /// - Returns: The responder to serve.
    package func responder(
        connection: String,
        serverVersion: String,
        agentIdleLimit: Duration
    ) -> MCPStdioResponder {
        SSHExecTool.responder(
            connection: connection,
            serverVersion: serverVersion,
            agentIdleLimit: agentIdleLimit
        ) { command, timeout in
            do throws(SSHExecError) {
                return .success(try await exec(connection: connection, command: command, timeout: timeout))
            } catch {
                return .failure(SSHExecFailure(error.description))
            }
        }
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
