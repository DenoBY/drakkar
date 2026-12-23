#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarState
import DrakkarUI
import Foundation

/// Review's Send to a claude on a server that does not answer.
///
/// sundial's place on the server has an uncommitted change and a claude tab on its main checkout. The server then
/// refuses the app's key: a note written in Review, Send's tooltip says it will wait, and Send takes the window to the
/// agent's tab, where the strip under its terminal says `1 note waits for dev-1 · Cancel`; Review has no notes left.
/// Cancel puts the note back in Review; Send again leaves it waiting, and once the server lets the key in again,
/// Reconnect delivers it to the agent's prompt.
enum ServerReviewSendScenario {
    static let file = "app.py"
    static let noted = "gamma(1)"
    static let text = "Say why"

    static let scenario = Scenario(
        block: .machines,
        covers: ScenarioPaths(
            "Sources/DrakkarState/Review/Notes/ReviewNotebook+Offline.swift",
            "Sources/DrakkarState/Project/Places/TabPlaces+MachineCache.swift",
            "Sources/DrakkarServices/Persistence/MachineCacheStore.swift",
            "Sources/DrakkarUI/Tabs/ExitStrip.swift",
        ),
        summary:
            "Send of a Review note to a claude on a Docker server that does not answer goes to the agent's tab, where "
            + "the strip under its terminal says the note waits, with Cancel that puts it back in Review; Send again "
            + "and Reconnect deliver it to the agent",
        launches: 2,
        needsServer: true
    ) { s in
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun() }
        s.ui.exposeSwiftUIAccessibility()
        switch s.launch {
        case 1: try await ServerConnectScenario.connect(server, s: s)
        default: try await sendWhileAway(server, s: s)
        }
    }

    private static func sendWhileAway(_ server: ScenarioServer, s: ScenarioContext) async throws {
        let store = s.app.store
        try await s.prepare("Claude Code on \(server.name) as on this Mac, signed in, answering what is typed") {
            let version = try s.found(
                try await store.serverPlaces.thisMacMoveAgent(.claude)?.version(),
                "this Mac's claude version"
            )
            _ = try await server.run(ServerScratchScenario.plantedClaude(version.description))
        }
        let folder = try await s.prepare("A checkout of sundial on \(server.name), \(file) changed in it") {
            try await server.run(
                "mkdir -p projects/sundial && cd projects/sundial && git init -q -b main"
                    + " && printf 'alpha\\nbeta\\ngamma\\n' > \(file) && git add \(file)"
                    + " && git -c user.name=Scenario -c user.email=scenario@drakkar.dev commit -q -m 'Add \(file)'"
                    + " && printf 'alpha\\nbeta\\n\(noted)\\n' > \(file) && pwd"
            )
        }
        let repo = try await s.prepare("sundial on this Mac") { try await s.disk.makeRepository("sundial") }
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
        let project = try s.ui.project(at: repo)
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
        var agent: PaneModel?
        try await s.step("Click \(newAgent)", within: .seconds(60)) {
            try s.user.press(try s.ui.menuItem(newAgent, in: window))
        } expect: {
            let place = try s.found(project.places.stores.first, "the place")
            let pane = try s.found(place.tabs.first?.orderedPanes.first, "the agent's pane on \(server.name)")
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains(ServerScratchScenario.banner), "its banner", got: s.tail(screen))
            agent = pane
        }
        let place = try s.found(project.places.stores.first, "the place")
        let pane = try s.found(agent, "the agent's pane")
        try await s.prepare("The agent tells it started and rests, as its hooks would") {
            store.handle(ClaudeHookEvent(name: .sessionStart, sessionID: pane.sessionID ?? "", agentID: pane.agentID))
        }
        try await s.step("Press ⌘4 (Review)", within: .seconds(30)) {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            _ = try s.ui.changedFileRow(file, in: window)
        }
        try await s.step("Click \(file) in CHANGED FILES") {
            try s.user.press(try s.ui.changedFileRow(file, in: window))
        } expect: {
            let diff = try s.ui.diffView(in: window)
            try s.check(diff.rows.contains { $0.line?.text == noted }, "\(noted) in the diff", got: "not yet")
        }

        try await s.prepare("\(server.name) stops answering: its connections drop, the app's key is refused") {
            try await server.goOffline()
        }
        try await s.step("Wait for \(server.name) to go offline", within: .seconds(60)) {
        } expect: {
            try s.check(store.machines.reached[server.name] == nil, "\(server.name) not answering", got: "answering")
            // Review learns it later, from the server's health: until then its note and Send do not wait.
            let strip = try s.found(ServerOfflineScenario.strip(in: window), "the offline strip in the Changes panel")
            try s.check(
                strip.sentence.hasPrefix("No connection to \(server.name) since"),
                "the strip naming \(server.name)",
                got: strip.sentence
            )
        }
        let review = try s.found(store.reviews?.store(for: place), "the place's review")
        let sent = SentNote(review: review, place: place, pane: pane)
        try await writeNote(in: window, s: s)
        try await send(sent, server: server.name, in: window, s: s)
        await s.shot("notes-waiting", of: window)
        try await s.step("Click Cancel in the pane's strip") {
            try s.user.press(try cancelLink(in: window, s: s))
        } expect: {
            try s.check(review.notebook.waitingNoteCount(of: pane) == 0, "no note waiting", got: "still waiting")
            try s.check(
                review.notebook.notes.map(\.note.text) == [text],
                "the note back in Review",
                got: "\(review.notebook.notes)"
            )
            let shown = try ServerLinkScenario.paneTexts(in: window, s: s)
            try s.check(!shown.contains { $0.contains("wait") }, "the strip without it", got: "\(shown)")
        }
        try await s.step("Press ⌘4 (Review)") {
            try s.user.choose("View", "Review", in: window)
        } expect: {
            _ = try s.ui.finishButton(in: window)
        }
        try await send(sent, server: server.name, in: window, s: s)

        try await ServerLinkScenario.reconnect(server, in: window, s: s)
        try await s.step("Look at the agent's pane", within: .seconds(60)) {
        } expect: {
            let screen = try s.ui.screen(of: pane)
            try s.check(screen.contains("said: # Review comments"), "the note at the agent", got: s.tail(screen))
            try s.check(review.notebook.waitingNoteCount(of: pane) == 0, "nothing left waiting", got: "still waiting")
            try s.check(review.notebook.notes.isEmpty, "no notes in Review", got: "\(review.notebook.notes.count)")
        }
        await s.shot("notes-delivered", of: window)
    }

    /// Clicks the line number of the changed line, types the note and saves it.
    private static func writeNote(in window: NSWindow, s: ScenarioContext) async throws {
        try await s.step("Click the line number of \(noted)") {
            let diff = try s.ui.diffView(in: window)
            let scroll = try ReviewWideLineScenario.scrollView(of: diff)
            let document = try s.found(scroll.documentView, "the diff's rows")
            let y = try ReviewWideLineScenario.middle(of: noted, in: diff)
            try s.user.click(at: document.convert(NSPoint(x: 40, y: y), to: nil), in: window)
        } expect: {
            let editor = try editor(in: window, s: s)
            let focused = (window.firstResponder as? NSView)?.isDescendant(of: editor) == true
            try s.check(focused, "the note editor taking the keyboard", got: "\(s.ui.focus(in: window)) focused")
        }
        try await s.step("Type “\(text)”") {
            s.user.type(text, in: window)
        } expect: {
            let editor = try editor(in: window, s: s)
            let field = UIProbe.subtree(editor).lazy.compactMap { $0 as? NSTextView }.first
            try ScenarioCheckFailure.requireEqual(field?.string, text, "the note's text")
            // The editor's buttons get their place on its first layout pass, which may come after the text.
            _ = try s.ui.button("Save", in: window, inside: editor)
        }
        try await s.step("Press Save") {
            try s.user.press(try s.ui.button("Save", in: window, inside: try editor(in: window, s: s)))
        } expect: {
            _ = try s.ui.finishButton(in: window)
        }
    }

    private struct SentNote {
        let review: ReviewStore
        let place: ProjectStore
        let pane: PaneModel
    }

    /// Clicks Send, whose tooltip says the note waits, and checks the note waits in the agent's pane.
    private static func send(_ sent: SentNote, server: String, in window: NSWindow, s: ScenarioContext) async throws {
        let (review, place, pane) = (sent.review, sent.place, sent.pane)
        // The only agent there goes by its kind; the tooltip names its session.
        let title = "Send to \(AgentKind.claude.mark) \(AgentKind.claude.name)"
        let session = "Send the notes to \(AgentKind.claude.mark) \(place.tabState.title(of: pane)) in "
        try await s.step("Click \(title)") {
            let send = try s.ui.finishButton(in: window)
            try ScenarioCheckFailure.requireEqual(send.main.title, title, "Send")
            try s.check(
                send.main.toolTip?.hasPrefix(session) == true,
                "the tooltip naming the session",
                got: send.main.toolTip ?? "none"
            )
            try s.check(
                send.main.toolTip?.hasSuffix(" · \(server) doesn't answer: they wait in its pane") == true,
                "the tooltip saying the notes wait",
                got: send.main.toolTip ?? "none"
            )
            try s.user.press(send.main)
        } expect: {
            try s.check(place.activeTab === place.tab(of: pane), "the agent's tab shown", got: "another")
            try s.check(review.notebook.notes.isEmpty, "no notes left in Review", got: "\(review.notebook.notes.count)")
            let shown = try ServerLinkScenario.paneTexts(in: window, s: s)
            try s.check(shown.contains("1 note waits for \(server) · "), "the strip saying it waits", got: "\(shown)")
            _ = try cancelLink(in: window, s: s)
        }
    }

    private static func cancelLink(in window: NSWindow, s: ScenarioContext) throws -> ChromeButton {
        let pane = try ServerLinkScenario.paneView(in: window, s: s)
        let link = UIProbe.subtree(pane).compactMap { $0 as? ChromeButton }
            .first { $0.title == "Cancel" && !$0.isHiddenOrHasHiddenAncestor }
        return try s.found(link, "Cancel in the pane's strip")
    }

    private static func editor(in window: NSWindow, s: ScenarioContext) throws -> NoteEditorView {
        try s.found(s.ui.views(in: window).lazy.compactMap { $0 as? NoteEditorView }.first, "the note editor")
    }
}
#endif
