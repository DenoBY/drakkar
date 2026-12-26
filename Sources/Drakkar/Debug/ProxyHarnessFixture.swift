#if DEBUG
import DrakkarCore
import DrakkarModel
import DrakkarState
import DrakkarUI
import Foundation
import Observation

/// The agents' proxy of the harness states: This Mac's and the sample servers' (``MachinesHarnessFixture``), kept in
/// memory; nothing reaches Keychain or a server.
///
/// States (`DRAKKAR_HARNESS=app`): settings-proxy (This Mac's Custom, imported from `~/.claude/settings.json`, its
/// check passed), -off (This Mac on None, a proxy in its Claude Code settings), -socks (a SOCKS address typed),
/// -checking (This Mac's check runs), -dev (dev-1 on Same as This Mac, checked from it), -loop (This Mac's proxy on
/// its loopback, dev-1 picked), -home (home-server offline, its own proxy), -dev2 (dev-2's own proxy refused the
/// sign-in), -empty (no server); settings-machines-dev, -home and -codex* show the Proxy row (OpenAI's 403 in
/// -codex-refused), as does machines-setup-signin-codex-refused its choice; machines-setup-req-proxy (Use
/// This Mac's proxy), -req-proxy-open (Another proxy for this server open), -req-proxy-loop (This Mac's proxy on its
/// loopback), -req-proxy-cfg (This Mac's proxy from its Claude Code settings), machines-setup-install-proxy (the
/// download of Claude Code failed, Change… open).
@MainActor
@Observable
final class SampleAgentProxy: AgentProxyEditing {
    var mac: MacProxySetting
    var macPassword = ""
    var agentSettingsProxy: AgentOwnProxy?
    private var servers: [String: ServerProxySetting] = [:]
    private var passwords: [String: String] = [:]
    private var checks: [ProxyMachine: AgentProxyCheckState] = [:]
    /// The servers whose host answers.
    private var reached: Set<String>

    /// Whether `state` is one of these.
    static func covers(_ state: String) -> Bool {
        state.hasPrefix("settings-proxy") || state == "settings-machines-dev" || state == "settings-machines-home"
            || state.hasPrefix("settings-machines-codex") || state.hasPrefix("machines-setup-req-proxy")
            || state == "machines-setup-install-proxy" || state == "machines-setup-signin-codex-refused"
    }

    init(state: String) {
        reached = ["dev-1", "dev-2"]
        let now = Date()
        let mine = AgentProxyFields(address: "http://proxy.example.com:3128")
        mac = MacProxySetting(mode: .custom, fields: mine, imported: state == "settings-proxy")
        switch state {
        case "settings-proxy-off", "machines-setup-req-proxy-cfg":
            mac = MacProxySetting(mode: .none, fields: mine)
            agentSettingsProxy = AgentOwnProxy(
                agent: .claude,
                proxy: AgentProxy(address: "http://proxy.example.com:3128")
            )
        case "settings-proxy-socks":
            mac.fields.address = "socks5://proxy.example.com:1080"
        case "settings-proxy-loop", "machines-setup-req-proxy-loop":
            mac.fields.address = "http://127.0.0.1:7890"
        case "machines-setup-install-proxy":
            mac.fields = AgentProxyFields(address: "http://10.1.0.5:3128", user: "deno")
            macPassword = "secret"
        default:
            break
        }
        servers["home-server"] = ServerProxySetting(
            mode: .custom,
            fields: AgentProxyFields(address: "http://10.1.0.5:3128", user: "svc-proxy"),
            passwordKey: "home"
        )
        passwords["home-server"] = "secret"
        servers["dev-2"] = ServerProxySetting(
            mode: .custom,
            fields: AgentProxyFields(address: "http://proxy.dev-2.example.net:8080", user: "deno"),
            passwordKey: "dev-2"
        )
        servers["dev-3"] = ServerProxySetting(mode: .none)
        checks[.thisMac] =
            state == "settings-proxy-checking"
            ? .checking
            : .checked([.reached(host: "api.anthropic.com", milliseconds: 240, throughProxy: true)], at: now)
        checks[.server("dev-1")] = .checked(Self.dev1Checks(in: state), at: now)
        checks[.server("dev-2")] = .checked([.proxyRefusedSignIn], at: now)
        if state == "machines-setup-install-proxy" {
            reached.insert("dev-4")
            checks[.server("dev-4")] = .checked([.proxyRefusedSignIn], at: now)
        }
        if state == "settings-proxy-socks" { checks[.thisMac] = nil }
    }

    private static func dev1Checks(in state: String) -> [AgentProxyCheck] {
        let claude = AgentProxyCheck.reached(host: "api.anthropic.com", milliseconds: 310, throughProxy: true)
        switch state {
        case "settings-machines-codex", "settings-machines-codex-expired":
            return [claude, .reached(host: "api.openai.com", milliseconds: 280, throughProxy: true)]
        case "settings-machines-codex-refused":
            return [claude, .refused(maker: "OpenAI", program: "Codex", status: 403)]
        default: return [claude]
        }
    }

    var macAgentsProxy: AgentProxy? {
        mac.mode == .none ? agentSettingsProxy?.proxy : AgentProxyResolution.mac(mode: mac.mode, custom: macCustom)
    }

    private var macCustom: AgentProxy { mac.fields.proxy(password: macPassword) }

    func setting(ofServer name: String) -> ServerProxySetting {
        servers[name] ?? ServerProxySetting()
    }

    func password(ofServer name: String) -> String {
        passwords[name] ?? ""
    }

    func resolved(ofServer name: String) -> ResolvedAgentProxy {
        AgentProxyResolution.server(
            mode: setting(ofServer: name).mode,
            custom: setting(ofServer: name).fields.proxy(password: password(ofServer: name)),
            macMode: mac.mode,
            macCustom: macCustom,
            agentSettings: agentSettingsProxy
        )
    }

    func checkState(of machine: ProxyMachine) -> AgentProxyCheckState? {
        if case .server(let name) = machine, !reached.contains(name), checks[machine] != .checking {
            return .waitsForConnection
        }
        return checks[machine]
    }

    func setMacMode(_ mode: MacProxyMode) {
        mac.mode = mode
        mac.imported = false
        checks[.thisMac] = nil
    }

    func setMac(fields: AgentProxyFields, password: String) {
        mac.fields = fields
        mac.imported = false
        macPassword = password
        checks[.thisMac] = nil
    }

    func setServerMode(_ name: String, _ mode: ServerProxyMode) {
        servers[name, default: ServerProxySetting()].mode = mode
        checks[.server(name)] = nil
    }

    func setServer(_ name: String, fields: AgentProxyFields, password: String) {
        servers[name, default: ServerProxySetting()].fields = fields
        passwords[name] = password
        checks[.server(name)] = nil
    }

    /// Runs nowhere: the check stays under way.
    func check(_ machine: ProxyMachine) {
        checks[machine] = .checking
    }

    func forgetImport() {
        mac.imported = false
    }
}

@MainActor
enum ProxyHarnessFixture {
    /// The server Settings › Proxy picks in `state`, `nil` for This Mac.
    static func selected(in state: String) -> String? {
        switch state {
        case "settings-proxy-dev", "settings-proxy-loop": "dev-1"
        case "settings-proxy-home": "home-server"
        case "settings-proxy-dev2": "dev-2"
        default: nil
        }
    }

    /// The setup state of MachinesHarnessFixture a proxy state stands on.
    static func setupState(_ state: String) -> String {
        guard SampleAgentProxy.covers(state) else { return state }
        switch state {
        case "machines-setup-install-proxy": return "machines-setup-install"
        case "machines-setup-signin-codex-refused": return state
        default: return "machines-setup-req"
        }
    }

    /// Gives the setup of `state` its proxy: open fields, a failed download.
    static func dress(_ model: MachineSetupModel, state: String, source: SampleAgentProxy?) {
        guard let source, state.hasPrefix("machines-setup"), SampleAgentProxy.covers(state) else { return }
        let proxy = SetupProxy(source: source, server: model.machine, agents: model.agents, isNew: true)
        model.proxy = proxy
        switch state {
        case "machines-setup-req-proxy-open":
            proxy.toggleFields()
            proxy.editor.type("http://10.2.0.7:3128", into: \.address)
            proxy.editor.type("svc-proxy", into: \.user)
            proxy.editor.commit()
        case "machines-setup-install-proxy":
            model.installItems[model.installItems.count - 1].progress = .failed(
                "The download failed: curl: (56) CONNECT tunnel failed, response 407"
            )
            model.installItems[model.installItems.count - 1].downloadFailed = true
            proxy.toggleFieldsAtInstall()
        default:
            break
        }
    }
}
#endif
