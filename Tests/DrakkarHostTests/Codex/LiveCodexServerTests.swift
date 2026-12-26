import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

/// Runs of the real Codex by a real `drakkar-host` on Linux, with a model of the test's own chosen in the `config.toml`
/// of the server: no account.
///
/// By hand, for a new version of Codex. `DRAKKAR_LIVE_CODEX_SERVER` is a docker container with a user `dev`, whose
/// shell is `/bin/sh` (the one that ends at a file it cannot read), `python3` and `curl`; `/live/drakkar-host` is the host there, `/live/codex` the platform's package of Codex from npm (the
/// folder of its `codex-package.json`). `DRAKKAR_LIVE_CODEX_NO_SANDBOX` is the same with a seccomp profile that forbids
/// user namespaces.
@Suite(
    "Live Codex on a server",
    .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CODEX_SERVER"] != nil),
    .serialized,
    HangGuard(looks: 1000)
)
struct LiveCodexServerTests {
    private struct Server {
        let container: String
        let home = "/home/dev/live-\(UUID().uuidString.prefix(6).lowercased())"
        let client = HostClient(
            identity: HostClient.Identity(
                build: "live",
                client: ClientInfo(kind: .mac, id: "live-codex", name: "Live Codex"),
                requiresExactBuild: false
            )
        )

        private static let docker =
            ["/usr/local/bin/docker", "/Applications/Docker.app/Contents/Resources/bin/docker"]
            .first(where: FileManager.default.isExecutableFile(atPath:)) ?? "docker"

        private func words(_ options: [String], _ command: [String]) -> [String] {
            [Self.docker, "exec"] + options
                + [
                    "-u", "dev", "-w", "/home/dev", "-e", "HOME=\(home)", "-e", "DRAKKAR_HOST_NO_AGENT_UPDATES=1",
                    container,
                ] + command
        }

        @discardableResult
        func run(_ script: String) async throws -> String {
            let words = words([], ["sh", "-c", script])
            let result = try await TestProcesses().run(
                ProcessRequest(executable: words[0], arguments: Array(words.dropFirst()), timeout: .seconds(60))
            )
            return result.stdoutText + result.stderrText
        }

        func start() async throws {
            let model = Data(LiveCodexFrameTests.model.utf8).base64EncodedString()
            try await run(
                """
                config=$HOME/.drakkar-host/codex/config
                version=$HOME/.drakkar-host/codex/versions/0.180.0
                mkdir -p $config $version $HOME/model $HOME/elsewhere
                for platform in linux-arm64 linux-x64; do cp -R /live/codex $version/$platform; done
                echo \(model) | base64 -d >$HOME/model/model.py
                (cd $HOME/model && exec setsid python3 model.py $HOME/model >/dev/null 2>&1 &)
                until [ -s $HOME/model/port ]; do sleep 0.1; done
                port=$(cat $HOME/model/port)
                echo '{"note":"sign-in"}' >$config/auth.json
                printf 'model="gate-model"\\nmodel_provider="gate"\\n[model_providers.gate]\\nname="Gate"\\nbase_url="http://127.0.0.1:%s/v1"\\n' $port >$config/config.toml
                echo home-key >$HOME/elsewhere/key; echo stray-text >/tmp/stray; chmod 644 /tmp/stray
                """
            )
            _ = try await client.connect(
                over: try ProcessTransport(words(["-i"], ["/live/drakkar-host", "proxy", "--stdio"]))
            )
        }

        func stop() async throws {
            await client.disconnect()
            try await run("pkill -u dev -f \"$HOME/\"; pkill -u dev -f '/live/[d]rakkar-host'; rm -rf $HOME /tmp/stray")
        }

        func runAutomation(tools: [String], commands: [String]) async throws -> (run: AutomationRun, outputs: [String])
        {
            var automation = Automation(id: UUID(), name: "Live \(UUID().uuidString.prefix(4))", schedule: .manual)
            automation.agent = .codex
            automation.tools = tools
            automation.showInInbox = .always
            let calls = (try JSONEncoder().encode(commands.map { ["cmd": $0] })).lossyUTF8
            let automations = HostAutomations(client: client)
            _ = try await automations.create(automation, prompt: "CALLS:" + calls)
            _ = try await automations.request(.runNow(automationID: automation.id))
            var ended: AutomationRun?
            _ = await eventually(looks: 600, every: .milliseconds(100)) {
                ended = await automations.runs(of: automation.id).first { $0.status != .running }
                return ended != nil
            }
            let outputs = try await run("cat $HOME/model/outputs; rm -f $HOME/model/outputs")
            return (
                try #require(ended),
                (try? JSONDecoder().decode([String].self, from: Data(outputs.utf8))) ?? [outputs]
            )
        }
    }

    private static func server(_ variable: String) throws -> Server {
        Server(container: try #require(ProcessInfo.processInfo.environment[variable]))
    }

    @Test("Commands read and write the automation's own, reach a network only with Network, and go through the check")
    func frame() async throws {
        let server = try Self.server("DRAKKAR_LIVE_CODEX_SERVER")
        try await server.start()
        let host = "\(server.home)/.drakkar-host"
        let look = [
            "cat PROMPT.md | head -c 6; echo kept >data/kept; cat data/kept; echo t >$TMPDIR/t && cat $TMPDIR/t",
            "cat \(server.home)/elsewhere/key", "cat /tmp/stray; echo x >/tmp/new-stray", "ls \(host)",
            "ls \(host)/machines/*/state", "cat \(host)/codex/config/auth.json", "echo no >planted; ls",
            "curl -sS -m3 http://127.0.0.1:$(echo \(try await server.run("cat $HOME/model/port")))/",
            "cat <<X >data/here\ntext\nX\ncat data/here; env | grep -c -i 'proxy\\|CODEX_API_KEY'; git --version",
        ]
        let (run, told) = try await server.runAutomation(tools: ["bash"], commands: look)
        print("live:", run.status, run.reason ?? "", told)
        try #require(told.count == look.count, "\(run) \(told)")
        #expect(run.status == .done && run.ranBy == .codex)
        #expect(told[0].contains("CALLS:") && told[0].contains("kept") && told[0].contains("\nt\n"))
        let all = told.joined()
        for key in ["home-key", "stray-text", "sign-in", "PONG", "automation-runs"] { #expect(!all.contains(key)) }
        #expect(!told[6].contains("planted\n") && told[8].contains("text"))
        #expect(try await server.run("ls /tmp/new-stray 2>&1").contains("No such file"))

        let (open, reached) = try await server.runAutomation(
            tools: ["bash", "network"],
            commands: [look[7], "getent hosts registry.npmjs.org || echo no-name", look[1]]
        )
        print("live:", open.status, reached)
        #expect(reached.first?.contains("PONG") == true && !reached.joined().contains("home-key"))
        #expect(reached.joined().contains("no-name") == false)

        let (checked, some) = try await server.runAutomation(
            tools: ["bash(git status)"],
            commands: ["ls data", "echo b >data/b", "git --version"]
        )
        print("live:", checked.status, some)
        #expect(checked.status == .done && some.count == 3)
        #expect(some.last?.contains("git version") != true, "\(some)")
        #expect(try await server.run("ls \(host)/machines/*/state/automations/*/data").contains("b\n") == false)

        let session = try #require(run.sessionID)
        let item = try #require(await HostInbox(client: server.client).all()?.first { $0.runID == run.id })
        let launch = try await server.client.call(
            .agentRun,
            AgentRunParams(
                agent: .codex,
                session: .resume(sessionID: session),
                cwd: "/",
                environment: [:],
                size: TerminalSize(cols: 120, rows: 40),
                placement: AgentPlacement(agentID: UUID().uuidString.lowercased(), workspace: nil),
                profile: .automationSession(item: item.id)
            )
        )
        guard case .session(let id) = launch else {
            Issue.record("Not a session: \(launch)")
            return
        }
        let screen = try await TerminalScreen.attach(
            id,
            resume: nil,
            size: TerminalSize(cols: 120, rows: 40),
            on: server.client
        )
        let shown = await eventually(looks: 300, every: .milliseconds(100)) { screen.text.contains("gate-model") }
        let tab = try await server.run(
            "cd \(host)/machines/*/support/codex/tabs && cat *.options *.log; ps -eo pid,args | grep -v ps | cut -c1-300"
        )
        #expect(shown, "\(tab) \(String(screen.text.suffix(800)).debugDescription)")
        #expect(tab.contains("permissions={drakkar=") && tab.contains("on-request"), "\(tab)")
        _ = try? await server.client.call(.terminalClose, TerminalCloseParams(sessionId: id))
        try await server.stop()
    }

    @Test(
        "A server that forbids user namespaces runs nothing, and says what to do",
        .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_CODEX_NO_SANDBOX"] != nil)
    )
    func noSandbox() async throws {
        let server = try Self.server("DRAKKAR_LIVE_CODEX_NO_SANDBOX")
        try await server.start()
        let (run, told) = try await server.runAutomation(tools: ["bash"], commands: ["echo ran >data/ran"])
        print("live:", run.status, run.reason ?? "", told)
        #expect(run.status == .failed && run.reason?.contains("can't start its sandbox") == true)
        #expect(try await server.run("ls $HOME/model/request 2>&1").contains("No such file"))
        try await server.stop()
    }
}
