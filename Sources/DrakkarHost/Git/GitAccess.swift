import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How a server's git reaches the projects' remotes by itself: one ed25519 key of its own for every hosting, in its
/// `~/.ssh`, and the commits' name and email in its global config. The agents push with it while the Mac is off;
/// nothing of the Mac's goes there, its ssh agent included.
package actor GitAccess {
    /// The user's home on the host, where `.ssh/` is.
    private let home: String
    /// What the key's public line ends with, so the user tells it apart on a hosting's page.
    private let keyComment: String
    private let runner: any ProcessRunner
    /// What git and ssh-keygen run with on top of the host's environment, such as the proxy the agents use.
    private let variables: @Sendable () -> [String: String]
    /// The host's own environment, whose way to ssh git takes.
    private let hostEnvironment: [String: String]
    private let log: DrakkarLog
    /// The making of the key under way, which every caller meanwhile waits for: two ssh-keygen at once would refuse
    /// each other's file.
    private var keyMaking: Task<Result<GitAccessKey, HostError>, Never>?

    /// How long a check of a remote may take: a network's or a proxy's, not the user's.
    static let checkLimit: Duration = .seconds(60)
    /// How long a step on the host's own disk may take.
    static let localLimit: Duration = .seconds(30)

    /// - Parameters:
    ///   - home: The user's home on the host.
    ///   - keyComment: The comment of a key the host makes.
    ///   - runner: Runs git and ssh-keygen.
    ///   - variables: What they run with on top of the host's environment.
    ///   - hostEnvironment: The host's own environment.
    ///   - log: Where what git and ssh-keygen said of a failure goes.
    package init(
        home: String,
        keyComment: String,
        runner: any ProcessRunner,
        variables: @escaping @Sendable () -> [String: String] = { [:] },
        hostEnvironment: [String: String],
        log: DrakkarLog
    ) {
        self.home = home
        self.keyComment = keyComment
        self.runner = runner
        self.variables = variables
        self.hostEnvironment = hostEnvironment
        self.log = log
    }

    /// The host's key, `~/.ssh/id_ed25519`: ssh offers it to every server unasked.
    var keyFile: String { home + "/.ssh/id_ed25519" }

    /// The key and identity, and with `remote`, whether `git ls-remote` reaches it.
    func status(remote: String?) async throws(HostError) -> GitAccessStatus {
        let remoteAccess: GitRemoteAccess?
        if let remote { remoteAccess = try await check(remote) } else { remoteAccess = nil }
        return GitAccessStatus(key: try await key(), identity: try await identity(), remote: remoteAccess)
    }

    /// Makes the key when the host has none; one already there stays as it is.
    func createKey() async throws(HostError) -> GitAccessKey {
        if let making = keyMaking { return try await making.value.get() }
        let making = Task { () async -> Result<GitAccessKey, HostError> in
            do throws(HostError) {
                return .success(try await self.makeKey())
            } catch {
                return .failure(error)
            }
        }
        keyMaking = making
        defer { keyMaking = nil }
        return try await making.value.get()
    }

    private func makeKey() async throws(HostError) -> GitAccessKey {
        if let key = try await key() { return key }
        // A key there that does not open, one with a passphrase: ssh-keygen would ask to overwrite it, and it is the
        // user's.
        guard !FileManager.default.fileExists(atPath: keyFile) else { throw .refused(.keyWithPassphrase) }
        let folder = home + "/.ssh"
        do {
            try FileManager.default.createDirectory(
                atPath: folder,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } catch {
            log.error("The host's ~/.ssh cannot be made", detail: "\(folder): \(error)")
            throw .internal
        }
        let made = try await run(
            "ssh-keygen",
            ["-q", "-t", "ed25519", "-N", "", "-C", keyComment, "-f", keyFile],
            limit: Self.localLimit,
            missing: .noSSHKeygen
        )
        guard made.status == 0, let key = try await key() else {
            log.error("ssh-keygen did not make the key, exit \(made.status)", detail: made.stderrText)
            throw .internal
        }
        return key
    }

    /// Gives the global config the name and email where it has none; a part it has stays the user's, unless
    /// `replacing`, as the user changes them from Settings › Machines.
    func setIdentity(name: String, email: String, replacing: Bool = false) async throws(HostError) -> GitIdentity {
        guard Self.isIdentityPart(name), Self.isIdentityPart(email) else { throw .refused(.invalidIdentity) }
        let current = try await identity()
        for (key, value, present) in [("user.name", name, current.name), ("user.email", email, current.email)]
        where present == nil || (replacing && present != value) {
            let set = try await run("git", ["config", "--global", key, value], limit: Self.localLimit, missing: .noGit)
            guard set.status == 0 else {
                log.error("git config --global \(key) failed, exit \(set.status)", detail: set.stderrText)
                throw .internal
            }
        }
        return try await identity()
    }

    /// The public line of the key; one whose `.pub` is gone is read from the private key.
    private func key() async throws(HostError) -> GitAccessKey? {
        if let line = Self.publicLine(at: keyFile + ".pub") { return GitAccessKey(publicKey: line) }
        guard FileManager.default.fileExists(atPath: keyFile) else { return nil }
        let derived = try await run("ssh-keygen", ["-y", "-f", keyFile], limit: Self.localLimit, missing: .noSSHKeygen)
        let line = derived.stdoutText.trimming(.whitespacesAndNewlines)
        // A key with a passphrase does not open without it: the host cannot push with it either.
        guard derived.status == 0, !line.isEmpty else { return nil }
        return GitAccessKey(publicKey: line)
    }

    private func identity() async throws(HostError) -> GitIdentity {
        GitIdentity(name: try await globalValue("user.name"), email: try await globalValue("user.email"))
    }

    private func globalValue(_ key: String) async throws(HostError) -> String? {
        let result = try await run(
            "git",
            ["config", "--global", "--get", key],
            limit: Self.localLimit,
            missing: .noGit
        )
        let value = result.stdoutText.trimming(.whitespacesAndNewlines)
        return result.status == 0 && !value.isEmpty ? value : nil
    }

    /// `git ls-remote <remote> HEAD`, with no prompt that would wait for an answer nobody gives.
    private func check(_ remote: String) async throws(HostError) -> GitRemoteAccess {
        guard GitRemoteAddress.isRemote(remote) else { throw .refused(.invalidRemote) }
        let environment = try await networkEnvironment()
        // Only a network's transports: a remote of a client's must not read the host's disk or run a program.
        let protocols =
            ["-c", "protocol.allow=never"]
            + ["https", "http", "ssh", "git"].flatMap { ["-c", "protocol.\($0).allow=always"] }
        let result: ProcessResult
        do {
            result = try await runner.run(
                request(
                    "git",
                    protocols + ["ls-remote", remote, "HEAD"],
                    environment: environment,
                    limit: Self.checkLimit
                )
            )
        } catch ProcessError.timedOut {
            return .unreachable(message: "git ls-remote did not end within \(Self.checkLimit.components.seconds) s")
        } catch ProcessError.executableNotFound {
            throw .refused(.noGit)
        } catch {
            log.error("git ls-remote did not run", detail: "\(error)")
            throw .internal
        }
        return GitRemoteAccess.reading(status: result.status, errors: result.stderrText)
    }

    /// Whether `host`, one of ``GitAccessCall/greetingHostings``, takes the key: `ssh -T git@<host>`, which such a
    /// hosting answers with a greeting of the key's account and no shell.
    func checkHosting(_ host: String) async throws(HostError) -> GitRemoteAccess {
        guard GitAccessCall.greetingHostings.contains(host) else { throw .refused(.invalidRemote) }
        // The same way to ssh as the remotes' when the user has none of their own: no prompt, the host's key, and a
        // hosting's key taken the first time.
        let options = [
            "BatchMode=yes", "StrictHostKeyChecking=accept-new", "ConnectTimeout=20", "IdentityFile=\(keyFile)",
            "UserKnownHostsFile=\(home)/.ssh/known_hosts",
        ]
        let result: ProcessResult
        do {
            result = try await runner.run(
                request(
                    "ssh",
                    ["-T"] + options.flatMap { ["-o", $0] } + ["git@\(host)"],
                    environment: ["LC_ALL": "C"],
                    limit: Self.checkLimit
                )
            )
        } catch ProcessError.timedOut {
            return .unreachable(message: "ssh did not end within \(Self.checkLimit.components.seconds) s")
        } catch ProcessError.executableNotFound {
            return .failed(message: "The server has no ssh.")
        } catch {
            log.error("ssh to a hosting did not run", detail: "\(error)")
            throw .internal
        }
        return GitRemoteAccess.greeting(status: result.status, output: result.stdoutText + "\n" + result.stderrText)
    }

    /// What git runs with to reach a remote by itself from `repository`, or with `nil` for a clone's origin: the
    /// agents' proxy, no prompt that would wait for an answer nobody gives, and the host's key.
    func remoteEnvironment(in repository: URL?) async -> [String: String] {
        let environment =
            (try? await networkEnvironment(in: repository)) ?? ["GIT_TERMINAL_PROMPT": "0", "LC_ALL": "C"]
        return variables().merging(environment) { _, own in own }
    }

    private func networkEnvironment(in repository: URL? = nil) async throws(HostError) -> [String: String] {
        // Git's words in English, the only ones read: `ls-remote` has no other way to say why.
        var environment = ["GIT_TERMINAL_PROMPT": "0", "SSH_ASKPASS_REQUIRE": "never", "LC_ALL": "C"]
        // The user's own way to ssh wins: the host's environment's, or a core.sshCommand of the repository's config or
        // the global one, which a GIT_SSH_COMMAND of ours would override. Otherwise one that asks nothing, offers the
        // host's key, and takes a hosting's key the first time, as the user who answers yes to the first push does.
        let ownSSH = try await run(
            "git",
            ["config", "--get", "core.sshCommand"],
            in: repository,
            limit: Self.localLimit,
            missing: .noGit
        )
        if ownSSH.status != 0, hostEnvironment["GIT_SSH_COMMAND"] == nil, hostEnvironment["GIT_SSH"] == nil {
            environment["GIT_SSH_COMMAND"] =
                "ssh -o BatchMode=yes -o StrictHostKeyChecking=accept-new -o ConnectTimeout=20"
                + " -o IdentityFile=\(Self.sshWord(keyFile))"
                + " -o UserKnownHostsFile=\(Self.sshWord(home + "/.ssh/known_hosts"))"
        }
        return environment
    }

    private func run(
        _ program: String,
        _ arguments: [String],
        in folder: URL? = nil,
        limit: Duration,
        missing: HostError.RefusalReason
    ) async throws(HostError) -> ProcessResult {
        do {
            return try await runner.run(request(program, arguments, in: folder, environment: [:], limit: limit))
        } catch ProcessError.executableNotFound {
            throw .refused(missing)
        } catch {
            log.error("\(program) did not run", detail: "\(error)")
            throw .internal
        }
    }

    private func request(
        _ program: String,
        _ arguments: [String],
        in folder: URL? = nil,
        environment: [String: String],
        limit: Duration
    ) -> ProcessRequest {
        ProcessRequest(
            executable: program,
            arguments: arguments,
            currentDirectory: folder ?? URL(filePath: home, directoryHint: .isDirectory),
            environment: variables().merging(environment) { _, own in own },
            timeout: limit
        )
    }

    /// A name or email git takes: not empty, on one line.
    private static func isIdentityPart(_ text: String) -> Bool {
        !text.trimming(.whitespaces).isEmpty && !text.contains(where: { $0.isNewline || $0 == "\0" })
    }

    /// `path` as one word of an ssh option, which git hands to a shell.
    private static func sshWord(_ path: String) -> String {
        "'" + path.replacing("'", with: #"'\''"#) + "'"
    }

    private static func publicLine(at path: String) -> String? {
        guard let data = FileManager.default.contents(atPath: path),
            let text = String(bytes: data, encoding: .utf8)?.trimming(.whitespacesAndNewlines), !text.isEmpty
        else { return nil }
        return text
    }
}

/// The addresses of remotes a server's host checks: a hosting's, by a network transport.
enum GitRemoteAddress {
    /// Whether `remote` is `<scheme>://…` of https, http, ssh or git, or scp-like `[user@]host:path`; never an
    /// option, a path on the host's disk, `file://` or a `<transport>::` helper.
    static func isRemote(_ remote: String) -> Bool {
        guard !remote.isEmpty, !remote.hasPrefix("-"), !remote.contains(where: { $0.isNewline || $0.isWhitespace }),
            !remote.contains("::")
        else { return false }
        if let scheme = remote.firstRange(of: "://") {
            let name = remote[..<scheme.lowerBound].lowercased()
            return ["https", "http", "ssh", "git", "git+ssh", "ssh+git"].contains(name)
                && scheme.upperBound < remote.endIndex
        }
        // scp-like: a colon before any slash, after a host that is not empty.
        guard let colon = remote.firstIndex(of: ":") else { return false }
        let host = remote[..<colon]
        return !host.isEmpty && !host.contains("/") && remote.index(after: colon) < remote.endIndex
    }
}

extension GitRemoteAccess {
    /// What `git ls-remote` tells by its status and its errors.
    static func reading(status: Int32, errors: String) -> GitRemoteAccess {
        guard status != 0 else { return .reachable }
        let message = Self.lastLines(of: errors)
        let lowered = errors.lowercased()
        if Self.deniedSigns.contains(where: lowered.contains) { return .denied(message: message) }
        if Self.unreachableSigns.contains(where: lowered.contains) { return .unreachable(message: message) }
        // What git says of any ssh that failed: refused, unless ssh did not get there or did not run at all.
        if lowered.contains("could not read from remote repository"),
            !["ssh: not found", "ssh: command not found", "cannot run ssh"].contains(where: lowered.contains)
        {
            return .denied(message: message)
        }
        return .failed(message: message)
    }

    /// What `ssh -T git@<hosting>` tells by its status and what it printed: GitHub greets and ends with 1, GitLab and
    /// Bitbucket with 0, and a key none of them knows is `Permission denied (publickey)`.
    static func greeting(status: Int32, output: String) -> GitRemoteAccess {
        let lowered = output.lowercased()
        if Self.greetingSigns.contains(where: lowered.contains) { return .reachable }
        let message = Self.lastLines(of: output)
        if Self.deniedSigns.contains(where: lowered.contains) { return .denied(message: message) }
        if Self.unreachableSigns.contains(where: lowered.contains) { return .unreachable(message: message) }
        return .failed(message: message.isEmpty ? "ssh ended with \(status) and no greeting." : message)
    }

    /// What the hostings greet a key they know with.
    static let greetingSigns = [
        "successfully authenticated", "welcome to gitlab", "authenticated via ssh key", "logged in as",
    ]

    /// What git and ssh say when the remote refuses the host.
    static let deniedSigns = [
        "permission denied", "authentication failed", "could not read username", "could not read password",
        "terminal prompts disabled", "repository not found", "access denied", "returned error: 401",
        "returned error: 403", "does not appear to be a git repository",
    ]

    /// What they say when the remote's server is not reached.
    static let unreachableSigns = [
        "could not resolve host", "could not resolve hostname", "name or service not known", "connection timed out",
        "operation timed out", "connection refused", "network is unreachable", "no route to host",
        "failed to connect", "could not connect", "proxy", "tunnel failed",
    ]

    /// The last lines of git's errors, up to 500 characters: what the user reads of them, without git's advice that
    /// follows every failure over ssh and ssh's note of a hosting's key it took.
    private static func lastLines(of errors: String) -> String {
        let advice = ["Please make sure you have the correct access rights", "and the repository exists."]
        let lines = errors.split(whereSeparator: \.isNewline).map { $0.trimming(.whitespaces) }
            .filter { !$0.isEmpty && !advice.contains($0) && !$0.hasPrefix("Warning: Permanently added ") }
        let text = lines.suffix(3).joined(separator: "\n")
        return text.count > 500 ? String(text.suffix(500)) : text
    }
}
