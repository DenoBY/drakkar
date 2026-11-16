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
/// with the key Drakkar filled in, as the server gave it.
enum ServerConnectionCallScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarHost/Connections/ServerConnectionGateway.swift",
            "Sources/DrakkarHost/Tools/HostEngine+ConnectionTools.swift",
            "Sources/DrakkarHost/Claude/HostAgentLaunch.swift",
        ),
        summary:
            "A claude on a Docker server's place of backend starts with ZABBIX_TOKEN bound to backend in its env and "
            + "calls tracker, a stdio MCP server bound to backend, with connection_call through the server's gateway: "
            + "the answer holds the key Drakkar filled in",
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
            let version = try s.found(try await store.thisMacMoveClaude?.version(), "this Mac's claude version")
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
            _ = try await HostPlaces(client: client).open(store.projectId(ofProjectAt: repo), at: checkout)
            let place = ProjectPlace(hostId: id, path: URL(filePath: checkout, directoryHint: .isDirectory))
            store.addPlace(place, toProjectAt: repo)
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
            let place = try s.found(project.placeStores.first, "the place")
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
    }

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
