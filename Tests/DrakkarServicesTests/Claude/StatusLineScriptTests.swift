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
/// The input on stdin, the user's Claude Code settings in `CLAUDE_CONFIG_DIR`, a real hook server.
@Suite("Status line proxy", .hangGuard)
struct StatusLineScriptTests {
    private final class Setup: Sendable {
        let temp: TempFolder
        let support: AppSupportFolder
        let script: URL
        let claudeConfig: URL
        let receiver = RecordingHookReceiver()
        let server: LocalHookServer

        init() throws {
            temp = try TempFolder()
            support = AppSupportFolder(url: try temp.folder("support dir"))
            script = try StatusLineScript.write(in: support.url)
            claudeConfig = try temp.folder("claude config")
            server = LocalHookServer(receiver: receiver, token: "t0k")
        }

        /// Writes Drakkar's settings with the status line mode an older version saved: `off` there hid the user's line.
        func keepOldOffMode() throws {
            try temp.write(#"{"claudeStatusLine":"off"}"#, to: "support dir/\(FileSettingsStore.fileName)")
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
            receiver.statusLines.withLock { $0.count }
        }
    }

    @Test("Without a line of the user's it prints nothing, and the input goes to Drakkar's status bar with the pane")
    func withoutUserLine() async throws {
        let setup = try Setup()
        #expect(try await setup.run().isEmpty)
        #expect(await eventually { setup.requests() == 1 })
        #expect(setup.receiver.statusLines.withLock { $0 } == [Data(input.utf8)])
        #expect(setup.receiver.statusLinePanes.withLock { $0 } == ["pane-3"])
        await setup.server.stop()
    }

    @Test("Runs the user's own line with the same input and still reports to Drakkar")
    func userLine() async throws {
        let setup = try Setup()
        try setup.giveUserLine()
        #expect(try await setup.run() == "mine: Opus 5.5")
        #expect(await eventually { setup.requests() == 1 })
        await setup.server.stop()
    }

    @Test("Off saved by an older version no longer hides the user's line")
    func oldOffIgnored() async throws {
        let setup = try Setup()
        try setup.keepOldOffMode()
        try setup.giveUserLine()
        #expect(try await setup.run() == "mine: Opus 5.5")
        await setup.server.stop()
    }

    @Test("Without Drakkar: the user's line still prints and nothing hangs")
    func drakkarGone() async throws {
        let setup = try Setup()
        #expect(try await setup.run(hookURL: "").isEmpty)
        try setup.giveUserLine()
        #expect(try await setup.run(hookURL: "http://127.0.0.1:1/hook") == "mine: Opus 5.5")
        #expect(try await setup.run(hookURL: "") == "mine: Opus 5.5")
        #expect(setup.requests() == 0)
    }

    @Test("A user's line that is the proxy itself prints nothing instead of calling itself")
    func nested() async throws {
        let setup = try Setup()
        try setup.giveUserLine()
        #expect(try await setup.run(extra: ["DRAKKAR_STATUS_LINE_NESTED": "1"]).isEmpty)
        #expect(setup.requests() == 0)
        await setup.server.stop()
    }
}
