import DrakkarCore
import DrakkarModel
import DrakkarState
import Foundation
import Testing

/// The proxy's settings in memory, recording what the screens change.
@MainActor
private final class FakeProxy: AgentProxyEditing {
    var mac = MacProxySetting()
    var macPassword = ""
    var agentSettingsProxy: AgentOwnProxy?
    var servers: [String: ServerProxySetting] = [:]
    var passwords: [String: String] = [:]
    var states: [ProxyMachine: AgentProxyCheckState] = [:]
    var calls: [String] = []

    var macAgentsProxy: AgentProxy? {
        let custom = mac.fields.proxy(password: macPassword)
        return mac.mode == .none ? agentSettingsProxy?.proxy : AgentProxyResolution.mac(mode: mac.mode, custom: custom)
    }

    func setting(ofServer name: String) -> ServerProxySetting { servers[name] ?? ServerProxySetting() }
    func password(ofServer name: String) -> String { passwords[name] ?? "" }

    func resolved(ofServer name: String) -> ResolvedAgentProxy {
        AgentProxyResolution.server(
            mode: setting(ofServer: name).mode,
            custom: setting(ofServer: name).fields.proxy(password: password(ofServer: name)),
            macMode: mac.mode,
            macCustom: mac.fields.proxy(password: macPassword),
            agentSettings: agentSettingsProxy
        )
    }

    func checkState(of machine: ProxyMachine) -> AgentProxyCheckState? { states[machine] }

    func setMacMode(_ mode: MacProxyMode) {
        calls.append("mac \(mode.rawValue)")
        mac.mode = mode
        mac.imported = false
    }

    func setMac(fields: AgentProxyFields, password: String) {
        calls.append("mac fields \(fields.address)")
        mac.fields = fields
        mac.imported = false
        macPassword = password
    }

    func setServerMode(_ name: String, _ mode: ServerProxyMode) {
        calls.append("\(name) \(mode.rawValue)")
        servers[name, default: ServerProxySetting()].mode = mode
    }

    func setServer(_ name: String, fields: AgentProxyFields, password: String) {
        calls.append("\(name) fields \(fields.address)")
        servers[name, default: ServerProxySetting()].fields = fields
        passwords[name] = password
    }

    func check(_ machine: ProxyMachine) { calls.append("check \(machine)") }

    func forgetImport() {
        calls.append("forget import")
        mac.imported = false
    }
}

@MainActor
struct ProxyPageTests {
    private static let mine = AgentProxyFields(address: "http://proxy.example.com:3128")

    private func macOnCustom(_ address: String = "http://proxy.example.com:3128") -> FakeProxy {
        let proxy = FakeProxy()
        proxy.mac = MacProxySetting(mode: .custom, fields: AgentProxyFields(address: address))
        return proxy
    }

    @Test func theListTellsEachMachinesModeAndWhereSameComesFrom() {
        let proxy = macOnCustom()
        #expect(ProxyWords.listLine(mac: proxy.mac) == "Custom · proxy.example.com:3128")
        #expect(ProxyWords.listLine(mac: MacProxySetting(mode: .none, fields: Self.mine)) == "None")
        let same = ProxyWords.listLine(server: ServerProxySetting(), same: proxy.sameAsMac)
        #expect(same.text == "Same as This Mac · Custom: proxy.example.com:3128" && !same.loopback)
        let custom = ServerProxySetting(mode: .custom, fields: AgentProxyFields(address: "10.1.0.5:3128"))
        #expect(ProxyWords.listLine(server: custom, same: proxy.sameAsMac).text == "Custom · 10.1.0.5:3128")
        #expect(ProxyWords.listLine(server: ServerProxySetting(mode: .none), same: proxy.sameAsMac).text == "None")
        // This Mac on None hands its servers the proxy of its agent's own settings.
        let none = FakeProxy()
        for agent in AgentKind.agents {
            none.agentSettingsProxy = AgentOwnProxy(
                agent: agent,
                proxy: AgentProxy(address: "http://proxy.example.com:3128")
            )
            #expect(
                ProxyWords.listLine(server: ServerProxySetting(), same: none.sameAsMac).text
                    == "Same as This Mac · from \(agent.productName) settings: proxy.example.com:3128"
            )
        }
        none.agentSettingsProxy = nil
        let nothing = ProxyWords.listLine(server: ServerProxySetting(), same: none.sameAsMac)
        #expect(nothing.text == "Same as This Mac · no proxy")
    }

    @Test func aLoopbackOfThisMacIsFlaggedOnTheServersOnSame() {
        let proxy = macOnCustom("http://127.0.0.1:7890")
        #expect(ProxyWords.listLine(server: ServerProxySetting(), same: proxy.sameAsMac).loopback)
        let warning = ProxyWords.loopbackWarning("dev-1", same: proxy.sameAsMac)
        #expect(warning?.title == "127.0.0.1:7890 on dev-1 is dev-1 itself")
        #expect(ProxyWords.loopbackWarning("dev-1", same: macOnCustom().sameAsMac) == nil)
    }

    @Test func theHintsSayWhatEachModeGives() {
        let proxy = macOnCustom()
        #expect(
            ProxyWords.serverHint("dev-1", mode: .same, same: proxy.sameAsMac)
                == "Same as This Mac · Custom: `http://proxy.example.com:3128`"
        )
        #expect(ProxyWords.serverHint("dev-1", mode: .custom, same: proxy.sameAsMac) == nil)
        #expect(
            ProxyWords.serverHint("dev-1", mode: .none, same: proxy.sameAsMac)
                == "Drakkar sets no proxy on dev-1: its agents use the server’s own settings and environment."
        )
        #expect(ProxyWords.macHint(.custom) == "Overrides the proxy in the agents’ own settings.")
    }

    @Test func theFieldsSaveOnlyWhenCommittedAndCheckWhatIsTyped() {
        let proxy = FakeProxy()
        let editor = ProxyEditor(machine: .server("dev-1"), source: proxy)
        editor.type("socks5://proxy.example.com:1080", into: \.address)
        #expect(editor.value.fieldProblem?.words == "Only HTTP and HTTPS proxies are supported.")
        #expect(proxy.calls.isEmpty)
        editor.revert()
        #expect(editor.value.address.isEmpty && editor.value.fieldProblem == nil)
        #expect(editor.value.problem?.words == "Type the proxy’s address first")
        editor.type("http://10.1.0.5:3128", into: \.address)
        editor.type("secret", into: \.password)
        editor.check()
        #expect(proxy.calls == ["dev-1 fields http://10.1.0.5:3128", "check server(\"dev-1\")"])
        #expect(proxy.password(ofServer: "dev-1") == "secret")
        // Nothing typed since: a commit saves nothing.
        editor.commit()
        #expect(proxy.calls.count == 2)
    }

    @Test func theImportIsToldOnceAndGoesWithAChange() {
        let proxy = macOnCustom()
        proxy.mac.imported = true
        let page = ProxyPageState()
        page.appeared(proxy)
        #expect(proxy.calls == ["forget import"])
        #expect(page.showsImportNote(proxy))
        proxy.setMacMode(.none)
        #expect(!page.showsImportNote(proxy))
        proxy.setMacMode(.custom)
        page.left()
        page.appeared(proxy)
        #expect(!page.showsImportNote(proxy))
        // The window closed on the page and opened again: the next opening says nothing either.
        proxy.mac.imported = true
        page.appeared(proxy)
        proxy.mac.imported = false
        page.appeared(proxy)
        #expect(!page.showsImportNote(proxy))
    }

    @Test func machinesTellsTheServersProxyAndItsLastCheck() {
        let proxy = macOnCustom()
        proxy.states[.server("dev-1")] = .checked(
            [
                .reached(host: "api.anthropic.com", milliseconds: 310, throughProxy: true),
                .refused(maker: "OpenAI", program: "codex", status: 403),
            ],
            at: Date()
        )
        let row = ProxyWords.factRow(
            "dev-1",
            setting: proxy.setting(ofServer: "dev-1"),
            resolved: proxy.resolved(ofServer: "dev-1"),
            check: proxy.checkState(of: .server("dev-1"))
        )
        #expect(row.lines.first?.map(\.text) == ["Same as This Mac · ", "Custom: ", "http://proxy.example.com:3128"])
        #expect(
            row.statuses == [
                ProxyStatus(.ok, "Reaches api.anthropic.com"),
                ProxyStatus(.error, "OpenAI refuses this server (403): codex may need a proxy"),
            ]
        )
        #expect(row.links.first?.action == .changeProxy("dev-1"))
        let offline = ProxyWords.factRow(
            "dev-1",
            setting: ServerProxySetting(mode: .none),
            resolved: .none,
            check: .waitsForConnection
        )
        #expect(offline.lines.first?.map(\.text) == ["None"])
        #expect(offline.statuses == [ProxyStatus(.idle, "Checked when dev-1 is back")])
    }

    @Test func aProxyTheServerRefusedIsToldInPlaceOfItsCheck() {
        let refused = AgentProxyCheckState.notApplied(reason: "The server's disk refused: full.")
        #expect(
            ProxyWords.status(refused, server: "dev-1")
                == ProxyStatus(.error, "Not applied on dev-1: The server's disk refused: full.")
        )
        let row = ProxyWords.factRow(
            "dev-1",
            setting: ServerProxySetting(mode: .none),
            resolved: .none,
            check: refused
        )
        #expect(row.statuses == [ProxyStatus(.error, "Not applied: The server's disk refused: full.")])
    }

    @Test func noLineShowsAUserOrPasswordTypedIntoTheAddress() {
        var mac = MacProxySetting(mode: .custom, fields: AgentProxyFields(address: "socks5://u:s3cret@p:1"))
        #expect(ProxyWords.listLine(mac: mac) == "Custom · socks5://p:1")
        mac.fields.address = "http://u:s3cret@p.example"
        #expect(ProxyWords.listLine(mac: mac) == "Custom · p.example:80")
        let server = ServerProxySetting(mode: .custom, fields: AgentProxyFields(address: "socks5://u:s3cret@p:1"))
        #expect(ProxyWords.listLine(server: server, same: .none).text == "Custom · socks5://p:1")
        let row = ProxyWords.factRow("dev-1", setting: server, resolved: .none, check: nil)
        #expect(row.lines.first?.map(\.text) == ["Custom · ", "socks5://p:1"])
    }

    @Test func theProxyRowStandsAfterTheAgentsAndIsNotMutedOffline() {
        var detail = MachineDetail()
        detail.hostVersion = "0.1.0"
        for agent in [AgentKind.claude, .codex] {
            detail.agents[agent] = MachineAgentFacts(signIn: SignInFacts(method: .account, account: "me@example.com"))
        }
        detail.git = GitFacts()
        let proxyRow = MachineFactRow("Proxy", lines: [[.init("None")]])
        let online = MachineSummary(name: "dev-1", address: "deploy@dev-1")
        #expect(
            online.rows(detail, proxy: proxyRow).map(\.label)
                == ["Drakkar host", "Claude Code", "Codex", "Proxy", "Git access", "Projects"]
        )
        let offline = MachineSummary(name: "dev-1", address: "deploy@dev-1", health: .offline(since: "14:02"))
        let rows = offline.rows(detail, proxy: proxyRow)
        #expect(rows.first { $0.label == "Proxy" }?.lines.first?.first?.look == .body)
        let mac = MachineSummary(name: "This Mac", address: "", kind: .thisMac)
        #expect(mac.rows(detail, proxy: proxyRow).allSatisfy { $0.label != "Proxy" })
    }
}

@MainActor
struct SetupProxyTests {
    private func proxy(_ address: String?) -> FakeProxy {
        let proxy = FakeProxy()
        if let address { proxy.mac = MacProxySetting(mode: .custom, fields: AgentProxyFields(address: address)) }
        return proxy
    }

    @Test func noProxyOnThisMacOffersNoChoice() {
        let setup = SetupProxy(source: proxy(nil), server: "dev-4", agents: [.claude], isNew: true)
        #expect(!setup.offersChoice)
    }

    @Test func thisMacsProxyIsTickedAndAnotherOneOpensTheFieldsAndUnticksIt() {
        let source = proxy("http://deno:pw@10.1.0.5:3128")
        let setup = SetupProxy(source: source, server: "dev-4", agents: [.claude], isNew: true)
        #expect(setup.offersChoice && setup.usesMac)
        #expect(
            setup.note == "`http://deno:••••@10.1.0.5:3128` · downloading Claude Code and the sign-in go through it"
        )
        setup.toggleFields()
        #expect(setup.isOpen && !setup.usesMac && setup.mode == .custom)
        setup.toggleFields()
        #expect(!setup.isOpen && setup.usesMac)
        setup.toggleUseMac()
        #expect(setup.mode == .none)
        setup.toggleFields()
        setup.toggleFields()
        #expect(setup.mode == .none)
        // Ticked again, the fields close.
        setup.toggleFields()
        setup.toggleUseMac()
        #expect(setup.usesMac && !setup.isOpen)
    }

    @Test func aLoopbackOfThisMacStartsUnticked() {
        let source = proxy("http://127.0.0.1:7890")
        let setup = SetupProxy(source: source, server: "dev-4", agents: [.claude], isNew: true)
        #expect(!setup.usesMac)
        #expect(setup.loopbackWarning?.title == "127.0.0.1 on the server is the server itself")
        // A setup resumed keeps what the server has.
        let resumed = SetupProxy(
            source: proxy("http://127.0.0.1:7890"),
            server: "dev-4",
            agents: [.claude],
            isNew: false
        )
        #expect(resumed.usesMac)
    }

    @Test func theFromClaudeCodeSettingsProxyIsNamed() {
        let source = FakeProxy()
        source.agentSettingsProxy = AgentOwnProxy(
            agent: .claude,
            proxy: AgentProxy(address: "http://proxy.example.com:3128")
        )
        let setup = SetupProxy(source: source, server: "dev-4", agents: [.claude], isNew: true)
        #expect(setup.note.contains(" · from Claude Code settings · "))
        setup.agents = [.claude, .codex]
        #expect(setup.note.hasSuffix(" · downloading Claude Code and Codex and the sign-in go through it"))
    }

    @Test func changeOfAFailedDownloadMakesTheServersOwnProxyOnceAnAddressIsSaved() {
        let source = proxy("http://10.1.0.5:3128")
        let setup = SetupProxy(source: source, server: "dev-4", agents: [.claude], isNew: true)
        #expect(setup.installLine == "Downloads go through This Mac’s proxy `http://10.1.0.5:3128`")
        setup.toggleFieldsAtInstall()
        #expect(setup.isOpen && setup.mode == .same)
        setup.editor.type("socks5://x:1080", into: \.address)
        setup.editor.commit()
        #expect(setup.mode == .same)
        setup.editor.type("http://10.2.0.7:3128", into: \.address)
        setup.editor.commit()
        #expect(setup.mode == .custom)
        #expect(setup.installLine == "Downloads go through the proxy `http://10.2.0.7:3128`")
    }

    @Test func checkWaitsForDrakkarOnTheServer() {
        let source = proxy("http://10.1.0.5:3128")
        source.states[.server("dev-4")] = .waitsForConnection
        let setup = SetupProxy(source: source, server: "dev-4", agents: [.claude], isNew: true)
        setup.toggleFields()
        setup.editor.type("http://10.2.0.7:3128", into: \.address)
        #expect(setup.checkBlocker == "Drakkar checks it from dev-4 once it’s installed there.")
        #expect(setup.status == nil)
        source.states[.server("dev-4")] = .checked([.proxyRefusedSignIn], at: Date())
        #expect(setup.checkBlocker == nil)
        #expect(setup.status == ProxyStatus(.error, "Proxy refused the sign-in (407)", meta: "check User and Password"))
    }
}
