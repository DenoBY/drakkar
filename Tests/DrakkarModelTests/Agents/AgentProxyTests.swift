import DrakkarModel
import Foundation
import Testing

@Suite("The agents' proxy: its address, variables, import, which machine gets which, and its check")
struct AgentProxyTests {
    @Test("Only an HTTP or HTTPS proxy with a host is taken; SOCKS and any other scheme are refused with why")
    func validation() {
        #expect(AgentProxy(address: "http://proxy.example:3128").problem == nil)
        #expect(AgentProxy(address: " https://proxy.example ").problem == nil)
        #expect(AgentProxy(address: "proxy.example:3128").problem == nil)
        #expect(AgentProxy(address: "http://[::1]:8080").problem == nil)
        #expect(AgentProxy(address: "").problem == .empty)
        #expect(AgentProxy(address: "socks5://proxy.example:1080").problem == .unsupportedScheme)
        #expect(AgentProxy(address: "socks://proxy.example:1080").problem == .unsupportedScheme)
        #expect(AgentProxy(address: "ftp://proxy.example").problem == .unsupportedScheme)
        #expect(AgentProxyAddress.Problem.unsupportedScheme.words == "Only HTTP and HTTPS proxies are supported.")
        #expect(AgentProxy(address: "http://:3128").problem == .invalid)
        #expect(AgentProxy(address: "http://proxy:port").problem == .invalid)
        #expect(AgentProxy(address: "http://proxy:70000").problem == .invalid)
        #expect(AgentProxy(address: "http://pro xy:1").problem == .invalid)
    }

    @Test("The URL carries the user and password encoded; the masked one hides the password; no scheme is HTTP")
    func url() {
        let proxy = AgentProxy(address: "proxy.example:3128/", user: "me@corp", password: "p:ss/word", bypass: "")
        #expect(proxy.url == "http://me%40corp:p%3Ass%2Fword@proxy.example:3128")
        #expect(proxy.maskedURL == "http://me@corp:••••@proxy.example:3128")
        #expect(proxy.endpoint == "proxy.example:3128")
        #expect(AgentProxy(address: "https://p.example:1", user: "u").url == "https://u@p.example:1")
        #expect(AgentProxy(address: "http://a:b@p.example:1").url == "http://a:b@p.example:1")
        #expect(AgentProxy(address: "http://a:b@p.example:1").maskedURL == "http://a:••••@p.example:1")
        #expect(AgentProxy(address: "socks5://p:1").url == nil)
    }

    @Test("A user and password typed into the address go to their fields, decoded; the address keeps neither")
    func credentialsApart() {
        let typed = AgentProxy(address: "http://me%40corp:p%3Ass@p.example:3128", user: "old", password: "old")
        #expect(
            typed.credentialsApart
                == AgentProxy(address: "http://p.example:3128", user: "me@corp", password: "p:ss", bypass: "")
        )
        // A user alone keeps the password typed in its field.
        #expect(
            AgentProxy(address: "p.example:1", password: "kept").credentialsApart
                == AgentProxy(address: "p.example:1", password: "kept")
        )
        #expect(
            AgentProxy(address: "https://u@p.example:1", password: "kept").credentialsApart
                == AgentProxy(address: "https://p.example:1", user: "u", password: "kept")
        )
        // Out of any address, one Drakkar can't use too; an unencoded / or @ stays in the password.
        #expect(
            AgentProxy(address: "socks5://a:b@p:1").credentialsApart
                == AgentProxy(address: "socks5://p:1", user: "a", password: "b")
        )
        #expect(
            AgentProxy(address: " u:pa/ss@word@p.example:port ").credentialsApart
                == AgentProxy(address: "p.example:port", user: "u", password: "pa/ss@word")
        )
        #expect(AgentProxy(address: "http://u:s3cret@").credentialsApart.address == "http://")
    }

    @Test("What the screens show of an address holds no user or password, whether it can be used or not")
    func shownWithoutCredentials() {
        #expect(AgentProxy(address: "socks5://u:s3cret@p:1").endpoint == "socks5://p:1")
        #expect(AgentProxy(address: "socks5://u:s3cret@p:1").shownAddress == "socks5://p:1")
        #expect(AgentProxy(address: "http://u:s3cret@p.example:1").shownAddress == "http://u:••••@p.example:1")
        #expect(AgentProxy(address: "http://u:s3cret@p.example:1").endpoint == "p.example:1")
        #expect(AgentProxy(address: "http://u:s3cret@:1").shownAddress == "http://:1")
    }

    @Test("A URL without a port names the scheme's, 80 or 443: curl and the agents go to the same one")
    func defaultPort() {
        #expect(AgentProxy(address: "http://p.example").url == "http://p.example:80")
        #expect(AgentProxy(address: "https://p.example", user: "u").url == "https://u@p.example:443")
        #expect(AgentProxy(address: "p.example").variables["HTTPS_PROXY"] == "http://p.example:80")
        #expect(AgentProxy(address: "https://[::1]").endpoint == "[::1]:443")
        #expect(AgentProxy(address: "http://p.example:3128").url == "http://p.example:3128")
        #expect(
            AgentProxyProbe.claude.result(
                status: 7,
                output: "000 000 0",
                errorOutput: "",
                proxy: AgentProxy(address: "http://p.example")
            ) == .unreachable(endpoint: "p.example:80")
        )
    }

    @Test("The variables: both proxies in both spellings, and the bypass with loopback for Drakkar's hooks")
    func variables() {
        let proxy = AgentProxy(address: "http://p.example:3128", user: "u", password: "s", bypass: "corp, .internal")
        let url = "http://u:s@p.example:3128"
        #expect(
            proxy.variables == [
                "HTTPS_PROXY": url, "https_proxy": url, "HTTP_PROXY": url, "http_proxy": url,
                "NO_PROXY": "corp,.internal,127.0.0.1,localhost", "no_proxy": "corp,.internal,127.0.0.1,localhost",
            ]
        )
        #expect(AgentProxy(address: "http://p:1", bypass: "localhost").variables["NO_PROXY"] == "localhost,127.0.0.1")
        #expect(AgentProxy(address: "socks5://p:1").variables.isEmpty)
    }

    @Test("Loopback is 127.0.0.0/8, localhost and ::1, whatever the scheme says")
    func loopback() {
        for address in ["http://127.0.0.1:7890", "127.1.2.3:1", "http://localhost:8080", "http://[::1]:3128"] {
            #expect(AgentProxyAddress.isLoopback(address), "\(address)")
        }
        for address in ["http://10.0.0.1:3128", "http://proxy.example", "http://127.example.com", "socks5://localhost"]
        {
            #expect(!AgentProxyAddress.isLoopback(address), "\(address)")
        }
        #expect(AgentProxy(address: "http://127.0.0.1:7890").isLoopback)
    }

    @Test("A name that starts like 127.x.y.z is no loopback address")
    func loopbackNeedsFourNumbers() {
        for host in ["127.evil.example.com", "127.0.0.256", "127.0.0.+1", "127.0.0.", "127.0.0.1.2", "127.00001.0.1"] {
            #expect(!AgentProxyAddress.isLoopback(host: host), "\(host)")
        }
        #expect(AgentProxyAddress.isLoopback(host: "127.255.0.9"))
    }

    @Test("Import: HTTPS_PROXY before HTTP_PROXY, either spelling; user and password out of the URL; loopback out")
    func importFromSettings() throws {
        let data = Data(
            #"""
            {"env": {"https_proxy": "http://me%40corp:p%3As@proxy.example:3128", "HTTP_PROXY": "http://other:1",
                     "NO_PROXY": "corp.example, 127.0.0.1,localhost, ::1, 127.0.0.0/8, .internal"}}
            """#.utf8
        )
        let proxy = try #require(ClaudeSettingsProxy.proxy(fromSettings: data))
        #expect(proxy.address == "http://proxy.example:3128")
        #expect(proxy.user == "me@corp" && proxy.password == "p:s")
        #expect(proxy.bypass == "corp.example, .internal")
        #expect(proxy.url == "http://me%40corp:p%3As@proxy.example:3128")
        let http = AgentProxy.inEnvironment(["http_proxy": "https://p.example:8443"])
        #expect(http == AgentProxy(address: "https://p.example:8443"))
    }

    @Test("Import takes no SOCKS proxy: the next HTTP one when there is one, else none; no env is none")
    func importWithoutSocks() {
        #expect(AgentProxy.inEnvironment(["ALL_PROXY": "socks5://s:1080"]) == nil)
        #expect(AgentProxy.inEnvironment(["HTTPS_PROXY": "socks5://s:1080"]) == nil)
        #expect(
            AgentProxy.inEnvironment(["HTTPS_PROXY": "socks5://s:1", "HTTP_PROXY": "http://h:2"])
                == AgentProxy(address: "http://h:2")
        )
        #expect(ClaudeSettingsProxy.proxy(fromSettings: Data(#"{"model":"opus"}"#.utf8)) == nil)
        #expect(ClaudeSettingsProxy.proxy(fromSettings: Data("not json".utf8)) == nil)
    }

    @Test("This Mac: Custom with a usable address is Drakkar's proxy; None, or a Custom it can't use, is none")
    func macResolution() {
        let custom = AgentProxy(address: "http://mac:1")
        #expect(AgentProxyResolution.mac(mode: .custom, custom: custom) == custom)
        #expect(AgentProxyResolution.mac(mode: .none, custom: custom) == nil)
        #expect(AgentProxyResolution.mac(mode: .custom, custom: AgentProxy(address: "")) == nil)
        #expect(AgentProxyResolution.mac(mode: .custom, custom: AgentProxy(address: "socks5://s:1")) == nil)
    }

    @Test("A server: every mode with every mode of This Mac, with and without a proxy in its Claude Code settings")
    func serverResolution() {
        let own = AgentProxy(address: "http://server:2")
        let mac = AgentProxy(address: "http://mac:1")
        let settings = AgentOwnProxy(agent: .claude, proxy: AgentProxy(address: "http://settings:3"))
        func resolve(
            _ mode: ServerProxyMode,
            own: AgentProxy = own,
            mac macMode: MacProxyMode,
            macCustom: AgentProxy = mac,
            settings: AgentOwnProxy?
        ) -> ResolvedAgentProxy {
            AgentProxyResolution.server(
                mode: mode,
                custom: own,
                macMode: macMode,
                macCustom: macCustom,
                agentSettings: settings
            )
        }
        for macMode in MacProxyMode.allCases {
            for found in [settings, nil] {
                #expect(resolve(.none, mac: macMode, settings: found) == .none)
                #expect(
                    resolve(.custom, mac: macMode, settings: found)
                        == ResolvedAgentProxy(proxy: own, source: .serverCustom)
                )
                #expect(
                    resolve(.custom, own: AgentProxy(address: "socks5://s:1"), mac: macMode, settings: found)
                        == ResolvedAgentProxy(proxy: nil, source: .serverCustom)
                )
                // This Mac's Custom wins over its Claude Code settings.
                #expect(
                    resolve(.same, mac: .custom, settings: found) == ResolvedAgentProxy(proxy: mac, source: .macCustom)
                )
                // A Custom of This Mac it can't use gives none, not the one of its settings.
                #expect(resolve(.same, mac: .custom, macCustom: AgentProxy(address: ""), settings: found) == .none)
            }
        }
        #expect(
            resolve(.same, mac: .none, settings: settings)
                == ResolvedAgentProxy(proxy: settings.proxy, source: .agentSettings(.claude))
        )
        #expect(resolve(.same, mac: .none, settings: nil) == .none)
    }

    @Test("The check reads curl's answer: reached with its time, 407, an address that does not answer, other failures")
    func check() {
        let proxy = AgentProxy(address: "http://p.example:3128")
        #expect(
            AgentProxyProbe.claude.result(status: 0, output: "200 404 0.2404", errorOutput: "", proxy: proxy)
                == .reached(host: "api.anthropic.com", milliseconds: 240, throughProxy: true)
        )
        #expect(
            AgentProxyProbe.claude.result(status: 0, output: "000 404 0.1", errorOutput: "", proxy: nil)
                == .reached(host: "api.anthropic.com", milliseconds: 100, throughProxy: false)
        )
        #expect(
            AgentProxyProbe.claude.result(status: 56, output: "407 000 0.05", errorOutput: "", proxy: proxy)
                == .proxyRefusedSignIn
        )
        for status: Int32 in [5, 7, 28] {
            #expect(
                AgentProxyProbe.claude.result(status: status, output: "000 000 0", errorOutput: "", proxy: proxy)
                    == .unreachable(endpoint: "p.example:3128")
            )
        }
        #expect(
            AgentProxyProbe.claude.result(status: 6, output: "000 000 0", errorOutput: "", proxy: nil)
                == .unreachable(endpoint: "api.anthropic.com:443")
        )
        #expect(
            AgentProxyProbe.claude.result(status: 56, output: "403 000 0", errorOutput: "x", proxy: proxy)
                == .failed("The proxy answered 403")
        )
        #expect(
            AgentProxyProbe.claude.result(
                status: 35,
                output: "000 000 0",
                errorOutput: "curl: (35) TLS failed\n",
                proxy: proxy
            )
                == .failed("curl: (35) TLS failed")
        )
        #expect(
            AgentProxyProbe.claude.result(status: 127, output: "", errorOutput: "", proxy: nil)
                == .failed("curl is not installed")
        )
        #expect(
            AgentProxyCheck.reached(host: "api.anthropic.com", milliseconds: 310, throughProxy: true).words(
                from: "dev-1"
            )
                == "Reaches api.anthropic.com from dev-1"
        )
        #expect(
            AgentProxyCheck.reached(host: "api.anthropic.com", milliseconds: 240, throughProxy: false).words()
                == "Reaches api.anthropic.com directly"
        )
        #expect(AgentProxyCheck.proxyRefusedSignIn.words() == "Proxy refused the sign-in (407)")
        #expect(AgentProxyCheck.unreachable(endpoint: "p:1").words() == "Can't reach p:1")
    }

    @Test("A 403 of a maker that does not serve every machine is its refusal; of any other host, an answer like all")
    func refusedByTheMaker() {
        let refused = CodexAgent().proxyProbe.result(status: 0, output: "000 403 0.2", errorOutput: "", proxy: nil)
        #expect(refused == .refused(maker: "OpenAI", program: "codex", status: 403))
        #expect(!refused.isReached)
        #expect(refused.words(isServer: true) == "OpenAI refuses this server (403): codex may need a proxy")
        #expect(refused.words(from: "dev-1") == "OpenAI refuses dev-1 (403): codex may need a proxy")
        #expect(refused.words() == "OpenAI refuses this Mac (403): codex may need a proxy")
        let codex = CodexAgent().proxyProbe.result(status: 0, output: "000 401 0.2", errorOutput: "", proxy: nil)
        #expect(codex == .reached(host: "api.openai.com", milliseconds: 200, throughProxy: false))
        let claude = AgentProxyProbe.claude.result(status: 0, output: "000 403 0.1", errorOutput: "", proxy: nil)
        #expect(claude == .reached(host: "api.anthropic.com", milliseconds: 100, throughProxy: false))

        #expect(AgentProxyCheck.summary([claude, refused]) == refused)
        #expect(
            AgentProxyCheck.summary([claude, codex])
                == .reached(host: "api.anthropic.com and api.openai.com", milliseconds: 200, throughProxy: false)
        )
        #expect(AgentProxyCheck.summary([]) == nil)
    }

    @Test("The check's curl gets the proxy only by its environment, with nothing else but PATH")
    func probeEnvironment() {
        let proxy = AgentProxy(address: "http://p:1", user: "u", password: "secret")
        #expect(!AgentProxyProbe.claude.arguments.contains { $0.contains("secret") || $0.contains("p:1") })
        let environment = AgentProxyProbe.environment(proxy: proxy, path: "/usr/bin")
        #expect(environment["HTTPS_PROXY"] == "http://u:secret@p:1" && environment["PATH"] == "/usr/bin")
        #expect(AgentProxyProbe.environment(proxy: nil, path: "/usr/bin") == ["PATH": "/usr/bin"])
    }
}
