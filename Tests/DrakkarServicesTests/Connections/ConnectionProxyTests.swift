import DrakkarLocalFiles
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarServices

@Suite("Test connection and the sign-ins of this Mac go through the proxy of its agents", .hangGuard)
struct ConnectionProxyTests {
    /// Reached only through a proxy: no DNS knows a `.test` name.
    private static let remote = "http://mcp.example.test/mcp"
    private static let signIn = "Basic " + Data("me:p@ss".utf8).base64EncodedString()

    private static func proxy(_ server: FakeHTTPServer, bypass: String = "") -> AgentProxy {
        AgentProxy(address: "http://127.0.0.1:\(server.port)", user: "me", password: "p@ss", bypass: bypass)
    }

    private static func answer(_ request: FakeHTTPServer.Request) -> FakeHTTPServer.Response? {
        switch request.method {
        case "initialize":
            FakeHTTPServer.answer(
                request,
                result: #"{"protocolVersion":"2025-06-18","capabilities":{},"serverInfo":{"name":"f","version":"1"}}"#
            )
        case "tools/list": FakeHTTPServer.answer(request, result: #"{"tools":[{"name":"search"}]}"#)
        default: .init(status: 202)
        }
    }

    private static func test(
        _ kind: ConnectionKind,
        in temp: TempFolder,
        through proxy: @escaping ConnectionProxySource
    ) async throws -> Result<[MCPTool], ConnectionFailure> {
        let config = ConnectionsConfig(
            folder: AppSupportFolder(url: temp.url),
            keychain: FakeKeychain(items: [:]),
            proxy: proxy
        )
        _ = try await config.saveFromForm(Connection(name: "srv", kind: kind), replacing: nil)
        let client = MCPClient(
            timeout: .seconds(600),
            environment: { ["PATH": "/usr/bin:/bin", "HTTPS_PROXY": "http://shell:1"] },
            directory: temp.url
        )
        return await client.serving(config).test(try await config.resolved(named: "srv"))
    }

    @Test("A server is asked through the proxy, signed in to with the user's name and password")
    func remoteServer() async throws {
        let temp = try TempFolder()
        let fake = try await FakeHTTPServer(handler: Self.answer)
        let proxy = Self.proxy(fake)
        let result = try await Self.test(.mcpHTTP(MCPHTTPServer(url: Self.remote)), in: temp) { proxy }
        #expect(try result.get().map(\.name) == ["search"])
        #expect(fake.requests.map(\.method) == ["initialize", "notifications/initialized", "tools/list"])
        for request in fake.requests {
            #expect(request.path == Self.remote)
            #expect(request.headers["proxy-authorization"] == Self.signIn)
        }
    }

    @Test("A proxy nobody listens on is named, not the server")
    func deadProxy() async throws {
        let temp = try TempFolder()
        let proxy = AgentProxy(address: "http://127.0.0.1:9")
        let result = try await Self.test(.mcpHTTP(MCPHTTPServer(url: Self.remote)), in: temp) { proxy }
        guard case .failure(let failure) = result else {
            Issue.record("reached \(Self.remote) through no proxy")
            return
        }
        #expect(failure.detail.hasPrefix("Couldn't reach the server through the proxy 127.0.0.1:9: "))
        #expect(failure.fix == ConnectionFailure.proxyFix)
    }

    @Test("The requests of a sign-in go through the proxy as it is then, and name it when it leads nowhere")
    func oauth() async throws {
        let fake = try await FakeHTTPServer { _ in .init(body: "{}") }
        let current = Mutex<AgentProxy?>(AgentProxy(address: "http://127.0.0.1:9"))
        let http = MCPOAuthHTTP { current.withLock { $0 } }
        let address = try #require(URL(string: "http://auth.example.test/.well-known/oauth-authorization-server"))
        do throws(MCPSignInError) {
            _ = try await http.get(address)
            Issue.record("reached \(address) through no proxy")
        } catch {
            #expect(error.why.hasPrefix("Couldn't reach auth.example.test through the proxy 127.0.0.1:9: "))
            #expect(error.fix == ConnectionFailure.proxyFix)
        }
        current.withLock { $0 = Self.proxy(fake) }
        #expect(try await http.get(address).status == 200)
        #expect(fake.requests.map(\.path) == [address.absoluteString])
        #expect(fake.requests.first?.headers["proxy-authorization"] == Self.signIn)
    }
}
