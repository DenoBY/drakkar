import DrakkarModel
import Foundation
import Testing

@testable import DrakkarServices

/// The claude a server's setup compares with: the one this Mac's agents start, never another the login shell finds.
@Suite("This Mac's facts for a server's setup")
struct MacSetupFactsTests {
    private struct AgentsClaude: AgentLocator {
        let lookupDescription = "zsh -l -c 'command -v claude'"
        let program: URL
        func locate(configuredPath: String?) async -> AgentLocation {
            .found(configuredPath.map { URL(filePath: $0) } ?? program)
        }
        func forget() async {}
        func version(of program: URL) async -> String? { nil }
    }

    private static func installation(configuredPath: String?, runner: FakeProcessRunner) -> ClaudeInstallation {
        ClaudeInstallation(
            locator: AgentsClaude(program: URL(filePath: "/stand-in/fake-claude.sh")),
            configuredPath: configuredPath,
            runner: runner,
            environment: [:]
        )
    }

    private static func claude(answering versions: [String: String]) -> FakeProcessRunner {
        FakeProcessRunner { request in
            guard request.arguments == ["--version"], let version = versions[request.executable] else {
                return ProcessResult(status: 1)
            }
            return ProcessResult(status: 0, stdout: Data("\(version) (Claude Code)\n".utf8))
        }
    }

    @Test("The claude of Settings tells the version and the folder, and no shell is asked")
    func configuredClaude() async throws {
        let runner = Self.claude(answering: ["/replay/claude": "2.1.337", "/stand-in/fake-claude.sh": "2.1.317"])
        let installation = Self.installation(configuredPath: "/replay/claude", runner: runner)

        #expect(await installation.version() == AgentVersion("2.1.337"))
        let claude = try #require(await installation.installed())
        #expect(claude.version == AgentVersion("2.1.337"))
        #expect(claude.folder.path(percentEncoded: false) == "/replay/")
        #expect(runner.requests.allSatisfy { $0.executable != "/bin/zsh" })
    }

    @Test("Without a claude in Settings the one the agents' lookup finds tells the version")
    func lookedUpClaude() async {
        let runner = Self.claude(answering: ["/stand-in/fake-claude.sh": "2.1.317"])
        let claude = await Self.installation(configuredPath: nil, runner: runner).installed()
        #expect(claude?.version == AgentVersion("2.1.317"))
    }

    @Test("A claude that tells no version gives none")
    func silentClaude() async {
        let installation = Self.installation(configuredPath: nil, runner: Self.claude(answering: [:]))
        #expect(await installation.version() == nil)
        #expect(await installation.installed() == nil)
    }
}
