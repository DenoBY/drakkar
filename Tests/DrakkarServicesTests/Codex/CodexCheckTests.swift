import DrakkarModel
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Whether Codex can start")
struct CodexCheckTests {
    private static let path = "/Users/dev/.local/bin/codex"
    private static let signedOut = #"{"id":2,"result":{"account":null,"requiresOpenaiAuth":true}}"#
    private static let ownProvider = #"{"id":2,"result":{"account":null,"requiresOpenaiAuth":false}}"#

    private static let keyed = #"{"id":2,"result":{"account":{"type":"apiKey"},"requiresOpenaiAuth":true}}"#

    /// Asks a Codex that prints `version`, and the `account` when `codex login status` says it has none.
    private static func check(
        version: String = "codex-cli 0.180.0",
        account: String? = nil,
        depth: AgentCheckDepth = .start,
        isInstalled: Bool = true
    ) async -> AgentCheck {
        let runner = FakeProcessRunner { request in
            switch request.arguments.last {
            case "--version": ProcessResult(status: 0, stdout: Data(version.utf8))
            case "status": ProcessResult(status: account == nil ? 0 : 1, stdout: Data())
            case "-f": ProcessResult(status: 0, stdout: Data((account ?? "").utf8))
            default: ProcessResult(status: 0, stdout: Data((isInstalled ? path : "").utf8))
            }
        }
        let locator = LoginShellAgentLocator.codex(runner: runner, home: URL(filePath: "/Users/dev")) {
            isInstalled && $0 == path
        }
        return await CodexAdapter(
            locator: locator,
            writeFiles: { _, _ in throw CancellationError() },
            writeAutomationFiles: { _ throws(AgentHeadlessRefusal) in
                throw AgentHeadlessRefusal(cause: .programNotFound, description: "none")
            }
        ).check(configuredPath: nil, depth: depth)
    }

    @Test("A signed-in Codex of a version Drakkar knows is ready")
    func ready() async {
        #expect(await Self.check() == .ready(FoundAgent(program: URL(filePath: Self.path), version: "0.180.0")))
    }

    @Test("An older version can't start; a pre-release counts as its release")
    func tooOld() async throws {
        let found = FoundAgent(program: URL(filePath: Self.path), version: "0.171.2")
        let minimum = try #require(AgentVersion("0.180.0"))
        #expect(await Self.check(version: "codex-cli 0.171.2") == .unready(.tooOld(found, minimum: minimum)))
        #expect(await Self.check(version: "codex-cli 0.180.0-alpha.3").found?.version == "0.180.0-alpha.3")
    }

    @Test("Without an account it has to sign in first, unless its model provider needs none or it does not tell")
    func signedOut() async {
        let found = FoundAgent(program: URL(filePath: Self.path), version: "0.180.0")
        #expect(await Self.check(account: Self.signedOut) == .unready(.signedOut(found)))
        #expect(await Self.check(account: Self.ownProvider) == .ready(found))
        #expect(await Self.check(account: Self.keyed) == .ready(found))
        #expect(await Self.check(account: "") == .ready(found))
    }

    @Test("A missing Codex tells how it was looked up")
    func notFound() async {
        let missing = AgentUnready.notFound(configuredPath: nil, lookup: "zsh -l -c 'command -v codex'")
        #expect(await Self.check(isInstalled: false) == .unready(missing))
    }
}
