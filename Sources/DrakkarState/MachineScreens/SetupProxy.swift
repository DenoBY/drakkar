import DrakkarCore
import DrakkarModel
import Observation

/// The server's proxy in its setup: Use This Mac's proxy, the server's own fields under Another proxy for this
/// server, and Change… of an install whose download failed.
///
/// Every choice goes straight to the proxy's settings, as in Settings › Proxy: the setup gives the server its proxy
/// before installing, and installs again when a failed download's proxy changes.
@Observable
@MainActor
package final class SetupProxy: ProxyEditorDelegate {
    /// The server set up.
    package let server: String
    /// The agents the server gets, whose downloads and sign-ins go through it.
    @ObservationIgnored package var agents: [AgentKind]
    /// The server's own fields.
    package let editor: ProxyEditor
    /// Whether the server's own fields are open.
    package private(set) var isOpen = false
    @ObservationIgnored private let source: any AgentProxyEditing
    /// The mode before Another proxy for this server opened the fields, back when they close.
    @ObservationIgnored private var before: ServerProxyMode?

    /// - Parameters:
    ///   - source: The proxy's settings.
    ///   - server: The server set up.
    ///   - agents: The agents the server gets.
    ///   - isNew: A setup from its first step: a proxy of This Mac on its loopback is not the server's to begin with.
    package init(source: any AgentProxyEditing, server: String, agents: [AgentKind], isNew: Bool) {
        self.agents = agents
        self.source = source
        self.server = server
        editor = ProxyEditor(machine: .server(server), source: source)
        editor.delegate = self
        if isNew, mode == .same, source.sameAsMac.proxy?.isLoopback == true { source.setServerMode(server, .none) }
    }

    /// The server's mode.
    package var mode: ServerProxyMode { source.setting(ofServer: server).mode }

    /// What Use This Mac's proxy gives: This Mac's Custom, else the proxy of its Claude Code settings.
    package var same: ResolvedAgentProxy { source.sameAsMac }

    /// Whether Requirements offers the choice: This Mac has a proxy.
    package var offersChoice: Bool { same.proxy != nil }

    /// Whether Use This Mac's proxy is ticked.
    package var usesMac: Bool { mode == .same }

    /// Ticks or unticks Use This Mac's proxy: ticked, the server's own fields close.
    package func toggleUseMac() {
        editor.commit()
        if usesMac {
            source.setServerMode(server, .none)
        } else {
            isOpen = false
            before = nil
            source.setServerMode(server, .same)
        }
    }

    /// Another proxy for this server: open, the server takes its own proxy and the box goes off; closed, the box is
    /// as it was.
    package func toggleFields() {
        if isOpen {
            editor.commit()
            isOpen = false
            source.setServerMode(server, before ?? .same)
            before = nil
        } else {
            before = mode
            isOpen = true
            source.setServerMode(server, .custom)
        }
    }

    /// Change… of a failed install: the server's own fields, its mode as it is until an address is saved.
    package func toggleFieldsAtInstall() {
        editor.commit()
        isOpen.toggle()
    }

    /// The fields were saved: an address that can be used makes the server's own proxy the one, as on Install.
    package func proxyEditorSaved(_ editor: ProxyEditor) {
        guard isOpen, mode != .custom, editor.value.problem == nil else { return }
        source.setServerMode(server, .custom)
    }

    /// The note under Use This Mac's proxy: the address, password as dots, where it comes from and what goes through
    /// it.
    package var note: String {
        guard let proxy = same.proxy else { return "" }
        return "`\(proxy.shownAddress)`\(from) · downloading \(agents.productNames) and the sign-in go through it"
    }

    /// The note under Use This Mac's proxy where a refused sign-in offers it.
    package var noteAtSignIn: String {
        guard let proxy = same.proxy else { return "" }
        return "`\(proxy.shownAddress)` · for every agent on this server"
    }

    private var from: String {
        guard case .agentSettings(let agent) = same.source else { return "" }
        return " · from \(agent.productName) settings"
    }

    /// The warning when This Mac's proxy listens on its loopback; `nil` for another.
    package var loopbackWarning: (title: String, text: String)? {
        guard let proxy = same.proxy, proxy.isLoopback else { return nil }
        return (
            "\(proxy.parts?.host ?? proxy.endpoint) on the server is the server itself",
            "This Mac’s proxy listens on this Mac, so downloads on \(server) can’t reach it. Give \(server) a proxy it "
                + "reaches, or none."
        )
    }

    /// The line of a failed install: what its downloads went through, before Change….
    package var installLine: String {
        let resolved = source.resolved(ofServer: server)
        guard let proxy = resolved.proxy else { return "Downloads go without a proxy" }
        let url = proxy.shownAddress
        return resolved.source == .serverCustom
            ? "Downloads go through the proxy `\(url)`" : "Downloads go through This Mac’s proxy `\(url)`"
    }

    /// Why Check is grey: an address that can't be used, or a server whose Drakkar does not answer yet.
    package var checkBlocker: String? {
        if let problem = editor.value.problem { return problem.words }
        if source.checkState(of: editor.machine) == .waitsForConnection {
            return "Drakkar checks it from \(server) once it’s installed there."
        }
        return nil
    }

    /// The status line of the check from the server.
    package var status: ProxyStatus? {
        let state = source.checkState(of: editor.machine)
        guard state != .waitsForConnection else { return nil }
        return ProxyWords.status(state, server: server)
    }
}
