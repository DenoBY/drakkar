#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Scratch on a Docker server: the header's machine button picks the server, whose host starts the agent in its
/// Scratch folder, and the header shows the round trip to it before the status; the history labels the session with its machine; a session that ends with the server is Lost, and
/// Resume takes it up there again; the next launch goes on with it on the server, and This Mac picked again starts the
/// next session here.
enum ServerScratchScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarMachineLink/ScratchMachines.swift",
            "Sources/DrakkarState/Agents/AppStore+ScratchServerAgent.swift",
            "Sources/DrakkarState/Scratch/ScratchStore.swift",
            "Sources/DrakkarUI/Machines/ScratchMachineModel.swift",
            "Sources/DrakkarUI/Scratch/ScratchWindowController.swift",
            "Sources/DrakkarUI/Scratch/ScratchWindowBody.swift",
            "Sources/DrakkarUI/Scratch/ScratchWindowHeader.swift",
        ),
        summary:
            "Scratch's machine button picks a Docker server: its host starts the agent in its Scratch folder, the "
            + "header shows the round trip to it, typing reaches it, the history labels its session, its session ended with the server is Lost and Resume takes "
            + "it up there; the next launch goes on with it there, This Mac picked again starts the next one here",
        launches: 3,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        switch s.launch {
        case 1: try await ServerConnectScenario.connect(server, s: s)
        case 2: try await pickServer(server, s: s)
        default: try await goOnThere(server, s: s)
        }
    }

    /// What the server's claude prints when it starts.
    static let banner = "Fake claude on the server"
    /// Where the session's id goes between the launches.
    private static func keptFile(_ s: ScenarioContext) -> URL {
        s.root.url.appending(path: "server-scratch-session")
    }

    // MARK: - Second launch

    private static func pickServer(_ server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        try await s.prepare("Claude Code on \(server.name) as on this Mac, signed in, answering what is typed") {
            let version = try s.found(try await store.thisMacMoveAgent(.claude)?.version(), "this Mac's claude version")
            _ = try await server.run(plantedClaude(version.description))
        }
        let (window, scratchWindow) = try await open(server, s: s)
        let host = try s.found(store.machines.reached[server.name]?.hostId, "\(server.name)'s host")
        try await s.step("Click the machine button in Scratch's header") {
            try s.user.press(try machineButton(in: scratchWindow, s: s))
        } expect: {
            _ = try s.ui.menuItem("This Mac", in: scratchWindow)
            _ = try s.ui.menuItem(server.name, in: scratchWindow)
        }
        await s.shot("machine-menu", of: scratchWindow)
        var pane: PaneModel?
        try await s.step("Click \(server.name): a new session starts there", within: .seconds(60)) {
            try s.user.press(try s.ui.menuItem(server.name, in: scratchWindow))
        } expect: {
            try ScenarioCheckFailure.requireEqual(store.scratch.machine, host, "Scratch's machine")
            let agent = try s.found(store.scratch.pane, "the Scratch agent")
            try s.check(agent.serverSession != nil, "its session on \(server.name)", got: "none")
            let screen = try s.ui.screen(of: agent)
            try s.check(screen.contains(banner), "“\(banner)” in its terminal", got: s.tail(screen))
            try ScenarioCheckFailure.requireEqual(try model(s).current, server.name, "the machine button")
            pane = agent
        }
        await s.shot("on-server", of: scratchWindow)
        let agent = try s.found(pane, "the Scratch agent on \(server.name)")
        try await s.step("Look at \(server.name): the agent runs in its Scratch folder") {
        } expect: {
            let folder = try await server.run("cd ~/.drakkar-host/scratch && pwd")
            try ScenarioCheckFailure.requireEqual(
                agent.directory.path(percentEncoded: false),
                folder + "/",
                "the agent's folder"
            )
        }
        try await s.step("Type “hello” to it") {
            s.user.type("hello\n", in: scratchWindow)
        } expect: {
            let screen = try s.ui.screen(of: agent)
            try s.check(screen.contains("said: hello"), "its answer", got: s.tail(screen))
        }
        try await s.step("Look at Scratch's header: the round trip to \(server.name)", within: .seconds(30)) {
        } expect: {
            let content = try s.found(scratchWindow.contentView, "Scratch's window")
            let trip = try s.found(
                ServerLinkScenario.roundTrips(in: content).first,
                "a round trip in the header, such as 42 ms"
            )
            try ScenarioCheckFailure.requireEqual(
                trip.toolTip,
                "Round trip to \(server.name): \(trip.stringValue)",
                "its tooltip"
            )
        }
        await s.shot("round-trip", of: scratchWindow)
        let session = try s.found(agent.sessionID, "its session")
        try await s.prepare("Its session has a transcript on \(server.name), as Claude Code writes it") {
            _ = try await server.run(transcript(session, in: agent.directory))
            try Data(session.utf8).write(to: keptFile(s))
        }
        try await s.step("Wait for \(server.name) to list the session", within: .seconds(30)) {
        } expect: {
            let rows = await store.scratch.history()
            try s.check(
                rows.contains { $0.id == session && $0.title == prompt },
                "the session titled “\(prompt)”",
                got: rows.map { "\($0.id) \($0.title)" }.joined(separator: ", ")
            )
        }
        try await s.step("Click the list of sessions: the session's row carries \(server.name)") {
            try s.user.press(try historyButton(in: scratchWindow, s: s))
        } expect: {
            // The current session's row is named as the header names it, until the agent names it.
            _ = try s.ui.menuItem(ScratchStore.newSessionTitle, in: scratchWindow)
            try ScenarioCheckFailure.requireEqual(
                try model(s).machine(ofSession: session)?.name,
                server.name,
                "the session's machine"
            )
        }
        await s.shot("history", of: scratchWindow)
        s.user.pressInFocus("\u{1b}", [], in: scratchWindow)
        let resumed = try await loseAndResume(session, of: agent, on: server, in: scratchWindow, s: s)
        try await s.prepare("The agent tells it started and rests, as its hooks would: quitting interrupts nothing") {
            store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: resumed.agentID))
        }
        try await s.quitForNextLaunch(from: window)
    }

    /// Restarts the server's host under the agent: once the server answers again its session is gone, the window says
    /// Lost, and Resume takes the same session up there.
    ///
    /// - Returns: The agent Resume started.
    private static func loseAndResume(
        _ session: String,
        of agent: PaneModel,
        on server: ScenarioServer,
        in scratchWindow: NSWindow,
        s: ScenarioContext
    ) async throws -> PaneModel {
        let store = s.app.store
        try await s.prepare("The agent tells of the prompt it took, as its hooks would: its session has a transcript") {
            store.handle(ClaudeHookEvent(name: .userPromptSubmit, sessionID: session, agentID: agent.agentID))
        }
        try await s.prepare("\(server.name) restarts: drakkar-host and the agent's session end there") {
            try await server.restartHost()
        }
        try await s.step("Wait for \(server.name) to answer again: the session ended with it", within: .seconds(60)) {
        } expect: {
            _ = try s.found(store.machines.reached[server.name], "\(server.name) answering")
            try s.check(agent.exit != nil, "the agent ended", got: "it runs")
            let lost = s.ui.views(in: scratchWindow).compactMap { $0 as? NSTextField }
                .first { $0.stringValue.hasPrefix("\(server.name) restarted at ") }
            let words = "“\(server.name) restarted at …” under the terminal"
            try s.check(lost != nil, words, got: s.ui.summary(of: scratchWindow))
            _ = try s.ui.button("Resume", in: scratchWindow)
            try ScenarioCheckFailure.requireEqual(try model(s).link?.word, "lost", "the window's link")
        }
        await s.shot("lost", of: scratchWindow)
        var resumed: PaneModel?
        try await s.step("Click Resume: the same session goes on on \(server.name)", within: .seconds(60)) {
            try s.user.press(try s.ui.button("Resume", in: scratchWindow))
        } expect: {
            let next = try s.found(store.scratch.pane, "the Scratch agent")
            try s.check(next !== agent, "a new agent", got: "the one that ended")
            try ScenarioCheckFailure.requireEqual(next.sessionID, session, "its session")
            try s.check(next.serverSession != nil, "its session on \(server.name)", got: "none")
            let screen = try s.ui.screen(of: next)
            try s.check(screen.contains(banner), "“\(banner)” in its terminal", got: s.tail(screen))
            let link = try model(s).link
            try s.check(link == nil, "no strip under it", got: "\(String(describing: link))")
            resumed = next
        }
        return try s.found(resumed, "the resumed agent")
    }

    // MARK: - Third launch

    private static func goOnThere(_ server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        let session = try String(contentsOf: keptFile(s), encoding: .utf8)
        let (_, scratchWindow) = try await open(server, s: s, expectOnServer: true)
        try await s.step("Look at Scratch: its session goes on on \(server.name)") {
        } expect: {
            let agent = try s.found(store.scratch.pane, "the Scratch agent")
            // The same session: a new one would have an id of its own.
            try ScenarioCheckFailure.requireEqual(agent.sessionID, session, "its session")
            try s.check(agent.serverSession != nil, "its session on \(server.name)", got: "none")
            try ScenarioCheckFailure.requireEqual(try model(s).current, server.name, "the machine button")
        }
        try await s.step("Click the machine button") {
            try s.user.press(try machineButton(in: scratchWindow, s: s))
        } expect: {
            _ = try s.ui.menuItem("This Mac", in: scratchWindow)
        }
        try await s.step("Click This Mac: the next session starts here", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("This Mac", in: scratchWindow))
        } expect: {
            try s.check(
                store.scratch.machine == nil,
                "Scratch on this Mac",
                got: "\(String(describing: store.scratch.machine))"
            )
            let agent = try s.found(store.scratch.pane, "the Scratch agent")
            try s.check(agent.serverSession == nil, "no session on a server", got: "one")
            let screen = try s.ui.screen(of: agent)
            try s.check(
                screen.contains(FakeClaude.banner),
                "“\(FakeClaude.banner)” in its terminal",
                got: s.tail(screen)
            )
            try ScenarioCheckFailure.requireEqual(try model(s).current, "This Mac", "the machine button")
        }
        await s.shot("back-here", of: scratchWindow)
    }

    // MARK: - Parts

    /// Opens a project, waits for the server and shows Scratch: on this Mac in a second launch, on the server in the
    /// next.
    private static func open(_ server: ScenarioServer, s: ScenarioContext, expectOnServer: Bool = false) async throws
        -> (window: NSWindow, scratch: NSWindow)
    {
        let store = s.app.store
        // A repository of its own each launch: the root keeps the one before.
        let repo = try await s.prepare("A project to open") { try await s.disk.makeRepository("shop-\(s.launch)") }
        let window = try await s.openProject(repo)
        try await s.step("Wait for \(server.name) to answer", within: .seconds(60)) {
        } expect: {
            _ = try s.found(store.machines.reached[server.name], "\(server.name) answering")
        }
        let scratchWindow = try s.found(
            NSApp.windows.first { $0.windowController is ScratchWindowController },
            "the Scratch window"
        )
        try await s.step("Press ⌘J", within: .seconds(60)) {
            try s.user.press("j", .command, in: window)
        } expect: {
            let agent = try s.found(store.scratch.pane, "the Scratch agent")
            let screen = try s.ui.screen(of: agent)
            let banner = expectOnServer ? banner : FakeClaude.banner
            try s.check(screen.contains(banner), "“\(banner)” in its terminal", got: s.tail(screen))
            _ = try machineButton(in: scratchWindow, s: s)
        }
        return (window, scratchWindow)
    }

    private static func machineButton(in window: NSWindow, s: ScenarioContext) throws -> ScratchMachineButton {
        let buttons = s.ui.views(in: window).compactMap { $0 as? ScratchMachineButton }.filter { !$0.isHidden }
        return try s.found(buttons.first, "the machine button in Scratch's header")
    }

    private static func historyButton(in window: NSWindow, s: ScenarioContext) throws -> ScratchHistoryButton {
        let buttons = s.ui.views(in: window).compactMap { $0 as? ScratchHistoryButton }
        return try s.found(buttons.first, "the list of sessions in Scratch's header")
    }

    /// The machine model of the Scratch window.
    private static func model(_ s: ScenarioContext) throws -> ScratchMachineModel {
        let controller = NSApp.windows.lazy.compactMap { $0.windowController as? ScratchWindowController }.first
        return try s.found(controller?.machine, "the Scratch window's machine")
    }

    /// The prompt that titles the session in its transcript.
    private static let prompt = "why is apt locked"

    /// A script that writes a transcript of `session` in Claude Code's folder of the server's host, under the project
    /// folder `folder` is.
    private static func transcript(_ session: String, in folder: URL) -> String {
        var path = folder.path(percentEncoded: false)
        if path.count > 1, path.hasSuffix("/") { path.removeLast() }
        let user =
            #"{"type":"user","uuid":"u-1","parentUuid":null,"sessionId":"\#(session)","cwd":"\#(path)","#
            + #""message":{"role":"user","content":"\#(prompt)"}}"#
        let assistant =
            #"{"type":"assistant","uuid":"a-1","parentUuid":"u-1","sessionId":"\#(session)","cwd":"\#(path)","#
            + #""message":{"role":"assistant","type":"message","content":[{"type":"text","text":"It is free."}]}}"#
        let encoded = Data((user + "\n" + assistant + "\n").utf8).base64EncodedString()
        let projects = "~/.drakkar-host/claude/config/projects/\(ProjectFolderName.encode(path))"
        return "mkdir -p \(projects) && echo '\(encoded)' | base64 -d > \(projects)/\(session).jsonl"
    }

    /// A Claude Code of `version` for the server's host, signed in, that prints ``banner`` and answers each line typed
    /// to it, `size` with the rows and columns of its terminal: the fixture has no curl to download one.
    static func plantedClaude(_ version: String) -> String {
        let program = """
            #!/bin/sh
            case "$1" in
            --version) echo '\(version) (Claude Code)' ;;
            auth) echo '{"loggedIn":true,"authMethod":"claude.ai"}' ;;
            *)
                echo '\(banner)'
                while IFS= read -r line; do
                    if [ "$line" = size ]; then echo "size: $(stty size </dev/tty)"; else echo "said: $line"; fi
                done
                ;;
            esac
            """
        let encoded = Data(program.utf8).base64EncodedString()
        return "for platform in linux-arm64-musl linux-x64-musl linux-arm64 linux-x64; do "
            + "folder=~/.drakkar-host/claude/versions/\(version)/$platform && mkdir -p $folder "
            + "&& echo '\(encoded)' | base64 -d > $folder/claude && chmod 755 $folder/claude; done"
    }
}
#endif
