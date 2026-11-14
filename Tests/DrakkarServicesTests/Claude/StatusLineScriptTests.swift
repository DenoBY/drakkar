import DrakkarCore
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// What the status line input of Claude Code looks like, trimmed to what the tests read.
private let input = #"{"session_id":"s-1","model":{"display_name":"Opus 5.5"},"effort":{"level":"high"}}"#

/// The status line proxy run as Claude Code runs it.
///
/// The input on stdin, Drakkar's settings next to the hooks folder, the user's Claude Code settings in
/// `CLAUDE_CONFIG_DIR`, a real hook server.
/// The requests the server got: pane and model.
private final class Received: Sendable {
    private let list = Mutex<[(agent: String?, model: String?)]>([])

    func add(agent: String?, model: String?) {
        list.withLock { $0.append((agent, model)) }
    }

    var all: [(agent: String?, model: String?)] {
        list.withLock { $0 }
    }
}

@Suite("Status line proxy", .hangGuard)
struct StatusLineScriptTests {
    private final class Setup: Sendable {
        let temp: TempFolder
        let support: AppSupportFolder
        let script: URL
        let claudeConfig: URL
        let server = LocalHookServer(receiver: RecordingHookReceiver(), token: "t0k")
        let received = Received()

        /// Writes the proxy waiting `seconds` for the server's line.
        ///
        /// Far past the app's limit by default: the server answers within the test process, which a
        /// full test run keeps so busy that its reply takes up to a second or two, and a late reply
        /// would leave the model alone where the server's line is checked.
        init(answerWithin seconds: Int = 30) async throws {
            temp = try TempFolder()
            support = AppSupportFolder(url: try temp.folder("support dir"))
            script = try StatusLineScript.write(in: support.url, mode: MacAgentFiles.mode, answerWithin: seconds)
            claudeConfig = try temp.folder("claude config")
            let received = self.received
            await server.provideStatusLine { agent, status in
                received.add(agent: agent, model: status.model)
                return "\u{1B}[97m\(status.model ?? "")\u{1B}[0m | from Drakkar"
            }
        }

        /// Saves Drakkar's settings with `mode`; `nil` leaves the key out, as a user who never chose.
        func choose(_ mode: StatusLineMode?) async throws {
            var settings = Settings()
            settings.statusLines[.claude] = mode
            try await FileSettingsStore(folder: support).save(settings)
        }

        /// Gives the user a `statusLine` of their own: an inline command that prints its stdin's model.
        func giveUserLine() throws {
            let command = #"printf 'mine: %s' "$(/usr/bin/plutil -extract model.display_name raw -o - -)""#
            let settings: [String: Any] = ["statusLine": ["type": "command", "command": command], "model": "opus"]
            let data = try JSONSerialization.data(withJSONObject: settings)
            try temp.write(String(bytes: data, encoding: .utf8) ?? "", to: "claude config/settings.json")
        }

        /// Runs the proxy; `hookURL` defaults to the running server.
        ///
        /// Without a timeout of its own: every wait in the proxy is bounded by curl's limit, and with
        /// Drakkar gone the connection is refused at once, so a deadline here would only time how fast
        /// the machine starts the proxy's programs, past 10 s in a full test run. A proxy that never
        /// ends fails the suite's time limit.
        func run(hookURL: String? = nil, extra: [String: String] = [:]) async throws -> String {
            var url = hookURL
            if url == nil { url = try await server.start().url.absoluteString }
            var environment = [
                "DRAKKAR_HOOK_URL": url ?? "",
                "DRAKKAR_TOKEN": "t0k",
                "DRAKKAR_AGENT_ID": "pane-3",
                "NO_PROXY": "127.0.0.1,localhost",
                "no_proxy": "127.0.0.1,localhost",
                "CLAUDE_CONFIG_DIR": claudeConfig.path(percentEncoded: false),
                "HOME": temp.url.path(percentEncoded: false),
            ]
            environment.merge(extra) { $1 }
            let result = try await SystemProcessRunner(environment: TestEnvironment.inherited).run(
                ProcessRequest(
                    executable: script.path(percentEncoded: false),
                    environment: environment,
                    input: Data(input.utf8)
                )
            )
            #expect(result.succeeded)
            #expect(result.stderr.isEmpty)
            return result.stdoutText
        }

        func requests() -> Int {
            received.all.count
        }
    }

    @Test("Drakkar prints the server's line and the server learns the pane and the input")
    func drakkarMode() async throws {
        let setup = try await Setup()
        try await setup.choose(.drakkar)
        try setup.giveUserLine()
        let output = try await setup.run()
        #expect(output == "\u{1B}[97mOpus 5.5\u{1B}[0m | from Drakkar\n")
        let first = try #require(setup.received.all.first)
        #expect(first.agent == "pane-3")
        #expect(first.model == "Opus 5.5")
        await setup.server.stop()
    }

    @Test("Mine runs the user's own line with the same input and still reports to Drakkar")
    func mineMode() async throws {
        let setup = try await Setup()
        try await setup.choose(.mine)
        try setup.giveUserLine()
        #expect(try await setup.run() == "mine: Opus 5.5")
        #expect(await eventually { setup.requests() == 1 })
        await setup.server.stop()
    }

    @Test("Off prints nothing and still reports to Drakkar")
    func offMode() async throws {
        let setup = try await Setup()
        try await setup.choose(.off)
        try setup.giveUserLine()
        #expect(try await setup.run().isEmpty)
        #expect(await eventually { setup.requests() == 1 })
        await setup.server.stop()
    }

    @Test("Never chosen: Mine when the user has a line, Drakkar when not; Mine without one is Drakkar")
    func defaults() async throws {
        let setup = try await Setup()
        try await setup.choose(nil)
        #expect(try await setup.run() == "\u{1B}[97mOpus 5.5\u{1B}[0m | from Drakkar\n")
        try await setup.choose(.mine)
        #expect(try await setup.run() == "\u{1B}[97mOpus 5.5\u{1B}[0m | from Drakkar\n")
        try setup.giveUserLine()
        try await setup.choose(nil)
        #expect(try await setup.run() == "mine: Opus 5.5")
        await setup.server.stop()
    }

    @Test("Without Drakkar: Mine still prints the user's line, Drakkar the model alone, neither hangs")
    func drakkarGone() async throws {
        let setup = try await Setup()
        try setup.giveUserLine()
        let closed = "http://127.0.0.1:1/hook"
        try await setup.choose(.mine)
        #expect(try await setup.run(hookURL: closed) == "mine: Opus 5.5")
        try await setup.choose(.drakkar)
        #expect(try await setup.run(hookURL: closed) == "Opus 5.5\n")
        #expect(try await setup.run(hookURL: "") == "Opus 5.5\n")
        #expect(setup.requests() == 0)
    }

    @Test("A Drakkar that does not answer in time costs only its line: the model alone")
    func drakkarStuck() async throws {
        let setup = try await Setup(answerWithin: 1)
        await setup.server.provideStatusLine { _, _ in
            try? await Task.sleep(for: .seconds(50))
            return "too late"
        }
        try await setup.choose(.drakkar)
        #expect(try await setup.run() == "Opus 5.5\n")
        await setup.server.stop()
    }

    @Test("A user's line that is the proxy itself prints nothing instead of calling itself")
    func nested() async throws {
        let setup = try await Setup()
        try await setup.choose(.drakkar)
        #expect(try await setup.run(extra: ["DRAKKAR_STATUS_LINE_NESTED": "1"]).isEmpty)
        #expect(setup.requests() == 0)
        await setup.server.stop()
    }
}
