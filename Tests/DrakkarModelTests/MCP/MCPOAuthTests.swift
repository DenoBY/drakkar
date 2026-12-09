import Foundation
import Testing

@testable import DrakkarModel

@Suite("Signing in to an MCP server with OAuth, without the network")
struct MCPOAuthTests {
    private static let server = "https://mcp.atlassian.com/v2/mcp"
    private static let issuer = "https://auth.atlassian.com/VCeDsk8ZHncYF1g234fKtc4lNipbBhu3"
    private static let challengeHeader =
        #"Bearer resource_metadata="https://mcp.atlassian.com/.well-known/oauth-protected-resource/v2/mcp""#
    private static let resourceMetadata = """
        {"resource": "https://mcp.atlassian.com/v2/mcp",
         "authorization_servers": ["https://auth.atlassian.com/VCeDsk8ZHncYF1g234fKtc4lNipbBhu3"],
         "scopes_supported": ["offline_access", "read:me", "read:jira-work", "write:jira-work", "delete:page"]}
        """
    private static let serverMetadata = """
        {"issuer": "https://auth.atlassian.com/VCeDsk8ZHncYF1g234fKtc4lNipbBhu3",
         "authorization_endpoint": "https://mcp.atlassian.com/v1/authorize",
         "token_endpoint": "https://auth.atlassian.com/oauth/token",
         "registration_endpoint": "https://auth.atlassian.com/VCeDsk8ZHncYF1g234fKtc4lNipbBhu3/dcr/register",
         "revocation_endpoint": "https://auth.atlassian.com/oauth/revoke",
         "code_challenge_methods_supported": ["S256"],
         "token_endpoint_auth_methods_supported": ["none", "client_secret_post"]}
        """
    private static let secret = "s3cr3t-T0KEN-value"

    private static let client = MCPOAuthClient(
        issuer: issuer,
        clientId: "client-1",
        redirect: MCPOAuthRedirect(port: 41011)
    )

    private static func atlassian() throws -> MCPOAuthServerMetadata {
        try MCPOAuthServerMetadata.parse(status: 200, body: Data(serverMetadata.utf8), issuer: issuer)
    }

    private static func fields(_ body: Data) -> [String: String] {
        let text = String(bytes: body, encoding: .utf8) ?? ""
        let parts = URLComponents(string: "http://x/?" + text)
        return Dictionary((parts?.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { first, _ in first }
    }

    private static func record(expiresIn: Int? = 3600, at now: Date = Date(timeIntervalSince1970: 1_000)) -> MCPSignIn {
        MCPSignIn(
            client: client,
            resource: server,
            scope: "read:me",
            tokenEndpoint: "https://auth.atlassian.com/oauth/token",
            revocationEndpoint: "https://auth.atlassian.com/oauth/revoke"
        )
        .signedIn(
            with: MCPOAuthTokenAnswer(accessToken: "access-1", refreshToken: "refresh-1", expiresIn: expiresIn),
            at: now
        )
    }

    // MARK: - Challenge

    @Test("Atlassian's 401 names where the resource's metadata is")
    func atlassianChallenge() throws {
        let challenge = try #require(MCPOAuthChallenge.parse(Self.challengeHeader))
        #expect(
            challenge.resourceMetadata == "https://mcp.atlassian.com/.well-known/oauth-protected-resource/v2/mcp"
        )
        #expect(challenge.scope == nil)
    }

    @Test(
        "The Bearer challenge reads among others, with quotes, escapes and any case",
        arguments: [
            (
                #"Basic realm="x", Bearer error="invalid_token", scope="read:me offline_access", "#
                    + #"resource_metadata="https://a/m""#,
                MCPOAuthChallenge(
                    resourceMetadata: "https://a/m",
                    scope: "read:me offline_access",
                    error: "invalid_token"
                )
            ),
            (#"bearer scope=files:read"#, MCPOAuthChallenge(scope: "files:read")),
            (#"Bearer realm="say \"hi\", ok", scope="a""#, MCPOAuthChallenge(scope: "a")),
            (#"Bearer"#, MCPOAuthChallenge()),
            (#"Bearer scope="first", scope="second""#, MCPOAuthChallenge(scope: "first")),
            (#"Basic dXNlcg==, Bearer scope="a""#, MCPOAuthChallenge(scope: "a")),
        ]
    )
    func challenges(header: String, expected: MCPOAuthChallenge) {
        #expect(MCPOAuthChallenge.parse(header) == expected)
    }

    @Test("A header without a Bearer challenge gives none")
    func noBearer() {
        #expect(MCPOAuthChallenge.parse(#"Basic realm="x""#) == nil)
        #expect(MCPOAuthChallenge.parse("") == nil)
        #expect(MCPOAuthChallenge.parse(#"Basic realm="Bearer x""#) == nil)
    }

    // MARK: - Addresses

    @Test("Resource metadata is the challenge's address, else the well-known one with the path, then without")
    func resourceMetadataAddresses() throws {
        let named = try MCPOAuthAddress.resourceMetadata(
            serverURL: Self.server,
            challenge: MCPOAuthChallenge.parse(Self.challengeHeader)
        )
        #expect(
            named.map(\.absoluteString) == ["https://mcp.atlassian.com/.well-known/oauth-protected-resource/v2/mcp"]
        )
        let guessed = try MCPOAuthAddress.resourceMetadata(serverURL: Self.server + "/?key=1", challenge: nil)
        #expect(
            guessed.map(\.absoluteString) == [
                "https://mcp.atlassian.com/.well-known/oauth-protected-resource/v2/mcp",
                "https://mcp.atlassian.com/.well-known/oauth-protected-resource",
            ]
        )
        let root = try MCPOAuthAddress.resourceMetadata(serverURL: "http://127.0.0.1:8080/", challenge: nil)
        #expect(root.map(\.absoluteString) == ["http://127.0.0.1:8080/.well-known/oauth-protected-resource"])
    }

    @Test("Authorization server metadata is looked for by RFC 8414, path inserted then appended, then OpenID")
    func serverMetadataAddresses() throws {
        let addresses = try MCPOAuthAddress.authorizationServerMetadata(issuer: Self.issuer)
        let path = "/VCeDsk8ZHncYF1g234fKtc4lNipbBhu3"
        #expect(
            addresses.map(\.absoluteString) == [
                "https://auth.atlassian.com/.well-known/oauth-authorization-server\(path)",
                "https://auth.atlassian.com\(path)/.well-known/oauth-authorization-server",
                "https://auth.atlassian.com/.well-known/openid-configuration\(path)",
                "https://auth.atlassian.com\(path)/.well-known/openid-configuration",
            ]
        )
        let plain = try MCPOAuthAddress.authorizationServerMetadata(issuer: "https://auth.example.com/")
        #expect(
            plain.map(\.absoluteString) == [
                "https://auth.example.com/.well-known/oauth-authorization-server",
                "https://auth.example.com/.well-known/openid-configuration",
            ]
        )
    }

    @Test(
        "Only https leaves this machine; http goes only to loopback",
        arguments: [
            ("https://auth.example.com/token", true),
            ("HTTPS://auth.example.com/token", true),
            ("http://127.0.0.1:9000/token", true),
            ("http://localhost:9000/token", true),
            ("http://[::1]:9000/token", true),
            ("http://auth.example.com/token", false),
            ("http://127.0.0.1.example.com/token", false),
            ("ftp://auth.example.com/token", false),
            ("https://user:pass@auth.example.com/token", false),
            ("https://auth.example.com/token#x", false),
            ("not an address", false),
            ("", false),
        ]
    )
    func secureAddresses(address: String, isSecure: Bool) {
        let secure = try? MCPOAuthAddress.secure(address)
        #expect((secure != nil) == isSecure)
    }

    @Test("A plain-http server out of this machine has nowhere secure to look for metadata")
    func insecureServer() {
        #expect(throws: MCPOAuthError.insecureAddress("http://mcp.example.com/mcp")) {
            try MCPOAuthAddress.resourceMetadata(serverURL: "http://mcp.example.com/mcp", challenge: nil)
        }
        #expect(throws: MCPOAuthError.insecureAddress("http://evil.example.com/m")) {
            try MCPOAuthAddress.resourceMetadata(
                serverURL: Self.server,
                challenge: MCPOAuthChallenge(resourceMetadata: "http://evil.example.com/m")
            )
        }
        #expect(throws: MCPOAuthError.insecureAddress("http://mcp.corp/mcp")) {
            try MCPOAuthAddress.resourceMetadata(
                serverURL: "http://mcp.corp/mcp",
                challenge: MCPOAuthChallenge(resourceMetadata: "https://mcp.corp/.well-known/oauth-protected-resource")
            )
        }
    }

    @Test(
        "A resource is the server's when origin and leading path segments match",
        arguments: [
            ("https://mcp.atlassian.com/v2/mcp", "https://mcp.atlassian.com/v2/mcp", true),
            ("https://MCP.atlassian.com:443/v2/mcp/", "https://mcp.atlassian.com/v2/mcp", true),
            ("https://mcp.atlassian.com/v2/mcp", "https://mcp.atlassian.com/v2/mcp?key=1", true),
            ("https://mcp.atlassian.com/", "https://mcp.atlassian.com/v2/mcp", true),
            ("https://mcp.atlassian.com/v2/mcp", "https://mcp.atlassian.com/v1/sse", false),
            ("https://mcp.atlassian.com/v2/mc", "https://mcp.atlassian.com/v2/mcp", false),
            ("https://mcp.atlassian.com/v2/mcp/x", "https://mcp.atlassian.com/v2/mcp", false),
            ("https://mcp.atlassian.com:8443/v2/mcp", "https://mcp.atlassian.com/v2/mcp", false),
            ("http://mcp.atlassian.com/v2/mcp", "https://mcp.atlassian.com/v2/mcp", false),
            ("https://evil.example.com/v2/mcp", "https://mcp.atlassian.com/v2/mcp", false),
        ]
    )
    func resources(resource: String, server: String, matches: Bool) {
        #expect(MCPOAuthAddress.isResource(resource, of: server) == matches)
    }

    // MARK: - Metadata

    @Test("Atlassian's resource metadata reads, and the scopes are all it takes unless the challenge names some")
    func atlassianResource() throws {
        let metadata = try MCPOAuthResourceMetadata.parse(
            status: 200,
            body: Data(Self.resourceMetadata.utf8),
            serverURL: Self.server
        )
        #expect(metadata.resource == Self.server)
        #expect(metadata.authorizationServer == Self.issuer)
        #expect(metadata.scope(challenge: nil) == "offline_access read:me read:jira-work write:jira-work delete:page")
        #expect(metadata.scope(challenge: MCPOAuthChallenge(scope: "read:me")) == "read:me")
        #expect(MCPOAuthResourceMetadata(resource: "x", authorizationServers: ["y"]).scope(challenge: nil) == nil)
    }

    @Test("Resource metadata about another resource, without a server, or unreadable is refused")
    func wrongResource() {
        #expect(throws: MCPOAuthError.otherResource("https://evil.example.com/mcp")) {
            try MCPOAuthResourceMetadata.parse(
                status: 200,
                body: Data(Self.resourceMetadata.replacing("mcp.atlassian.com/v2", with: "evil.example.com").utf8),
                serverURL: Self.server
            )
        }
        #expect(throws: MCPOAuthError.noAuthorizationServer) {
            try MCPOAuthResourceMetadata.parse(
                status: 200,
                body: Data(#"{"resource": "https://mcp.atlassian.com/v2/mcp", "authorization_servers": []}"#.utf8),
                serverURL: Self.server
            )
        }
        #expect(throws: MCPOAuthError.unreadable(status: 404)) {
            try MCPOAuthResourceMetadata.parse(
                status: 404,
                body: Data(Self.resourceMetadata.utf8),
                serverURL: Self.server
            )
        }
        #expect(throws: MCPOAuthError.unreadable(status: 200)) {
            try MCPOAuthResourceMetadata.parse(status: 200, body: Data("<html>".utf8), serverURL: Self.server)
        }
    }

    @Test("Atlassian's authorization server metadata reads")
    func atlassianServer() throws {
        let metadata = try Self.atlassian()
        #expect(metadata.issuer == Self.issuer)
        #expect(metadata.tokenEndpoint == "https://auth.atlassian.com/oauth/token")
        #expect(metadata.revocationEndpoint == "https://auth.atlassian.com/oauth/revoke")
        #expect(metadata.registrationEndpoint?.hasSuffix("/dcr/register") == true)
        #expect(metadata.tokenEndpointAuthMethods == ["none", "client_secret_post"])
    }

    @Test(
        "Server metadata with an insecure endpoint, no S256, or another issuer is refused",
        arguments: [
            (
                #""token_endpoint": "https://auth.atlassian.com/oauth/token""#,
                #""token_endpoint": "http://auth.atlassian.com/oauth/token""#,
                MCPOAuthError.insecureAddress("http://auth.atlassian.com/oauth/token")
            ),
            (
                #""revocation_endpoint": "https://"#,
                #""revocation_endpoint": "http://"#,
                MCPOAuthError.insecureAddress("http://auth.atlassian.com/oauth/revoke")
            ),
            (#"["S256"]"#, #"["plain"]"#, MCPOAuthError.noS256),
            (
                #""issuer": "https://auth.atlassian.com/"#,
                #""issuer": "https://evil.example.com/"#,
                MCPOAuthError.otherIssuer("https://evil.example.com/VCeDsk8ZHncYF1g234fKtc4lNipbBhu3")
            ),
        ]
    )
    func wrongServer(original: String, replacement: String, error: MCPOAuthError) {
        let body = Data(Self.serverMetadata.replacing(original, with: replacement).utf8)
        #expect(throws: error) {
            try MCPOAuthServerMetadata.parse(status: 200, body: body, issuer: Self.issuer)
        }
    }

    @Test("A server that does not list PKCE methods or lacks registration still reads")
    func lenientServer() throws {
        let body = #"{"authorization_endpoint": "https://a/authorize", "token_endpoint": "https://a/token"}"#
        let metadata = try MCPOAuthServerMetadata.parse(status: 200, body: Data(body.utf8), issuer: "https://a")
        #expect(metadata.registrationEndpoint == nil)
        #expect(throws: MCPOAuthError.registrationNotOffered) {
            try MCPOAuthClient.registration(
                at: metadata,
                clientName: "Drakkar (mac)",
                redirect: MCPOAuthRedirect(port: 1),
                scope: nil
            )
        }
    }

    // MARK: - Registration

    @Test("Registration asks for a public client with a code, a refresh token and a loopback redirect")
    func registrationBody() throws {
        let request = try MCPOAuthClient.registration(
            at: Self.atlassian(),
            clientName: MCPOAuthClient.name(machine: "Studio"),
            redirect: MCPOAuthRedirect(port: 41011),
            scope: "read:me offline_access"
        )
        #expect(request.url.absoluteString.hasSuffix("/dcr/register"))
        #expect(request.headers["Content-Type"] == "application/json")
        let json = try JSONDecoder().decode(JSONValue.self, from: request.body)
        #expect(json["client_name"] == "Drakkar (Studio)")
        #expect(json["redirect_uris"] == ["http://127.0.0.1:41011/callback"])
        #expect(json["grant_types"] == ["authorization_code", "refresh_token"])
        #expect(json["response_types"] == ["code"])
        #expect(json["token_endpoint_auth_method"] == "none")
        #expect(json["scope"] == "read:me offline_access")
    }

    @Test("A registration answer gives the client; a refused address means localhost on the same port")
    func registrationAnswer() throws {
        let redirect = MCPOAuthRedirect(port: 41011)
        let client = try MCPOAuthClient.registered(
            status: 201,
            body: Data(#"{"client_id": "abc", "token_endpoint_auth_method": "none"}"#.utf8),
            issuer: Self.issuer,
            redirect: redirect
        )
        #expect(client == MCPOAuthClient(issuer: Self.issuer, clientId: "abc", redirect: redirect))
        let withSecret = try MCPOAuthClient.registered(
            status: 201,
            body: Data(#"{"client_id": "abc", "client_secret": "\#(Self.secret)"}"#.utf8),
            issuer: Self.issuer,
            redirect: redirect
        )
        #expect(withSecret.authMethod == .clientSecretBasic)
        do {
            _ = try MCPOAuthClient.registered(
                status: 400,
                body: Data(#"{"error": "invalid_redirect_uri", "error_description": "no loopback"}"#.utf8),
                issuer: Self.issuer,
                redirect: redirect
            )
            Issue.record("A refused registration gave a client")
        } catch {
            guard case .refused(let refusal) = error else { throw error }
            #expect(refusal.meansRedirectRefused)
            #expect(refusal.detail == "no loopback")
        }
        #expect(redirect.fallback == MCPOAuthRedirect(host: .localhost, port: 41011))
        #expect(redirect.fallback?.uri == "http://localhost:41011/callback")
        #expect(redirect.fallback?.fallback == nil)
        #expect(throws: MCPOAuthError.unreadable(status: 201)) {
            try MCPOAuthClient.registered(status: 201, body: Data("{}".utf8), issuer: Self.issuer, redirect: redirect)
        }
        #expect(throws: MCPOAuthError.unreadable(status: 201)) {
            try MCPOAuthClient.registered(
                status: 201,
                body: Data(#"{"client_id": "abc", "token_endpoint_auth_method": "private_key_jwt"}"#.utf8),
                issuer: Self.issuer,
                redirect: redirect
            )
        }
    }

    // MARK: - Authorize, token, refresh, revoke

    @Test("PKCE's S256 challenge matches RFC 7636's example")
    func pkce() {
        let pkce = MCPOAuthPKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        #expect(pkce.challenge == "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM")
        let fresh = MCPOAuthPKCE.make()
        #expect(fresh.verifier.count == 43)
        #expect(fresh.verifier.allSatisfy { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" })
        #expect(fresh != MCPOAuthPKCE.make())
        #expect(MCPOAuthRandom.token() != MCPOAuthRandom.token())
        #expect(!"\(fresh)".contains(fresh.verifier))
    }

    @Test("The browser's address carries the client, PKCE, state, resource and scope, encoded")
    func authorizationURL() throws {
        let pkce = MCPOAuthPKCE(verifier: "dBjftJeZ4CVP-mB92K27uhbUJU1p1r_wW1gFWFOEjXk")
        let url = try Self.client.authorizationURL(
            endpoint: "https://mcp.atlassian.com/v1/authorize?audience=api",
            pkce: pkce,
            state: "st/ate+1",
            resource: Self.server,
            scope: "read:me offline_access"
        )
        let parts = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false))
        #expect(parts.host == "mcp.atlassian.com")
        let items = Dictionary((parts.queryItems ?? []).map { ($0.name, $0.value ?? "") }) { first, _ in first }
        #expect(
            items == [
                "audience": "api",
                "response_type": "code",
                "client_id": "client-1",
                "redirect_uri": "http://127.0.0.1:41011/callback",
                "code_challenge": "E9Melhoa2OwvFrEMTJguCHaoeK1t8URWbuGJSstw-cM",
                "code_challenge_method": "S256",
                "state": "st/ate+1",
                "resource": Self.server,
                "scope": "read:me offline_access",
            ]
        )
        #expect(!url.absoluteString.contains(" "))
        let noScope = try Self.client.authorizationURL(
            endpoint: "https://a/authorize",
            pkce: pkce,
            state: "s",
            resource: "https://a/mcp",
            scope: nil
        )
        #expect(!noScope.absoluteString.contains("scope="))
        #expect(throws: MCPOAuthError.insecureAddress("http://a/authorize")) {
            try Self.client.authorizationURL(
                endpoint: "http://a/authorize",
                pkce: pkce,
                state: "s",
                resource: "https://a/mcp",
                scope: nil
            )
        }
    }

    @Test("Token, refresh and revoke are forms with the client's proof and the resource")
    func tokenForms() throws {
        let pkce = MCPOAuthPKCE(verifier: "verifier")
        let exchange = try Self.client.codeExchange(
            code: "c&d=e",
            pkce: pkce,
            tokenEndpoint: "https://auth.atlassian.com/oauth/token",
            resource: Self.server
        )
        #expect(exchange.headers["Content-Type"] == "application/x-www-form-urlencoded")
        #expect(exchange.headers["Authorization"] == nil)
        #expect(
            Self.fields(exchange.body) == [
                "grant_type": "authorization_code",
                "code": "c&d=e",
                "redirect_uri": "http://127.0.0.1:41011/callback",
                "code_verifier": "verifier",
                "resource": Self.server,
                "client_id": "client-1",
            ]
        )
        let refresh = try Self.record().refreshRequest()
        #expect(refresh?.url.absoluteString == "https://auth.atlassian.com/oauth/token")
        #expect(
            refresh.map { Self.fields($0.body) } == [
                "grant_type": "refresh_token",
                "refresh_token": "refresh-1",
                "resource": Self.server,
                "client_id": "client-1",
            ]
        )
        let revoke = try Self.record().revocationRequest()
        #expect(revoke?.url.absoluteString == "https://auth.atlassian.com/oauth/revoke")
        #expect(
            revoke.map { Self.fields($0.body) } == [
                "token": "refresh-1",
                "token_type_hint": "refresh_token",
                "client_id": "client-1",
            ]
        )
    }

    @Test("A client with a secret proves itself in the body or in Basic, as it registered")
    func clientSecret() throws {
        var client = Self.client
        client.clientSecret = "a:b"
        client.authMethod = .clientSecretPost
        let post = try client.refresh("r", tokenEndpoint: "https://a/token", resource: "https://a/mcp")
        #expect(Self.fields(post.body)["client_secret"] == "a:b")
        client.authMethod = .clientSecretBasic
        let basic = try client.refresh("r", tokenEndpoint: "https://a/token", resource: "https://a/mcp")
        #expect(Self.fields(basic.body)["client_id"] == nil)
        #expect(basic.headers["Authorization"] == "Basic " + Data("client-1:a%3Ab".utf8).base64EncodedString())
        #expect(!"\(basic)".contains("Basic"))
    }

    @Test("A token answer reads; invalid_grant means the sign-in is over")
    func tokenAnswers() throws {
        let answer = try MCPOAuthTokenAnswer.parse(
            status: 200,
            body: Data(
                #"{"access_token": "a", "token_type": "bearer", "expires_in": "3600", "refresh_token": "r"}"#.utf8
            )
        )
        #expect(answer == MCPOAuthTokenAnswer(accessToken: "a", refreshToken: "r", expiresIn: 3600))
        #expect(
            try MCPOAuthTokenAnswer.parse(status: 200, body: Data(#"{"access_token": "a", "expires_in": 60}"#.utf8))
                == MCPOAuthTokenAnswer(accessToken: "a", expiresIn: 60)
        )
        #expect(throws: MCPOAuthError.unreadable(status: 200)) {
            try MCPOAuthTokenAnswer.parse(status: 200, body: Data(#"{"access_token": "a", "token_type": "mac"}"#.utf8))
        }
        #expect(throws: MCPOAuthError.unreadable(status: 502)) {
            try MCPOAuthTokenAnswer.parse(status: 502, body: Data("Bad gateway".utf8))
        }
        let expired = MCPOAuthError.answer(status: 400, body: Data(#"{"error": "invalid_grant"}"#.utf8))
        #expect(expired == .refused(MCPOAuthRefusal(code: "invalid_grant")))
        guard case .refused(let refusal) = expired else { return }
        #expect(refusal.meansExpired)
        #expect(!refusal.meansClientUnknown)
        #expect(MCPOAuthRefusal(code: "invalid_client").meansClientUnknown)
    }

    @Test("The callback is this sign-in's only on its path and with its state")
    func callbacks() {
        let state = "abc"
        #expect(MCPOAuthCallback.parse(target: "/callback?code=x%2By&state=abc", state: state) == .code("x+y"))
        #expect(
            MCPOAuthCallback.parse(
                target: "/callback?error=access_denied&error_description=No+thanks&state=abc",
                state: state
            )
                == .refused(MCPOAuthRefusal(code: "access_denied", detail: "No thanks"))
        )
        for target in [
            "/callback?code=x&state=abd",
            "/callback?code=x",
            "/callback?state=abc",
            "/other?code=x&state=abc",
            "/callback/x?code=x&state=abc",
            "/favicon.ico",
            "http://evil/callback?code=x&state=abc",
            "",
        ] {
            #expect(MCPOAuthCallback.parse(target: target, state: state) == nil, "\(target)")
        }
        #expect(MCPOAuthCallback.parse(target: "/callback?code=x&state=", state: "") == nil)
        #expect(!"\(MCPOAuthCallback.code(Self.secret))".contains(Self.secret))
    }

    // MARK: - The record

    @Test("The record is renewed 60 s ahead, and never without an expiry")
    func refreshAhead() {
        let now = Date(timeIntervalSince1970: 1_000)
        let record = Self.record(at: now)
        #expect(!record.needsRefresh(at: now.addingTimeInterval(3_539)))
        #expect(record.needsRefresh(at: now.addingTimeInterval(3_540)))
        #expect(record.needsRefresh(at: now.addingTimeInterval(4_000)))
        #expect(!Self.record(expiresIn: nil, at: now).needsRefresh(at: now.addingTimeInterval(1_000_000)))
        #expect(!record.signedOut().needsRefresh(at: now.addingTimeInterval(4_000)))
        #expect(record.authorization == "Bearer access-1")
        #expect(record.signedOut().authorization == nil)
    }

    @Test("Renewal keeps the sign-in's moment and the refresh token unless rotated")
    func renewal() throws {
        let record = Self.record()
        let later = Date(timeIntervalSince1970: 5_000)
        let kept = record.refreshed(with: MCPOAuthTokenAnswer(accessToken: "access-2", expiresIn: 60), at: later)
        let session = try #require(kept.session)
        #expect(session.accessToken == "access-2")
        #expect(session.refreshToken == "refresh-1")
        #expect(session.expiresAt == Date(timeIntervalSince1970: 5_060))
        #expect(session.signedInAt == Date(timeIntervalSince1970: 1_000))
        let rotated = record.refreshed(
            with: MCPOAuthTokenAnswer(accessToken: "a", refreshToken: "refresh-2"),
            at: later
        )
        #expect(rotated.session?.refreshToken == "refresh-2")
        let signedOut = record.signedOut()
        #expect(signedOut.refreshed(with: MCPOAuthTokenAnswer(accessToken: "a"), at: later) == signedOut)
    }

    @Test("A refused renewal expires the sign-in; a passing failure leaves it")
    func failedRenewal() throws {
        let record = Self.record()
        let expired = record.afterFailedRefresh(.refused(MCPOAuthRefusal(code: "invalid_grant")))
        #expect(expired?.session == nil)
        #expect(expired?.expired == true)
        #expect(expired?.client == record.client)
        #expect(expired?.reusableClient(issuer: Self.issuer) == record.client)
        let forgotten = record.afterFailedRefresh(.refused(MCPOAuthRefusal(code: "invalid_client")))
        #expect(forgotten?.expired == true)
        #expect(forgotten?.reusableClient(issuer: Self.issuer) == nil)
        #expect(record.afterFailedRefresh(.unreadable(status: 503)) == nil)
        #expect(record.afterFailedRefresh(.refused(MCPOAuthRefusal(code: "temporarily_unavailable"))) == nil)
        #expect(record.reusableClient(issuer: "https://other.example.com") == nil)
        #expect(try Self.record().signedOut().refreshRequest() == nil)
    }

    @Test("Status: signed in, expired, signed out, and signed out for another address")
    func status() {
        let record = Self.record()
        #expect(record.status(serverURL: Self.server) == .signedIn(at: Date(timeIntervalSince1970: 1_000)))
        #expect(record.status(serverURL: "https://mcp.atlassian.com/v1/sse") == .signedOut)
        #expect(record.expiring().status(serverURL: Self.server) == .expired)
        #expect(record.signedOut().status(serverURL: Self.server) == .signedOut)
        #expect(record.expiring().signedIn(with: MCPOAuthTokenAnswer(accessToken: "a"), at: Date()).expired == false)
    }

    @Test("A sign-in to a plain-http server out of this machine gives no token")
    func insecureRecord() {
        var record = Self.record()
        record.resource = "http://mcp.corp/mcp"
        #expect(record.status(serverURL: "http://mcp.corp/mcp") == .signedOut)
        record.resource = "http://127.0.0.1:8080/mcp"
        #expect(
            record.status(serverURL: "http://127.0.0.1:8080/mcp") == .signedIn(at: Date(timeIntervalSince1970: 1_000))
        )
    }

    @Test("A writer replaces the record only when its client and sign-in moment are what it read")
    func conditionalWrite() {
        let read = Self.record()
        let renewed = read.refreshed(with: MCPOAuthTokenAnswer(accessToken: "access-2"), at: Date())
        #expect(MCPSignIn.mayReplace(read, readAs: read))
        #expect(MCPSignIn.mayReplace(renewed, readAs: read))
        #expect(!MCPSignIn.mayReplace(nil, readAs: read))
        #expect(!MCPSignIn.mayReplace(read.signedOut(), readAs: read))
        #expect(!MCPSignIn.mayReplace(read.expiring(), readAs: read))
        let again = read.signedIn(with: MCPOAuthTokenAnswer(accessToken: "x"), at: Date(timeIntervalSince1970: 2_000))
        #expect(!MCPSignIn.mayReplace(again, readAs: read))
        var otherClient = read
        otherClient.client.clientId = "client-2"
        #expect(!MCPSignIn.mayReplace(otherClient, readAs: read))
    }

    @Test("The record survives writing and reading, to the millisecond, whatever the encoder does with dates")
    func codable() throws {
        let record = Self.record(at: Date(timeIntervalSince1970: 1_000.123_456))
        #expect(record.session?.signedInAt == Date(timeIntervalSince1970: 1_000.123))
        for encoder in [JSONEncoder(), Self.isoEncoder] {
            let data = try encoder.encode(record)
            let read = try JSONDecoder().decode(MCPSignIn.self, from: data)
            #expect(read == record)
            #expect(read.revision == record.revision)
        }
        let old =
            #"{"client": {"issuer": "i", "clientId": "c", "authMethod": "none", "#
            + #""redirect": {"host": "localhost", "port": 5}}, "resource": "r", "tokenEndpoint": "t"}"#
        let minimal = try JSONDecoder().decode(MCPSignIn.self, from: Data(old.utf8))
        #expect(minimal.session == nil)
        #expect(minimal.expired == false)
        #expect(minimal.client.redirect == MCPOAuthRedirect(host: .localhost, port: 5))
    }

    @Test("A value never appears however the record or its parts are printed")
    func noValues() throws {
        var client = Self.client
        client.clientSecret = Self.secret
        let record = MCPSignIn(client: client, resource: Self.server, scope: nil, server: try Self.atlassian())
            .signedIn(with: MCPOAuthTokenAnswer(accessToken: Self.secret, refreshToken: Self.secret), at: Date())
        let request = try #require(try record.refreshRequest())
        let printed: [Any] = [
            record, try #require(record.session), client, request,
            MCPOAuthTokenAnswer(accessToken: Self.secret),
        ]
        for value in printed {
            var dumped = ""
            dump(value, to: &dumped)
            for text in ["\(value)", String(describing: value), String(reflecting: value), dumped] {
                #expect(!text.contains(Self.secret), "\(type(of: value))")
            }
        }
    }

    private static var isoEncoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        return encoder
    }

    @Test(
        "A key is a name in a header or an Authorization of the config's own, never a name in the address",
        arguments: [
            (MCPHTTPServer(url: "https://mcp.example.com/${ORG}/mcp"), false),
            (MCPHTTPServer(url: "https://mcp.example.com/mcp", headers: ["X-Api-Key": "${API_KEY}"]), true),
            (MCPHTTPServer(url: "https://mcp.example.com/mcp", headers: ["authorization": "Bearer pasted"]), true),
            (MCPHTTPServer(url: "https://mcp.example.com/mcp", headers: ["X-Org": "acme"]), false),
        ]
    )
    func sendsKey(server: MCPHTTPServer, sendsKey: Bool) {
        #expect(server.sendsKey == sendsKey)
    }

    @Test("The record's name is a valid secret name a config cannot use")
    func reservedName() {
        #expect(SecretReference.isValidName(MCPSignIn.secretName))
    }
}
