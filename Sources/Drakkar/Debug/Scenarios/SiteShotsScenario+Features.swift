#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation

/// The shots of the workspaces one by one, of Settings › Connections, of an agent handing work out and of the notices.
extension SiteShotsScenario {
    // MARK: - Workspaces one by one

    /// Clicks main of this Mac in the sidebar, as the user does: the film of the servers starts there.
    static func clickMain(_ site: Site, s: ScenarioContext) async throws {
        let project = site.project
        try await s.step("Click main of this Mac in the sidebar") {
            // The server's main reads the same and sits lower: this Mac's group is the first.
            let rows = s.ui.views(in: site.window).compactMap { $0 as? WorkspaceRowView }.filter { row in
                UIProbe.subtree(row).contains { ($0 as? NSTextField)?.stringValue == "main" }
            }
            let top = rows.max { $0.convert($0.bounds, to: nil).maxY < $1.convert($1.bounds, to: nil).maxY }
            try s.user.press(try s.found(top, "the row of main"))
        } expect: {
            try s.check(project.shownStore === project, "this Mac's place shown", got: "the server's")
            let tab = try s.found(project.activeTab, "an active tab")
            try s.check(project.mainTabs.contains { $0 === tab }, "a tab of main in front", got: "another tab")
        }
    }

    /// Clicks the workspaces in the sidebar one after another, as the user does: two of this Mac's, then the server's.
    static func walkWorkspaces(_ site: Site, s: ScenarioContext) async throws {
        try await pause(2.5)
        for agent in [Agent.health, .validation] {
            let workspace = try s.found(site.workspaces[agent], "the workspace of \(agent.name)")
            try await s.step("Click \(agent.name) in the sidebar") {
                try s.user.press(try s.ui.workspaceRow(agent.name, in: site.window))
            } expect: {
                let tab = try s.found(site.project.activeTab, "an active tab")
                try s.check(tab === site.project.tab(for: workspace), "\(agent.name) in front", got: "another tab")
            }
            try await pause(2.5)
        }
        let place = site.server.place
        try await s.step("Click \(serverWorkspace) on \(place.mainName) in the sidebar") {
            try s.user.press(try s.ui.workspaceRow(serverWorkspace, in: site.window))
        } expect: {
            try s.check(site.project.shownStore === place, "the place on the server shown", got: "this Mac's")
            let tab = try s.found(place.activeTab, "an active tab on the server")
            let shown = place.tabs(for: site.server.workspace).contains { $0 === tab }
            try s.check(shown, "\(serverWorkspace) in front", got: "another tab")
        }
        try await pause(4)
    }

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

    /// What the user asks the lead, a real claude in a new tab of main: each answer of it a table narrow enough to
    /// stand beside the sidebar's rows of the workspaces in the website's picture.
    static let leadRequest =
        "Hand two tasks to workspaces of their own with create_workspaces, in one call, both of type feature. "
        + "delete-endpoint: add DELETE /bookmarks/<id> to bookmarks/app.py, with a test in tests/test_app.py. "
        + "port-option: let python3 -m bookmarks.app take its port from a PORT variable, and say so in README.md. "
        + "Tell each agent not to run anything. Then, and after each report, reply with only a Markdown table, "
        + "no words around it: a row per workspace, columns Workspace and Status, the status in four words at most, "
        + "working or what it changed once done."

    /// The window while the lead hands work out: lower than ``size``, so the lead's last answer, just above its
    /// prompt, stands beside the rows of the workspaces it made, and narrower, so the lead's terminal ends inside the
    /// site's crops and none of its lines runs past their edge.
    static let delegateSize = NSSize(width: 1020, height: 734)

    /// Makes the project window `size`, its top left corner where it is, as the user does by dragging its edge.
    static func resize(_ site: Site, to size: NSSize, s: ScenarioContext) async throws {
        let window = site.window
        guard window.frame.size != size else { return }
        try await s.prepare("The user makes the window \(Int(size.width))×\(Int(size.height))") {
            let frame = window.frame
            let origin = NSPoint(x: frame.minX, y: frame.maxY - size.height)
            window.setFrame(NSRect(origin: origin, size: size), display: true)
            window.contentView?.layoutSubtreeIfNeeded()
        }
    }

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
            try s.check(words.contains("Tell each agent"), "the request typed", got: s.tail(screen))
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
                _ = try s.found(site.project.tab(for: workspace), "a tab of \(name)")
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
                    (name, handedOutWorkspace(name, site).flatMap { site.project.tab(for: $0)?.status })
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
            site.project.show(.workspaces)
            site.project.activate(lead)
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
            site.project.show(.workspaces)
            site.project.activate(lead)
        }
        try await s.prepare("Settings › Notifications: agents that need you or finish show in the window") {
            var settings = s.app.store.settings
            for category in [NoticeCategory.needsYou, .finished] { settings.notifications[category].inWindow = true }
            await s.app.store.saveSettings(settings)
        }
        var asks: [(PaneModel, String)] = []
        for (name, ask) in attentionAsks {
            let workspace = try s.found(handedOutWorkspace(name, site), "the workspace \(name)")
            asks.append((try s.found(site.project.tab(for: workspace)?.agentPane, "the claude of \(name)"), ask))
        }
        let health = try s.found(site.workspaces[.health], "the workspace of \(Agent.health.name)")
        let asking = try s.found(site.project.tab(for: health)?.agentPane, "the claude of health-endpoint")
        asks.append((asking, questionAsk))
        // The user asked them before turning to the lead; their answers come while it is in front.
        try await s.prepare("Three agents behind the lead have a short ask each") {
            for (pane, ask) in asks { try s.ui.terminal(of: pane).sendText(ask, submit: true) }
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
            let health = site.workspaces[.health].flatMap { site.project.tab(for: $0)?.status }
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
