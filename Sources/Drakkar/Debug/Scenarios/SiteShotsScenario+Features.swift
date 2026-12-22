#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// The shots of Settings › Connections, of an agent handing work out and of the notices.
extension SiteShotsScenario {
    // MARK: - Connections

    /// The connections of the shot: none is ever reached, nothing tests them, and every value is a stand-in.
    static let demoConnections: [Connection] = {
        let github = MCPHTTPServer(
            url: "https://api.githubcopilot.com/mcp/",
            headers: ["Authorization": "Bearer ${GITHUB_TOKEN}"]
        )
        let sentry = MCPStdioServer(
            command: "npx",
            args: ["-y", "@sentry/mcp-server"],
            env: ["SENTRY_ACCESS_TOKEN": "${SENTRY_ACCESS_TOKEN}"]
        )
        // Addresses of the documentation range, which no host has.
        let prod = SSHServer(host: "203.0.113.10", user: "deploy", key: .file("~/.ssh/id_ed25519"))
        let staging = SSHServer(host: "203.0.113.20", user: "deploy", key: .file("~/.ssh/id_ed25519"))
        return [
            Connection(name: "github", kind: .mcpHTTP(github)),
            Connection(name: "sentry", kind: .mcpStdio(sentry)),
            Connection(name: "PYPI_TOKEN", kind: .secret),
            Connection(name: "bookmarks.prod", kind: .ssh(prod), environment: .production),
            Connection(name: "bookmarks.staging", kind: .ssh(staging), environment: .staging),
        ]
    }()

    /// Settings › Connections with ``demoConnections``, the folder bookmarks bound to the project, github picked.
    static func showConnections(_ site: Site, s: ScenarioContext) async throws {
        let connections = s.app.store.connections
        let root = site.project.project.root.path(percentEncoded: false)
        try await s.prepare("The user's connections: github, sentry, PYPI_TOKEN and the folder bookmarks") {
            for connection in demoConnections {
                try await connections.save(connection, replacing: nil)
                for secret in connection.secretNames {
                    try await connections.setValue("stand-in-value", for: secret, in: connection.name)
                }
            }
            let binding = ConnectionBinding(projects: [root])
            for name in ["github", "sentry", "PYPI_TOKEN"] {
                try await connections.bind(connection: name, to: binding, notifying: false)
            }
            try await connections.bind(folder: "bookmarks", to: binding, notifying: false)
        }
        var shown: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: site.window)
        } expect: {
            shown = try s.ui.settingsWindow()
        }
        let settings = try s.found(shown, "the Settings window")
        try await s.prepare("The user makes Settings \(Int(settingsSize.width))×\(Int(settingsSize.height))") {
            settings.setFrame(NSRect(origin: settings.frame.origin, size: settingsSize), display: true)
            settings.contentView?.layoutSubtreeIfNeeded()
        }
        try await s.step("Click Connections in the list") {
            try s.user.press(try s.ui.accessibleButton("Connections", in: settings))
        } expect: {
            try s.ui.requireSettingsPage("Connections", in: settings)
            _ = try s.ui.accessibleButton("bookmarks.prod", in: settings)
        }
        try await s.step("Click github") {
            try s.user.press(try s.ui.accessibleButton("github", in: settings))
        } expect: {
            let row = try ConnectionsSettingsScenario.connectionRow("github", s, in: settings)
            try s.check(row.isSelected, "github picked", got: "not")
        }
    }

    /// The Settings window of the connections shot, in points: at its narrowest, where the config wraps its lines,
    /// so `${GITHUB_TOKEN}` in the config, Test connection and the row of its value lie close together.
    static let settingsSize = NSSize(width: 860, height: 780)

    // MARK: - Signing in

    /// The connection of the sign-in picture: an MCP server that asks for a sign-in in the browser, as Atlassian's does.
    static let signInConnection = "atlassian"
    /// Its server while the run lasts: ``ScenarioOAuthServer`` on 127.0.0.1, which the cut picture leaves out.
    @MainActor private static var oauthServer: ScenarioOAuthServer?

    /// SIGN-IN of atlassian's card in Settings › Connections, synced to the run's server: This Mac signed in, then the
    /// server, each in the stand-in browser, and the tools of the test after This Mac's sign-in listed under them.
    static func showSignIns(_ site: Site, s: ScenarioContext) async throws {
        let store = s.app.store
        let name = signInConnection
        let server = try await s.prepare("Find the run's server") { try ScenarioServer.ofThisRun().name }
        try await s.prepare("\(name), an MCP server that asks for a sign-in; Sync connections on for \(server)") {
            let started = try await ScenarioOAuthServer.start()
            oauthServer = started
            try await store.connections.save(started.connection(named: name), replacing: nil)
            store.machines.update(server) { $0.syncConnections = true }
        }
        try await openSettings(at: "Connections", site, s: s)
        let settings = try s.ui.settingsWindow()
        try await s.step("Click \(name)") {
            try s.user.press(try s.ui.accessibleButton(name, in: settings))
        } expect: {
            let row = try ConnectionsSettingsScenario.connectionRow(name, s, in: settings)
            try s.check(row.isSelected, "\(name) picked", got: "not")
        }
        try await s.step("Click Test connection", within: .seconds(30)) {
            try s.user.press(try s.ui.accessibleButton("Test connection", in: settings))
        } expect: {
            try s.check(store.connections.signIns.showsGroup(of: name), "SIGN-IN shown", got: "not")
            _ = try s.ui.accessibleButton("Sign in… \(server)", in: settings)
        }
        for machine in [SignInMachine.thisMac, .server(server)] {
            try await s.step("Click Sign in… of \(machine.name)", within: .seconds(60)) {
                try s.user.press(try s.ui.accessibleButton("Sign in… \(machine.name)", in: settings))
            } expect: {
                let row = store.connections.signIns.rows(of: name).first { $0.machine == machine }
                guard case .signedIn? = row?.state else {
                    throw ScenarioCheckFailure(
                        expected: "\(machine.name) signed in",
                        actual: "\(String(describing: row))"
                    )
                }
                let tools = store.connections.listings.tools[name]?.count ?? 0
                try s.check(tools == ScenarioOAuthServer.tools.count, "its tools listed", got: "\(tools)")
            }
        }
    }

    /// SIGN-IN and TOOLS of the card, the pane's full width: the config above them names the stand-in's address.
    static func signInFrame(s: ScenarioContext) throws -> NSRect {
        let settings = try s.ui.settingsWindow()
        let elements = s.ui.accessibleElements(in: settings)
        let label = try s.found(elements.first { $0.role == .staticText && $0.name == "SIGN-IN" }, "SIGN-IN")
        let toolNames = Set(ScenarioOAuthServer.tools.map(\.name))
        let tools = elements.filter { $0.role == .staticText && toolNames.contains($0.name) }
        let last = try s.found(tools.last, "the tools of \(signInConnection)")
        let top = settings.convertFromScreen(try s.found(label.object.accessibilityFrame?(), "the frame of SIGN-IN"))
        let bottom = settings.convertFromScreen(try s.found(last.object.accessibilityFrame?(), "the frame of a tool"))
        let size = settings.frame.size
        let maxY = min(size.height, top.maxY + cropMargin)
        let minY = max(0, bottom.minY - cropMargin)
        let left = top.minX - cropMargin
        return NSRect(x: left, y: minY, width: size.width - left, height: maxY - minY)
    }

    /// Closes Settings, as the user does with its close button.
    static func closeSettings(s: ScenarioContext) async throws {
        guard let settings = try? s.ui.settingsWindow() else { return }
        try await s.step("Click the close button of Settings") {
            try s.found(settings.standardWindowButton(.closeButton), "the close button").performClick(nil)
        } expect: {
            try s.check(!settings.isVisible, "Settings closed", got: "open")
        }
    }

    // MARK: - Handing work out

    /// The workspaces the lead hands out, by name.
    static let handedOut = ["delete-endpoint", "port-option"]

    /// What the user asks the lead, a claude in a new tab of main: the picture reads the request, the call and the
    /// table it answers both reports with.
    static let leadRequest =
        "Hand two tasks to workspaces of their own. delete-endpoint: add DELETE /bookmarks/<id> with a test. "
        + "port-option: take the port from a PORT variable and note it in the README. Sum up both in a table."

    /// The tab of the lead once it is opened: a tab of main, which goes beside the tab in front, not last.
    @MainActor private static var lead: TabModel?

    /// The lead's tab in main.
    static func leadTab(_ site: Site, s: ScenarioContext) throws -> TabModel {
        let tab = try s.found(lead, "the lead's tab")
        try s.check(site.project.mainTabs.contains { $0 === tab }, "the lead's tab in main", got: "closed")
        return tab
    }

    /// The workspace the lead handed out as `name`, `nil` before it is there.
    static func handedOutWorkspace(_ name: String, _ site: Site) -> WorkspaceModel? {
        site.project.workspaces.first { $0.branch?.hasSuffix("/\(name)") == true }
    }

    /// Opens the lead in a new tab of main and types ``leadRequest`` to it, as the user does, without sending it.
    static func typeLeadRequest(_ site: Site, s: ScenarioContext) async throws {
        let tab = try await openClaudeTabInMain(site, s: s)
        lead = tab
        let pane = try s.found(tab.agentPane, "the lead's claude")
        try await s.step("Type the request to the lead") {
            let terminal = try s.ui.terminal(of: pane)
            for character in leadRequest {
                terminal.sendText(String(character))
                try? await Task.sleep(for: .milliseconds(15))
            }
        } expect: {
            let screen = try s.ui.screen(of: pane)
            // The prompt wraps the request at the terminal's width: its words, one space apart.
            let words = screen.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            try s.check(words.contains("Sum up both"), "the request typed", got: s.tail(screen))
        }
    }

    /// Sends the request with Return and waits for the workspaces it hands out.
    static func sendLeadRequest(_ site: Site, s: ScenarioContext) async throws {
        let tab = try leadTab(site, s: s)
        let pane = try s.found(tab.agentPane, "the lead's claude")
        try await s.step("Press Return to the lead", within: .seconds(90)) {
            try s.ui.terminal(of: pane).sendText("", submit: true)
        } expect: {
            for name in handedOut {
                let workspace = try s.found(
                    handedOutWorkspace(name, site),
                    "a workspace \(name)",
                    got: "workspaces: \(site.project.workspaces.map { $0.branch ?? $0.folderName })"
                )
                _ = try s.found(site.project.tabState.tab(for: workspace), "a tab of \(name)")
            }
        }
    }

    /// Waits until the agents handed out are done and the lead, woken with their reports, answered them.
    static func waitForReports(_ site: Site, s: ScenarioContext) async throws {
        let lead = try leadTab(site, s: s)
        for _ in 0..<2 {
            try await s.step("Wait for the workspaces' reports to the lead", within: .seconds(420)) {
            } expect: {
                let statuses = handedOut.map { name in
                    (name, handedOutWorkspace(name, site).flatMap { site.project.tabState.tab(for: $0)?.status })
                }
                let shown = statuses.map { "\($0.0): \($0.1.map { "\($0)" } ?? "no tab")" }.joined(separator: ", ")
                // Done turns idle once the user saw it.
                let finished: Set<AgentStatus> = [.done, .idle]
                try s.check(statuses.allSatisfy { $0.1.map(finished.contains) == true }, "both done", got: shown)
                try s.check(
                    finished.contains(lead.status),
                    "the lead done after their reports",
                    got: "\(lead.status); \(shown)"
                )
            }
            // A report wakes the lead a moment after its workspace is done: the second look sees whether it did.
            try await pause(4)
        }
        try await s.prepare("The user looks at the lead") {
            site.project.showPlace(site.project)
            site.project.viewState.show(.workspaces)
            site.project.tabState.activate(lead)
        }
    }

    // MARK: - Notices

    /// What the user asks the agents for the notices: two answer at once, one asks the user a question first.
    static let attentionAsks: [(workspace: String, ask: String)] = [
        ("delete-endpoint", "In one sentence, what did you change? Do not run anything."),
        ("port-option", "In one sentence, what did you change? Do not run anything."),
    ]
    static let questionAsk =
        "Use the AskUserQuestion tool to ask me whether GET /health should also return the app's version. "
        + "Change nothing until I answer."

    /// Lets the notices of agents into the window, the lead in front, and gives three agents behind it a short ask.
    static func askForAttention(_ site: Site, s: ScenarioContext) async throws {
        let lead = try leadTab(site, s: s)
        try await s.prepare("The user looks at the lead") {
            site.project.showPlace(site.project)
            site.project.viewState.show(.workspaces)
            site.project.tabState.activate(lead)
        }
        try await showInWindow([.needsYou, .finished], s: s)
        var asks: [(PaneModel, String)] = []
        for (name, ask) in attentionAsks {
            let workspace = try s.found(handedOutWorkspace(name, site), "the workspace \(name)")
            asks.append(
                (try s.found(site.project.tabState.tab(for: workspace)?.agentPane, "the claude of \(name)"), ask)
            )
        }
        let health = try s.found(site.workspaces[.health], "the workspace of \(Agent.health.name)")
        let asking = try s.found(site.project.tabState.tab(for: health)?.agentPane, "the claude of health-endpoint")
        asks.append((asking, questionAsk))
        // The user asked them before turning to the lead; their answers come while it is in front.
        try await s.prepare("Three agents behind the lead have a short ask each") {
            for (pane, ask) in asks { try s.ui.terminal(of: pane).sendText(ask, submit: true) }
        }
    }

    /// Lets the notices of `categories` into the window, as Settings › Notifications does; the rest go to the history.
    static func showInWindow(_ categories: [NoticeCategory], s: ScenarioContext) async throws {
        let names = categories.isEmpty ? "none" : categories.map(\.rawValue).joined(separator: " and ")
        try await s.prepare("Settings › Notifications: notices in the window — \(names)") {
            var settings = s.app.store.settings
            for category in NoticeCategory.allCases {
                settings.notifications[category].inWindow = categories.contains(category)
            }
            await s.app.store.appSettings.save(settings)
        }
    }

    /// Waits for the first notice of an agent and holds the stack, as the pointer resting on it does, until three are
    /// there or the asks had their time.
    static func holdNotices(_ site: Site, s: ScenarioContext) async throws {
        let center = s.app.store.noticeCenter
        let place = try s.found(NoticeStack.of(site.window)?.place, "the notice stack of the window")
        let notices = { center.stack(in: place).filter { if case .agent = $0.content { true } else { false } } }
        try await s.step("Wait for the first notice of an agent", within: .seconds(60)) {
        } expect: {
            try s.check(!notices().isEmpty, "a notice in the window", got: "none")
        }
        // The pointer over the stack stops the timers of all its notices, and of those that come while it rests.
        center.hold(place)
        _ = await ScenarioWait.until(within: .seconds(30), every: .milliseconds(200)) {
            try s.check(notices().count >= attentionAsks.count + 1, "a notice of each", got: "\(notices().count)")
        }
    }

    /// Waits for the notices of at least two agents in the window for the picture.
    static func waitForNotices(_ site: Site, s: ScenarioContext) async throws {
        let center = s.app.store.noticeCenter
        let place = try s.found(NoticeStack.of(site.window)?.place, "the notice stack of the window")
        try await s.step("Look at the notices of the agents", within: .seconds(60)) {
        } expect: {
            let notices = center.stack(in: place).filter { if case .agent = $0.content { true } else { false } }
            try s.check(notices.count >= 2, "two notices of agents or more", got: "\(notices.count)")
            // The notice and the sidebar tell the same: the agent that asks needs you there too.
            let health = site.workspaces[.health].flatMap { site.project.tabState.tab(for: $0)?.status }
            let words = health.map { "\($0)" } ?? "no tab"
            try s.check(health == .needsYou, "health-endpoint needs you", got: words)
            let views = s.ui.views(in: site.window).compactMap { $0 as? NoticeView }
                .filter { !$0.isHiddenOrHasHiddenAncestor }
            try s.check(views.count == center.stack(in: place).count, "each notice drawn", got: "\(views.count)")
        }
        try await pause(1)
    }
}
#endif
