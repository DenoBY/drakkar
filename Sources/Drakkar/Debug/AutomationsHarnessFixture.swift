#if DEBUG
import DrakkarCore
import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarState
import DrakkarUI
import Foundation

/// Sample automations for Settings › Automations, written as an agent or the form would, in the harness's own
/// folder: Morning logs, Weekly prices, Chat requests with a run under way, Weekly news.
///
/// Nothing reaches launchd, the Keychain or a background program: their services here do nothing.
enum AutomationsHarnessFixture {
    static let morningLogs = id("A0000000-0000-4000-8000-000000000001")
    static let weeklyPrices = id("A0000000-0000-4000-8000-000000000002")
    static let chatRequests = id("A0000000-0000-4000-8000-000000000003")
    static let weeklyNews = id("A0000000-0000-4000-8000-000000000004")
    private static let taskRun = id("B0000000-0000-4000-8000-000000000001")

    private static func id(_ text: String) -> UUID {
        UUID(uuidString: text) ?? UUID()
    }

    /// The services of the harness, with a launchd that says the job is turned off in Login Items when asked.
    static func services(
        folder: AppSupportFolder,
        trash: URL,
        turnedOff: Bool
    ) -> AutomationServices {
        let agent = AutomationLaunchAgent(
            bundleID: "dev.drakkar.harness",
            launchAgents: folder.url.appending(path: "LaunchAgents", directoryHint: .isDirectory),
            program: "/usr/bin/false",
            control: NoLaunchControl()
        )
        let client = HarnessAutomations.client(folder: folder, trash: FileFlowStore.trash(into: trash))
        let connections = ConnectionsConfig(folder: folder, keychain: NoKeychain())
        let mcp = MCPClient(clientVersion: "0.1.0")
        let processes = NoProcesses()
        return AutomationServices(
            folder: folder,
            host: HostAutomations(client: client),
            inbox: HostInbox(client: client),
            connections: connections,
            background: AutomationBackgroundControl(
                agent: agent,
                ownsJob: false,
                processes: NoProcesses(),
                program: "/usr/bin/false"
            ),
            launchAgent: agent,
            // Only so that the job is asked for at all: its launchd here is the one above.
            isFromApp: turnedOff,
            usesStandardFolder: turnedOff,
            client: mcp,
            agentChanges: AgentChangeLog(folder: folder),
            toldChanges: AutomationChangeLog(folder: folder),
            callJournal: ConnectionCallJournal(folder: folder),
            knownHosts: SSHKnownHosts(folder: folder, processes: processes),
            sshRunner: SSHConnectionRunner(folder: folder, connections: connections, processes: processes),
            sessionFolder: AutomationSessionFolder(folder: folder),
            home: folder.url,
            gateway: MacConnectionGateway(folder: folder, config: connections, client: mcp, processes: processes),
            signIns: connections.signIns,
            renameQueue: SignInRenameQueue(folder: folder)
        )
    }

    /// The projects automations name, as folders in the harness's own.
    static func projects(in folder: AppSupportFolder) -> [Project] {
        ["billing", "admin-panel", "shop"].map {
            Project(root: folder.url.appending(path: "Projects/\($0)", directoryHint: .isDirectory))
        }
    }

    private static func path(of project: String, in folder: AppSupportFolder) -> String {
        folder.url.appending(path: "Projects/\(project)").path(percentEncoded: false)
    }

    // MARK: - Files

    /// Writes what `state` shows; called before the store starts, so it reads all of it at once.
    static func write(state: String, services: AutomationServices) async throws {
        let folder = services.folder
        for project in projects(in: folder) {
            try FileManager.default.createDirectory(at: project.root, withIntermediateDirectories: true)
        }
        if state == "settings-automations-open" { try AutomationModeStore(folder: folder.url).write(.whileOpen) }
        if state == "settings-automations-off" { try AutomationModeStore(folder: folder.url).write(.off) }
        guard state != "settings-automations-empty" else { return }
        if state != "settings-automations-no-connections" { try await writeConnections(services, state: state) }
        let store = services.store
        try await add(morning(state, folder: folder), files: morningFiles, store: store)
        try await add(prices(folder: folder), files: priceFiles, store: store)
        try await add(chats(state), files: chatFiles, store: store)
        try await add(news(state), files: newsFiles, store: store)
        try writeRuns(state, folder: folder)
        if ["settings-automations-waiting", "settings-automations-waiting-file", "settings-automations-allowed"]
            .contains(state)
        {
            try changeFromOutside(services, addingTool: true)
        }
        if state == "settings-automations-waiting-outside" { try changeFromOutside(services, addingTool: false) }
    }

    private static func add(
        _ automation: Automation,
        files: [SampleFile],
        store: any AutomationStore
    ) async throws {
        // Created without its scripts, which only exist once the edit writes them.
        var bare = automation
        bare.runFirst = nil
        bare.runAfter = nil
        let entry = try await store.create(bare, prompt: files.first?.text ?? "")
        let rest = files.dropFirst()
        let edits = rest.filter { !$0.path.hasPrefix(AutomationsPage.dataPrefix) }.map { file in
            AutomationFolderEdit.write(path: file.path, data: Data(file.text.utf8), executable: file.isExecutable)
        }
        let edited = try await store.edit(entry.slug, shown: entry.hash, edits: edits + [.settings(automation)])
        for file in rest where file.path.hasPrefix(AutomationsPage.dataPrefix) {
            try await store.writeData(Data(file.text.utf8), path: file.path, in: edited.slug)
        }
        try await store.setEnabled(true, for: automation.id)
    }

    private static func morning(_ state: String, folder: AppSupportFolder) -> Automation {
        var tools = state == "settings-automations-no-connections" ? [] : ["logs.search", "metrics.query"]
        if state == "settings-automations-tools-start" { tools.append(AutomationsStore.startTaskTool) }
        // Without a sandbox only an automation that runs commands is held: the strip shows over one.
        if state == "settings-automations-tools" || state == "settings-automations-where-nosandbox" {
            tools += ["bash(git log)", "bash(git show)"]
        }
        if state == "settings-automations-tools-bound" { tools.append("primrose.landing.exec") }
        // A secret deleted from Connections, or renamed outside Drakkar.
        if ["settings-automations-missing", "settings-automations-tools-missing"].contains(state) {
            tools.append(AutomationToolName.secret("SELF_ZABBIX_TOKEN").name)
        }
        return Automation(
            id: morningLogs,
            name: "Morning logs",
            projectPath: path(of: "billing", in: folder),
            schedule: AutomationTime(hour: 8, minute: 0).map(AutomationSchedule.daily) ?? .manual,
            model: "sonnet",
            tools: tools
        )
    }

    private static func prices(folder: AppSupportFolder) -> Automation {
        Automation(
            id: weeklyPrices,
            name: "Weekly prices",
            projectPath: path(of: "shop", in: folder),
            schedule: AutomationTime(hour: 9, minute: 0).map(AutomationSchedule.mondays) ?? .manual,
            model: "sonnet",
            tools: ["browser.open"]
        )
    }

    private static func chats(_ state: String) -> Automation {
        var tools = ["chats.read"]
        if state == "settings-automations-warn" { tools.append("prod-logs.exec") }
        return Automation(
            id: chatRequests,
            name: "Chat requests",
            schedule: .everyTenMinutes,
            runFirst: "scripts/new-messages.sh",
            model: "haiku",
            tools: tools
        )
    }

    private static func news(_ state: String) -> Automation {
        var tools = ["browser.open", "secret(TELEGRAM_TOKEN)"]
        if state == "settings-automations-tools-start-no-project" { tools.append(AutomationsStore.startTaskTool) }
        return Automation(
            id: weeklyNews,
            name: "Weekly news",
            schedule: AutomationTime(hour: 8, minute: 30).map(AutomationSchedule.mondays) ?? .manual,
            runAfter: "scripts/send-telegram.sh",
            showInInbox: .always,
            model: "haiku",
            tools: tools
        )
    }

    private static func skill(_ name: String, loads: String, about: String, body: String) -> String {
        "---\nname: \(name)\ndescription: \(loads)\nabout: \(about)\n---\n\n\(body)\n"
    }

    /// The prompt first, then each file.
    private static let morningFiles: [SampleFile] = [
        SampleFile(
            "PROMPT.md",
            "Use the read-logs skill to go through last night's logs and metrics for billing.\n"
                + "Then use write-report to report new errors with a plan to fix them.\n"
                + "If nothing is new, end the run without a report.\n",
            false
        ),
        SampleFile(
            "skills/read-logs/SKILL.md",
            skill(
                "read-logs",
                loads: "Reading logs or metrics, or looking for new errors",
                about: "Reads the night's logs and groups the errors",
                body: "Errors today: !`logs-cli errors --since 24h --count`\n"
                    + "Count errors with scripts/count-errors.sh.\n"
                    + "Parse lines with scripts/parse-logs.py, using the filters.\n"
                    + "The log format is in references/log-format.md."
            ),
            false
        ),
        SampleFile(
            "skills/read-logs/scripts/count-errors.sh",
            "#!/bin/sh\n# Prints a line for each error kind since yesterday.\nlogs-cli errors --since 24h --group-by kind\n",
            true
        ),
        SampleFile(
            "skills/read-logs/scripts/parse-logs.py",
            "import sys\n\ndef errors(lines):\n    return [l for l in lines if \" ERROR \" in l]\n\n"
                + "print(\"\\n\".join(errors(sys.stdin)))\n",
            true
        ),
        SampleFile(
            "skills/read-logs/scripts/filters/billing.json",
            "{\n  \"services\": [\"invoices\", \"payments\"],\n  \"level\": \"error\"\n}\n",
            false
        ),
        SampleFile("skills/read-logs/scripts/filters/noise.txt", "health-check\ncache miss\n", false),
        SampleFile(
            "skills/read-logs/references/log-format.md",
            "# Log format\n\nEach line: time, level, service, message.\n",
            false
        ),
        SampleFile(
            "skills/write-report/SKILL.md",
            skill(
                "write-report",
                loads: "Writing the report for the Inbox",
                about: "Writes the Inbox report",
                body: "Follow template.md. One plan point for each thing to fix."
            ),
            false
        ),
        SampleFile("skills/write-report/template.md", "# {{ title }}\n\n{{ summary }}\n\n## Plan\n", false),
    ]

    private static let priceFiles: [SampleFile] = [
        SampleFile(
            "PROMPT.md",
            "Use the compare-prices skill on the pages in pages.txt.\nReport where our prices are higher.\n",
            false
        ),
        SampleFile("pages.txt", "https://example.com/prices\nhttps://example.org/plans\n", false),
        SampleFile(
            "skills/compare-prices/SKILL.md",
            skill(
                "compare-prices",
                loads: "Comparing prices on the listed pages",
                about: "Compares prices",
                body: "Compare plan by plan, per month."
            ),
            false
        ),
    ]

    private static let chatFiles: [SampleFile] = [
        SampleFile(
            "PROMPT.md",
            "Use the sort-requests skill on the new messages.\nWrite each work request down as a draft task for its "
                + "project.\nIf the request or its project is unclear, ask me.\n",
            false
        ),
        SampleFile(
            "scripts/new-messages.sh",
            "#!/bin/sh\n# Prints new messages. Prints nothing when there are none.\n"
                + "# Drakkar gives it the previous run's time as $LAST_RUN.\n"
                + "chat-cli new --since \"$LAST_RUN\" --skip-ids data/seen.txt --add-ids data/seen.txt\n",
            true
        ),
        SampleFile("data/seen.txt", "msg-8841\nmsg-8842\nmsg-8847\n", false),
        SampleFile(
            "skills/sort-requests/SKILL.md",
            skill(
                "sort-requests",
                loads: "Sorting new chat messages",
                about: "Sorts requests by project",
                body: "projects.md says which channel belongs to which project."
            ),
            false
        ),
        SampleFile("skills/sort-requests/projects.md", "#billing-dev: billing\n#admin: admin-panel\n", false),
    ]

    private static let newsFiles: [SampleFile] = [
        SampleFile(
            "PROMPT.md",
            "Use the pick-top skill on the subreddits in sources.txt.\n"
                + "Give the top 5 news items of the week, each with a link and one line.\n",
            false
        ),
        SampleFile("sources.txt", "r/programming\nr/webdev\n", false),
        SampleFile(
            "scripts/send-telegram.sh",
            "#!/bin/sh\n# $1 is the result file. The chat is fixed here, the agent cannot change it.\n"
                + "curl -s \"https://api.telegram.org/bot$TELEGRAM_TOKEN/sendMessage\" \\\n"
                + "  -d chat_id=123456 --data-urlencode text@\"$1\"\n",
            true
        ),
        SampleFile(
            "skills/pick-top/SKILL.md",
            skill(
                "pick-top",
                loads: "Choosing posts for the digest",
                about: "Picks the week's posts",
                body: "Rank by comments, not by votes.\nSkip posts about hiring."
            ),
            false
        ),
    ]

    // MARK: - Connections

    /// A stdio MCP server in `sh`: it answers the handshake and lists the tools it gets as its argument.
    static let serverScript = #"""
        #!/bin/sh
        reply() { printf '{"jsonrpc":"2.0","id":%s,"result":%s}\n' "$id" "$1"; }
        while IFS= read -r line; do
          id=$(printf '%s' "$line" | sed -n 's/.*"id":\([0-9]*\).*/\1/p')
          case "$line" in
            *initialized*) ;;
            *initialize*) reply '{"protocolVersion":"2025-06-18","capabilities":{"tools":{}},"serverInfo":{"name":"fake","version":"1"}}' ;;
            *tools*list*) reply "$1" ;;
          esac
        done

        """#

    /// The server of ``serverScript`` at `path` listing `list`, each tool by its name and what it does.
    static func server(script path: String, tools list: [(String, String)]) -> MCPStdioServer {
        let items = list.map { #"{"name":"\#($0.0)","description":"\#($0.1)","inputSchema":{"type":"object"}}"# }
        return MCPStdioServer(command: "/bin/sh", args: [path, #"{"tools":[\#(items.joined(separator: ","))]}"#])
    }

    private static func writeConnections(_ services: AutomationServices, state: String) async throws {
        let script = services.folder.url.appending(path: "fake-server.sh")
        try serverScript.write(to: script, atomically: true, encoding: .utf8)
        let path = script.path(percentEncoded: false)
        let servers: [(String, [(String, String)])] = [
            ("browser", [("open", "Open a page and read it")]),
            ("chats", [("read", "Read new messages"), ("send", "Send a message")]),
            ("logs", [("search", "Search log lines"), ("tail", "Follow the logs")]),
            ("metrics", [("query", "Query a metric")]),
        ]
        for (name, list) in servers {
            _ = try await services.connections.saveFromForm(
                Connection(name: name, kind: .mcpStdio(server(script: path, tools: list))),
                replacing: nil
            )
        }
        _ = try await services.connections.saveFromForm(
            Connection(
                name: "prod-logs",
                kind: .ssh(SSHServer(host: "logs.example.com", user: "deploy", key: .file("~/.ssh/id_ed25519")))
            ),
            replacing: nil
        )
        _ = try await services.connections.saveFromForm(
            Connection(name: "TELEGRAM_TOKEN", kind: .secret),
            replacing: nil
        )
        guard ["settings-automations-tools-folders", "settings-automations-tools-bound"].contains(state) else {
            return
        }
        try await services.connections.addFolder("primrose")
        for (name, host) in [
            ("primrose.landing", "landing.primrose.example"), ("primrose.prod", "10.0.4.12"),
            ("prod", "prod.drakkar.dev"),
        ] {
            _ = try await services.connections.saveFromForm(
                Connection(
                    name: name,
                    kind: .ssh(SSHServer(host: host, user: "deploy", key: .file("~/.ssh/id_ed25519")))
                ),
                replacing: nil
            )
        }
        if state == "settings-automations-tools-bound" {
            try await services.connections.bind(
                folder: "primrose",
                to: ConnectionBinding(projects: [Self.path(of: "Primrose", in: services.folder)])
            )
        }
    }

    // MARK: - Runs

    private static func writeRuns(_ state: String, folder: AppSupportFolder) throws {
        let runs = AutomationRunStore(folder: folder.url)
        let now = Date()
        func ago(_ hours: Double) -> Date { now.addingTimeInterval(-hours * 3600) }
        func record(
            _ automation: UUID,
            _ status: AutomationRun.Status,
            hoursAgo: Double,
            seconds: Double,
            tokens: Int?,
            summary: String? = nil,
            reason: String? = nil,
            id: UUID = UUID(),
            result: String? = nil
        ) throws {
            let run = AutomationRun(
                id: id,
                automationID: automation,
                status: status,
                startedAt: ago(hoursAgo),
                finishedAt: status == .running ? nil : ago(hoursAgo).addingTimeInterval(seconds),
                tokens: tokens.map { AutomationTokens(input: $0 / 2, output: $0 - $0 / 2) },
                reason: reason,
                summary: summary
            )
            try runs.write(run)
            if let result {
                try result.write(to: runs.resultFile(of: run), atomically: true, encoding: .utf8)
            }
            if status == .running {
                try liveOutput.write(to: runs.outputFile(of: run), atomically: true, encoding: .utf8)
            }
        }
        let report =
            "## 3 errors in the night logs\nThree new errors overnight.\n1. Fix the 500 on /invoices/export\n"
            + "2. Retry the payment webhook after a 429\n3. Silence the health-check warning"
        let tasks = state == "settings-automations-runs-tasks"
        try record(
            morningLogs,
            .done,
            hoursAgo: 3,
            seconds: 192,
            tokens: 18_400,
            summary: "report in Inbox",
            id: tasks ? taskRun : UUID(),
            result: report
        )
        try record(morningLogs, .done, hoursAgo: 27, seconds: 160, tokens: 12_600, summary: "report in Inbox")
        try record(morningLogs, .nothingToDo, hoursAgo: 51, seconds: 65, tokens: 6200, summary: "nothing new")
        try record(morningLogs, .skipped, hoursAgo: 75, seconds: 0, tokens: nil, summary: "missed, past 12 hours")
        try record(morningLogs, .failed, hoursAgo: 99, seconds: 3600, tokens: 44_100, reason: "no result after 1 hour")
        try record(weeklyPrices, .failed, hoursAgo: 30, seconds: 3600, tokens: 41_200, reason: "no result after 1 hour")
        try record(chatRequests, .running, hoursAgo: 80.0 / 3600, seconds: 0, tokens: nil, summary: "agent working")
        try record(
            chatRequests,
            .nothingToDo,
            hoursAgo: 0.2,
            seconds: 1,
            tokens: 0,
            summary: "printed nothing, no agent"
        )
        try record(
            chatRequests,
            .nothingToDo,
            hoursAgo: 0.4,
            seconds: 1,
            tokens: 0,
            summary: "printed nothing, no agent"
        )
        try record(chatRequests, .done, hoursAgo: 1, seconds: 38, tokens: 1900, summary: "question in Inbox")
        try record(
            weeklyNews,
            .done,
            hoursAgo: 28,
            seconds: 70,
            tokens: 5200,
            summary: state == "settings-automations-run-open" ? "stays here, Never" : "digest in Inbox",
            result: "## Top of the week\n1. [Swift 6.2 is out](https://example.com) A faster build.\n"
                + "2. [A new way to test](https://example.org) Fewer mocks."
        )
        if tasks { try writeTasks(folder: folder) }
    }

    private static let liveOutput = """
        2 new messages
        {"type":"system","subtype":"init","session_id":"00000000-0000-4000-8000-000000000001"}
        {"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"Skill","input":{"skill":"sort-requests"}}]}}
        {"type":"assistant","message":{"role":"assistant","content":[{"type":"tool_use","name":"mcp__chats__read","input":{}}]}}
        {"type":"assistant","message":{"role":"assistant","content":[{"type":"text","text":"Client X asks for a VAT field on the invoice form.\\nIt could be billing or admin-panel."}]}}

        """

    private static func writeTasks(folder: AppSupportFolder) throws {
        let inbox = InboxFolder(folder: folder.url)
        let tasks: [(String, InboxStartedTask.Status)] = [
            ("Fix the 500 on /invoices/export", .working),
            ("Retry the payment webhook after a 429", .needsYou),
            ("Silence the health-check warning", .done),
            ("Add an index to the invoices table", .queued),
        ]
        for (title, status) in tasks {
            try inbox.write(
                InboxItem(
                    id: UUID(),
                    automationID: morningLogs,
                    automationName: "Morning logs",
                    createdAt: Date(),
                    title: title,
                    kind: .started(InboxStartedTask(title: title, status: status)),
                    taskRequest: InboxTaskRequest(title: title, prompt: title, runID: taskRun)
                )
            )
        }
    }

    // MARK: - Changes from outside

    private static func changeFromOutside(_ services: AutomationServices, addingTool: Bool) throws {
        let folder = services.folder.url.appending(path: "automations/morning-logs", directoryHint: .isDirectory)
        let settings = folder.appending(path: Automation.fileName)
        var automation = try Automation.parse(try Data(contentsOf: settings))
        if addingTool {
            automation.tools.append("prod-logs.exec")
            let script = folder.appending(path: "skills/read-logs/scripts/check-host.sh")
            try "#!/bin/sh\n# Checks the host when an error repeats.\nssh prod-logs uptime\n"
                .write(to: script, atomically: true, encoding: .utf8)
        } else {
            automation.runFirst = "skills/read-logs/scripts/count-errors.sh"
        }
        try automation.encoded().write(to: settings)
    }

    // MARK: - The page

    private static let morning = "morning-logs"
    private static let prices = "weekly-prices"
    private static let chats = "chat-requests"
    private static let news = "weekly-news"

    /// What a state shows of the page, for those that take no more than selecting.
    private static let pages: [String: @MainActor (AutomationsPageState) -> Void] = [
        "settings-automations-skill": {
            $0.expanded.insert(AutomationsPageState.skillKey(morning, "read-logs"))
            $0.select(skill: "read-logs", in: morning)
        },
        "settings-automations-skill-file": openParseLogs,
        "settings-automations-file-menu": openParseLogs,
        "settings-automations-data": {
            $0.expanded.insert(chats)
            $0.open(file: "data/seen.txt", in: chats)
        },
        "settings-automations-run-first": {
            $0.expanded.insert(chats)
            $0.open(file: "scripts/new-messages.sh", in: chats)
        },
        "settings-automations-run-after": {
            $0.expanded.insert(news)
            $0.open(file: "scripts/send-telegram.sh", in: news)
        },
        "settings-automations-folder": { $0.select(slug: prices) },
        "settings-automations-rename": { $0.focusesName = true },
        "settings-automations-new-file": { $0.startNaming(in: morning, skill: nil) },
        "settings-automations-new-file-error": {
            $0.naming = AutomationFileNaming(
                slug: morning,
                skill: nil,
                path: nil,
                name: AutomationsPage.promptFile,
                problem: "the automation already has \(AutomationsPage.promptFile)"
            )
        },
        "settings-automations-skill-menu": {
            $0.expanded.insert(AutomationsPageState.skillKey(morning, "read-logs"))
        },
        "settings-automations-tools": { $0.section = .tools },
        "settings-automations-tools-folders": { $0.section = .tools },
        "settings-automations-tools-bound": { $0.section = .tools },
        "settings-automations-tools-missing": { $0.section = .tools },
        "settings-automations-tools-start": { $0.section = .tools },
        "settings-automations-no-connections": { $0.section = .tools },
        "settings-automations-warn": {
            $0.select(slug: chats)
            $0.section = .tools
        },
        "settings-automations-tools-start-no-project": {
            $0.select(slug: news)
            $0.section = .tools
        },
        "settings-automations-runs": {
            $0.select(slug: chats)
            $0.section = .runs
        },
        "settings-automations-runs-tasks": { $0.section = .runs },
        "settings-automations-run-open": {
            $0.select(slug: news)
            $0.section = .runs
        },
        "settings-automations-waiting-file": {
            $0.expanded.insert(AutomationsPageState.skillKey(morning, "read-logs"))
            $0.open(file: "scripts/check-host.sh", ofSkill: "read-logs", in: morning)
        },
        "settings-automations-notice": { $0.select(slug: prices) },
    ]

    private static func openParseLogs(_ page: AutomationsPageState) {
        page.expanded.insert(AutomationsPageState.skillKey(morning, "read-logs"))
        page.open(file: "scripts/parse-logs.py", ofSkill: "read-logs", in: morning)
    }

    /// The right-click menus of the states that show one.
    private static let menus = [
        "settings-automations-file-menu": "Menu for scripts/parse-logs.py",
        "settings-automations-auto-menu": "Menu for Morning logs",
        "settings-automations-skill-menu": "Menu for read-logs",
    ]

    /// Puts the page in the state named; `menu` opens a row's right-click menu once the page shows it.
    static func show(
        state: String,
        store: AppStore,
        page: AutomationsPageState,
        menu: @escaping (String) -> Void
    ) async {
        page.select(slug: morning)
        page.expanded.insert(morning)
        pages[state]?(page)
        if let label = menus[state] { menu(label) }
        await act(state: state, store: store, page: page)
    }

    /// What a state does beyond selecting.
    private static func act(state: String, store: AppStore, page: AutomationsPageState) async {
        switch state {
        case "settings-automations-new":
            if let entry = try? await store.automations.create(
                Automation(id: UUID(), name: "Untitled", model: "sonnet"),
                prompt: "What should the agent do on each run?"
            ) {
                // As the page's own New does: the entry comes from the host's news, and a name focused before it
                // came finds no row to take it.
                for _ in 0..<100 where store.automations.entry(slug: entry.slug) == nil {
                    try? await Task.sleep(for: .milliseconds(20))
                }
                page.expanded.insert(entry.slug)
                page.select(slug: entry.slug)
                page.focusesName = true
            }
        case "settings-automations-run-open":
            page.openRun = await store.automations.runs(of: weeklyNews).first?.id
        case "settings-automations-allowed":
            if let request = store.automations.entry(slug: morning)?.allowRequest {
                try? await store.automations.allow(morning, shown: request.hash)
            }
            store.noticeCenter.post(
                .message(NoticeMessage(.done, title: "Morning logs allowed", detail: "Next run: tomorrow at 08:00.")),
                category: nil,
                in: .settings
            )
            store.noticeCenter.hold(.settings)
        case "settings-automations-notice":
            store.noticeCenter.post(
                .automation(.changed(automation: morningLogs, name: "Morning logs")),
                category: nil,
                in: .settings
            )
            store.noticeCenter.hold(.settings)
        default:
            break
        }
    }
}

/// A file of a sample automation.
private struct SampleFile {
    var path: String
    var text: String
    var isExecutable: Bool

    init(_ path: String, _ text: String, _ isExecutable: Bool) {
        self.path = path
        self.text = text
        self.isExecutable = isExecutable
    }
}

private struct NoLaunchControl: LaunchControl {
    func bootstrap(plist: URL) async -> Int32 { 5 }
    func bootout(label: String) async -> Int32 { 0 }
    func kickstart(label: String) async -> Int32 { 1 }
    func status(label: String) async -> LaunchJobStatus { .notLoaded }
}

/// Starts nothing: the harness has no background program.
private struct NoProcesses: ProcessRunner {
    func run(_ request: ProcessRequest) async throws -> ProcessResult { ProcessResult(status: 0) }
    func stream(_ request: ProcessRequest) -> AsyncThrowingStream<ProcessEvent, any Error> {
        AsyncThrowingStream { $0.finish() }
    }
}

/// Holds nothing: the harness never reaches the real Keychain.
private struct NoKeychain: KeychainStore {
    func value(of account: String) async throws(KeychainError) -> String? { nil }
    func contains(_ account: String) async throws(KeychainError) -> Bool { false }
    func store(_ value: String, for account: String) async throws(KeychainError) {}
    func remove(_ account: String) async throws(KeychainError) {}
    func accounts() async throws(KeychainError) -> [String] { [] }
}
#endif
