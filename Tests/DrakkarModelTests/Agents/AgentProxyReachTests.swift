import DrakkarModel
import Testing

@Suite("Which addresses the proxy of the agents takes, for what Drakkar asks the network for them")
struct AgentProxyReachTests {
    private static func takes(_ address: String, bypass: String = "") -> Bool {
        AgentProxy(address: "http://proxy.example:3128", bypass: bypass).takes(address)
    }

    @Test("Any host goes through it but loopback, which a proxy would look for on itself")
    func loopback() {
        #expect(Self.takes("https://mcp.example.com/mcp"))
        #expect(Self.takes("http://10.0.0.7:8080/mcp"))
        for address in ["http://127.0.0.1:9/mcp", "http://localhost/mcp", "http://api.localhost", "http://[::1]:80/"] {
            #expect(!Self.takes(address), "\(address)")
        }
    }

    @Test("A host in Bypass goes around it with its subdomains, in any case, and no host that only ends like it")
    func hosts() {
        for bypass in ["example.com", ".example.com", "*.example.com", "other.test, EXAMPLE.com "] {
            #expect(!Self.takes("https://mcp.example.com/mcp", bypass: bypass), "\(bypass)")
            #expect(!Self.takes("https://Example.com/mcp", bypass: bypass), "\(bypass)")
            #expect(Self.takes("https://notexample.com/mcp", bypass: bypass), "\(bypass)")
        }
        #expect(!Self.takes("https://any.test", bypass: "*"))
        #expect(Self.takes("https://any.test", bypass: " , "))
    }

    @Test("A port in Bypass lets by that port alone")
    func ports() {
        #expect(!Self.takes("https://mcp.example.com/mcp", bypass: "mcp.example.com:443"))
        #expect(!Self.takes("http://mcp.example.com/mcp", bypass: "mcp.example.com:80"))
        #expect(Self.takes("https://mcp.example.com:8443/mcp", bypass: "mcp.example.com:443"))
    }

    @Test("A range of addresses in Bypass lets by the addresses in it, and no name")
    func ranges() {
        #expect(!Self.takes("http://10.200.0.7/mcp", bypass: "10.0.0.0/8"))
        #expect(Self.takes("http://11.0.0.7/mcp", bypass: "10.0.0.0/8"))
        #expect(!Self.takes("http://192.168.7.9/mcp", bypass: "192.168.4.0/22"))
        #expect(Self.takes("http://192.168.8.1/mcp", bypass: "192.168.4.0/22"))
        #expect(!Self.takes("http://[fd00:1::5]/mcp", bypass: "fd00::/8"))
        #expect(Self.takes("https://mcp.example.com", bypass: "10.0.0.0/8, 10.0.0.0/99, x/8"))
    }

    @Test("A proxy whose own address can't be used takes nothing")
    func unusable() {
        #expect(!AgentProxy(address: "socks5://proxy.example:1080").takes("https://mcp.example.com"))
        #expect(AgentProxy(address: "http://proxy.example").taking("not an address") == nil)
    }

    @Test("It is signed in to with its user and password, else with those typed into its address")
    func credentials() throws {
        let fields = try #require(AgentProxy(address: "p.example:1", user: "me@corp", password: "p:ss").credentials)
        #expect(fields == ("me@corp", "p:ss"))
        let typed = try #require(AgentProxy(address: "http://me%40corp:p%3Ass@p.example:1").credentials)
        #expect(typed == ("me@corp", "p:ss"))
        #expect(AgentProxy(address: "http://p.example:1").credentials == nil)
    }
}
