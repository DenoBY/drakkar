#if DEBUG
import DrakkarCore
import DrakkarModel
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation
import Observation

/// The card of `atlassian`, which signs in in the browser, synced to dev-1.
///
/// `settings-connections-oauth-<stage>` for each of ``stages``. The links of its rows work on the sample.
@MainActor
enum ConnectionSignInsHarness {
    static let connection = "atlassian"
    static let server = "dev-1"
    static let url = "https://mcp.atlassian.com/v2/mcp"
    static let user = "Morning digest"

    /// Where This Mac and dev-1 stand, and what This Mac's last test found.
    struct Stage {
        var mac: ConnectionSignInRowState
        var server: ConnectionSignInRowState
        var macFailure: ConnectionSignInFailure?
        var test: ConnectionTestState
        var listsTools = false
        var tellsExpiry = false
    }

    private static let needsSignIn = ConnectionTestState.failed(
        ConnectionFailure(.needsSignIn, detail: "The server asks you to sign in.")
    )
    private static let connected = ConnectionTestState.passed(.connected(seconds: 0.6))
    private static let signedAt = Date(timeIntervalSinceNow: -3_600)
    private static let refused = MCPSignInError.registrationRefused(host: "mcp.atlassian.com", nil)

    static let stages: [String: Stage] = [
        "needs": Stage(mac: .notSignedIn, server: .notSignedIn, test: needsSignIn),
        "waiting": Stage(
            mac: .waiting(browser: URL(string: "https://auth.atlassian.com/authorize")),
            server: .notSignedIn,
            test: needsSignIn
        ),
        "signed": Stage(
            mac: .signedIn(at: signedAt),
            server: .signedIn(at: signedAt),
            test: connected,
            listsTools: true
        ),
        "failed": Stage(
            mac: .notSignedIn,
            server: .notSignedIn,
            macFailure: ConnectionSignInFailure(why: refused.why, fix: refused.fix),
            test: needsSignIn
        ),
        "expired": Stage(
            mac: .expired,
            server: .signedIn(at: signedAt),
            test: needsSignIn,
            listsTools: true,
            tellsExpiry: true
        ),
        "offline": Stage(mac: .signedIn(at: signedAt), server: .offline, test: connected, listsTools: true),
    ]

    static let tools = [
        ("getJiraIssue", "Read a Jira issue"), ("searchJiraIssuesUsingJql", "Find issues with JQL"),
        ("createJiraIssue", "Create a Jira issue"), ("addCommentToJiraIssue", "Comment on an issue"),
        ("getConfluencePage", "Read a Confluence page"), ("searchConfluenceUsingCql", "Find pages with CQL"),
    ]
    .map { MCPTool(name: $0.0, description: $0.1, inputSchema: [:]) }

    /// The stage of `state`, `nil` for a state of another page.
    static func stage(of state: String) -> Stage? {
        let prefix = "settings-connections-oauth-"
        guard state.hasPrefix(prefix) else { return nil }
        return stages[String(state.dropFirst(prefix.count))]
    }

    /// Gives Settings the sample sign-ins and dev-1, offline when the stage says so.
    static func install(_ state: String, in model: SettingsModel) {
        guard let stage = stage(of: state) else { return }
        model.connectionSignIns = SampleSignIns(stage)
        let since = stage.server == .offline ? "14:02" : nil
        model.connectionsSync = ConnectionsSyncFacts(targets: [.init(server, offlineSince: since)])
    }

    /// Shows what This Mac's test found and the tools a signed-in machine listed, and tells an expiry.
    static func settle(_ store: AppStore, stage: Stage) {
        store.connections.listings.show(stage.listsTools ? .connected(tools: tools) : .needsSignIn, of: connection)
        store.connections.testing.show(stage.test, of: connection)
        guard stage.tellsExpiry else { return }
        let key = ConnectionSignInKey(connection: connection, machine: .thisMac)
        store.noticeCenter.post(.automation(.signInExpired(key, users: [user])), category: nil, in: .settings)
        store.noticeCenter.hold(.settings)
    }
}

/// This Mac's and dev-1's sign-ins to atlassian's server, as a stage sets them; Sign in waits for the browser,
/// Cancel and Sign out leave the row not signed in.
@MainActor
@Observable
private final class SampleSignIns: ConnectionSignInsEditing {
    private var states: [SignInMachine: ConnectionSignInRowState]
    private var failures: [SignInMachine: ConnectionSignInFailure]
    private let machines: [SignInMachine] = [.thisMac, .server(ConnectionSignInsHarness.server)]

    init(_ stage: ConnectionSignInsHarness.Stage) {
        states = [.thisMac: stage.mac, .server(ConnectionSignInsHarness.server): stage.server]
        failures = stage.macFailure.map { [.thisMac: $0] } ?? [:]
    }

    func showsGroup(of name: String) -> Bool {
        name == ConnectionSignInsHarness.connection
    }

    func rows(of name: String) -> [ConnectionSignInRow] {
        guard showsGroup(of: name) else { return [] }
        let busy = states.values.contains { if case .waiting = $0 { true } else { false } }
        return machines.map { machine in
            let state = states[machine] ?? .notSignedIn
            let action: ConnectionSignInAction? =
                switch state {
                case .notSignedIn, .expired: .signIn
                case .waiting: .cancel
                case .signedIn: .signOut
                case .offline: nil
                }
            return ConnectionSignInRow(
                machine: machine,
                state: state,
                action: action,
                isActionEnabled: action != .signIn || !busy,
                failure: failures[machine]
            )
        }
    }

    func needsSignIn(_ name: String) -> Bool {
        rows(of: name).contains { row in
            switch row.state {
            case .notSignedIn, .expired, .waiting: true
            case .signedIn, .offline: false
            }
        }
    }

    func isSignedInAnywhere(_ name: String) -> Bool {
        rows(of: name).contains { if case .signedIn = $0.state { true } else { false } }
    }

    func signIn(_ connection: String, on machine: SignInMachine) {
        failures[machine] = nil
        states[machine] = .waiting(browser: nil)
    }

    func cancelSignIn(_ connection: String, on machine: SignInMachine) {
        states[machine] = .notSignedIn
    }

    func signOut(_ connection: String, on machine: SignInMachine) async {
        states[machine] = .notSignedIn
    }

    func refresh() async {}
}
#endif
