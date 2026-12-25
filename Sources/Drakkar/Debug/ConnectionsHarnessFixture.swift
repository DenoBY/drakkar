#if DEBUG
import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Settings › Connections for its screenshots: `DRAKKAR_HARNESS_STATE=settings-connections` with the panel of chats
/// open, and `-add`, `-addjson`, `-addbad`, `-addsecret`, `-plain`, `-signin`, `-failed`, `-exited` (a stdio server's
/// test failed with what it printed), `-editfail`, `-jsonbad`, `-changesecret`, `-allow`, `-allowout`, `-addssh`,
/// `-addsshpaste`, `-trust`, `-ssh`, `-sshok` (its test passed), `-sshchanged`, `-lastcall` (its last call failed,
/// with the notice), `-rowmenu`, `-rename`, `-renamedup`, `-delused`, `-empty`; with the folder primrose,
/// `-folder` (its landing waits for Allow), `-folderpane` (its own panel, an MCP server in it too), `-folderenv` (its
/// secret's env name), `-foldermove` (a move refused),
/// `-foldername` (Drakkar's own name typed for a folder), `-folderbound` (primrose bound to the project Primrose, with
/// its notice), `-folderbind` (the question before it) and `-foldermenu` (the bound folder's menu);
/// `-oauth-<stage>`: atlassian, which signs in in the browser, in place of tracker (``ConnectionSignInsHarness``).
///
/// Files stay in the harness's folder, values in memory, launchd untouched, and no server is asked: what a test
/// would find is set directly.
@MainActor
final class ConnectionsHarnessFixture {
    /// The services the harness's store runs on.
    let services: AutomationServices
    /// The connections this Mac's host of the harness reads and changes.
    let book: MacConnectionsBook
    private let state: String
    private let config: ConnectionsConfig
    private let home: URL

    private static let exampleConfig = """
        {
          "mcpServers": {
            "tracker": {
              "url": "https://tracker.example/mcp",
              "headers": { "Authorization": "Bearer ${TRACKER_KEY}" }
            }
          }
        }
        """
    private static let brokenConfig = exampleConfig.replacing("/mcp\",", with: "/mcp\"")
    private static let brokenServer = """
        {
          "url": "https://metrics.example.com/mcp"
          "headers": {}
        }
        """
    private static let pastedKey = """
        -----BEGIN OPENSSH PRIVATE KEY-----
        b3BlbnNzaC1rZXktdjEAAAAAexample…
        -----END OPENSSH PRIVATE KEY-----
        """
    private static let fingerprint = "SHA256:Zk3vT0a9mB7qLw2nYc8RfU1sXe4HpJ6dGi5KoV0tQaM"
    private static let oldFingerprint = "ED25519 SHA256:p9XcQe1LuN6yHs3TgB8vRa0ZmW5oKf2JiD7nYtC4xEg"

    /// Takes everything from the harness's folder and home.
    init(state: String, folder: AppSupportFolder, home: URL, runner: any ProcessRunner) {
        self.state = state
        self.home = home
        let connections = ConnectionServices(
            folder: folder,
            keychain: ThrowawayKeychain(),
            client: MCPClient(),
            processes: runner
        )
        config = connections.config
        book = MacConnectionsBook(services: connections, folder: folder, removesLeftValues: false)
        let agent = AutomationLaunchAgent(
            bundleID: "dev.drakkar.harness",
            launchAgents: home.appending(path: "LaunchAgents", directoryHint: .isDirectory),
            program: "/usr/bin/false",
            control: NoLaunchControl()
        )
        let client = HarnessAutomations.client(
            folder: folder,
            connections: connections,
            trash: FileFlowStore.trash(into: home.appending(path: "Trash", directoryHint: .isDirectory))
        )
        services = AutomationAssembly.services(
            folder: folder,
            thisMac: client,
            home: home,
            connections: connections,
            job: AutomationAssembly.Job(
                agent: agent,
                program: "/usr/bin/false",
                processes: runner,
                ownsJob: false,
                isFromApp: false,
                usesStandardFolder: false
            )
        )
    }

    private var variant: String { state.replacing("settings-connections", with: "").replacing("-", with: "") }
    private var signIn: ConnectionSignInsHarness.Stage? { ConnectionSignInsHarness.stage(of: state) }

    // MARK: - Before the window

    /// Writes the connections of the state with their values, the automations that use them and the keys in `.ssh`.
    func settle(_ store: AppStore, page: ConnectionsPageState) async {
        writeKeys()
        writeImportFile()
        guard variant != "empty" else {
            await store.connections.refresh()
            return
        }
        await seedConnections()
        await seedAutomations(store)
        await store.connections.refresh()
        await store.automations.refresh()
        showStatuses(of: store.connections)
        applyState(to: store.connections, page: page)
        if let signIn { ConnectionSignInsHarness.settle(store, stage: signIn) }
        if variant == "lastcall" {
            store.noticeCenter.post(
                .automation(.callFailed(connection: "prod-logs", reason: "Timed out after 15 s")),
                category: nil,
                in: .settings
            )
            store.noticeCenter.hold(.settings)
        }
        if variant == "folderbound" {
            let change = ConnectionBindingChange(
                target: .folder("primrose"),
                binding: ConnectionBinding(projects: [Self.primroseProject]),
                names: ["Primrose"],
                was: .none,
                stopped: ["Landing deploy", "Weekly report"]
            )
            store.noticeCenter.post(.automation(.bound(change)), category: nil, in: .settings)
            store.noticeCenter.hold(.settings)
        }
    }

    private struct Seed {
        var connection: Connection
        var value: String?
        var status: MCPServerStatus

        init(_ connection: Connection, _ value: String?, _ status: MCPServerStatus) {
            self.connection = connection
            self.value = value
            self.status = status
        }
    }

    private func seeds() -> [Seed] {
        func tools(_ list: (String, String)...) -> MCPServerStatus {
            .connected(tools: list.map { MCPTool(name: $0.0, description: $0.1, inputSchema: [:]) })
        }
        let logs = Connection(
            name: "logs",
            kind: .mcpStdio(MCPStdioServer(command: "npx", args: ["logs-mcp"], env: ["LOGS_TOKEN": "${LOGS_TOKEN}"]))
        )
        let metrics = Connection(
            name: "metrics",
            kind: .mcpHTTP(MCPHTTPServer(url: "https://metrics.example.com/mcp"))
        )
        let browser = Connection(
            name: "browser",
            kind: .mcpStdio(MCPStdioServer(command: "npx", args: ["browser-mcp"]))
        )
        let chats = Connection(
            name: "chats",
            kind: .mcpHTTP(
                MCPHTTPServer(
                    url: "https://chats.example.com/mcp",
                    headers: ["Authorization": "Bearer ${CHATS_TOKEN}"]
                )
            )
        )
        let tracker = Connection(
            name: "tracker",
            kind: .mcpHTTP(
                MCPHTTPServer(
                    url: "https://tracker.example/mcp",
                    headers: ["Authorization": "Bearer ${TRACKER_KEY}"]
                )
            )
        )
        let prodLogs = Connection(
            name: "prod-logs",
            kind: .ssh(SSHServer(host: "example.com", user: "deploy", key: .file("~/.ssh/id_ed25519")))
        )
        let atlassian = Connection(
            name: ConnectionSignInsHarness.connection,
            kind: .mcpHTTP(MCPHTTPServer(url: ConnectionSignInsHarness.url))
        )
        let signsIn = signIn != nil
        let seeds: [Seed?] = [
            Seed(logs, "example", tools(("search", "search log lines"))),
            Seed(metrics, nil, tools(("query", "read charts and numbers"))),
            Seed(browser, nil, tools(("open", "open a web page"))),
            signsIn ? Seed(atlassian, nil, .needsSignIn) : nil,
            Seed(chats, "example", tools(("read", "read messages"), ("post", "send a message"))),
            signsIn ? nil : Seed(tracker, "example", .needsSignIn),
            Seed(prodLogs, nil, tools(("exec", "Run a command on this server"))),
            Seed(Connection(name: "TELEGRAM_TOKEN", kind: .secret), "example", tools()),
        ]
        return seeds.compactMap(\.self)
    }

    private func seedConnections() async {
        let left: Set<String> =
            switch variant {
            case "addjson", "addbad": ["tracker"]
            case "addssh", "addsshpaste": ["prod-logs"]
            default: []
            }
        let only: Set<String>? = variant == "import" ? ["logs", "prod-logs"] : nil
        for seed in seeds() where !left.contains(seed.connection.name) && only?.contains(seed.connection.name) != false
        {
            var connection = seed.connection
            if variant == "signin", connection.name == "chats" {
                connection.kind = .mcpHTTP(MCPHTTPServer(url: "https://chats.example.com/mcp"))
            }
            if variant == "editfail", connection.name == "metrics" {
                connection.kind = .mcpHTTP(MCPHTTPServer(url: "https://metrics.example.invalid/mcp"))
            }
            _ = try? await config.saveFromForm(connection, replacing: nil)
            guard let value = seed.value else { continue }
            for secret in connection.secretNames {
                try? await config.secrets.set(value, for: secret, in: connection.name)
            }
        }
        await proposeChange()
        if isFolderState { await seedFolder() }
    }

    private var isFolderState: Bool {
        variant.hasPrefix("folder")
    }

    /// The folder primrose, its own prod beside the one outside folders, its secret, and its landing an agent added.
    private func seedFolder() async {
        let key = SSHServer.Key.file("~/.ssh/id_ed25519")
        _ = try? await config.addFolder("primrose")
        for (name, host) in [("primrose.prod", "10.0.4.12"), ("prod", "prod.drakkar.dev")] {
            let connection = Connection(name: name, kind: .ssh(SSHServer(host: host, user: "deploy", key: key)))
            _ = try? await config.saveFromForm(connection, replacing: nil)
        }
        _ = try? await config.saveFromForm(Connection(name: "primrose.API_KEY", kind: .secret), replacing: nil)
        try? await config.secrets.set("example", for: "API_KEY", in: "primrose.API_KEY")
        let landing = SSHServer(host: "landing.primrose.example", user: "deploy", key: key)
        _ = try? await config.ask(Connection(name: "primrose.landing", kind: .ssh(landing)), by: Self.agent)
        if variant == "folderpane" {
            let docs = MCPHTTPServer(url: "https://docs.example.com/mcp")
            _ = try? await config.saveFromForm(Connection(name: "primrose.docs", kind: .mcpHTTP(docs)), replacing: nil)
        }
        if ["folderbound", "foldermenu"].contains(variant) {
            try? await config.bind(folder: "primrose", to: ConnectionBinding(projects: [Self.primroseProject]))
        }
    }

    private static let primroseProject = "/Users/dev/Projects/Primrose"

    private static var agent: AgentChangeAuthor {
        AgentChangeAuthor(agent: .claude, place: "drakkar · main", savedAt: .now)
    }

    private func proposeChange() async {
        let change: Connection? =
            switch variant {
            case "allow":
                Connection(
                    name: "logs",
                    kind: .mcpStdio(
                        MCPStdioServer(
                            command: "npx",
                            args: ["logs-mcp@2", "--follow"],
                            env: ["LOGS_TOKEN": "${LOGS_TOKEN}"]
                        )
                    )
                )
            case "allowout":
                Connection(
                    name: "chats",
                    kind: .mcpHTTP(
                        MCPHTTPServer(
                            url: "https://chats-proxy.example.net/mcp",
                            headers: ["Authorization": "Bearer ${CHATS_TOKEN}"]
                        )
                    )
                )
            default: nil
            }
        if let change { _ = try? await config.ask(change, by: Self.agent) }
    }

    private func seedAutomations(_ store: AppStore) async {
        let automations = [
            Automation(id: UUID(), name: "Morning logs", tools: ["logs.search", "metrics.query"]),
            Automation(id: UUID(), name: "Weekly prices", tools: ["browser.open"]),
            Automation(id: UUID(), name: "Chat requests", tools: ["chats.read"]),
            Automation(id: UUID(), name: "Weekly news", tools: ["browser.open", "secret(TELEGRAM_TOKEN)"]),
        ]
        let signInAutomations =
            signIn == nil
            ? []
            : [Automation(id: UUID(), name: ConnectionSignInsHarness.user, tools: ["atlassian.getJiraIssue"])]
        let folderAutomations =
            isFolderState
            ? [
                Automation(id: UUID(), name: "Landing deploy", tools: ["secret(primrose.API_KEY)"]),
                Automation(id: UUID(), name: "Weekly report", tools: ["secret(primrose.API_KEY)", "prod.exec"]),
            ] : []
        await store.automations.refresh()
        for automation in automations + folderAutomations + signInAutomations {
            _ = try? await store.automations.create(automation)
        }
    }

    private func showStatuses(of store: ConnectionsStore) {
        // What tracker listed before its key went wrong stays in its panel.
        store.listings.show(
            .connected(tools: [MCPTool(name: "create", description: "create a ticket", inputSchema: [:])]),
            of: "tracker"
        )
        for seed in seeds() where store.entry(named: seed.connection.name) != nil {
            store.listings.show(seed.status, of: seed.connection.name)
        }
        if variant == "signin" {
            store.listings.show(.needsSignIn, of: "chats")
            store.testing.show(
                .failed(ConnectionFailure(.needsSignIn, detail: "The server asks you to sign in.")),
                of: "chats"
            )
        }
        if variant == "failed" {
            store.testing.show(.failed(.keyNotAccepted), of: "tracker")
        }
        if variant == "editfail" {
            store.testing.show(
                .failed(ConnectionFailure(.notMCP, detail: "The server answered with HTTP 404.")),
                of: "metrics"
            )
        }
        if variant == "exited" {
            let failure = ConnectionFailure(
                .exited(code: 1),
                detail: "The server exited with code 1 before it answered.",
                fix: "Install the server, or check \"command\" in the config.",
                output: """
                    Error: LOGS_TOKEN is not set
                        at main (file:///…/logs-mcp/dist/index.js:14:11)
                    npm error code 1
                    """
            )
            store.testing.show(.failed(failure), of: "logs")
        }
    }

    private static let selections = [
        "failed": "tracker", "changesecret": "tracker", "editfail": "metrics", "jsonbad": "metrics",
        "plain": "TELEGRAM_TOKEN", "ssh": "prod-logs", "sshok": "prod-logs", "sshchanged": "prod-logs",
        "lastcall": "prod-logs", "allow": "logs", "exited": "logs",
        "delused": "browser", "folder": "primrose.landing", "folderenv": "primrose.API_KEY", "foldermove": "prod",
        "foldername": "prod", "folderbound": "primrose.prod", "folderbind": "primrose.prod",
        "foldermenu": "primrose.prod",
    ]

    private func applyState(to store: ConnectionsStore, page: ConnectionsPageState) {
        page.select(signIn == nil ? Self.selections[variant] ?? "chats" : ConnectionSignInsHarness.connection)
        let key = SSHHostKey(line: "example.com ssh-ed25519 AAAAexample", fingerprint: Self.fingerprint)
        let server = SSHServer(host: "example.com", user: "deploy", key: .file("~/.ssh/id_ed25519"))
        switch variant {
        case "foldermove":
            page.changeProblems["prod"] = "Couldn’t move: primrose already has prod. Rename one of them first."
        case "foldername":
            page.folderNaming = ConnectionFolderNaming(name: "drakkar", problem: "drakkar is Drakkar’s own name")
        case "rename":
            page.renameRequest = "chats"
        case "renamedup":
            page.renameRequest = "chats"
            page.renameProblem = ConnectionRenameProblem(
                connection: "chats",
                typed: "logs",
                text: ConnectionsPage.renamedTaken + "logs"
            )
        case "jsonbad":
            page.keep(
                draft: Self.brokenServer,
                of: "metrics",
                problem: ConnectionConfigError(
                    message: "Not valid JSON: Expected ',' or '}' after object value at line 3, column 3.",
                    fix: "Nothing is added until it parses."
                )
            )
        case "trust":
            store.testing.show(.running, of: "prod-logs")
            page.select("prod-logs")
            store.testing.show(SSHHostQuestion(server: server, key: key), of: "prod-logs")
        case "sshok":
            store.testing.show(.passed(.connected(seconds: 0.4)), of: "prod-logs")
        case "sshchanged":
            store.testing.show(.failed(.keyChanged), of: "prod-logs")
            store.testing.show(SSHHostQuestion(server: server, key: key, was: Self.oldFingerprint), of: "prod-logs")
        case "lastcall":
            let failure = ConnectionFailure.timedOut(SSHConnectionRunner.place(of: server), seconds: 15)
            let at = Date(timeIntervalSinceNow: -300)
            let record = ConnectionCallRecord(at: at, failure: failure, failingSince: at, caller: "claude in Drakkar")
            store.callLog.show(record, of: "prod-logs")
        default:
            break
        }
    }

    // MARK: - After the window

    /// Opens what the state shows over the page, once the window can show it.
    func present(on model: SettingsModel) {
        switch variant {
        case "rowmenu": model.openConnectionMenu(of: "chats")
        case "foldermenu": model.openConnectionFolderMenu(of: "primrose")
        case "folderpane": model.connectionsPage.selectFolder("primrose")

        default: model.connectionsPage.dialog = Self.dialogs[variant]
        }
    }

    private static let dialogs: [String: ConnectionsDialog] = [
        "add": .add(ConnectionAddDraft()),
        "addjson": .add(ConnectionAddDraft(text: exampleConfig)),
        "addbad": .add(ConnectionAddDraft(text: brokenConfig)),
        "addsecret": .add(ConnectionAddDraft(mode: .secret, name: "DEPLOY_TOKEN", value: "example-value")),
        "addssh": .add(ConnectionAddDraft(mode: .ssh, name: "prod-logs", host: "example.com", user: "deploy")),
        "addsshpaste": .add(
            ConnectionAddDraft(
                mode: .ssh,
                name: "prod-logs",
                host: "example.com",
                user: "deploy",
                key: .pasted,
                keyText: pastedKey
            )
        ),
        "changesecret": .secret(connection: "tracker", name: "TRACKER_KEY", isSet: false),
        "delused": .delete(connection: "browser", used: ["Weekly prices", "Weekly news"]),
        "folderbind": .bind(
            ConnectionBindQuestion(
                target: .folder("primrose"),
                binding: ConnectionBinding(projects: [primroseProject]),
                names: ["Primrose"],
                count: 3,
                users: [
                    ConnectionBindQuestion.User(name: "Landing deploy", project: "Drakkar"),
                    ConnectionBindQuestion.User(name: "Weekly report", project: "No project"),
                ]
            )
        ),
    ]

    // MARK: - Files

    private func writeKeys() {
        let folder = home.appending(path: ".ssh", directoryHint: .isDirectory)
        let keys: [(String, String)] = [
            ("id_ed25519", "none"),
            ("id_rsa", "none"),
            ("work_ed25519", "aes256-ctr"),
            ("clients/acme/prod-logs-deploy_ed25519", "none"),
        ]
        for (path, cipher) in keys {
            let file = folder.appending(path: path, directoryHint: .notDirectory)
            try? FileManager.default.createDirectory(
                at: file.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let body = Data("openssh-key-v1\0\0\0\0\u{4}\(cipher)".utf8).base64EncodedString()
            let text = "-----BEGIN OPENSSH PRIVATE KEY-----\n\(body)\n-----END OPENSSH PRIVATE KEY-----\n"
            FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: Data(text.utf8))
        }
    }

    private func writeImportFile() {
        let file = home.appending(path: ".claude.json", directoryHint: .notDirectory)
        let text = """
            {
              "mcpServers": {
                "logs": { "command": "npx", "args": ["logs-mcp"], "env": { "LOGS_TOKEN": "example" } },
                "metrics": { "url": "https://metrics.example.com/mcp" },
                "browser": { "command": "npx", "args": ["browser-mcp"] },
                "chats": { "url": "https://chats.example.com/mcp", "headers": { "Authorization": "Bearer example" } }
              }
            }
            """
        FileManager.default.createFile(atPath: file.path(percentEncoded: false), contents: Data(text.utf8))
    }
}

/// launchd for a harness: nothing is loaded, nothing is asked.
private struct NoLaunchControl: LaunchControl {
    func bootstrap(plist: URL) async -> Int32 { 0 }
    func bootout(label: String) async -> Int32 { 0 }
    func kickstart(label: String) async -> Int32 { 0 }
    func status(label: String) async -> LaunchJobStatus { .notLoaded }
}
#endif
