import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// This Mac's Claude Code as a move reaches it (``LocalClaude`` over ``ClaudeInstallation``): its version, its sign-in,
/// and its update, in the move's words.
///
/// Only a claude of the native installer gets the update from Drakkar. No claude runs: a scripted runner answers.
@Suite("This Mac's Claude Code in a move")
struct LocalClaudeTests {
    /// Answers each run of claude by its arguments, and keeps what ran.
    private final class Claude: ProcessRunner {
        let ran = Mutex<[[String]]>([])
        /// The environment of each run.
        let environments = Mutex<[[String: String]]>([])
        let version = Mutex("2.1.94")
        let signedIn = Mutex(true)
        /// What `install` does.
        let install = Mutex(Install.brings("2.1.96"))

        enum Install {
            /// It installs this version, which `--version` tells from then on.
            case brings(String)
            /// It fails, printing this.
            case fails(String)
        }

        func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
            ran.withLock { $0.append(request.arguments) }
            environments.withLock { $0.append(request.environment) }
            let result = answer(request.arguments)
            return AsyncThrowingStream { continuation in
                continuation.yield(.stdout(result.stdout))
                continuation.yield(.stderr(result.stderr))
                continuation.yield(.exited(result.status))
                continuation.finish()
            }
        }

        private func answer(_ arguments: [String]) -> ProcessResult {
            switch arguments.first {
            case "--version":
                return ProcessResult(status: 0, stdout: Data("\(version.withLock { $0 }) (Claude Code)\n".utf8))
            case "auth":
                let signedIn = signedIn.withLock { $0 }
                return ProcessResult(status: signedIn ? 0 : 1, stdout: Data("{\"loggedIn\":\(signedIn)}".utf8))
            case "install":
                switch install.withLock({ $0 }) {
                case .brings(let installed):
                    version.withLock { $0 = installed }
                    return ProcessResult(status: 0, stdout: Data("Claude Code installed\n".utf8))
                case .fails(let words):
                    return ProcessResult(status: 1, stderr: Data(words.utf8))
                }
            default:
                return ProcessResult(status: 2)
            }
        }
    }

    private struct Locator: AgentLocator {
        let found: Bool
        let lookupDescription = "zsh -l -c 'command -v claude'"
        let program = URL(filePath: "/Users/dev/.local/bin/claude")
        func locate(configuredPath: String?) async -> AgentLocation {
            found ? .found(program) : .notFound(configuredPath: configuredPath)
        }
        func forget() async {}
        func version(of program: URL) async -> String? { nil }
    }

    private static func local(
        _ claude: Claude,
        found: Bool = true,
        realPath: String? = nil,
        proxy: AgentProxy? = nil
    ) -> LocalClaude {
        LocalClaude(
            ClaudeInstallation(
                locator: Locator(found: found),
                configuredPath: nil,
                runner: claude,
                environment: ["HOME": "/Users/dev", "HTTPS_PROXY": "http://shell:1"],
                proxy: proxy
            ) { realPath ?? $0.path(percentEncoded: false) }
        )
    }

    private static func wanted() throws -> ClaudeVersion {
        try #require(ClaudeVersion("2.1.96"))
    }

    @Test("Its version and sign-in come from the claude the agents start; none found tells no version")
    func versionAndSignIn() async throws {
        let claude = Claude()
        let local = Self.local(claude)
        #expect(try await local.version() == ClaudeVersion("2.1.94"))
        #expect(try await local.isSignedIn())
        claude.signedIn.withLock { $0 = false }
        #expect(try await !local.isSignedIn())
        #expect(
            claude.ran.withLock { $0 } == [["--version"], ["auth", "status", "--json"], ["auth", "status", "--json"]]
        )

        let none = Self.local(Claude(), found: false)
        #expect(try await none.version() == nil)
        await #expect(throws: HostError.agentSetup(.claude, .notInstalled)) { try await none.isSignedIn() }
    }

    @Test("A claude of the native installer is brought up with its own `claude install <version>`")
    func nativeUpdate() async throws {
        let claude = Claude()
        try await Self.local(claude).update(to: try Self.wanted())
        #expect(claude.ran.withLock { $0 } == [["install", "2.1.96"], ["--version"]])
        #expect(claude.environments.withLock { $0.first?["HTTPS_PROXY"] } == "http://shell:1")
    }

    @Test("Its download goes through This Mac's proxy, which Drakkar gives its own run of claude in the environment")
    func updateThroughProxy() async throws {
        let claude = Claude()
        let proxy = AgentProxy(address: "http://p.example:3128", user: "u", password: "s", bypass: "corp")
        try await Self.local(claude, proxy: proxy).update(to: try Self.wanted())
        let install = try #require(claude.environments.withLock { $0.first })
        #expect(install["HTTPS_PROXY"] == "http://u:s@p.example:3128" && install["http_proxy"] == proxy.url)
        #expect(install["NO_PROXY"] == "corp,127.0.0.1,localhost" && install["HOME"] == "/Users/dev")
    }

    @Test("A failed install tells its command and claude's words; one that leaves the agents' version older fails too")
    func failedUpdate() async throws {
        let claude = Claude()
        claude.install.withLock { $0 = .fails("Error: download failed: connect ETIMEDOUT") }
        await #expect(
            throws: MoveUpdateFailure(
                .claudeFailed("Error: download failed: connect ETIMEDOUT"),
                command: "claude install 2.1.96"
            )
        ) { try await Self.local(claude).update(to: try Self.wanted()) }

        let elsewhere = Claude()
        elsewhere.install.withLock { $0 = .brings("2.1.94") }
        await #expect(throws: MoveUpdateFailure.self) { try await Self.local(elsewhere).update(to: try Self.wanted()) }
    }

    @Test(
        "A claude that npm or Homebrew installed is theirs to update: the move gives the command and runs nothing",
        arguments: [
            (
                "/opt/homebrew/lib/node_modules/@anthropic-ai/claude-code/cli.js",
                "npm install -g @anthropic-ai/claude-code@2.1.96"
            ),
            ("/opt/homebrew/Caskroom/claude-code/2.1.94/claude", "brew upgrade --cask claude-code"),
        ]
    )
    func updateByTheUser(realPath: String, command: String) async throws {
        let claude = Claude()
        await #expect(throws: MoveUpdateFailure(nil, command: command)) {
            try await Self.local(claude, realPath: realPath).update(to: try Self.wanted())
        }
        #expect(claude.ran.withLock { $0 }.isEmpty)
    }

    @Test("No claude on this Mac: nothing to update")
    func noClaude() async {
        await #expect(throws: MoveUpdateFailure(.notInstalled)) {
            try await Self.local(Claude(), found: false).update(to: try Self.wanted())
        }
    }
}
