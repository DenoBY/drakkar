#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// An agent on a server calls a connection bound to its project through the server's gateway, and starts with the
/// plain secret bound to it in its environment.
///
/// backend has a place on the server; tracker, a stdio MCP server whose script lives on the server, and ZABBIX_TOKEN
/// are bound to backend on this Mac, and Sync connections puts them there, bound to the place. New claude tab of the
/// place's main starts the agent there: ZABBIX_TOKEN is in its environment, and `connection_call` of tracker answers
/// with the key Drakkar filled in, as the server gave it. Broken there, tracker's next call fails on the server, and
/// this Mac tells it and shows it in tracker's card as it would its own.
enum ServerConnectionCallScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarHost/Connections/ServerConnectionGateway.swift",
            "Sources/DrakkarHost/Tools/HostEngine+ConnectionTools.swift",
            "Sources/DrakkarHost/Claude/HostAgentLaunch.swift",
            "Sources/DrakkarHost/Connections/HostMCPChannels.swift",
            "Sources/DrakkarHost/Connections/ServerConnectionCalls.swift",
            "Sources/DrakkarHost/Tools/HostEngine+ConnectionCalls.swift",
            "Sources/DrakkarProtocol/Connections/ConnectionCallNews.swift",
            "Sources/DrakkarState/Automations/ServerConnectionCallFeeds.swift",
        ),
        summary:
            "A claude on a Docker server's place of backend starts with ZABBIX_TOKEN bound to backend in its env and "
            + "calls tracker, a stdio MCP server bound to backend, with connection_call through the server's gateway: "
            + "the answer holds the key Drakkar filled in; tracker broken there, the next call is told once and shows "
            + "in tracker's card as claude in backend on the server, and a call that gets through ends it",
        launches: 2,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        if s.launch == 1 {
            try await ServerConnectScenario.connect(server, s: s)
        } else {
            try await call(on: server, s: s)
        }
    }

    /// What the server's claude prints when it starts.
    private static let banner = "Fake claude on the server"
    /// Where tracker's script lies on the server.
    private static let script = "/tmp/drakkar-scenario-tracker.sh"
    /// Where the server's host keeps the copy of this Mac's connections.
    private static let folder = "~/.drakkar-host/state/connections"

    private static func call(on server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        try await s.prepare("Claude Code on \(server.name) as on this Mac, that reads its env and calls Drakkar") {
            let version = try s.found(
                try await store.serverPlaces.thisMacMoveAgent(.claude)?.version(),
                "this Mac's claude version"
            )
            _ = try await server.run(plantedClaude(version.description))
            let encoded = Data(trackerScript.utf8).base64EncodedString()
            _ = try await server.run("echo '\(encoded)' | base64 -d > \(script) && chmod 755 \(script)")
        }
        let checkout = try await s.prepare("A checkout of backend on \(server.name)") {
            try await server.run(
                "mkdir -p projects/backend && cd projects/backend && git init -q -b main"
                    + " && git -c user.name=Scenario -c user.email=scenario@drakkar.dev commit -q --allow-empty"
                    + " -m 'Start backend' && pwd"
            )
        }
        let repo = try await s.prepare("backend on this Mac") { try await s.disk.makeRepository("backend") }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        var hostId: HostID?
        try await s.step("Wait for \(server.name) to answer", within: .seconds(60)) {
        } expect: {
            hostId = try s.found(store.machines.reached[server.name], "\(server.name) answering").hostId
        }
        try await s.prepare("backend has a place on \(server.name), as Add to leaves it") {
            let id = try s.found(hostId, "the host id of \(server.name)")
            let client = try s.found(store.machines.link(of: server.name)?.client, "the client of \(server.name)")
            _ = try await HostPlaces(client: client).open(
                store.knownProjects.projectId(ofProjectAt: repo),
                at: checkout
            )
            let place = ProjectPlace(hostId: id, path: URL(filePath: checkout, directoryHint: .isDirectory))
            store.knownProjects.addPlace(place, toProjectAt: repo)
        }
        try await s.prepare(
            "tracker, a stdio server on \(server.name) that answers with its KEY, and ZABBIX_TOKEN, both bound to "
                + "backend; Sync connections on, as the user turned it on in Settings › Machines"
        ) {
            let connections = store.connections
            let tracker = MCPStdioServer(command: script, env: ["KEY": "${KEY}"])
            try await connections.save(Connection(name: "tracker", kind: .mcpStdio(tracker)), replacing: nil)
            try await connections.setValue("tracker-key-42", for: "KEY", in: "tracker")
            try await connections.save(try Connection.secret(name: "ZABBIX_TOKEN"), replacing: nil)
            try await connections.setValue("zbx-7", for: "ZABBIX_TOKEN", in: "ZABBIX_TOKEN")
            let binding = ConnectionBinding(projects: [project.project.root.path(percentEncoded: false)])
            try await connections.bind(connection: "tracker", to: binding, notifying: false)
            try await connections.bind(connection: "ZABBIX_TOKEN", to: binding, notifying: false)
            store.machines.update(server.name) { $0.syncConnections = true }
        }
        try await s.step("Wait for both on \(server.name), bound to the place", within: .seconds(60)) {
        } expect: {
            _ = try await server.run("test -f \(folder)/secrets/ZABBIX_TOKEN/ZABBIX_TOKEN.json")
            _ = try await server.run("test -f \(folder)/secrets/tracker/KEY.json")
            let bound = try await server.run("grep -c '\(checkout)' \(folder)/connections.json || true")
            try s.check(bound != "0", "the place's folder in the bindings there", got: bound)
        }

        try await s.step("Look at the sidebar", within: .seconds(30)) {
        } expect: {
            _ = try ServerPlaceScenario.mainRow(on: server.name, in: window)
        }
        let newAgent = "New \(AgentKind.defaultAgent.name) tab"
        try await s.step("Click main on \(server.name)") {
            try ServerPlaceScenario.clickMain(on: server.name, in: window, s: s)
        } expect: {
            _ = try s.ui.menuItem(newAgent, in: window)
        }
        var started: PaneModel?
        try await s.step("Click \(newAgent)", within: .seconds(60)) {
            try s.user.press(try s.ui.menuItem(newAgent, in: window))
        } expect: {
            let place = try s.found(project.places.stores.first, "the place")
            let pane = try s.found(place.tabs.first?.orderedPanes.first, "the agent's pane on \(server.name)")
            try s.check(pane.serverSession != nil, "its session on \(server.name)", got: "none yet")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(banner), "its banner", got: s.tail(screen))
            started = pane
        }
        let pane = try s.found(started, "the agent's pane")
        try await s.step("Ask the agent for ZABBIX_TOKEN", within: .seconds(30)) {
            s.user.type("env ZABBIX_TOKEN\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("Env ZABBIX_TOKEN: zbx-7"), "ZABBIX_TOKEN of the agent", got: s.tail(screen))
        }
        try await s.step("Have the agent call tracker's echo with connection_call", within: .seconds(60)) {
            s.user.type("call\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(
                screen.contains("Answer: key tracker-key-42"),
                "the answer as the server gave it, the key filled in",
                got: s.tail(screen)
            )
        }
        await s.shot("called", of: window)
        try await failedCall(on: server, pane: pane, window: window, s: s)
    }

    /// tracker stops starting on the server: the agent's next call fails there, the Mac tells it once and shows it in
    /// tracker's card, named after the server, and a call that gets through there ends it.
    private static func failedCall(
        on server: ScenarioServer,
        pane: PaneModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        let connections = s.app.store.connections
        try await setKey(
            "tracker-key-43",
            script: brokenScript,
            "tracker breaks on \(server.name): its program exits with 3 before it answers; the user sets a new KEY, "
                + "which starts it anew",
            on: server,
            s: s
        )
        var told: NoticeView?
        try await s.step("Have the agent call tracker again", within: .seconds(60)) {
            s.user.type("call\n", in: window)
        } expect: {
            told = try s.notice("tracker: last call failed", saying: "Exited with code 3", in: window)
            let call = try s.found(connections.failedCalls["tracker"], "tracker's failed call")
            try s.check(
                call.caller == "\(AgentKind.defaultAgent.name) in backend on \(server.name)",
                "the agent and the server as the caller",
                got: call.caller ?? "none"
            )
            try s.check(
                call.failure?.output == "tracker: no database here",
                "what the server wrote to stderr",
                got: call.failure?.output ?? "none"
            )
        }
        var opened: NSWindow?
        try await s.step("Click Open in the notice") {
            let notice = try s.found(told, "the notice")
            try s.user.press(try s.ui.button("Open", in: window, inside: notice))
        } expect: {
            let settings = try s.ui.settingsWindow()
            let line = "Last call failed · just now — Exited with code 3"
            try s.check(s.ui.showsText(line, in: settings), "“\(line)”", got: "not shown")
            let who = "\(AgentKind.defaultAgent.name) in backend on \(server.name) called it at "
            try s.check(s.ui.showsText(startingWith: who, in: settings), "“\(who)…” in the box", got: "not shown")
            opened = settings
        }
        let settings = try s.found(opened, "the Settings window")
        await s.shot("server-call-failed", of: settings)

        try await setKey(
            "tracker-key-44",
            script: trackerScript,
            "tracker mended on \(server.name), and a new KEY that starts it anew",
            on: server,
            s: s
        )
        try await s.step("Have the agent call tracker once more", within: .seconds(60)) {
            s.user.type("call\n", in: window)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("Answer: key tracker-key-44"), "the answer", got: s.tail(screen))
            try s.check(connections.failedCalls["tracker"] == nil, "the failure ended", got: "still shown")
            try s.check(!s.ui.showsText(startingWith: "Last call failed", in: settings), "the box gone", got: "shown")
            let center = s.app.store.noticeCenter
            let stacks = s.app.store.appWindows.windows.flatMap { center.stack(in: .project($0.id)) }
            let told = (center.history + center.stack(in: .settings) + stacks).filter { notice in
                if case .automation(.callFailed(connection: "tracker", _)) = notice.content { true } else { false }
            }
            try s.check(told.count == 1, "one notice of the failure", got: "\(told.count)")
        }
    }

    /// Puts `script` in tracker's place on the server and sets its KEY to `key`, then waits for the server to get the
    /// value: a new value starts tracker anew at the next call.
    private static func setKey(
        _ key: String,
        script: String,
        _ what: String,
        on server: ScenarioServer,
        s: ScenarioContext
    ) async throws {
        let file = "\(folder)/secrets/tracker/KEY.json"
        var before = ""
        try await s.prepare(what) {
            before = try await server.run("cat \(file)")
            let encoded = Data(script.utf8).base64EncodedString()
            _ = try await server.run("echo '\(encoded)' | base64 -d > \(Self.script) && chmod 755 \(Self.script)")
            try await s.app.store.connections.setValue(key, for: "KEY", in: "tracker")
        }
        try await s.step("Wait for the new KEY on \(server.name)", within: .seconds(60)) {
        } expect: {
            let now = try await server.run("cat \(file)")
            try s.check(now != before, "the new value there", got: "the old one")
        }
    }

    /// A tracker that ends at once, saying why.
    private static let brokenScript = """
        #!/bin/sh
        echo "tracker: no database here" >&2
        exit 3

        """

    /// A stdio MCP server that answers each call with the `KEY` it was started with.
    private static let trackerScript = #"""
        #!/bin/sh
        reply() { printf '{"jsonrpc":"2.0","id":%s,"result":%s}\n' "$id" "$1"; }
        while IFS= read -r line; do
          id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
          case "$line" in
            *initialized*) ;;
            *initialize*) reply '{"protocolVersion":"2025-06-18","capabilities":{},"serverInfo":{"name":"t","version":"1"}}' ;;
            *tools*list*) reply '{"tools":[{"name":"echo","description":"Echoes","inputSchema":{"type":"object"}}]}' ;;
            *tools*call*) reply "{\"content\":[{\"type\":\"text\",\"text\":\"key $KEY\"}]}" ;;
          esac
        done

        """#

    /// A Claude Code of `version` for the server's host, signed in, that prints ``banner``; `env <name>` prints that
    /// variable of its environment, `call` calls tracker's echo through Drakkar's `/mcp` with busybox's wget, as an
    /// agent's MCP client would, and prints the text of the answer.
    private static func plantedClaude(_ version: String) -> String {
        let body =
            #"{"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"connection_call","#
            + #""arguments":{"connection":"tracker","tool":"echo","arguments":{}}}}"#
        let program = #"""
            #!/bin/sh
            case "$1" in
            --version) echo '\#(version) (Claude Code)' ;;
            auth) echo '{"loggedIn":true,"authMethod":"claude.ai"}' ;;
            *)
                echo '\#(banner)'
                while IFS= read -r line; do
                    case "$line" in
                    "env "*) echo "Env ${line#env }: $(printenv "${line#env }" || echo unset)" ;;
                    call)
                        answer=$(wget -q -O - --header 'Content-Type: application/json' \
                            --header "X-Drakkar-Token: $DRAKKAR_TOKEN" --header "X-Drakkar-Agent: $DRAKKAR_AGENT_ID" \
                            --post-data '\#(body)' "${DRAKKAR_HOOK_URL%/hook}/mcp" 2>&1)
                        echo "Answer: $(printf '%s' "$answer" | sed -n 's/.*"text":"\([^"]*\)".*/\1/p')"
                        ;;
                    *) echo "said: $line" ;;
                    esac
                done
                ;;
            esac
            """#
        let encoded = Data(program.utf8).base64EncodedString()
        return "for platform in linux-arm64-musl linux-x64-musl linux-arm64 linux-x64; do "
            + "folder=~/.drakkar-host/claude/versions/\(version)/$platform && mkdir -p $folder "
            + "&& echo '\(encoded)' | base64 -d > $folder/claude && chmod 755 $folder/claude; done"
    }
}
#endif
