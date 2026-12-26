import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// How a server's agents sign in to Codex: by a code the user enters in a browser of their own, or an API key.
///
/// Codex keeps either itself in the agents' `CODEX_HOME`, whose `auth.json` the host never reads.
package struct CodexHostSignIn: HostAgentSignIn {
    private let program: @Sendable () -> CodexProgram?
    private let prepareHome: @Sendable () throws(AgentFileFailure) -> Void
    private let processes: any ProcessRunner
    private let server: CodexShortServer

    static let limit: Duration = .seconds(30)
    /// A code that ran out ends the sign-in a moment around its time, by the clock of OpenAI.
    private static let clockDrift: Duration = .seconds(30)

    /// - Parameters:
    ///   - program: The Codex installed, with the agents' environment; `nil` before one is.
    ///   - prepareHome: Makes the `CODEX_HOME` of that environment, without which no command of Codex runs.
    ///   - processes: Runs it.
    init(
        program: @escaping @Sendable () -> CodexProgram?,
        prepareHome: @escaping @Sendable () throws(AgentFileFailure) -> Void,
        processes: any ProcessRunner
    ) {
        self.program = program
        self.prepareHome = prepareHome
        self.processes = processes
        server = CodexShortServer(program: { program() }, processes: processes)
    }

    package func status() async throws(AgentSetupFailure) -> AgentAuthStatus {
        guard try await run(["login", "status"]).succeeded else {
            return AgentAuthStatus(method: .none, signedIn: false)
        }
        let account = try? await server.ask(.account)["account"]
        guard account?["type"]?.stringValue != "apiKey" else {
            return AgentAuthStatus(method: .apiKey, signedIn: true)
        }
        return AgentAuthStatus(
            method: .account,
            signedIn: await accountIsAccepted(),
            email: account?["email"]?.stringValue
        )
    }

    /// Whether OpenAI still takes the sign-in, which `codex login status` does not tell: an answer that needs it does.
    ///
    /// Without the network it counts as good.
    private func accountIsAccepted() async -> Bool {
        do throws(CodexQuestionError) {
            _ = try await server.ask(.limits)
            return true
        } catch .refused(let reason) {
            return CodexRunFailure(reason) != .notSignedIn
        } catch {
            return true
        }
    }

    package func login(_ id: UUID) async -> AsyncStream<AgentLoginLine> {
        let (lines, continuation) = AsyncStream.makeStream(of: AgentLoginLine.self)
        let task = Task { await signIn(continuation) }
        continuation.onTermination = { _ in task.cancel() }
        return lines
    }

    private func signIn(_ lines: AsyncStream<AgentLoginLine>.Continuation) async {
        defer { lines.finish() }
        var request: ProcessRequest
        do throws(AgentSetupFailure) {
            request = try command(["login", "--device-auth"])
        } catch {
            lines.yield(.failed(error))
            return
        }
        request.stopsProcessGroup = true
        var output = ""
        var end: ContinuousClock.Instant?
        var status: Int32 = -1
        do {
            for try await event in processes.stream(request) {
                switch event {
                case .stdout(let data), .stderr(let data):
                    output += data.lossyUTF8
                    guard end == nil, let told = CodexSignInText.deviceCode(in: output) else { continue }
                    end = .now + told.lifetime
                    lines.yield(
                        .enterCode(
                            told.code,
                            page: told.page,
                            expiresAt: Date().addingTimeInterval(TimeInterval(told.lifetime.components.seconds))
                        )
                    )
                case .exited(let code):
                    status = code
                }
            }
        } catch {
            lines.yield(.failed(.programFailed(ErrorText.of(error))))
            return
        }
        guard !Task.isCancelled else { return }
        if status == 0 {
            lines.yield(.signedIn)
        } else if CodexRunFailure(output) == .regionBlocked {
            lines.yield(.failed(.refusedByMaker(status: 403)))
        } else if let end, .now + Self.clockDrift >= end {
            lines.yield(.failed(.codeExpired))
        } else {
            lines.yield(.failed(.programFailed(CodexSignInText.failure(in: output))))
        }
    }

    /// Its page takes the code; none comes back here.
    package func submit(_ code: String, to id: UUID) async throws(AgentSetupFailure) { throw .noSignIn }

    package func setToken(_ kind: AgentTokenKind, _ value: String) async throws(AgentSetupFailure) {
        guard kind == .apiKey else { throw .noSignIn }
        let result = try await run(["login", "--with-api-key"], input: value.trimming(.whitespacesAndNewlines) + "\n")
        guard result.succeeded else {
            throw .programFailed(CodexSignInText.failure(in: result.stderrText))
        }
    }

    package func logout() async throws(AgentSetupFailure) {
        let result = try await run(["logout"])
        guard result.succeeded else {
            throw .programFailed(CodexSignInText.failure(in: result.stderrText))
        }
    }

    private func run(_ arguments: [String], input: String? = nil) async throws(AgentSetupFailure) -> ProcessResult {
        var request = try command(arguments)
        request.timeout = Self.limit
        request.input = input.map { Data($0.utf8) }
        do {
            return try await processes.run(request)
        } catch {
            throw .programFailed(ErrorText.of(error))
        }
    }

    private func command(_ arguments: [String]) throws(AgentSetupFailure) -> ProcessRequest {
        guard let program = program() else { throw .notInstalled }
        do throws(AgentFileFailure) {
            try prepareHome()
        } catch {
            throw .diskFailed(ErrorText.of(error))
        }
        var request = ProcessRequest(
            executable: program.executable.path(percentEncoded: false),
            arguments: arguments,
            environment: program.environment
        )
        request.inheritsEnvironment = false
        return request
    }
}

extension CodexQuestion {
    /// Asks for no new token: Codex renews one when it needs to, and each renewal ends the one the tabs hold.
    static let account = CodexQuestion(method: "account/read", parameters: ["refreshToken": false])
    static let limits = CodexQuestion(method: "account/rateLimits/read", parameters: .object([:]))
}
