#if DEBUG
import AppKit
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// A connection to an MCP server that asks for a sign-in, as Atlassian's does, on a fake server and browser.
///
/// Allowed and tested, it needs a sign-in: SIGN-IN shows This Mac not signed in. Sign in… waits for the browser, which
/// comes back, and the test lists the tools. An agent's call after the access token expired renews it unnoticed, the
/// refresh token rotated once; after the server stopped taking the sign-in, the call fails, the row says sign-in
/// expired, a notice tells it and the bell is red. Sign in… of the notice signs in again with the same client, and Sign
/// out revokes the grant at the server. No token reaches a file.
enum ConnectionsOAuthScenario {
    private static let name = "tracker"
    private static let expiredTitle = "tracker: sign-in expired"
    private static let signInNote = "Each machine signs in on its own."
    private static let expiryDetail = "Agents can't reach it until you sign in again."

    static let scenario = Scenario(
        block: .settings,
        covers: ScenarioPaths(
            "Sources/DrakkarUI/Settings/SettingsConnectionSignIn.swift",
            "Sources/DrakkarState/Automations/ConnectionSignInsStore.swift",
            "Sources/DrakkarServices/Connections/ConnectionSignIns.swift",
            "Sources/DrakkarServices/Connections/MCPHTTPChannel.swift",
            "Sources/DrakkarServices/Connections/MCPOAuthCallbackListener.swift",
            "Sources/DrakkarServices/Connections/MCPOAuthHTTP.swift",
            "Sources/DrakkarServices/Connections/MCPSignInError.swift",
            "Sources/DrakkarServices/Connections/MCPSignInLock.swift",
            "Sources/DrakkarModel/MCP/OAuth/"
        ),
        summary:
            "An MCP server that asks for a sign-in: Allow and Test connection show Needs sign-in and SIGN-IN; Sign in… "
            + "waits for the browser, then signed in and the tools; an expired access token renews unnoticed with one "
            + "rotation; a revoked sign-in fails the agent's call, sign-in expired with a notice and a red bell; Sign "
            + "in… of the notice reuses the client, Sign out revokes at the server",
        usesStandInBrowser: true
    ) { s in
        try await run(s)
    }

    /// What the steps work with.
    private struct Stand {
        let oauth: ScenarioOAuthServer
        let browser: ScenarioBrowser
        let signIns: ConnectionSignIns
        let support: URL
        let window: NSWindow
        let settings: NSWindow
        let agent: PaneModel
    }

    private static func run(_ s: ScenarioContext) async throws {
        let oauth = try await s.prepare("Start tracker's server, which asks for a sign-in") {
            try await ScenarioOAuthServer.start()
        }
        defer { oauth.stop() }
        let browser = try s.found(s.app.browser, "the stand-in browser")
        let keychain = try s.found(s.app.keychain, "the run's Keychain")
        let support = s.root.url.appending(path: "support", directoryHint: .isDirectory)
        let signIns = ConnectionsConfig(folder: AppSupportFolder(url: support), keychain: keychain).signIns
        let connections = s.app.store.connections

        let repo = try await s.prepare("Make the repository backend on main") {
            try await s.disk.makeGitRepository("backend")
        }
        let window = try await s.openProject(repo)
        let project = try s.ui.project(at: repo)
        var claude: PaneModel?
        try await s.step("Choose File › New Claude Tab", within: .seconds(30)) {
            try s.user.choose("File", "New Claude Tab", in: window)
        } expect: {
            claude = try s.runningClaude(in: project)
        }
        let agent = try s.found(claude, "the claude pane")
        let settings = try await openConnections(oauth, s: s, window: window, support: support)
        let t = Stand(
            oauth: oauth,
            browser: browser,
            signIns: signIns,
            support: support,
            window: window,
            settings: settings,
            agent: agent
        )
        try await allowAndTest(t, s: s)
        try await signIn(t, s: s)
        try await s.prepare("tracker is bound to backend") {
            let root = project.project.root.path(percentEncoded: false)
            _ = try await connections.bind(
                connection: name,
                to: ConnectionBinding(projects: [root]),
                notifying: false
            )
        }
        try await renewUnnoticed(t, s: s)
        let notice = try await expire(t, s: s)
        try await signInAgainAndOut(t, s: s, notice: notice)
        try requireNoTokens(in: support, s: s)
    }

    /// Settings › Connections with tracker added to connections.json by hand: it waits for Allow.
    private static func openConnections(
        _ oauth: ScenarioOAuthServer,
        s: ScenarioContext,
        window: NSWindow,
        support: URL
    ) async throws -> NSWindow {
        try await s.prepare("tracker's config is pasted into connections.json in an editor") {
            let draft = s.root.url.appending(path: "draft", directoryHint: .isDirectory)
            try FileManager.default.createDirectory(at: draft, withIntermediateDirectories: true)
            let config = ConnectionsConfig(folder: AppSupportFolder(url: draft), keychain: ThrowawayKeychain())
            _ = try await config.saveFromForm(oauth.connection(named: name), replacing: nil)
            let file = ConnectionsConfig.fileName
            let text = try String(contentsOf: draft.appending(path: file), encoding: .utf8)
            try text.write(to: support.appending(path: file), atomically: true, encoding: .utf8)
        }
        s.ui.exposeSwiftUIAccessibility()
        var shown: NSWindow?
        try await s.step("Press ⌘, (Settings…)") {
            try s.user.press(",", .command, in: window)
        } expect: {
            shown = try s.ui.settingsWindow()
        }
        let settings = try s.found(shown, "the Settings window")
        try await s.prepare("Settings is the window in front") {
            settings.orderFront(nil)
            s.app.store.isSettingsInFront = true
        }
        try await s.step("Click Connections in the list") {
            try s.user.press(try s.ui.accessibleButton("Connections", in: settings))
        } expect: {
            try s.ui.requireSettingsPage("Connections", in: settings)
            let words = try ConnectionsSettingsScenario.rowWords(name, s, in: settings)
            try s.check(words.contains("waits for Allow"), "tracker waiting for Allow", got: "\(words)")
        }
        return settings
    }

    /// Allow, then Test connection: the server asks for a sign-in, which SIGN-IN offers.
    private static func allowAndTest(_ t: Stand, s: ScenarioContext) async throws {
        let connections = s.app.store.connections
        try await s.step("Click tracker") {
            try s.user.press(try s.ui.accessibleButton(name, in: t.settings))
        } expect: {
            _ = try s.ui.accessibleButton("Allow", in: t.settings)
        }
        try await s.step("Click Allow") {
            try s.user.press(try s.ui.accessibleButton("Allow", in: t.settings))
        } expect: {
            try s.check(s.ui.accessibleButtons("Allow", in: t.settings).isEmpty, "no Allow left", got: "an Allow")
            let allowed = t.support.appending(path: "connections-allowed.json")
            let file = (try? String(contentsOf: allowed, encoding: .utf8)) ?? ""
            try s.check(file.contains(t.oauth.url), "tracker's address allowed", got: file)
            try s.check(!s.ui.showsText(signInNote, in: t.settings), "no SIGN-IN before a test", got: "shown")
        }
        try await s.step("Click Test connection") {
            try s.user.press(try s.ui.accessibleButton("Test connection", in: t.settings))
        } expect: {
            guard case .failed(let failure)? = connections.tests[name], failure.cause == .needsSignIn else {
                throw ScenarioCheckFailure(
                    expected: "the test needing a sign-in",
                    actual: "\(String(describing: connections.tests[name]))"
                )
            }
            try s.check(
                s.ui.showsText("Needs sign-in", in: t.settings),
                "Needs sign-in on the test row",
                got: "not shown"
            )
            try requireRow("not signed in", link: "Sign in…", s: s, settings: t.settings)
            try s.check(
                s.ui.showsText(signInNote, in: t.settings),
                "SIGN-IN's note",
                got: s.ui.accessibilityDump(of: t.settings)
            )
            try s.check(
                s.ui.showsText("Tools appear after you sign in", in: t.settings),
                "TOOLS waiting for a sign-in",
                got: "not shown"
            )
            let words = try ConnectionsSettingsScenario.rowWords(name, s, in: t.settings)
            try s.check(words.contains("needs sign-in"), "the row needing a sign-in", got: "\(words)")
            try s.check(t.oauth.counts.unauthorized > 0, "the server asked for a sign-in", got: "no 401")
            try s.check(t.oauth.counts.registrations.isEmpty, "nothing registered yet", got: "\(t.oauth.counts)")
        }
        await s.shot("needs-sign-in", of: t.settings)
    }

    /// Sign in… while the user is still on the server's page, then back from it.
    private static func signIn(_ t: Stand, s: ScenarioContext) async throws {
        let connections = s.app.store.connections
        try await s.prepare("The user stays on the server's sign-in page") { t.browser.hold() }
        try await s.step("Click Sign in… of This Mac") {
            try s.user.press(try s.ui.accessibleButton("Sign in… This Mac", in: t.settings))
        } expect: {
            try requireRow("waiting for the browser…", link: "Cancel", s: s, settings: t.settings)
            let page = try s.found(t.browser.held.first, "the sign-in page in the browser")
            try ScenarioCheckFailure.requireEqual(page.path(), "/authorize", "the page opened")
            let registrations = t.oauth.counts.registrations
            try s.check(
                registrations.count == 1 && registrations[0].hasPrefix("Drakkar ("),
                "one registration as Drakkar (<this Mac>)",
                got: "\(registrations)"
            )
        }
        await s.shot("waiting-for-browser", of: t.settings)
        try await s.step("Allow access on the server's page") {
            t.browser.comeBack()
        } expect: {
            try requireRow("signed in", link: "Sign out", s: s, settings: t.settings)
            try s.check(s.ui.showsText("in Keychain", in: t.settings), "where the sign-in is kept", got: "not shown")
            guard case .passed? = connections.tests[name] else {
                throw ScenarioCheckFailure(
                    expected: "the test passing on its own",
                    actual: "\(String(describing: connections.tests[name]))"
                )
            }
            for tool in ScenarioOAuthServer.tools {
                try s.check(
                    s.ui.showsText("\(name).\(tool.name)", in: t.settings),
                    "the tool \(tool.name)",
                    got: "none"
                )
            }
            let words = try ConnectionsSettingsScenario.rowWords(name, s, in: t.settings)
            try s.check(!words.contains("needs sign-in"), "the row needing nothing", got: "\(words)")
            let record = try await record(in: t.signIns, s: s)
            try s.check(record.session != nil, "tokens in Keychain", got: "none")
            try ScenarioCheckFailure.requireEqual(record.resource, t.oauth.url, "the resource signed in to")
            try ScenarioCheckFailure.requireEqual(record.client.clientId, "client-1", "the client")
            try ScenarioCheckFailure.requireEqual(t.oauth.counts.tokenRequests, 1, "requests for tokens")
            let lock = t.support.appending(path: "connection-sign-ins")
            try s.check(
                FileManager.default.fileExists(atPath: lock.path(percentEncoded: false)),
                "the sign-in's lock in the data folder",
                got: "no \(lock.lastPathComponent)"
            )
        }
        await s.shot("signed-in", of: t.settings)
    }

    /// The access token stops working; the next call renews it and goes on, nothing told.
    private static func renewUnnoticed(_ t: Stand, s: ScenarioContext) async throws {
        var answer = MCPToolResult(text: "")
        try await s.prepare("The agent calls tracker's search_issues with connection_call") {
            answer = try await callTool("search_issues", agent: t.agent, s: s)
        }
        try await s.step("Look at the answer") {
        } expect: {
            try s.check(!answer.isError, "an answer", got: answer.text)
            try ScenarioCheckFailure.requireEqual(answer.text, "search_issues answered", "the answer")
            try ScenarioCheckFailure.requireEqual(t.oauth.counts.refreshes, 0, "renewals")
        }
        var before: MCPSignIn?
        try await s.prepare("The server stops taking the access token, as an hour later") {
            before = try await t.signIns.record(of: name)
            t.oauth.expireAccessTokens()
        }
        try await s.prepare("The agent calls tracker's get_issue") {
            answer = try await callTool("get_issue", agent: t.agent, s: s)
        }
        try await s.step("Look at the answer") {
        } expect: {
            try s.check(!answer.isError, "an answer", got: answer.text)
            try ScenarioCheckFailure.requireEqual(answer.text, "get_issue answered", "the answer")
            try ScenarioCheckFailure.requireEqual(t.oauth.counts.refreshes, 1, "renewals")
            try ScenarioCheckFailure.requireEqual(t.oauth.counts.refusedRefreshes, 0, "renewals refused")
            try ScenarioCheckFailure.requireEqual(
                t.oauth.counts.toolCalls,
                ["search_issues", "get_issue"],
                "the calls the server answered"
            )
            let record = try await record(in: t.signIns, s: s)
            let was = try s.found(before?.session?.refreshToken, "the refresh token before")
            let now = try s.found(record.session?.refreshToken, "the refresh token now")
            try s.check(now != was, "the refresh token rotated", got: "kept \(was)")
            try requireRow("signed in", link: "Sign out", s: s, settings: t.settings)
            try requireNoNotice(s: s, in: [t.settings, t.window])
        }
    }

    /// The server stops taking the sign-in; the next call fails, the row says so, a notice tells it, the bell is red.
    private static func expire(_ t: Stand, s: ScenarioContext) async throws -> NoticeView {
        var answer = MCPToolResult(text: "")
        var told: NoticeView?
        try await s.prepare("The user revokes Drakkar at the server") { t.oauth.revokeSignIns() }
        try await s.prepare("The agent calls tracker's search_issues") {
            answer = try await callTool("search_issues", agent: t.agent, s: s)
        }
        try await s.step("Look at the answer, the card and the bell") {
        } expect: {
            try s.check(answer.isError, "a failure", got: answer.text)
            try s.check(
                answer.text.contains("ask the user to sign in in Settings › Connections"),
                "the agent told to ask for a sign-in",
                got: answer.text
            )
            try ScenarioCheckFailure.requireEqual(t.oauth.counts.refusedRefreshes, 1, "renewals refused")
            try requireRow("sign-in expired", link: "Sign in…", s: s, settings: t.settings)
            let words = try ConnectionsSettingsScenario.rowWords(name, s, in: t.settings)
            try s.check(words.contains("needs sign-in"), "the row needing a sign-in", got: "\(words)")
            told = try told ?? s.notice(expiredTitle, saying: "This Mac · \(expiryDetail)", in: t.settings)
            let bell = try NotificationsScenario.bell(in: t.window, s: s)
            try s.check(
                bell.textColor == Theme.Color.statusError,
                "the bell red",
                got: "\(String(describing: bell.textColor))"
            )
            try s.check(
                s.app.store.noticeProblems.contains(
                    .connectionSignInExpired(.init(connection: name, machine: .thisMac))
                ),
                "the expiry a problem of the bell",
                got: "\(s.app.store.noticeProblems)"
            )
            let record = try await record(in: t.signIns, s: s)
            try s.check(record.expired && record.session == nil, "the record expired, no tokens", got: "\(record)")
        }
        try await s.prepare("The pointer rests on the notice, which keeps it") {
            s.app.store.noticeCenter.hold(.settings)
        }
        await s.shot("sign-in-expired", of: t.settings)
        await s.shot("bell-red", of: t.window)
        return try s.found(told, "the notice")
    }

    /// Sign in… of the notice opens the browser at once and signs in with the same client; Sign out revokes.
    private static func signInAgainAndOut(_ t: Stand, s: ScenarioContext, notice: NoticeView) async throws {
        let center = s.app.store.noticeCenter
        try await s.step("Click Sign in… in the notice") {
            try s.user.press(try s.ui.button("Sign in…", in: t.settings, inside: notice))
        } expect: {
            try ScenarioCheckFailure.requireEqual(t.browser.opened.count, 2, "pages the browser opened")
            try requireRow("signed in", link: "Sign out", s: s, settings: t.settings)
            try ScenarioCheckFailure.requireEqual(t.oauth.counts.registrations.count, 1, "registrations")
            let record = try await record(in: t.signIns, s: s)
            try ScenarioCheckFailure.requireEqual(record.client.clientId, "client-1", "the client reused")
            try s.check(!record.expired && record.session != nil, "tokens again", got: "\(record)")
            try s.check(
                !s.app.store.noticeProblems.contains(
                    .connectionSignInExpired(.init(connection: name, machine: .thisMac))
                ),
                "no problem left",
                got: "\(s.app.store.noticeProblems)"
            )
            let bell = try NotificationsScenario.bell(in: t.window, s: s)
            try s.check(bell.textColor != Theme.Color.statusError, "the bell not red", got: "red")
        }
        try await s.prepare("The pointer leaves the notices") { center.release(.settings) }
        var refresh = ""
        try await s.prepare("Read the refresh token Sign out will revoke") {
            refresh = try s.found(try await record(in: t.signIns, s: s).session?.refreshToken, "the refresh token")
        }
        try await s.step("Click Sign out of This Mac") {
            try s.user.press(try s.ui.accessibleButton("Sign out This Mac", in: t.settings))
        } expect: {
            try requireRow("not signed in", link: "Sign in…", s: s, settings: t.settings)
            try ScenarioCheckFailure.requireEqual(t.oauth.counts.revoked, [refresh], "the tokens revoked at the server")
            let record = try await record(in: t.signIns, s: s)
            try s.check(record.session == nil, "no tokens", got: "tokens kept")
            try ScenarioCheckFailure.requireEqual(record.client.clientId, "client-1", "the client kept")
        }
        await s.shot("signed-out", of: t.settings)
    }

    // MARK: - Checks

    /// Checks that This Mac's row of SIGN-IN says `words` and offers `link`.
    private static func requireRow(_ words: String, link: String, s: ScenarioContext, settings: NSWindow) throws {
        try s.check(
            s.ui.showsText("This Mac", in: settings),
            "This Mac's row",
            got: s.ui.accessibilityDump(of: settings)
        )
        try s.check(s.ui.showsText(words, in: settings), "This Mac \(words)", got: s.ui.accessibilityDump(of: settings))
        _ = try s.ui.accessibleButton("\(link) This Mac", in: settings)
    }

    /// Checks that no notice in `windows` speaks of tracker.
    private static func requireNoNotice(s: ScenarioContext, in windows: [NSWindow]) throws {
        let told = windows.flatMap { window in
            s.ui.views(in: window).compactMap { $0 as? NoticeView }.filter { !$0.isLeaving }.flatMap { notice in
                UIProbe.subtree(notice).compactMap { ($0 as? NSTextField)?.stringValue }
            }
        }
        try s.check(!told.contains { $0.hasPrefix("\(name):") }, "nothing told of tracker", got: "\(told)")
    }

    /// Checks that no file of the data folder holds a token the server gave.
    private static func requireNoTokens(in support: URL, s: ScenarioContext) throws {
        let files =
            FileManager.default.enumerator(at: support, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL } ?? []
        for file in files {
            guard let text = try? String(contentsOf: file, encoding: .utf8) else { continue }
            try s.check(
                !text.contains(/(access|refresh)-\d/),
                "no token in \(file.lastPathComponent)",
                got: "a token"
            )
        }
    }

    /// This Mac's record of tracker in the run's Keychain.
    private static func record(in signIns: ConnectionSignIns, s: ScenarioContext) async throws -> MCPSignIn {
        let record = try await signIns.record(of: name)
        return try s.found(record, "the sign-in in Keychain")
    }

    private static func callTool(_ tool: String, agent: PaneModel, s: ScenarioContext) async throws -> MCPToolResult {
        try await ConnectionCallScenario.call(
            AutomationMCPTools.connectionCall,
            ["connection": .string(name), "tool": .string(tool)],
            as: agent,
            s: s
        )
    }
}
#endif
