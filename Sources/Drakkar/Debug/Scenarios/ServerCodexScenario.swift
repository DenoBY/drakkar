#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

enum ServerCodexScenario {
    private static let home = "~/.drakkar-host/codex/config"
    private static let login = "~/fake-login.json"
    private static let code = "FAKE-C0DE1"
    private static let banner = "Fake codex"
    private static let trustQuestion = "Trust this folder?"

    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarHost/Agents/Setup/",
            "Sources/DrakkarHost/Codex/Setup/",
            "Sources/DrakkarHost/Codex/AgentFiles/",
            "Sources/DrakkarHost/Codex/Move/",
            "Sources/DrakkarHost/Move/SessionMover.swift",
            "Sources/DrakkarHost/Codex/Headless/",
            "Sources/DrakkarHostLinux/Codex/",
            "Sources/DrakkarHostLinux/Process/OwnProcesses.swift",
            "Sources/DrakkarModel/Agents/AgentServerSetup.swift",
            "Sources/DrakkarState/MachineScreens/AgentSignInModel.swift",
            "Sources/DrakkarUI/Machines/AgentSignInView.swift",
            "Sources/DrakkarMachineLink/ServerSetter.swift",
            "Sources/DrakkarState/Project/Places/ProjectMachineAgents.swift",
            "Sources/Drakkar/MacAgentPrograms.swift",
            "Scripts/fake-codex.py",
            "Tests/DrakkarHostTests/Fixtures/linux-host/scenario.Dockerfile",
        ),
        summary:
            "Codex and Claude on a Docker server: Requirements offers both, each has its sign-in; OpenAI refuses the "
            + "server and Try again gets a code, which signs in by itself once entered; the server's page has a line for "
            + "each, and an expired Codex sign-in leaves the server online; another program there gets nothing from "
            + "Drakkar's sockets; a tab of Codex there asks about the folder, "
            + "tells its status, and goes on after the link was lost; a workspace of this Mac moves there with its Codex, "
            + "which goes on with the same session; an automation of Codex there asks in the Inbox, "
            + "goes on in a terminal and by an answer; Ask and Scratch offer Codex there",
        launches: 2,
        needsServer: true,
        serverRunsAgents: true,
        otherAgents: [.codex],
        timeLimit: .seconds(240)
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        if s.launch == 1 {
            try await setUp(server, s: s)
        } else {
            try await work(on: server, s: s)
        }
    }

    // MARK: - The setup

    private static func setUp(_ server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        try await s.prepare("Claude Code signed in and Codex refused by OpenAI on \(server.name)") {
            let version = try s.found(
                try await store.serverPlaces.thisMacMoveAgent(.claude)?.version(),
                "this Mac's claude version"
            )
            _ = try await server.run(ServerScratchScenario.plantedClaude(version.description))
            try await plantCodex(on: server)
            _ = try await server.run("echo '{\"refused\":true}' > \(login)")
        }
        let window = try await ServerConnectScenario.reachRequirements(server, s: s)
        try await s.step("Look at the agents of this Mac on Requirements", within: .seconds(20)) {
        } expect: {
            for text in ["Agents on the server", "Claude Code", "Codex", "Claude sign-in", "Codex sign-in"] {
                try s.check(s.ui.showsText(text, in: window), "“\(text)”", got: "not there")
            }
        }
        await s.shot("requirements", of: window)
        try await s.step("Click Install", within: .seconds(90)) {
            try s.user.press(try ServerConnectScenario.installButton(in: window, s: s))
        } expect: {
            try s.check(s.ui.showsText("Install Codex 0.180.0", in: window), "Codex installed", got: "not yet")
            try s.check(try button("Continue", in: window, s: s).isEnabled, "Continue enabled", got: "disabled")
        }
        await s.shot("installed", of: window)
        try await s.step("Click Continue", within: .seconds(20)) {
            try s.user.press(try button("Continue", in: window, s: s))
        } expect: {
            let shown = s.ui.accessibleElements(in: window).map(\.name).joined(separator: " | ")
            try s.check(s.ui.showsText("Sync my Claude instructions to the server", in: window), "Claude", got: shown)
            try s.check(s.ui.showsText("Sync connections to the server", in: window), "connections", got: shown)
            try s.check(try button("Continue", in: window, s: s).isEnabled, "Claude signed in", got: "not yet")
        }
        try await s.step("Click Continue: Codex's turn, which OpenAI refuses", within: .seconds(30)) {
            try s.user.press(try button("Continue", in: window, s: s))
        } expect: {
            try s.check(s.ui.showsText("OpenAI refused this server (403)", in: window), "the refusal", got: "not yet")
            try s.check(s.ui.showsText("Another proxy for this server", in: window), "a proxy", got: "not there")
            _ = try button("Skip", in: window, s: s)
        }
        await s.shot("codex-refused", of: window)
        try await s.prepare("OpenAI answers \(server.name) now, as through a proxy") {
            _ = try await server.run("echo '{}' > \(login)")
        }
        try await s.step("Click Try again", within: .seconds(30)) {
            try s.user.press(try button("Try again", in: window, s: s))
        } expect: {
            try s.check(s.ui.showsText(code, in: window), "the code", got: "not yet")
            _ = try button("Copy and open page", in: window, s: s)
            try s.check(s.ui.showsText("auth.openai.com/codex/device", in: window), "its page", got: "not there")
        }
        await s.shot("codex-code", of: window)
        try await s.step("The code is entered in the browser", within: .seconds(30)) {
            _ = try await server.run("echo '{\"entered\":true}' > \(login)")
        } expect: {
            let saved = try SavedMachines.read(in: s.root).servers.first
            try ScenarioCheckFailure.requireEqual(saved?[.codex]?.signInMethod, .account, "how Codex signed in")
            try s.check(saved?.setupFinished == true, "the setup finished", got: "not yet")
            try s.check(s.ui.showsText("Key for this server", in: window), "Git access next", got: "not yet")
        }
        try await s.step("Press Esc") {
            s.user.postKey("\u{1b}", [], in: window)
        } expect: {
            try s.check(!s.ui.showsText("Set up server", in: window), "the setup closed", got: "still up")
        }
        let machines = try await ServerConnectScenario.openMachines(
            from: window,
            server: server,
            status: "online",
            s: s
        )
        try await s.step("Look at \(server.name)'s page", within: .seconds(30)) {
        } expect: {
            try s.check(
                s.ui.showsText("ChatGPT account · sam@example.com", in: machines),
                "Codex's sign-in",
                got: "not there"
            )
            try s.check(s.ui.showsText("0.180.0 · same as this Mac", in: machines), "its version", got: "not there")
        }
        await s.shot("page", of: machines)
        try await s.quitForNextLaunch(from: window)
    }

    private static func plantCodex(on server: ScenarioServer) async throws {
        let scripts = URL(filePath: ProcessInfo.processInfo.environment["DRAKKAR_FAKE_CLAUDE"] ?? "")
            .deletingLastPathComponent()
        for (file, name) in [("fake-codex.sh", "codex"), ("fake-codex.py", "fake-codex.py")] {
            let text = try Data(contentsOf: scripts.appending(path: file)).base64EncodedString()
            for platform in ["linux-arm64", "linux-x64"] {
                let folder = "~/.drakkar-host/codex/versions/0.180.0/\(platform)/bin"
                _ = try await server.run(
                    "mkdir -p \(folder) && echo '\(text)' | base64 -d > \(folder)/\(name) && chmod 755 \(folder)/\(name)"
                )
            }
        }
    }

    private static func button(_ title: String, in window: NSWindow, s: ScenarioContext) throws -> AccessibleElement {
        try s.found(s.ui.accessibleButtons(title, in: window).last, "“\(title)”")
    }

    // MARK: - A tab there

    private static func refuseStrangers(on server: ScenarioServer, s: ScenarioContext) async throws {
        let client = try s.found(s.app.store.machines.link(of: server.name)?.client, "the client of \(server.name)")
        var session: TerminalSessionID?
        try await s.step("A shell runs on \(server.name)", within: .seconds(20)) {
            let opened = try await client.call(
                .terminalOpen,
                TerminalOpenParams(
                    cwd: nil,
                    command: ["/bin/sh"],
                    environment: [:],
                    size: TerminalSize(cols: 80, rows: 24)
                )
            )
            if case .session(let id) = opened { session = id }
        } expect: {
            _ = try s.found(session, "its session")
        }
        let id = try s.found(session, "its session")
        var told = ""
        try await s.step("Another program there calls Drakkar and the shell", within: .seconds(20)) {
            let script = Data(stranger.utf8).base64EncodedString()
            told = try await server.run(
                "echo '\(script)' | base64 -d > stranger.py"
                    + " && python3 stranger.py ~/.drakkar-host/machines/*/run \(id.rawValue)"
            )
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                told.split(separator: "\n").map(String.init),
                ["host.initialize answered", "power.status -32007", "session.hello closed"],
                "the answers"
            )
        }
        try await s.step("The shell ends, and the log told of the refusal", within: .seconds(20)) {
            _ = try await client.call(.terminalClose, TerminalCloseParams(sessionId: id))
            told = try await server.run("grep -c 'not one of Drakkar' ~/.drakkar-host/logs/drakkar-host.log")
        } expect: {
            try ScenarioCheckFailure.requireEqual(told, "1", "its lines in the log")
        }
    }

    private static let stranger = """
        import json, socket, struct, sys
        run, session = sys.argv[1:]
        client = {"kind": "mac", "id": "stranger", "name": "stranger"}
        hello = {"protocolVersion": 1, "build": "stranger", "client": client, "capabilities": [],
                 "connection": "00000000-0000-4000-8000-000000000001"}
        def read(stream, count):
            data = stream.read(count)
            if len(data) < count: sys.exit("the connection ended in a frame")
            return data
        def call(connection, stream, number, method, params):
            body = json.dumps({"jsonrpc": "2.0", "id": number, "method": method, "params": params}).encode()
            try: connection.sendall(struct.pack(">IB", len(body) + 1, 1) + body)
            except BrokenPipeError: return print(method, "closed")
            while True:
                try: head = stream.read(5)
                except ConnectionResetError: head = b""
                if not head: return print(method, "closed")
                length, kind = struct.unpack(">IB", head)
                answer = read(stream, length - 1)
                if kind == 1 and json.loads(answer).get("id") == number:
                    return print(method, json.loads(answer).get("error", {}).get("code", "answered"))
        def connect(path):
            connection = socket.socket(socket.AF_UNIX)
            connection.settimeout(10)
            connection.connect(path)
            return connection, connection.makefile("rb")
        host = connect(run + "/daemon.sock")
        call(*host, 1, "host.initialize", hello)
        call(*host, 2, "power.status", {})
        call(*connect(run + "/sessions/" + session + ".sock"), 1, "session.hello", {"sessionProtocolVersion": 1})
        """

    private static func work(on server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        let repo = try await s.prepare("sundial on this Mac") { try await s.disk.makeRepository("sundial") }
        let folder = try await s.prepare("The same sundial on \(server.name), which Codex was never told of") {
            _ = try await server.run("echo '{}' > \(home)/fake-trust.json")
            let bundle = repo.deletingLastPathComponent().appending(path: "sundial.bundle")
            try await s.disk.git(["bundle", "create", "-q", bundle.path(percentEncoded: false), "--all"], in: repo)
            let bytes = try Data(contentsOf: bundle).base64EncodedString()
            return try await server.run(
                "mkdir -p projects && echo '\(bytes)' | base64 -d > sundial.bundle"
                    + " && git clone -q -b main sundial.bundle projects/sundial && cd projects/sundial && pwd"
            )
        }
        let window = try await s.openProject(repo)
        var hostId: HostID?
        try await s.step("Wait for \(server.name) to answer", within: .seconds(60)) {
        } expect: {
            hostId = try s.found(store.machines.reached[server.name], "\(server.name) answering").hostId
        }
        try await s.prepare("sundial has a place on \(server.name), as Add to leaves it") {
            let id = try s.found(hostId, "the host id of \(server.name)")
            let client = try s.found(store.machines.link(of: server.name)?.client, "the client of \(server.name)")
            _ = try await HostPlaces(client: client).open(store.knownProjects.projectId(ofProjectAt: repo), at: folder)
            let place = ProjectPlace(hostId: id, path: URL(filePath: folder, directoryHint: .isDirectory))
            store.knownProjects.addPlace(place, toProjectAt: repo)
        }
        try await refuseStrangers(on: server, s: s)
        let project = try s.ui.project(at: repo)
        try await CodexTabScenario.waitUntilFound(.codex, s: s)
        try await s.step("Click + of the tab strip", within: .seconds(30)) {
            try s.user.press(try s.ui.tabStrip(in: window).newTab)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                s.ui.menuItems(in: window).map { $0.accessibilityLabel() ?? "" },
                ["Claude", "Codex", "Shell", "Claude", "Codex", "Shell"],
                "the agents of this Mac and of \(server.name)"
            )
        }
        await s.shot("menu", of: window)
        var opened: PaneModel?
        try await s.step("Click Codex under \(server.name.uppercased())", within: .seconds(60)) {
            try s.user.press(try s.found(s.ui.menuItems(in: window).dropLast().last, "Codex on \(server.name)"))
        } expect: {
            let place = try s.found(project.places.stores.first, "the store of the place")
            let pane = try s.found(place.tabs.first?.agentPane, "its agent")
            try requireScreen(trustQuestion, of: pane, s: s)
            try CodexTabScenario.requireStatus(.needsYou, of: pane, s: s)
            opened = pane
        }
        let codex = try s.found(opened, "the Codex on \(server.name)")
        await s.shot("trust", of: window)
        try await s.step("Press ↵", within: .seconds(30)) {
            try s.requireTyping(into: codex, in: window)
            s.user.pressInFocus("\r", [], in: window)
        } expect: {
            try requireScreen(banner, of: codex, s: s)
        }
        try await s.step("Type “work”", within: .seconds(20)) {
            s.user.type("work\n", in: window)
        } expect: {
            try requireScreen("Working.", of: codex, s: s)
            try CodexTabScenario.requireStatus(.working, of: codex, s: s)
        }
        try await loseLink(to: server, codex: codex, window: window, s: s)
        try await s.step("Type “done”", within: .seconds(20)) {
            s.user.type("done\n", in: window)
        } expect: {
            try requireScreen("Done.", of: codex, s: s)
            try CodexTabScenario.requireStatus(.done, of: codex, s: s)
        }
        await s.shot("tab", of: window)
        try await moveWorkspace(of: project, to: server, window: window, s: s)
        let client = try s.found(store.machines.link(of: server.name)?.client, "the client of \(server.name)")
        let run = InboxRun(s: s, window: window, project: project, repo: repo, morningID: UUID(), chatsID: UUID())
        try await automate(run, on: server, client: client)
        try await askAndScratch(on: server, window: window, project: project, s: s)
        try await expire(on: server, codex: codex, window: window, s: s)
    }

    // MARK: - Without a tab

    private static func automate(_ run: InboxRun, on server: ScenarioServer, client: HostClient) async throws {
        let s = run.s
        let automations = s.app.store.automations
        let id = UUID()
        try await s.prepare("An automation of Codex on \(server.name) that may run git log alone") {
            var automation = Automation(id: id, name: "Importer watch", schedule: .manual)
            automation.agent = .codex
            automation.tools = ["bash(git log)"]
            automation.showInInbox = .always
            _ = try await HostAutomations(client: client).create(automation, prompt: "Watch.")
        }
        var row: String?
        try await s.step("Look at the automations: the server's is there", within: .seconds(30)) {
        } expect: {
            row = try s.found(automations.entries.first { $0.automation?.id == id }?.slug, "its row")
        }
        let slug = try s.found(row, "its row")
        let item = try await CodexAutomationsScenario.runs(run, slug: slug)
        try await s.step("Click Continue in terminal: Codex goes on there with its session", within: .seconds(60)) {
            try s.user.press(try run.iconButton("Continue in terminal"))
        } expect: {
            let pane = try s.found(run.panes.pane(ofItem: item.id), "the item's pane")
            try ScenarioCheckFailure.requireEqual(pane.kind, .codex, "the pane's agent")
            try s.check(pane.serverSession != nil, "its session on \(server.name)", got: "none")
            let session = try s.found(run.inbox.item(item.id)?.sessionID, "the run's session")
            try requireScreen(session, of: pane, s: s)
        }
        await s.shot("inbox-terminal", of: run.window)
        try await s.step("Look at its server's options on \(server.name): the run's frame") {
        } expect: {
            try await requireNewestTabOptions(["permissions={drakkar={", "network={enabled=false}"], on: server, s: s)
        }
        try await s.step("The session ends: the card is back", within: .seconds(30)) {
            run.panes.end(ofItem: item.id)
        } expect: {
            _ = try run.pressable("Restart")
        }
        try await CodexAutomationsScenario.answer(run, item: item)
        try await s.step("Press ⌘8: back to the tabs") {
            try s.user.press("8", .command, in: run.window)
        } expect: {
            try s.check(!run.project.viewState.isInboxOpen, "the Inbox closed", got: "open")
        }
    }

    private static func askAndScratch(
        on server: ScenarioServer,
        window: NSWindow,
        project: ProjectStore,
        s: ScenarioContext
    ) async throws {
        let store = s.app.store
        try await s.step("Look at whom Ask offers for the copy on \(server.name)") {
        } expect: {
            let place = try s.found(project.places.stores.first, "the store of the place")
            try ScenarioCheckFailure.requireEqual(place.askChoices, [.claude, .codex], "its agents")
        }
        try await s.step("Press ⌘J", within: .seconds(60)) {
            try s.user.press("j", .command, in: window)
        } expect: {
            _ = try s.found(store.scratch.activeTab?.pane, "the Scratch agent")
        }
        let scratch = try s.found(
            NSApp.windows.first { $0.isVisible && $0.windowController is ScratchWindowController },
            "the Scratch window"
        )
        try await s.step("Press ⌘T: + offers Codex on \(server.name) too") {
            try s.user.press("t", .command, in: scratch)
        } expect: {
            try ScenarioCheckFailure.requireEqual(
                s.ui.menuItems(in: scratch).map { $0.accessibilityLabel() ?? "" },
                ["Claude", "Codex", "Shell", "Claude", "Codex", "Shell"],
                "the agents of this Mac and of \(server.name)"
            )
        }
        await s.shot("scratch-menu", of: scratch)
        try await s.step("Click Codex under \(server.name.uppercased()): it starts in Manual", within: .seconds(60)) {
            try s.user.press(try s.found(s.ui.menuItems(in: scratch).dropLast().last, "Codex on \(server.name)"))
        } expect: {
            let pane = try s.found(store.scratch.activeTab?.pane, "the tab's agent")
            try ScenarioCheckFailure.requireEqual(pane.kind, .codex, "the tab's agent")
            try s.check(pane.serverSession != nil, "its session on \(server.name)", got: "none")
            try await requireNewestTabOptions(
                [#"sandbox_mode="read-only""#, #"approval_policy="on-request""#],
                on: server,
                s: s
            )
        }
        await s.shot("scratch", of: scratch)
        try await s.prepare("The Scratch window closes") { scratch.close() }
    }

    private static func requireNewestTabOptions(_ words: [String], on server: ScenarioServer, s: ScenarioContext)
        async throws
    {
        let options = try await server.run(
            "cat \"$(ls -t ~/.drakkar-host/machines/*/support/codex/tabs/*.options | head -1)\""
        )
        for word in words { try s.check(options.contains(word), word, got: options) }
    }

    private static func loseLink(
        to server: ScenarioServer,
        codex: PaneModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("\(server.name) goes offline under the tab", within: .seconds(60)) {
            try await server.goOffline()
        } expect: {
            try s.check(s.app.store.machines.reached[server.name] == nil, "no link", got: "still there")
        }
        try await s.step("It comes back", within: .seconds(60)) {
            try await server.comeBack()
            await s.app.store.machines.link(of: server.name)?.reconnectNow()
        } expect: {
            _ = try s.found(s.app.store.machines.reached[server.name], "\(server.name) answering")
            try CodexTabScenario.requireStatus(.working, of: codex, s: s)
        }
    }

    private static func moveWorkspace(
        of project: ProjectStore,
        to server: ScenarioServer,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.prepare("A workspace of this Mac with a tab of Codex") {
            let shown = project.settings.snapshot()
            project.settings.saveWorkspaceSettings(
                setup: "touch setup-ran",
                teardown: nil,
                copy: shown.copy,
                shown: shown
            )
            project.showPlace(project)
            await project.creations.newWorkspace(NewWorkspaceRequest(branchName: "cart", agent: .codex))
        }
        var made: WorkspaceModel?
        var ran: PaneModel?
        try await s.step("Look at its Codex", within: .seconds(30)) {
        } expect: {
            let workspace = try s.found(project.workspaces.first, "the new workspace")
            let pane = try s.found(project.tabs(for: workspace).first?.agentPane, "its agent")
            try ScenarioCheckFailure.requireEqual(pane.kind, .codex, "the agent")
            try requireScreen(banner, of: pane, s: s)
            (made, ran) = (workspace, pane)
        }
        let (workspace, codex) = (try s.found(made, "the workspace"), try s.found(ran, "its Codex"))
        try await s.step("Type “the word is heron”", within: .seconds(20)) {
            try s.requireTyping(into: codex, in: window)
            s.user.type("the word is heron\n", in: window)
        } expect: {
            try requireScreen("Fake codex: the word is heron", of: codex, s: s)
            try CodexTabScenario.requireStatus(.done, of: codex, s: s)
            let row = try s.ui.workspaceRow(workspace.name, in: window)
            try s.check(UIProbe.isOnScreen(row), "the \(workspace.name) row laid out", got: "not yet")
        }
        let session = try s.found(codex.sessionID, "its session")
        try await s.step("Right-click \(workspace.name)") {
            try s.user.rightClick(try s.ui.workspaceRow(workspace.name, in: window))
        } expect: {
            _ = try s.ui.menuItem("Move to", in: window)
        }
        try await s.step("Click Move to") {
            try s.user.press(try s.ui.menuItem("Move to", in: window))
        } expect: {
            _ = try s.ui.menuItem(server.name, in: window)
        }
        try await s.step("Click \(server.name)", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem(server.name, in: window))
        } expect: {
            _ = try s.ui.accessibleButton("Move to \(server.name)", in: window)
        }
        await s.shot("move-sheet", of: window)
        let place = try s.found(project.places.stores.first, "the store of the place")
        var there: PaneModel?
        try await s.step("Click Move to \(server.name)", within: .seconds(120)) {
            try s.user.press(try s.ui.accessibleButton("Move to \(server.name)", in: window))
        } expect: {
            let texts = s.ui.accessibleElements(in: window).map(\.name).joined(separator: " | ")
            try s.check(s.ui.accessibleButtons("Retry", in: window).isEmpty, "no failure", got: texts)
            let moved = try s.found(place.workspaces.first { $0.name == workspace.name }, "it on \(server.name)")
            let pane = try s.found(place.tabs(for: moved).first?.agentPane, "its agent there")
            try ScenarioCheckFailure.requireEqual(pane.sessionID, session, "the session it goes on with")
            try requireScreen(banner, of: pane, s: s)
            try s.check(!s.disk.exists(workspace.path), "the folder on this Mac gone", got: "still there")
            there = pane
        }
        let pane = try s.found(there, "the Codex there")
        try await s.step("Show it and type “go on”", within: .seconds(30)) {
            let notice = try s.notice("\(workspace.name) moved to \(server.name)", in: window)
            try s.user.press(try s.ui.button("Show", in: window, inside: notice))
            try s.requireTyping(into: pane, in: window)
            s.user.type("go on\n", in: window)
        } expect: {
            try requireScreen("Fake codex: go on", of: pane, s: s)
            try CodexTabScenario.requireStatus(.done, of: pane, s: s)
        }
        await s.shot("moved", of: window)
        try await s.step("Press ⌘2: the session lists with \(server.name)", within: .seconds(30)) {
            try s.user.press("2", .command, in: window)
        } expect: {
            _ = try s.ui.drawnRow("the word is heron", inListLabeled: "Sessions", in: window)
            let marks = try s.found(s.app.delegate.hooks.machines, "the machines' labels")
            try ScenarioCheckFailure.requireEqual(
                marks.machine(of: .session(session))?.name,
                server.name,
                "the session's machine"
            )
        }
        await s.shot("session-listed", of: window)
        try await s.step("Press ⌘1") {
            try s.user.press("1", .command, in: window)
        } expect: {
            try ScenarioCheckFailure.requireEqual(project.shownStore.viewState.mode, .workspaces, "the mode")
        }
    }

    private static func expire(
        on server: ScenarioServer,
        codex: PaneModel,
        window: NSWindow,
        s: ScenarioContext
    ) async throws {
        try await s.step("Codex's sign-in is revoked, and the server is reached again", within: .seconds(90)) {
            _ = try await server.run(
                "echo '{\"revoked\":true,\"account\":{\"type\":\"chatgpt\",\"email\":\"sam@example.com\"}}' > \(login)"
            )
            try await server.goOffline()
            try await server.comeBack()
            await s.app.store.machines.link(of: server.name)?.reconnectNow()
        } expect: {
            _ = try s.found(s.app.store.machines.reached[server.name], "\(server.name) answering")
        }
        let machines = try await ServerConnectScenario.openMachines(
            from: window,
            server: server,
            status: "online",
            s: s
        )
        try await s.step("Look at \(server.name)'s page", within: .seconds(30)) {
        } expect: {
            try s.check(s.ui.showsText(startingWith: "online · ", in: machines), "the server online", got: "not there")
            let working = s.ui.accessibleElements(in: machines).contains {
                $0.name.hasSuffix("Claude agents keep working.")
            }
            try s.check(working, "who works", got: "not there")
            _ = try button("Sign in again…", in: machines, s: s)
        }
        await s.shot("page-expired", of: machines)
    }

    private static func requireScreen(_ text: String, of pane: PaneModel, s: ScenarioContext) throws {
        let screen = try s.ui.screen(of: pane)
        try s.check(screen.contains(text), "“\(text)” in the pane", got: s.tail(screen))
    }
}
#endif
