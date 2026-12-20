#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarTerminal
import DrakkarUI
import Foundation
import Network

/// The docs' pictures after Settings › Machines: Workspace settings, the agents' copies of a workspace, find in a
/// terminal, the status bar with background tasks, and Settings › Notifications and Proxy last, as they change what
/// notices and agents get.
extension SiteShotsScenario {
    // MARK: - Workspace settings

    /// The setup of bookmarks' workspaces: their own virtualenv with the linter and the type checker.
    static let workspaceSetup = "python3 -m venv .venv && .venv/bin/pip install -q ruff mypy"
    /// The local settings of bookmarks, copied into each workspace; nothing secret in them.
    static let localEnv = """
        BOOKMARKS_DB=~/.bookmarks/db.sqlite
        LOG_LEVEL=debug

        """
    /// A command of Claude Code the user keeps in `.claude/`, which git does not see.
    static let testCommandFile = """
        Run `python3 -m unittest -q` and list the tests that fail, with the line each fails on.

        """

    /// bookmarks keeps `.env` and `.claude/` on this Mac only, which Workspace settings copy and sync as they do by
    /// default; they run ``workspaceSetup`` and no teardown; ▾ › Workspace settings… opens them.
    static func showWorkspaceSettings(_ site: Site, s: ScenarioContext) async throws {
        try await closeSettings(s: s)
        let project = site.project
        try await s.prepare("bookmarks has .env and .claude/commands/test.md, kept out of git on this Mac") {
            try Data(localEnv.utf8).write(to: projectFolder.appending(path: ".env"))
            let commands = projectFolder.appending(path: ".claude/commands", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: commands, withIntermediateDirectories: true)
            try Data(testCommandFile.utf8).write(to: commands.appending(path: "test.md"))
            let exclude = projectFolder.appending(path: ".git/info/exclude")
            let kept = (try? String(contentsOf: exclude, encoding: .utf8)) ?? ""
            try (kept + ".env\n.claude/\n.venv/\n").write(to: exclude, atomically: true, encoding: .utf8)
        }
        try await s.prepare("The user types the setup and clears the teardown in Workspace settings") {
            let shown = project.settings.snapshot()
            let saved = project.settings.saveWorkspaceSettings(
                setup: workspaceSetup,
                teardown: nil,
                copy: shown.copy,
                shown: shown
            )
            try s.check(saved, "the settings saved", got: "refused")
            // The report of the Inbox was the picture before: the sidebar of workspaces comes back.
            if project.viewState.isInboxOpen { project.viewState.toggleInbox() }
            if project.viewState.isGitLogOpen { project.viewState.toggleGitLog() }
            project.showPlace(project)
            project.viewState.show(.workspaces)
        }
        try await s.step("Look at the sidebar of this Mac's workspaces", within: .seconds(30)) {
        } expect: {
            let more = s.ui.views(in: site.window).compactMap { $0 as? ChromeButton }
                .first { $0.toolTip == "Shell or options" }
            let state =
                "\(project.viewState.mode), inbox \(project.viewState.isInboxOpen), sidebars "
                + "\(s.ui.views(in: site.window).filter { $0 is WorkspacesSidebar }.count): \(s.ui.summary(of: site.window))"
            try s.check(more.map(UIProbe.isOnScreen) == true, "the ▾ of New workspace on screen", got: state)
        }
        try await WorkspaceSettingsScenario.clickMore(in: site.window, s: s)
        try await s.step("Click Workspace settings…", within: .seconds(30)) {
            try s.user.press(try s.ui.menuItem("Workspace settings…", in: site.window))
        } expect: {
            try s.check(s.ui.showsText("Workspace settings", in: site.window), "Workspace settings open", got: "closed")
            _ = try s.ui.accessibleButton("Only me", in: site.window)
        }
        let rows = WorkspaceSettingsScenario.listColumn(in: site.window, s: s).map(\.name)
        for line in [".env*", ".claude/"] where !rows.contains(line) {
            s.note("workspace-settings: no line \(line) in \(rows.joined(separator: " | "))")
        }
    }

    /// The card of Workspace settings over the window; the whole window, with a note, when it is not found.
    static func workspaceSettingsCard(_ site: Site, s: ScenarioContext) -> NSRect {
        let card = s.ui.views(in: site.window).first { String(describing: type(of: $0)) == "WorkspaceSettingsCard" }
        guard let card else {
            s.note("workspace-settings: no card to cut the picture to")
            return NSRect(origin: .zero, size: site.window.frame.size)
        }
        return card.convert(card.bounds, to: nil)
    }

    /// Done on the card: the settings as they were.
    static func closeWorkspaceSettings(_ site: Site, s: ScenarioContext) async throws {
        guard s.ui.showsText("Workspace settings", in: site.window) else { return }
        try await s.step("Click Done") {
            try s.user.press(try s.ui.accessibleButton("Done", in: site.window))
        } expect: {
            try s.check(s.ui.accessibleButtons("Only me", in: site.window).isEmpty, "the card closed", got: "open")
        }
    }

    // MARK: - Agents' copies

    /// A copy of a subagent of health-endpoint's claude: its id, as Claude Code names its copy `agent-<id>`.
    static let workingCopy = "a3f91c2e"
    static let unmergedCopy = "a7d204b9"
    static let cleanCopy = "a0c5e816"
    /// The branch the clean copy's subagent made for its work, which the user merged.
    static let cleanBranch = "docs/health-check"

    /// The faster large-library test the working subagent writes: 24 lines in, 3 out.
    static let fasterLargeTest = """
        import time
        import unittest

        from bookmarks.store import Bookmark, Store


        def large_library(size: int) -> list[Bookmark]:
            \"\"\"`size` bookmarks, newest first as Store keeps them, made without Store.add.\"\"\"
            return [Bookmark(url=f"https://example.com/{n}", title=f"Page {n}") for n in reversed(range(size))]


        class LargeLibraryTest(unittest.TestCase):
            def test_a_large_library(self) -> None:
                store = Store()
                store._items = large_library(800_000)
                self.assertEqual(len(store.all()), 800_000)
                self.assertEqual(store.all()[0].url, "https://example.com/799999")
                self.assertEqual(store.all()[-1].url, "https://example.com/0")

            def test_add_to_a_large_library(self) -> None:
                store = Store()
                store._items = large_library(100_000)
                start = time.perf_counter()
                for n in range(1_000):
                    store.add(f"https://example.com/new/{n}")
                self.assertLess(time.perf_counter() - start, 1.0)

            def test_remove_from_a_large_library(self) -> None:
                store = Store()
                store._items = large_library(100_000)
                self.assertTrue(store.remove(store.all()[50_000].id))
                self.assertEqual(len(store.all()), 99_999)


        if __name__ == "__main__":
            unittest.main()

        """
    static let healthDoc = """
        # Health check

        The load balancer calls `GET /health` every 10 seconds and takes an instance out after three failures.

        ```sh
        curl localhost:8000/health
        ```

        """
    static let searchModule = """
        \"\"\"Search of bookmarks by a word of their URL or title.\"\"\"
        from bookmarks.store import Bookmark


        def matches(bookmark: Bookmark, query: str) -> bool:
            word = query.casefold()
            return word in bookmark.url.casefold() or word in bookmark.title.casefold()

        """

    /// health-endpoint's claude had three subagents work in copies of their own, made by Drakkar's `worktree-create`
    /// as Claude Code runs it, their starts and stops as its hooks tell: one wrote docs on a branch of its own, which
    /// the user merged, one committed a search and stopped, and one still edits the large-library test.
    static func showAgentWorktrees(_ site: Site, s: ScenarioContext) async throws {
        try await closeWorkspaceSettings(site, s: s)
        let workspace = try s.found(site.workspaces[.health], "health-endpoint")
        let pane = try s.found(site.project.tabState.tab(for: workspace)?.agentPane, "health-endpoint's claude")
        let session = try s.found(pane.sessionID, "the session of health-endpoint's claude")
        let folder = workspace.path
        let event = { (name: ClaudeHookEvent.Name, id: String) in
            s.app.store.handle(ClaudeHookEvent(name: name, sessionID: session, agentID: pane.agentID, subagentID: id))
        }
        try await showTab(of: .health, site, s: s)
        try await s.prepare(
            "Subagent \(cleanCopy) writes docs/health.md on \(cleanBranch) and stops; the user merges it"
        ) {
            event(.subagentStart, cleanCopy)
            let copy = try await makeAgentCopy(cleanCopy, of: folder, for: pane, session: session, s: s)
            _ = try await s.disk.git(["switch", "--quiet", "-c", cleanBranch], in: copy)
            try await s.disk.commit("Document the health check", writing: ["docs/health.md": healthDoc], in: copy)
            event(.subagentStop, cleanCopy)
            _ = try await s.disk.git(["merge", "--no-ff", "--quiet", "--no-edit", cleanBranch], in: folder)
        }
        try await s.prepare("Subagent \(unmergedCopy) commits a search of bookmarks and stops") {
            event(.subagentStart, unmergedCopy)
            let copy = try await makeAgentCopy(unmergedCopy, of: folder, for: pane, session: session, s: s)
            try await s.disk.commit(
                "Add a search of bookmarks by URL or title",
                writing: ["bookmarks/search.py": searchModule],
                in: copy
            )
            event(.subagentStop, unmergedCopy)
        }
        try await s.prepare("Subagent \(workingCopy) starts and rewrites the large-library test, not committed yet") {
            event(.subagentStart, workingCopy)
            let copy = try await makeAgentCopy(workingCopy, of: folder, for: pane, session: session, s: s)
            try Data(fasterLargeTest.utf8).write(to: copy.appending(path: "tests/test_large.py"))
            await site.project.refreshGit()
        }
        let group = "3 agent worktrees"
        try await s.step("Click ⑂ \(group)", within: .seconds(60)) {
            let row = try s.ui.sidebarButton(group, in: site.window)
            if !row.isAccessibilityExpanded() { try s.user.press(row) }
        } expect: {
            _ = try s.ui.sidebarButton("agent-\(workingCopy)", in: site.window)
        }
        let label = { (name: String) in (try? s.ui.sidebarButton(name, in: site.window))?.accessibilityLabel() ?? "" }
        let wanted = [
            ("agent-\(workingCopy)", "working"), ("agent-\(unmergedCopy)", "unmerged"), (cleanBranch, "clean"),
        ]
        let settled = await ScenarioWait.until(within: .seconds(30)) {
            for (name, state) in wanted {
                try s.check(label(name).contains(state), "\(name) \(state)", got: label(name))
            }
            _ = try s.ui.button("Clean up", in: site.window, inside: try s.ui.sidebarButton(group, in: site.window))
        }
        if let settled { s.note("agent-worktrees: \(settled)") }
        s.note("agent-worktrees: " + wanted.map { label($0.0) }.joined(separator: " | "))
    }

    /// Runs Drakkar's `worktree-create` for subagent `id` of `pane`, as Claude Code does, and returns the copy.
    private static func makeAgentCopy(
        _ id: String,
        of folder: URL,
        for pane: PaneModel,
        session: String,
        s: ScenarioContext
    ) async throws -> URL {
        let result = try await AgentCopiesScenario.runWorktreeCreate(
            for: pane,
            in: folder,
            session: session,
            name: "agent-\(id)",
            s: s
        )
        try s.check(result.succeeded, "worktree-create to make agent-\(id)", got: result.stderrText)
        let path = result.stdoutText.trimmingCharacters(in: .whitespacesAndNewlines)
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    /// The column of the sidebar with the rail beside it, between the title bar and the status bar.
    static func sidebarFrame(_ site: Site, s: ScenarioContext) -> NSRect {
        guard let sidebar = s.ui.views(in: site.window).first(where: { $0 is WorkspacesSidebar }) else {
            s.note("agent-worktrees: no sidebar to cut the picture to")
            return NSRect(origin: .zero, size: site.window.frame.size)
        }
        let frame = sidebar.convert(sidebar.bounds, to: nil)
        return NSRect(x: 0, y: frame.minY, width: frame.maxX, height: frame.height)
    }

    // MARK: - Find in a terminal

    /// The tests the shell runs: the store's, verbose, without the slow large library.
    static let findTestCommand = "python3 -m unittest tests.test_store -v"
    /// What the user looks for in the output, and the match made current with ↵: the second of the two tests' `ok`
    /// and the verdict's `OK`.
    static let terminalQuery = "ok"
    static let currentMatch = 2

    /// A shell below pagination's claude runs the tests; ⌘F, the query, and ↵ up to the second match from the top.
    ///
    /// Below, not beside: the shell is as wide as the tab, so unittest's rule of 70 dashes fits a line and the find
    /// card in its top right corner covers none of the output.
    static func showTerminalFind(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        try await showTab(of: .pagination, site, s: s)
        try await splitWithShell(of: .pagination, below: true, site, s: s)
        let made = site.project.activeTab?.orderedPanes.first { $0.kind == .shell }
        let pane = try s.found(made, "the shell")
        try await s.step("Type “\(findTestCommand)” and press Return", within: .seconds(120)) {
            try s.ui.terminal(of: pane).sendText(findTestCommand, submit: true)
        } expect: {
            let screen = try s.ui.screen(of: pane)
            let lines = screen.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
            let verdict = lines.contains { $0 == "OK" || $0.hasPrefix("OK (") || $0.hasPrefix("FAILED (") }
            try s.check(screen.contains("Ran ") && verdict, "the tests run", got: s.tail(screen))
        }
        let terminal = try s.ui.terminal(of: pane)
        try await s.step("Press ⌘F") {
            try s.user.press("f", .command, in: window)
        } expect: {
            let card = try s.found(TerminalFindScenario.visibleCard(in: window, s: s), "the find card")
            try s.check(card.hasFocus, "the find field focused", got: s.ui.focus(in: window))
        }
        var total = 0
        try await s.step("Type “\(terminalQuery)”") {
            s.user.type(terminalQuery, in: window)
        } expect: {
            let search = try s.found(terminal.search, "find open")
            let found = try s.found(search.total, "the count of matches")
            try s.check(found >= currentMatch, "\(currentMatch) matches at least", got: "\(found)")
            try ScenarioCheckFailure.requireEqual(search.position, found, "the newest match current")
            total = found
        }
        try await s.step("Press Return \(total - currentMatch) times") {
            for _ in 0..<(total - currentMatch) {
                s.user.type("\n", in: window)
                try await Task.sleep(for: .milliseconds(50))
            }
        } expect: {
            let search = try s.found(terminal.search, "find open")
            try ScenarioCheckFailure.requireEqual(search.position, currentMatch, "the current match")
            let card = try s.found(TerminalFindScenario.visibleCard(in: window, s: s), "the find card")
            _ = try s.ui.label("\(currentMatch) of \(total)", in: window, inside: card)
        }
    }

    // MARK: - The status bar

    /// validate-urls' claude in focus with the limits back in the status bar, while two new workspaces run their
    /// setup: the corner says `2 tasks`.
    static func showStatusBar(_ site: Site, s: ScenarioContext) async throws {
        let window = site.window
        // The card of workspace-settings stays open until agent-worktrees closes it: a run without that one closes it
        // here, or its shade darkens the bar.
        try await closeWorkspaceSettings(site, s: s)
        try await s.prepare("Settings › Agents: the user ticks 5h / week limits again") {
            var settings = s.app.store.settings
            settings.statusBarParts.limits = true
            await s.app.store.appSettings.save(settings)
        }
        try await focusAgent(of: .validation, site, s: s)
        let before = Set(site.project.workspaces.map(\.path))
        try await s.step("Press ⌘N twice (claude in a new workspace)", within: .seconds(30)) {
            try s.user.press("n", .command, in: window)
            try await Task.sleep(for: .milliseconds(300))
            try s.user.press("n", .command, in: window)
        } expect: {
            let made = site.project.creations.pending.count + site.project.workspaces.count - before.count
            try s.check(made >= 2, "two workspaces under way", got: "\(made)")
        }
        newWorkspaces = { Set(site.project.workspaces.map(\.path)).subtracting(before) }
        let both = await ScenarioWait.until(within: .seconds(90)) {
            _ = try s.ui.label("2 tasks", in: window, inside: try s.ui.activityCorner(in: window))
        }
        if let both { s.note("terminal-status-bar: no 2 tasks in the corner: \(both)") }
        try await focusAgent(of: .validation, site, s: s)
        let bar = try s.found(s.ui.views(in: window).first { $0 is StatusBarView }, "the status bar")
        let texts = UIProbe.subtree(bar).compactMap { ($0 as? TextLabel)?.stringValue }.filter { !$0.isEmpty }
        s.note("terminal-status-bar: " + texts.joined(separator: " | "))
    }

    /// The workspaces ⌘N made for the status bar's picture, once they are there.
    @MainActor static var newWorkspaces: () -> Set<URL> = { [] }

    /// Clicks the claude pane in the tab of `agent`, as the user does.
    private static func focusAgent(of agent: Agent, _ site: Site, s: ScenarioContext) async throws {
        let workspace = try s.found(site.workspaces[agent], "the workspace of \(agent.name)")
        let tab = try s.found(site.project.tabState.tab(for: workspace), "the tab of \(agent.name)")
        let pane = try s.found(tab.agentPane, "the claude of \(agent.name)")
        try await s.step("Click the claude of \(agent.name)") {
            site.project.showPlace(site.project)
            site.project.viewState.show(.workspaces)
            site.project.tabState.activate(tab)
            site.window.makeFirstResponder(try s.ui.terminal(of: pane))
        } expect: {
            try s.check(site.project.activeTab === tab, "\(agent.name) in front", got: "another tab")
            try s.check(tab.focusedPane === pane, "its claude in focus", got: "another pane")
        }
    }

    /// The status bar along the bottom of the window.
    static func statusBarFrame(_ site: Site, s: ScenarioContext) -> NSRect {
        guard let bar = s.ui.views(in: site.window).first(where: { $0 is StatusBarView }) else {
            s.note("terminal-status-bar: no status bar to cut the picture to")
            return NSRect(origin: .zero, size: site.window.frame.size)
        }
        return bar.convert(bar.bounds, to: nil)
    }

    /// Waits for the setups of the status bar's picture to end, so the next pages start from a quiet window.
    static func waitForNewWorkspaces(_ site: Site, s: ScenarioContext) async {
        let done = await ScenarioWait.until(within: .seconds(180)) {
            try s.check(s.ui.hasNoActivityCorner(in: site.window), "no task left", got: "still setting up")
            try s.check(newWorkspaces().count == 2, "two new workspaces", got: "\(newWorkspaces().count)")
        }
        if let done { s.note("terminal-status-bar: the new workspaces after it: \(done)") }
    }

    // MARK: - Settings › Notifications

    /// Settings › Notifications as Drakkar has it by default: the run sent every notice to the history.
    static func showNotificationsPage(_ site: Site, s: ScenarioContext) async throws {
        await waitForNewWorkspaces(site, s: s)
        try await s.prepare("The user puts Settings › Notifications back as it came: notices in the window again") {
            var settings = s.app.store.settings
            settings.notifications = NotificationSettings()
            await s.app.store.appSettings.save(settings)
        }
        try await openSettings(at: "Notifications", site, s: s)
        try await s.step("Look at the table") {
        } expect: {
            let settings = try s.ui.settingsWindow()
            for column in ["IN WINDOW", "MACOS", "SOUND"] {
                try s.check(s.ui.showsText(column, in: settings), column, got: s.ui.buttonSummary(in: settings))
            }
        }
    }

    // MARK: - Settings › Proxy

    /// This Mac's proxy in the picture: a proxy client on this Mac, as companies run one, and a sign-in for it.
    static let proxyPort: UInt16 = 3128
    static let proxyUser = "sam.rivera"
    static let proxyPassword = "bookmarks-demo"
    static let proxyBypass = "bookmarks.internal, 10.0.0.0/8"
    /// The proxy of the picture while it runs: Check goes through it.
    @MainActor private static var proxy: NWListener?

    /// Settings › Proxy: This Mac on Custom with its fields, and Check through the proxy.
    static func showProxyPage(_ site: Site, s: ScenarioContext) async throws {
        let port = try await s.prepare("A proxy client runs on this Mac at 127.0.0.1:\(proxyPort)") {
            let started = try await SiteShotsProxy.start(port: proxyPort)
            proxy = started.listener
            return started.port
        }
        let address = "http://127.0.0.1:\(port)"
        let store = try s.found(s.app.store.agentProxy, "the agents' proxy")
        try await openSettings(at: "Proxy", site, s: s)
        let settings = try s.ui.settingsWindow()
        try await s.step("Click This Mac, then Custom") {
            try s.user.press(try s.found(s.ui.accessibleButtons("This Mac", in: settings).first, "This Mac"))
            try s.user.press(try s.ui.accessibleButton("Custom", in: settings))
        } expect: {
            try ScenarioCheckFailure.requireEqual(store.mac.mode, .custom, "This Mac's mode")
            _ = try s.found(ProxySettingsScenario.field("Address", s, in: settings), "the Address field")
        }
        for (label, text) in [("Address", address), ("User", proxyUser), ("Password", proxyPassword)] {
            try await s.step("Type the \(label) and press ↵") {
                try ProxySettingsScenario.type(text + "\n", into: label, s, in: settings)
            } expect: {
                try ScenarioCheckFailure.requireEqual(store.mac.mode, .custom, "This Mac's mode")
            }
        }
        try await s.step("Type the Bypass and press ↵") {
            try ProxySettingsScenario.type(proxyBypass + "\n", into: "Bypass", s, in: settings)
        } expect: {
            try ScenarioCheckFailure.requireEqual(store.mac.fields.address, address, "This Mac's address")
            try ScenarioCheckFailure.requireEqual(store.mac.fields.bypass, proxyBypass, "This Mac's bypass")
        }
        try await s.step("Click Check", within: .seconds(60)) {
            try s.user.press(try s.ui.accessibleButton("Check", in: settings))
        } expect: {
            let state = store.checkState(of: .thisMac)
            guard case .checked(let result, _) = state else {
                throw ScenarioCheckFailure(expected: "the check over", actual: String(describing: state))
            }
            s.note("settings-proxy: Check says “\(result.words())”")
        }
    }

    /// Stops the proxy of the picture.
    static func stopProxy(s: ScenarioContext) async throws {
        try await s.prepare("The proxy client stops") {
            proxy?.cancel()
            proxy = nil
        }
    }
}

/// A proxy on 127.0.0.1 that passes HTTPS through with `CONNECT`, as a company's proxy client does; it asks for no
/// sign-in and takes any.
nonisolated enum SiteShotsProxy {
    /// Starts listening on `port`, or on any free port when it is taken.
    ///
    /// - Returns: The listener and its port.
    static func start(port: UInt16) async throws -> (listener: NWListener, port: UInt16) {
        do {
            return try await listen(on: port)
        } catch {
            return try await listen(on: 0)
        }
    }

    private static func listen(on port: UInt16) async throws -> (listener: NWListener, port: UInt16) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? .any)
        let listener = try NWListener(using: parameters)
        let queue = DispatchQueue(label: "site-shots-proxy")
        listener.newConnectionHandler = { client in serve(client, on: queue) }
        let ready: UInt16 = try await withCheckedThrowingContinuation { continuation in
            let once = Once()
            listener.stateUpdateHandler = { state in
                switch state {
                case .ready: once.run { continuation.resume(returning: listener.port?.rawValue ?? port) }
                case .failed(let error): once.run { continuation.resume(throwing: error) }
                case .waiting(let error):
                    listener.cancel()
                    once.run { continuation.resume(throwing: error) }
                default: break
                }
            }
            listener.start(queue: queue)
        }
        return (listener, ready)
    }

    /// Reads the request of `client`; a `CONNECT host:port` gets the connection, anything else a 405.
    private static func serve(_ client: NWConnection, on queue: DispatchQueue) {
        client.start(queue: queue)
        readHead(of: client, Data()) { head in
            guard let head, let line = String(bytes: head, encoding: .utf8)?.split(separator: "\r\n").first else {
                client.cancel()
                return
            }
            let words = line.split(separator: " ")
            guard words.count >= 2, words[0] == "CONNECT", let colon = words[1].lastIndex(of: ":"),
                let port = NWEndpoint.Port(String(words[1][words[1].index(after: colon)...]))
            else {
                answer("405 Method Not Allowed", to: client)
                return
            }
            let host = NWEndpoint.Host(String(words[1][..<colon]))
            let upstream = NWConnection(host: host, port: port, using: .tcp)
            let once = Once()
            upstream.stateUpdateHandler = { state in
                switch state {
                case .ready:
                    once.run {
                        client.send(
                            content: Data("HTTP/1.1 200 Connection established\r\n\r\n".utf8),
                            completion: .contentProcessed { _ in
                                pipe(from: client, to: upstream)
                                pipe(from: upstream, to: client)
                            }
                        )
                    }
                case .failed, .waiting:
                    once.run {
                        upstream.cancel()
                        answer("502 Bad Gateway", to: client)
                    }
                default: break
                }
            }
            upstream.start(queue: queue)
        }
    }

    /// Reads from `client` up to the empty line that ends the request's head.
    private static func readHead(of client: NWConnection, _ read: Data, then: @escaping @Sendable (Data?) -> Void) {
        client.receive(minimumIncompleteLength: 1, maximumLength: 8192) { data, _, isComplete, error in
            var head = read
            if let data { head.append(data) }
            if head.range(of: Data("\r\n\r\n".utf8)) != nil {
                then(head)
            } else if isComplete || error != nil || head.count > 65536 {
                then(nil)
            } else {
                readHead(of: client, head, then: then)
            }
        }
    }

    private static func answer(_ status: String, to client: NWConnection) {
        client.send(
            content: Data("HTTP/1.1 \(status)\r\nContent-Length: 0\r\n\r\n".utf8),
            completion: .contentProcessed { _ in client.cancel() }
        )
    }

    /// Passes what `source` sends on to `target` until either ends.
    private static func pipe(from source: NWConnection, to target: NWConnection) {
        source.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
            if let data, !data.isEmpty {
                target.send(
                    content: data,
                    completion: .contentProcessed { sent in
                        if sent == nil, !isComplete, error == nil {
                            pipe(from: source, to: target)
                        } else {
                            source.cancel()
                            target.cancel()
                        }
                    }
                )
            } else if isComplete || error != nil {
                source.cancel()
                target.cancel()
            } else {
                pipe(from: source, to: target)
            }
        }
    }

    /// Runs a block once, from whichever thread gets there first.
    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var done = false

        func run(_ block: () -> Void) {
            lock.lock()
            let first = !done
            done = true
            lock.unlock()
            if first { block() }
        }
    }
}
#endif
