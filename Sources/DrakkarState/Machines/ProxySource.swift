import DrakkarCore
import DrakkarModel
import Observation

/// The agents' proxy as Settings › Proxy, the setup of a server and Settings › Machines read and change it: This
/// Mac's and each server's setting, what each machine gets, the checks.
///
/// ``AgentProxyStore`` is the app's; the harness hands one of its own.
@MainActor
package protocol AgentProxyEditing: AnyObject {
    var mac: MacProxySetting { get }
    var macPassword: String { get }
    /// The HTTP or HTTPS proxy an agent of This Mac has in its own settings, `nil` without one.
    var agentSettingsProxy: AgentOwnProxy? { get }
    /// What This Mac's agents use, and what its check goes through.
    var macAgentsProxy: AgentProxy? { get }
    func setting(ofServer name: String) -> ServerProxySetting
    func password(ofServer name: String) -> String
    func resolved(ofServer name: String) -> ResolvedAgentProxy
    func checkState(of machine: ProxyMachine) -> AgentProxyCheckState?
    func setMacMode(_ mode: MacProxyMode)
    func setMac(fields: AgentProxyFields, password: String)
    func setServerMode(_ name: String, _ mode: ServerProxyMode)
    func setServer(_ name: String, fields: AgentProxyFields, password: String)
    func check(_ machine: ProxyMachine)
    func forgetImport()
}

extension AgentProxyStore: AgentProxyEditing {}

extension AgentProxyEditing {
    /// What a server on Same as This Mac gets now, whatever the server is on.
    package var sameAsMac: ResolvedAgentProxy {
        AgentProxyResolution.server(
            mode: .same,
            custom: AgentProxy(address: ""),
            macMode: mac.mode,
            macCustom: mac.fields.proxy(password: macPassword),
            agentSettings: agentSettingsProxy
        )
    }

    /// The Custom fields of `machine` as kept, with its password.
    package func stored(_ machine: ProxyMachine) -> ProxyDraft {
        switch machine {
        case .thisMac: ProxyDraft(mac.fields, password: macPassword)
        case .server(let name): ProxyDraft(setting(ofServer: name).fields, password: password(ofServer: name))
        }
    }
}

/// The four fields of a Custom proxy as typed.
package struct ProxyDraft: Hashable, Sendable {
    package var address = ""
    package var user = ""
    package var password = ""
    package var bypass = ""

    package init(address: String = "", user: String = "", password: String = "", bypass: String = "") {
        self.address = address
        self.user = user
        self.password = password
        self.bypass = bypass
    }

    package init(_ fields: AgentProxyFields, password: String) {
        self.init(address: fields.address, user: fields.user, password: password, bypass: fields.bypass)
    }

    /// Everything but the password, as the settings keep it.
    package var fields: AgentProxyFields {
        AgentProxyFields(address: address, user: user, bypass: bypass)
    }

    /// Why the address can't be used; `nil` when it can.
    package var problem: AgentProxyAddress.Problem? {
        AgentProxy(address: address).problem
    }

    /// The problem the Address field shows under it: none while nothing is typed.
    package var fieldProblem: AgentProxyAddress.Problem? {
        problem == .empty ? nil : problem
    }
}

/// Who is told when the fields of a machine's proxy are saved.
@MainActor
package protocol ProxyEditorDelegate: AnyObject {
    /// What was typed is saved, and changed the proxy.
    func proxyEditorSaved(_ editor: ProxyEditor)
}

/// The Custom fields of one machine while the user types: kept apart until ↵ or leaving a field saves them all, so a
/// check runs what is typed.
@Observable
@MainActor
package final class ProxyEditor {
    package let machine: ProxyMachine
    @ObservationIgnored private let source: any AgentProxyEditing
    /// What is typed and not saved yet; `nil` shows what is kept.
    private var draft: ProxyDraft?
    /// Told after what was typed is saved, when it changed anything.
    @ObservationIgnored package weak var delegate: (any ProxyEditorDelegate)?

    package init(machine: ProxyMachine, source: any AgentProxyEditing) {
        self.machine = machine
        self.source = source
    }

    /// The fields as shown: what is typed, else what is kept.
    package var value: ProxyDraft { draft ?? source.stored(machine) }

    /// Types `text` into the field at `field`.
    package func type(_ text: String, into field: WritableKeyPath<ProxyDraft, String>) {
        var typed = value
        guard typed[keyPath: field] != text else { return }
        typed[keyPath: field] = text
        draft = typed
    }

    /// Saves what is typed: the password goes to Keychain.
    package func commit() {
        guard let draft else { return }
        self.draft = nil
        guard draft != source.stored(machine) else { return }
        switch machine {
        case .thisMac: source.setMac(fields: draft.fields, password: draft.password)
        case .server(let name): source.setServer(name, fields: draft.fields, password: draft.password)
        }
        delegate?.proxyEditorSaved(self)
    }

    /// Esc: what is kept comes back.
    package func revert() {
        draft = nil
    }

    /// Check: saves what is typed, then asks through it where the machine's agents run.
    package func check() {
        commit()
        source.check(machine)
    }
}

/// How a check stands, as its status line draws it: a dot, the words in its colour, muted words after them.
package struct ProxyStatus: Hashable, Sendable {
    /// The dot of the line.
    package enum Dot: Hashable, Sendable {
        /// Blue and pulsing: the check runs.
        case working
        case ok
        case error
        /// Grey: nothing to tell until the server is back.
        case idle
    }

    package var dot: Dot
    package var words: String
    package var meta: String?

    package init(_ dot: Dot, _ words: String, meta: String? = nil) {
        self.dot = dot
        self.words = words
        self.meta = meta
    }
}

/// The words of the agents' proxy on its screens.
package enum ProxyWords {
    /// The lead of Settings › Proxy.
    package static let lead =
        "The proxy agents start with: in tabs, automations and Scratch on this Mac, and on your servers. Servers use "
        + "This Mac’s unless set here. A running agent takes a change after a restart."
    /// The line under This Mac's name in its panel.
    package static let macHeadline = "Agents in tabs, automations and Scratch on this Mac"
    package static let addressHint = "HTTP or HTTPS proxy, like http://host:port"
    package static let addressPlaceholder = "http://host:port"
    package static let optional = "Optional"
    package static let bypassPlaceholder = "example.internal, 10.0.0.0/8"
    package static let keychain = "Kept in Keychain on this Mac."
    /// The note under This Mac's mode the first time the page shows the proxy imported from the settings of the agent
    /// whose proxy This Mac followed: the one there was before Drakkar kept a proxy of its own.
    package static var imported: String {
        guard let file = AgentKind.impliedAgent.definition?.profile.program?.settingsFile else {
            return "Imported from the agent's settings"
        }
        return "Imported from `\(file)`"
    }

    /// The title of This Mac's mode.
    package static func title(_ mode: MacProxyMode) -> String {
        switch mode {
        case .none: "None"
        case .custom: "Custom"
        }
    }

    /// The title of a server's mode.
    package static func title(_ mode: ServerProxyMode) -> String {
        switch mode {
        case .same: "Same as This Mac"
        case .custom: "Custom"
        case .none: "None"
        }
    }

    /// Where the proxy of Same as This Mac comes from, as `Same as This Mac · Custom: …` names it: `Custom`, `from
    /// Claude Code settings`; `nil` for none.
    package static func source(_ same: ResolvedAgentProxy) -> String? {
        guard same.proxy != nil else { return nil }
        switch same.source {
        case .macCustom: return "Custom"
        case .agentSettings(let agent): return "from \(agent.productName) settings"
        case .serverCustom, .none: return nil
        }
    }

    /// The second line of This Mac's row: `None`, `Custom · proxy.example.com:3128`.
    package static func listLine(mac: MacProxySetting) -> String {
        let address = mac.fields.address.trimmingCharacters(in: .whitespaces)
        guard mac.mode == .custom, !address.isEmpty else { return title(mac.mode) }
        return "Custom · " + AgentProxy(address: address).endpoint
    }

    /// The second line of a server's row: `Same as This Mac · Custom: 10.1.0.5:3128`, `Custom · 10.1.0.5:3128`,
    /// `None`; and whether Same as This Mac hands it a proxy on its own loopback, `· loopback` after it.
    ///
    /// - Parameters:
    ///   - setting: The server's setting.
    ///   - same: What Same as This Mac gives now.
    /// - Returns: The line and whether it ends in `· loopback`.
    package static func listLine(server setting: ServerProxySetting, same: ResolvedAgentProxy) -> (
        text: String, loopback: Bool
    ) {
        switch setting.mode {
        case .none:
            return ("None", false)
        case .custom:
            let address = setting.fields.address.trimmingCharacters(in: .whitespaces)
            return (address.isEmpty ? "Custom" : "Custom · " + AgentProxy(address: address).endpoint, false)
        case .same:
            guard let proxy = same.proxy, let source = source(same) else {
                return ("Same as This Mac · no proxy", false)
            }
            return ("Same as This Mac · \(source): \(proxy.endpoint)", proxy.isLoopback)
        }
    }

    /// The hint under This Mac's mode.
    package static func macHint(_ mode: MacProxyMode) -> String {
        switch mode {
        case .none: "Drakkar sets no proxy: agents use their own settings and environment."
        case .custom: "Overrides the proxy in the agents’ own settings."
        }
    }

    /// The hint under a server's mode, the proxy of Same as This Mac in backticks; `nil` for Custom.
    package static func serverHint(_ name: String, mode: ServerProxyMode, same: ResolvedAgentProxy) -> String? {
        switch mode {
        case .custom:
            return nil
        case .none:
            return "Drakkar sets no proxy on \(name): its agents use the server’s own settings and environment."
        case .same:
            guard let proxy = same.proxy, let source = source(same) else {
                return "Same as This Mac · no proxy: Drakkar sets none on \(name); its agents use the server’s own "
                    + "settings and environment."
            }
            return "Same as This Mac · \(source): `\(proxy.shownAddress)`"
        }
    }

    /// The warning of a server on Same as This Mac whose proxy listens on This Mac's loopback; `nil` for another.
    package static func loopbackWarning(_ name: String, same: ResolvedAgentProxy) -> (title: String, text: String)? {
        guard let proxy = same.proxy, proxy.isLoopback else { return nil }
        return (
            "\(proxy.endpoint) on \(name) is \(name) itself",
            "This Mac’s proxy listens on this Mac; \(name)’s agents won’t find it there. Choose Custom with an "
                + "address \(name) reaches."
        )
    }

    /// The hint under Password: on a server, where its host keeps it too.
    package static func passwordHint(server: String?) -> String {
        guard let server else { return keychain }
        return "Kept in Keychain on this Mac and, for \(server)’s agents, in a file only your user there can read."
    }

    /// The hint under Bypass, `NO_PROXY` in backticks.
    package static let bypassHint =
        "`NO_PROXY`, separated by commas. Drakkar adds 127.0.0.1 and localhost by itself, for its hooks."

    /// Why a server's Check is grey while its host is not connected, such as `home-server is offline since 14:02`;
    /// `nil` while it is.
    package static func offlineReason(_ server: MachineSummary) -> String? {
        guard !server.health.isConnected else { return nil }
        return "\(server.name) is \(state(of: server.health))"
    }

    /// The state in the line under a server's name: `online`, `offline since 14:02`, `updating Drakkar`.
    package static func state(of health: MachineHealth) -> String {
        health == .updating ? "updating Drakkar" : health.word
    }

    /// The status line of a check, `nil` before one.
    ///
    /// - Parameters:
    ///   - state: Where the check stands.
    ///   - server: The server it runs on, named in the words; `nil` for This Mac, or to leave it unnamed.
    /// - Returns: The line.
    package static func status(_ state: AgentProxyCheckState?, server: String?) -> ProxyStatus? {
        switch state {
        case nil: return nil
        case .checking: return ProxyStatus(.working, "Checking…")
        case .waitsForConnection: return ProxyStatus(.idle, "Checked when \(server ?? "the server") is back")
        case .notApplied(let reason):
            return ProxyStatus(.error, "Not applied" + (server.map { " on \($0)" } ?? "") + ": " + reason)
        case .checked(let checks, _):
            return AgentProxyCheck.summary(checks).map { status(of: $0, server: server) }
        }
    }

    private static func status(of check: AgentProxyCheck, server: String?) -> ProxyStatus {
        ProxyStatus(check.isReached ? .ok : .error, check.words(from: server), meta: check.meta)
    }

    /// The Proxy row of a server's panel in Settings › Machines: where its proxy comes from and the address, the last
    /// check, Change… to Settings › Proxy.
    ///
    /// - Parameters:
    ///   - name: The server.
    ///   - setting: Its setting.
    ///   - resolved: What it gets.
    ///   - check: Its last check.
    /// - Returns: The row.
    package static func factRow(
        _ name: String,
        setting: ServerProxySetting,
        resolved: ResolvedAgentProxy,
        check: AgentProxyCheckState?
    ) -> MachineFactRow {
        var line: [MachineFactRow.Span]
        switch setting.mode {
        case .same:
            line = [.init("Same as This Mac · ")]
            if let proxy = resolved.proxy, let source = source(resolved) {
                line += [.init("\(source): "), .init(proxy.shownAddress, .mono)]
            } else {
                line.append(.init("no proxy"))
            }
        case .custom:
            let address = setting.fields.address.trimmingCharacters(in: .whitespaces)
            line = [.init(address.isEmpty ? "Custom" : "Custom · ")]
            if !address.isEmpty {
                line.append(.init(resolved.proxy?.shownAddress ?? AgentProxy(address: address).shownAddress, .mono))
            }
        case .none:
            line = [.init("None")]
        }
        var row = MachineFactRow("Proxy", lines: [line], links: [.init("Change…", .changeProxy(name))])
        // Words without the server's name: the panel is the server's.
        switch check {
        case .checked(let checks, _):
            row.statuses = checks.map { check in
                ProxyStatus(status(of: check, server: nil).dot, check.words(isServer: true))
            }
        case .notApplied: row.statuses = [status(check, server: nil)].compactMap(\.self)
        default: row.statuses = [status(check, server: name)].compactMap(\.self)
        }
        return row
    }
}

/// What Settings › Proxy shows: the machine picked, the fields typed on each, the note of the imported proxy.
@Observable
@MainActor
package final class ProxyPageState {
    /// The server picked, `nil` for This Mac.
    package var selected: String?
    /// Whether This Mac's panel says its proxy came from the agent's settings file: this opening of the page only, until
    /// This Mac's proxy changes.
    package private(set) var showsImport = false
    /// This Mac's setting when the page opened with the imported proxy.
    @ObservationIgnored private var imported: MacProxySetting?
    @ObservationIgnored private var editors: [ProxyMachine: ProxyEditor] = [:]

    package init() {}

    /// The page opened: an imported proxy is told this once, and not on the next opening.
    package func appeared(_ source: any AgentProxyEditing) {
        guard source.mac.imported else {
            showsImport = false
            imported = nil
            return
        }
        showsImport = true
        imported = MacProxySetting(mode: source.mac.mode, fields: source.mac.fields)
        source.forgetImport()
    }

    /// The page closed or another one shows: the fields typed are saved, the note goes.
    package func left() {
        for editor in editors.values { editor.commit() }
        showsImport = false
        imported = nil
    }

    /// Whether the note of the imported proxy shows under This Mac's mode: until its mode or fields change.
    package func showsImportNote(_ source: any AgentProxyEditing) -> Bool {
        guard showsImport, let imported else { return false }
        return source.mac.mode == .custom && source.mac.mode == imported.mode && source.mac.fields == imported.fields
    }

    /// The fields of `machine`, made on first use.
    package func editor(of machine: ProxyMachine, _ source: any AgentProxyEditing) -> ProxyEditor {
        if let editor = editors[machine] { return editor }
        let editor = ProxyEditor(machine: machine, source: source)
        editors[machine] = editor
        return editor
    }
}
