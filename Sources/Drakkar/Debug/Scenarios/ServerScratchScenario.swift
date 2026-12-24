#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// Scratch on a Docker server, in tabs beside this Mac's.
///
/// "+" opens a terminal there, in a Scratch folder its host makes, and an agent in that folder; the bottom bar shows the
/// round trip to it. A session that ends with the server is Lost in its own tab alone, and Resume takes it up there
/// again; closed, it is in the history under its machine's name and opens in a new tab there. The next launch goes on
/// with it on the server, and "+" starts the next one here.
enum ServerScratchScenario {
    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarMachineLink/ScratchMachines.swift",
            "Sources/DrakkarState/Agents/ServerAgents+Scratch.swift",
            "Sources/DrakkarState/Scratch/ScratchServers.swift",
            "Sources/DrakkarState/Scratch/ScratchStore.swift",
            "Sources/DrakkarState/Scratch/ScratchTab.swift",
            "Sources/DrakkarState/Scratch/ScratchTab+Start.swift",
            "Sources/DrakkarState/Project/Tabs/PanePrograms+ServerTerminals.swift",
            "Sources/DrakkarState/MachineScreens/ScratchMachineModel.swift",
            "Sources/DrakkarUI/Scratch/ScratchWindowController.swift",
            "Sources/DrakkarUI/Scratch/ScratchWindowBody.swift",
            "Sources/DrakkarUI/Scratch/ScratchWindowHeader.swift",
            "Sources/DrakkarUI/Scratch/ScratchStatusBar.swift",
            "Sources/DrakkarUI/Scratch/ScratchTabStrip.swift",
            "Sources/DrakkarHost/Agents/ScratchFolder.swift",
        ),
        summary:
            "Scratch's + opens a terminal on a Docker server, whose host makes the Scratch folder, and an agent in it, "
            + "this Mac's tab as it was; the bottom bar shows the round trip, typing reaches both, a session ended with "
            + "the server is Lost in its tab alone and Resume takes it up there; closed, the history opens it in a new "
            + "tab there; the next launch goes on with it there, and + starts the next one here",
        launches: 3,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        switch s.launch {
        case 1: try await ServerConnectScenario.connect(server, s: s)
        case 2: try await openTabsThere(server, s: s)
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

    private static func openTabsThere(_ server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        try await s.prepare("Claude Code on \(server.name) as on this Mac, signed in, answering what is typed") {
            let version = try s.found(
                try await store.serverPlaces.thisMacMoveAgent(.claude)?.version(),
                "this Mac's claude version"
            )
            _ = try await server.run(plantedClaude(version.description))
        }
        let (window, scratchWindow) = try await open(server, s: s)
        let here = try s.found(store.scratch.activeTab, "this Mac's tab")
        let agentHere = here.pane
        try await openShellThere(server, in: scratchWindow, s: s)
        let host = try s.found(store.machines.reached[server.name]?.hostId, "\(server.name)'s host")
        var pane: PaneModel?
        try await s.step("Press ⌘T and 3: a new session starts on \(server.name)", within: .seconds(60)) {
            try pickNewTab("3", in: scratchWindow, s: s)
        } expect: {
            let tab = try s.found(store.scratch.activeTab, "the tab in front")
            try ScenarioCheckFailure.requireEqual(tab.machine, host, "its machine")
            let agent = try s.found(tab.pane, "its agent")
            try s.check(agent.serverSession != nil, "its session on \(server.name)", got: "none")
            let screen = try s.ui.screen(of: agent)
            try s.check(screen.contains(banner), "“\(banner)” in its terminal", got: s.tail(screen))
            try ScenarioCheckFailure.requireEqual(
                try model(s).tabs[tab.id]?.name,
                server.name,
                "the server after its name"
            )
            try s.check(here.pane === agentHere && agentHere?.exit == nil, "this Mac's agent as it was", got: "gone")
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
        try await s.step("Look at the bottom bar: the round trip to \(server.name)", within: .seconds(30)) {
        } expect: {
            let content = try s.found(scratchWindow.contentView, "Scratch's window")
            let trip = try s.found(
                ServerLinkScenario.roundTrips(in: content).first,
                "a round trip in the bottom bar, such as 42 ms"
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
        let resumed = try await loseAndResume(session, of: agent, on: server, in: scratchWindow, s: s)
        try await s.prepare("The agent tells it started and rests, as its hooks would: quitting interrupts nothing") {
            store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: resumed.agentID))
        }
        try s.check(here.pane === agentHere && agentHere?.exit == nil, "this Mac's agent through it all", got: "gone")
        try await reopenFromHistory(session, on: server, in: scratchWindow, s: s)
        try await s.prepare("The agent opened again tells it started: quitting interrupts nothing") {
            let agent = try s.found(store.scratch.activeTab?.pane, "the tab's agent")
            store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: session, agentID: agent.agentID))
            if let agentHere {
                store.handle(
                    ClaudeHookEvent(
                        name: .sessionStart,
                        sessionID: agentHere.sessionID ?? "",
                        agentID: agentHere.agentID
                    )
                )
            }
        }
        try await s.quitForNextLaunch(from: window)
    }

    private static func openShellThere(_ server: ScenarioServer, in scratchWindow: NSWindow, s: ScenarioContext)
        async throws
    {
        let scratch = s.app.store.scratch
        try await s.prepare("\(server.name) has no Scratch folder yet") {
            let found = try await server.run("test -e ~/.drakkar-host/scratch && echo there || echo none")
            try ScenarioCheckFailure.requireEqual(found, "none", "its Scratch folder")
        }
        try await s.step("Press ⌘T: + offers Claude and Shell on this Mac and on \(server.name)") {
            try s.user.press("t", .command, in: scratchWindow)
        } expect: {
            for title in ["THIS MAC", server.name.uppercased()] { _ = try s.ui.label(title, in: scratchWindow) }
        }
        await s.shot("new-tab-menu", of: scratchWindow)
        try await s.step("Press 4: a terminal opens on \(server.name) in its Scratch folder", within: .seconds(60)) {
            s.user.pressInFocus("4", [], in: scratchWindow)
        } expect: {
            let tab = try s.found(scratch.activeTab, "the tab in front")
            try ScenarioCheckFailure.requireEqual(tab.kind, .shell, "what it runs")
            let shell = try s.found(tab.pane, "its shell")
            try s.check(shell.serverSession != nil, "its session on \(server.name)", got: "none")
            let screen = try s.ui.screen(of: shell)
            try s.check(screen.contains("~/.drakkar-host/scratch"), "its prompt there", got: s.tail(screen))
            try s.requireTyping(into: shell, in: scratchWindow)
        }
        try await s.step("Type pwd: the folder its host made", within: .seconds(30)) {
            s.user.type("pwd\n", in: scratchWindow)
        } expect: {
            let screen = try s.ui.screen(of: try s.found(scratch.activeTab?.pane, "the shell"))
            try s.check(screen.contains("/.drakkar-host/scratch\n"), "the Scratch folder", got: s.tail(screen))
        }
        await s.shot("shell-on-server", of: scratchWindow)
        try await s.step("Type exit: its tab closes", within: .seconds(30)) {
            s.user.type("exit\n", in: scratchWindow)
        } expect: {
            try ScenarioCheckFailure.requireEqual(scratch.tabs.map(\.kind), [.agent], "the tabs left")
        }
    }

    private static func reopenFromHistory(
        _ session: String,
        on server: ScenarioServer,
        in scratchWindow: NSWindow,
        s: ScenarioContext
    ) async throws {
        let scratch = s.app.store.scratch
        try await s.step("Press ⌘W: the tab closes, its session goes to the history") {
            try s.user.press("w", .command, in: scratchWindow)
        } expect: {
            try ScenarioCheckFailure.requireEqual(scratch.tabs.count, 1, "the tabs left")
            try s.check(scratch.isShown, "the window on screen", got: "hidden")
        }
        try await s.step("Wait for \(server.name) to list the session", within: .seconds(30)) {
        } expect: {
            let rows = await scratch.history()
            try s.check(
                rows.contains { $0.id == session && $0.title == prompt },
                "the session titled “\(prompt)”",
                got: rows.map { "\($0.id) \($0.title)" }.joined(separator: ", ")
            )
        }
        try await s.step("Click the earlier sessions: the session's row carries \(server.name)") {
            try s.user.press(try historyButton(in: scratchWindow, s: s))
        } expect: {
            _ = try s.ui.menuItem(prompt, in: scratchWindow)
            _ = try s.ui.label(server.name, in: scratchWindow)
        }
        await s.shot("history", of: scratchWindow)
        try await s.step("Click it: it goes on in a new tab on \(server.name)", within: .seconds(60)) {
            try s.user.press(try s.ui.menuItem(prompt, in: scratchWindow))
        } expect: {
            try ScenarioCheckFailure.requireEqual(scratch.tabs.count, 2, "the tabs")
            let agent = try s.found(scratch.activeTab?.pane, "the tab's agent")
            try ScenarioCheckFailure.requireEqual(agent.sessionID, session, "its session")
            let screen = try s.ui.screen(of: agent)
            try s.check(screen.contains(banner), "“\(banner)” in its terminal", got: s.tail(screen))
        }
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
            try ScenarioCheckFailure.requireEqual(
                try link(of: store.scratch.activeTab, s: s)?.word,
                "lost",
                "the tab's link"
            )
        }
        await s.shot("lost", of: scratchWindow)
        var resumed: PaneModel?
        try await s.step("Click Resume: the same session goes on on \(server.name)", within: .seconds(60)) {
            try s.user.press(try s.ui.button("Resume", in: scratchWindow))
        } expect: {
            let next = try s.found(store.scratch.activeTab?.pane, "the Scratch agent")
            try s.check(next !== agent, "a new agent", got: "the one that ended")
            try ScenarioCheckFailure.requireEqual(next.sessionID, session, "its session")
            try s.check(next.serverSession != nil, "its session on \(server.name)", got: "none")
            let screen = try s.ui.screen(of: next)
            try s.check(screen.contains(banner), "“\(banner)” in its terminal", got: s.tail(screen))
            let link = try link(of: store.scratch.activeTab, s: s)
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
            let agent = try s.found(store.scratch.activeTab?.pane, "the Scratch agent")
            // The same session: a new one would have an id of its own.
            try ScenarioCheckFailure.requireEqual(agent.sessionID, session, "its session")
            try s.check(agent.serverSession != nil, "its session on \(server.name)", got: "none")
            try ScenarioCheckFailure.requireEqual(store.scratch.tabs.count, 2, "the tabs of the last launch")
            try s.check(
                store.scratch.tabs.first?.pane == nil,
                "this Mac's tab waiting to come in front",
                got: "it runs"
            )
        }
        let there = try s.found(store.scratch.activeTab?.pane, "the agent on \(server.name)")
        try await s.step("Press ⌘T and 1: the next session starts here", within: .seconds(30)) {
            try pickNewTab("1", in: scratchWindow, s: s)
        } expect: {
            try ScenarioCheckFailure.requireEqual(store.scratch.activeTab?.machine, nil, "its machine")
            let agent = try s.found(store.scratch.activeTab?.pane, "the Scratch agent")
            try s.check(agent.serverSession == nil, "no session on a server", got: "one")
            let screen = try s.ui.screen(of: agent)
            try s.check(
                screen.contains(FakeClaude.banner),
                "“\(FakeClaude.banner)” in its terminal",
                got: s.tail(screen)
            )
            try s.check(there.exit == nil && there.serverSession != nil, "the server's agent as it was", got: "gone")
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
            let agent = try s.found(store.scratch.activeTab?.pane, "the Scratch agent")
            let screen = try s.ui.screen(of: agent)
            let banner = expectOnServer ? banner : FakeClaude.banner
            try s.check(screen.contains(banner), "“\(banner)” in its terminal", got: s.tail(screen))
        }
        return (window, scratchWindow)
    }

    private static func pickNewTab(_ key: String, in window: NSWindow, s: ScenarioContext) throws {
        try s.user.press("t", .command, in: window)
        s.user.pressInFocus(key, [], in: window)
    }

    private static func historyButton(in window: NSWindow, s: ScenarioContext) throws -> ScratchHistoryButton {
        let buttons = s.ui.views(in: window).compactMap { $0 as? ScratchHistoryButton }
        return try s.found(buttons.first, "the earlier sessions in Scratch's header")
    }

    private static func model(_ s: ScenarioContext) throws -> ScratchMachineModel {
        let controller = NSApp.windows.lazy.compactMap { $0.windowController as? ScratchWindowController }.first
        return try s.found(controller?.machine, "the Scratch window's machine")
    }

    private static func link(of tab: ScratchTab?, s: ScenarioContext) throws -> PaneLink? {
        let tab = try s.found(tab, "the tab in front")
        return try model(s).tabs[tab.id]?.link
    }

    /// The prompt that titles the session in its transcript.
    private static let prompt = "why is apt locked"

    /// A script that writes a transcript of `session` in Claude Code's folder of the server's host, under the project
    /// folder `folder` is.
    private static func transcript(_ session: String, in folder: URL) -> String {
        let path = PathKey.plain(folder)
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
