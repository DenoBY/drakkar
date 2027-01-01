import DrakkarLocalFiles
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// How a server's agents sign in to Claude: an account signed in with `claude auth login` in their
/// `CLAUDE_CONFIG_DIR`, or a token or API key the host keeps in its secrets and gives them as a variable.
///
/// Everything goes through Claude Code's documented commands (`auth status --json`, `auth login`, `auth logout`)
/// with the agents' environment, so what it says is what the agents get.
package actor ClaudeAuth: HostAgentSignIn {
    private let folders: ClaudeSetupFolders
    private let installer: AgentInstaller
    private let runner: any ProcessRunner
    private let environment: @Sendable () -> [String: String]
    /// The sign-ins under way, by the id the client gave: where their code goes.
    private var logins: [UUID: CodePipe] = [:]

    /// How long a token of `claude setup-token` lasts, as Claude Code tells when it makes one.
    static let tokenLifetime: TimeInterval = 365 * 24 * 60 * 60
    /// How long a status may take: Claude Code may refresh the account's sign-in on the way.
    static let statusLimit: Duration = .seconds(30)

    /// The sign-in of the Claude Code `installer` puts in `folders`.
    ///
    /// - Parameters:
    ///   - folders: Where the host keeps Claude Code and its sign-in.
    ///   - installer: The Claude Code the host installed.
    ///   - runner: Runs Claude Code's sign-in and status.
    ///   - environment: The variables of the Claude Code the host runs, without the sign-in's
    ///     (``ClaudeSetup/variables(folders:proxy:signIn:language:)``).
    package init(
        folders: ClaudeSetupFolders,
        installer: AgentInstaller,
        runner: any ProcessRunner,
        environment: @escaping @Sendable () -> [String: String]
    ) {
        self.folders = folders
        self.installer = installer
        self.runner = runner
        self.environment = environment
    }

    /// The variable the agents sign in with, `nil` for an account's or none.
    package nonisolated func signInVariable() -> (name: String, value: String)? {
        kept().map { (name: Self.variable(of: $0.kind), value: $0.value) }
    }

    package func status() async throws(AgentSetupFailure) -> AgentAuthStatus {
        let claude = try binary()
        let token = kept()
        var request = ProcessRequest(
            executable: claude,
            arguments: ["auth", "status", "--json"],
            environment: variables(with: token),
            timeout: Self.statusLimit
        )
        request.inheritsEnvironment = false
        let result: ProcessResult
        do {
            result = try await runner.run(request)
        } catch {
            throw .programFailed(ErrorText.of(error))
        }
        // It answers 1 when signed out, with the same JSON.
        guard let reply = try? JSONDecoder().decode(StatusReply.self, from: result.stdout) else {
            throw .programFailed(result.stderrText)
        }
        let method: AgentAuthStatus.Method =
            switch token?.kind {
            case .oauthToken: .oauthToken
            case .apiKey: .apiKey
            case nil: reply.loggedIn ? .account : .none
            }
        let expiresAt: Date? =
            switch method {
            case .oauthToken: token.map { $0.setAt.addingTimeInterval(Self.tokenLifetime) }
            case .account:
                reply.loginExpiresAt.flatMap {
                    try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse($0)
                }
            case .apiKey, .none: nil
            }
        return AgentAuthStatus(method: method, signedIn: reply.loggedIn, expiresAt: expiresAt, email: reply.email)
    }

    /// Signs in with a claude.ai account: tells the page to open, waits for its code, and ends with the sign-in.
    ///
    /// A token kept before stays until the account is in: the agents keep working on it while the user signs in.
    package func login(_ id: UUID) -> AsyncStream<AgentLoginLine> {
        let (lines, continuation) = AsyncStream.makeStream(of: AgentLoginLine.self)
        let task = Task { await self.runLogin(id, continuation) }
        continuation.onTermination = { _ in task.cancel() }
        return lines
    }

    /// Passes the code of the sign-in `id` to Claude Code.
    package func submit(_ code: String, to id: UUID) throws(AgentSetupFailure) {
        guard let pipe = logins[id] else { throw .noSignIn }
        let line = Array(code.filter { !$0.isNewline }.utf8) + [UInt8(ascii: "\n")]
        guard pipe.send(line) else { throw .noSignIn }
    }

    /// Keeps a token or API key for the agents, which then sign in with it.
    package func setToken(_ kind: AgentTokenKind, _ value: String) throws(AgentSetupFailure) {
        let token = KeptToken(kind: kind, value: value.trimming(.whitespacesAndNewlines), setAt: Date())
        do throws(VersionedFileError) {
            try keptToken.write(token)
        } catch {
            throw .diskFailed(ErrorText.of(error))
        }
    }

    package func logout() async throws(AgentSetupFailure) {
        do {
            try StoredFile.remove(folders.token)
        } catch {
            throw .diskFailed(ErrorText.of(error))
        }
        guard let claude = try? binary() else { return }
        var request = ProcessRequest(
            executable: claude,
            arguments: ["auth", "logout"],
            environment: variables(with: nil),
            timeout: Self.statusLimit
        )
        request.inheritsEnvironment = false
        do {
            let result = try await runner.run(request)
            guard result.succeeded else { throw AgentSetupFailure.programFailed(result.stderrText) }
        } catch let error as AgentSetupFailure {
            throw error
        } catch {
            throw .programFailed(ErrorText.of(error))
        }
    }

    // MARK: - Sign-in

    private func runLogin(_ id: UUID, _ continuation: AsyncStream<AgentLoginLine>.Continuation) async {
        defer { continuation.finish() }
        let claude: String
        let pipe: CodePipe
        do throws(AgentSetupFailure) {
            claude = try binary()
            pipe = try CodePipe(in: folders.root)
        } catch {
            continuation.yield(.failed(error))
            return
        }
        logins[id] = pipe
        defer {
            logins[id] = nil
            pipe.remove()
        }
        // The code comes on stdin; a pipe the host holds open for writing lets Claude Code start at once.
        var request = ProcessRequest(
            executable: "/bin/sh",
            arguments: ["-c", #"exec "$0" auth login --claudeai < "$1""#, claude, pipe.path],
            environment: variables(with: nil)
        )
        request.inheritsEnvironment = false
        request.stopsProcessGroup = true
        var output = ""
        var told = (page: false, code: false)
        var status: Int32 = -1
        do {
            for try await event in runner.stream(request) {
                switch event {
                case .stdout(let data), .stderr(let data):
                    output += data.lossyUTF8
                    if !told.page, let page = Self.signInPage(in: output) {
                        told.page = true
                        continuation.yield(.signInPage(page))
                    }
                    if told.page, !told.code, output.contains("Paste code") {
                        told.code = true
                        continuation.yield(.waitingForCode)
                    }
                case .exited(let code):
                    status = code
                }
            }
        } catch {
            continuation.yield(.failed(.programFailed(ErrorText.of(error))))
            return
        }
        guard !Task.isCancelled else { return }
        guard status == 0 else {
            continuation.yield(.failed(.programFailed(Self.lastLines(of: output))))
            return
        }
        // A token kept would hide the account from the agents: the account the user just signed in wins.
        do {
            try StoredFile.remove(folders.token)
        } catch {
            continuation.yield(.failed(.diskFailed(error.reason)))
            return
        }
        continuation.yield(.signedIn)
    }

    /// The page `claude auth login` asks to open: the URL after `visit:`, on its line or the next one, as versions
    /// print it.
    static func signInPage(in output: String) -> String? {
        guard let visit = output.firstRange(of: "visit:") else { return nil }
        let rest = output[visit.upperBound...].drop { $0 == " " || $0 == "\t" || $0.isNewline }
        let url = rest.prefix { !$0.isWhitespace && $0 != "\u{1B}" }
        // The line is whole once a break or a space follows it.
        guard url.hasPrefix("https://"), url.endIndex < rest.endIndex else { return nil }
        return String(url)
    }

    private static func lastLines(of output: String) -> String {
        output.split(whereSeparator: \.isNewline).suffix(3).joined(separator: "\n")
    }

    // MARK: - Kept token

    struct KeptToken: Codable, Sendable {
        var kind: AgentTokenKind
        var value: String
        var setAt: Date
    }

    private nonisolated var keptToken: VersionedFile<KeptToken> {
        Self.storedToken(in: folders)
    }

    static func storedToken(in folders: ClaudeSetupFolders) -> VersionedFile<KeptToken> {
        folders.agent.stored(
            folders.token,
            versions: KeptTokenVersions.self,
            coding: .readable.dates(.secondsSince2001)
        )
    }

    private enum KeptTokenVersions: Int, DataFileVersions {
        case v1 = 1

        static let kind = DataFileKind.userData

        func upgraded(_ file: JSONValue) -> JSONValue? {
            switch self {
            case .v1: nil
            }
        }
    }

    private nonisolated func kept() -> KeptToken? {
        keptToken.read().content
    }

    private nonisolated static func variable(of kind: AgentTokenKind) -> String {
        switch kind {
        case .oauthToken: "CLAUDE_CODE_OAUTH_TOKEN"
        case .apiKey: "ANTHROPIC_API_KEY"
        }
    }

    private nonisolated func variables(with token: KeptToken?) -> [String: String] {
        var variables = environment()
        if let token { variables[Self.variable(of: token.kind)] = token.value }
        return variables
    }

    private nonisolated func binary() throws(AgentSetupFailure) -> String {
        guard let binary = installer.current() else { throw .notInstalled }
        return binary.path(percentEncoded: false)
    }

    /// What `claude auth status --json` answers that the host reads.
    private struct StatusReply: Decodable {
        var loggedIn: Bool
        var email: String?
        var loginExpiresAt: String?
    }
}

/// A named pipe the code of a sign-in goes through, held open for writing by the host.
private final class CodePipe: Sendable {
    let path: String
    private let descriptor: Int32

    init(in folder: URL) throws(AgentSetupFailure) {
        let path = folder.appending(path: "login-\(UUID().uuidString).pipe").path(percentEncoded: false)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        } catch {
            throw .diskFailed(ErrorText.of(error))
        }
        guard mkfifo(path, 0o600) == 0 else { throw .diskFailed(ErrorText.of(errno: errno)) }
        // Read and write: an open that only writes would wait for the reader, which waits for the shell.
        let descriptor = open(path, O_RDWR | O_CLOEXEC)
        guard descriptor >= 0 else {
            unlink(path)
            throw .diskFailed(ErrorText.of(errno: errno))
        }
        self.path = path
        self.descriptor = descriptor
    }

    func send(_ bytes: [UInt8]) -> Bool {
        bytes.withUnsafeBytes { buffer in
            write(descriptor, buffer.baseAddress, buffer.count) == buffer.count
        }
    }

    func remove() {
        close(descriptor)
        unlink(path)
    }
}
