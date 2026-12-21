import DrakkarModel
import Foundation
import Testing

@Suite("Connections")
struct ConnectionTests {
    private static let secretValue = "s3cr3t-v4lu3"
    private static let fold: @Sendable (String) -> String = { $0.lowercased() }

    private static func reason(_ text: String) -> ConnectionConfigError? {
        do {
            _ = try Connection.parseMCPServers(text, folding: Self.fold)
            return nil
        } catch {
            return error
        }
    }

    // MARK: - mcpServers

    @Test("A README block gives one connection per server, by kind")
    func parseBlock() throws {
        let connections = try Connection.parseMCPServers(
            #"""
            {"mcpServers": {
              "Tracker API": {"url": "https://tracker.example/mcp", "headers": {"Authorization": "Bearer ${TRACKER_KEY}"}},
              "logs": {"command": "npx", "args": ["logs-mcp", "--verbose"], "env": {"LOGS_TOKEN": "${LOGS_TOKEN}"}}
            }}
            """#,
            folding: Self.fold
        )
        #expect(Set(connections.map(\.name)) == ["tracker-api", "logs"])
        let tracker = try #require(connections.first { $0.name == "tracker-api" })
        #expect(
            tracker.kind
                == .mcpHTTP(
                    MCPHTTPServer(
                        url: "https://tracker.example/mcp",
                        headers: ["Authorization": "Bearer ${TRACKER_KEY}"]
                    )
                )
        )
        #expect(tracker.secretNames == ["TRACKER_KEY"])
        let logs = try #require(connections.first { $0.name == "logs" })
        #expect(
            logs.kind
                == .mcpStdio(
                    MCPStdioServer(
                        command: "npx",
                        args: ["logs-mcp", "--verbose"],
                        env: ["LOGS_TOKEN": "${LOGS_TOKEN}"]
                    )
                )
        )
    }

    @Test("Settings of other clients in a README are left out")
    func otherClientKeys() throws {
        let connections = try Connection.parseMCPServers(
            #"{"mcpServers": {"a": {"type": "stdio", "command": "x", "disabled": false, "autoApprove": []}}, "other": 1}"#,
            folding: Self.fold
        )
        #expect(connections == [Connection(name: "a", kind: .mcpStdio(MCPStdioServer(command: "x")))])
    }

    @Test("Names that come to the same slug stay apart")
    func sameSlug() throws {
        let connections = try Connection.parseMCPServers(
            #"{"mcpServers": {"My Server": {"command": "a"}, "my-server": {"command": "b"}}}"#,
            folding: Self.fold
        )
        #expect(Set(connections.map(\.name)).count == 2)
    }

    @Test(
        "An invalid block gives a reason and a way to fix it",
        arguments: [
            ("{", "Not valid JSON"),
            ("", "Not valid JSON"),
            ("[]", "No servers here"),
            ("{}", "No servers here"),
            (#"{"mcpServers": {}}"#, "No servers here"),
            (#"{"mcpServers": []}"#, "No servers here"),
            (#"{"mcpServers": {"a": {}}}"#, "a has no \"command\" or \"url\""),
            (#"{"mcpServers": {"a": 1}}"#, "a has no \"command\" or \"url\""),
            (#"{"mcpServers": {"a": {"command": "x", "url": "https://y"}}}"#, "both"),
            (#"{"mcpServers": {"a": {"command": 5}}}"#, "\"command\""),
            (#"{"mcpServers": {"a": {"command": ""}}}"#, "\"command\""),
            (#"{"mcpServers": {"a": {"command": "x", "args": "y"}}}"#, "\"args\""),
            (#"{"mcpServers": {"a": {"command": "x", "args": [3000]}}}"#, "\"args\""),
            (#"{"mcpServers": {"a": {"command": "x", "env": {"K": 1}}}}"#, "\"env\""),
            (#"{"mcpServers": {"a": {"url": 5}}}"#, "\"url\""),
            (#"{"mcpServers": {"a": {"url": "ftp://x"}}}"#, "\"url\""),
            (#"{"mcpServers": {"a": {"url": "not a url"}}}"#, "\"url\""),
            (#"{"mcpServers": {"a": {"url": "https://x", "headers": []}}}"#, "\"headers\""),
            (#"{"mcpServers": {"a": {"url": "https://x", "type": "sse"}}}"#, "type"),
            (#"{"mcpServers": {"a": {"url": "https://x", "headers": {"A": "${DRAKKAR_SIGN_IN}"}}}}"#, "sign-in"),
            (#"{"mcpServers": {"a": {"command": "x", "env": {"A": "${DRAKKAR_SIGN_IN}"}}}}"#, "sign-in"),
            (#"{"mcpServers": {"a": {"command": "x", "args": ["${SSH_PRIVATE_KEY}"]}}}"#, "SSH key under"),
            (#"{"mcpServers": {"a": {"url": "https://x", "headers": {"A": "${SSH_KEY_PASSPHRASE}"}}}}"#, "passphrase"),
        ]
    )
    func invalid(text: String, word: String) throws {
        let error = try #require(Self.reason(text))
        #expect(error.message.contains(word), "\(error.message)")
        #expect(!error.fix.isEmpty)
    }

    @Test("A reason never quotes a value from the text")
    func reasonsKeepValues() throws {
        for text in [
            #"{"mcpServers": {"a": {"url": "ftp://\#(Self.secretValue)@x"}}}"#,
            #"{"mcpServers": {"a": {"url": "https://x", "type": "\#(Self.secretValue)"}}}"#,
            #"{"mcpServers": {"a": {"command": "x", "env": {"K": 1, "L": "\#(Self.secretValue)"}}}}"#,
            #"{"mcpServers": {"a": {"url": "https://x", "headers": {"Authorization": "\#(Self.secretValue)" "#,
        ] {
            let error = try #require(Self.reason(text))
            #expect(!error.description.contains(Self.secretValue), "\(error)")
        }
    }

    @Test("A server's own JSON reads and writes back, as its panel edits it")
    func panelJSON() throws {
        let text = #"{"url": "https://x/mcp", "headers": {"A": "${B}"}}"#
        let connection = try Connection.parseMCPServer(name: "x", text)
        #expect(connection.name == "x")
        #expect(connection.secretNames == ["B"])
        let written = try #require(connection.mcpServerJSON)
        #expect(
            written == """
                {
                  "url": "https://x/mcp",
                  "headers": {
                    "A": "${B}"
                  }
                }
                """
        )
        #expect(try Connection.parseMCPServer(name: "x", written) == connection)
        #expect(throws: ConnectionConfigError.self) {
            try Connection.parseMCPServer(name: "x", "{")
        }
        #expect(Connection(name: "S", kind: .secret).mcpServerJSON == nil)
    }

    @Test("An address with a reference in it is still an address")
    func urlWithReference() throws {
        let connection = try Connection.parseMCPServer(name: "x", #"{"url": "https://${HOST}/mcp?key=${KEY}"}"#)
        #expect(connection.secretNames == ["HOST", "KEY"])
    }

    // MARK: - ${NAME}

    @Test(
        "References read by name, each once, in order",
        arguments: [
            ("Bearer ${TOKEN}", ["TOKEN"]),
            ("${A}${B}-${A}", ["A", "B"]),
            ("${a_1} ${_x}", ["a_1", "_x"]),
            ("no references", []),
            ("", []),
            ("$NAME", []),
            ("${}", []),
            ("${1BAD}", []),
            ("${BAD-NAME}", []),
            ("${NAME:-default}", []),
            ("${UNCLOSED", []),
            ("${${INNER}}", ["INNER"]),
            ("${имя}", []),
        ]
    )
    func references(text: String, names: [String]) {
        #expect(SecretReference.names(in: text) == names)
    }

    @Test("Substitution goes through once, and an unknown name stays")
    func substitution() {
        #expect(SecretReference.substituting(in: "Bearer ${A}!", values: ["A": "x"]) == "Bearer x!")
        #expect(SecretReference.substituting(in: "${A} ${B}", values: ["A": "x"]) == "x ${B}")
        #expect(SecretReference.substituting(in: "${A}", values: ["A": "${B}", "B": "y"]) == "${B}")
        #expect(SecretReference.substituting(in: "${ not } $x", values: [:]) == "${ not } $x")
    }

    @Test("All the places a secret can be referred to count")
    func secretNames() {
        let stdio = Connection(
            name: "a",
            kind: .mcpStdio(
                MCPStdioServer(
                    command: "${CMD}",
                    args: ["--key=${ARG}", "${CMD}"],
                    env: ["Z": "${Z_VAL}", "B": "${B_VAL}", "${NOT_A_KEY}": "plain"]
                )
            )
        )
        #expect(stdio.secretNames == ["CMD", "ARG", "B_VAL", "Z_VAL"])
        let http = Connection(
            name: "b",
            kind: .mcpHTTP(MCPHTTPServer(url: "https://x/${U}", headers: ["H": "a ${H1}", "I": "${U}"]))
        )
        #expect(http.secretNames == ["U", "H1"])
        #expect(Connection(name: "TOKEN", kind: .secret).secretNames == ["TOKEN"])
        #expect(Connection(name: "s", kind: .ssh(SSHServer(host: "h", user: "u", key: .stored))).secretNames.isEmpty)
    }

    @Test("Resolving fills in every value, and names the first one missing")
    func resolving() throws {
        let connection = Connection(
            name: "a",
            kind: .mcpHTTP(MCPHTTPServer(url: "https://x/${U}", headers: ["H": "Bearer ${T}"]))
        )
        let resolved = try connection.resolving(secrets: ["U": "u1", "T": "t1", "OTHER": "o"])
        #expect(resolved.kind == .mcpHTTP(MCPHTTPServer(url: "https://x/u1", headers: ["H": "Bearer t1"])))
        do {
            _ = try connection.resolving(secrets: ["U": Self.secretValue])
            Issue.record("A secret without a value must give a reason")
        } catch {
            #expect(error.message == "T has no value yet.")
            #expect(!error.description.contains(Self.secretValue))
        }
        let stdio = Connection(
            name: "b",
            kind: .mcpStdio(MCPStdioServer(command: "${C}", args: ["${A}"], env: ["E": "${V}"]))
        )
        let filled = try stdio.resolving(secrets: ["C": "c", "A": "a", "V": "v"])
        #expect(filled.kind == .mcpStdio(MCPStdioServer(command: "c", args: ["a"], env: ["E": "v"])))
    }

    // MARK: - Secrets stay out of descriptions

    private static var leaky: [Connection] {
        [
            Connection(
                name: "stdio",
                kind: .mcpStdio(
                    MCPStdioServer(
                        command: "run-\(secretValue)",
                        args: ["--key=\(secretValue)"],
                        env: ["TOKEN": secretValue]
                    )
                )
            ),
            Connection(
                name: "http",
                kind: .mcpHTTP(
                    MCPHTTPServer(
                        url: "https://u:\(secretValue)@x/?key=\(secretValue)",
                        headers: ["Authorization": "Bearer \(secretValue)"]
                    )
                )
            ),
            Connection(
                name: "ssh",
                kind: .ssh(SSHServer(host: "\(secretValue).example", user: secretValue, key: .file(secretValue)))
            ),
        ]
    }

    @Test("A value never appears however a connection is printed")
    func noValueInDescription() throws {
        for connection in Self.leaky {
            var dumped = ""
            dump(connection, to: &dumped)
            var kindDumped = ""
            dump(connection.kind, to: &kindDumped)
            let printed = [
                connection.description,
                "\(connection)",
                String(describing: connection),
                String(reflecting: connection),
                "\([connection])",
                "\(Optional(connection) as Any)",
                "\(connection.kind)",
                String(reflecting: connection.kind),
                dumped,
                kindDumped,
                "\(Mirror(reflecting: connection).children.map(\.value))",
            ]
            for text in printed {
                #expect(!text.contains(Self.secretValue), "\(text)")
            }
            #expect(connection.description.contains(connection.name))
        }
    }

    @Test("A server's own type prints no value either")
    func noValueInParts() {
        let stdio = MCPStdioServer(command: "c", args: [Self.secretValue], env: ["T": Self.secretValue])
        let http = MCPHTTPServer(url: "https://\(Self.secretValue)", headers: ["T": Self.secretValue])
        let ssh = SSHServer(host: Self.secretValue, user: Self.secretValue, key: .file(Self.secretValue))
        var dumped = ""
        dump(stdio, to: &dumped)
        dump(http, to: &dumped)
        dump(ssh, to: &dumped)
        for text in ["\(stdio)", "\(http)", "\(ssh)", String(reflecting: stdio), String(reflecting: http), dumped] {
            #expect(!text.contains(Self.secretValue), "\(text)")
        }
    }

    // MARK: - SSH and secrets

    @Test("SSH takes a port and a key, and refuses what would read as an option")
    func ssh() throws {
        let key = SSHServer.Key.file("~/.ssh/id")
        let connection = try Connection.ssh(
            name: "Prod Logs",
            host: "example.com",
            user: "deploy",
            key: key,
            folding: Self.fold
        )
        #expect(connection.name == "prod-logs")
        #expect(connection.kind == .ssh(SSHServer(host: "example.com", port: 22, user: "deploy", key: key)))
        let refused = [
            SSHServer(host: "-oProxyCommand=x", user: "u", key: .stored),
            SSHServer(host: "", user: "u", key: .stored),
            SSHServer(host: "a b", user: "u", key: .stored),
            SSHServer(host: "h", port: 0, user: "u", key: .stored),
            SSHServer(host: "h", port: 70000, user: "u", key: .stored),
            SSHServer(host: "h", user: "-x", key: .stored),
            SSHServer(host: "h", user: "", key: .stored),
            SSHServer(host: "h", user: "u", key: .file("-i")),
            SSHServer(host: "h", user: "u", key: .file("")),
        ]
        for server in refused {
            #expect(throws: ConnectionConfigError.self) {
                try SSHServer.checked(
                    host: server.host,
                    port: server.port,
                    user: server.user,
                    key: server.key,
                    machineKeys: [:]
                )
            }
        }
    }

    @Test("A plain secret's name must be an env name")
    func plainSecret() throws {
        #expect(try Connection.secret(name: "TELEGRAM_TOKEN").kind == .secret)
        for name in ["", "1A", "A-B", "A B"] {
            #expect(throws: ConnectionConfigError.self) { try Connection.secret(name: name) }
        }
    }

    // MARK: - connections.json

    @Test("Every kind survives writing and reading")
    func roundTrip() throws {
        let connections = [
            Connection(
                name: "logs",
                kind: .mcpStdio(MCPStdioServer(command: "npx", args: ["a"], env: ["T": "${T}"]))
            ),
            Connection(name: "metrics", kind: .mcpHTTP(MCPHTTPServer(url: "https://x", headers: ["A": "${B}"]))),
            Connection(name: "prod", kind: .ssh(SSHServer(host: "h", port: 2222, user: "u", key: .file("~/.ssh/id")))),
            Connection(name: "pasted", kind: .ssh(SSHServer(host: "h", user: "u", key: .stored))),
            Connection(name: "TOKEN", kind: .secret),
        ]
        let data = try JSONEncoder().encode(connections)
        #expect(try JSONDecoder().decode([Connection].self, from: data) == connections)
    }

    @Test("A file's server naming an SSH secret reads, and names it as Drakkar's own")
    func fileNamingSSHSecret() throws {
        let json = #"[{"name": "a", "kind": "mcp", "server": {"command": "x", "args": ["${SSH_KEY_PASSPHRASE}"]}}]"#
        let connections = try JSONDecoder().decode([Connection].self, from: Data(json.utf8))
        #expect(connections.map(\.namedOwnSecret) == [SSHServer.passphraseSecretName])
    }

    @Test("A wrong entry of the file is a decoding error, not a crash")
    func wrongEntry() {
        for json in [
            #"[{"name": "a"}]"#,
            #"[{"name": "a", "kind": "ftp"}]"#,
            #"[{"name": "a", "kind": "mcp", "server": {}}]"#,
            #"[{"name": "a", "kind": "ssh", "host": "-x", "user": "u"}]"#,
            #"[{"name": "1", "kind": "secret"}]"#,
            #"[{"name": "a", "kind": "mcp", "server": {"url": "https://x/${DRAKKAR_SIGN_IN}"}}]"#,
        ] {
            #expect(throws: DecodingError.self, "\(json)") {
                try JSONDecoder().decode([Connection].self, from: Data(json.utf8))
            }
        }
    }
}
