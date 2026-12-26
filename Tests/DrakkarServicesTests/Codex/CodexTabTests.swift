import Darwin
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

/// The tab script with `Scripts/fake-codex.sh` in place of Codex: its processes, sockets and settings are real.
@Suite("A Codex tab", .serialized)
struct CodexTabTests {
    @Test("The tab's own source names the session, its question, the answer and the interrupted turn")
    func tells() async throws {
        let tab = try await CodexTabStand()
        let run = try tab.start()
        let session = try #require(await run.session)

        run.type("run git push")
        #expect(await run.prints("Context: Rule"))
        #expect(await run.prints("Allow git push? (y)"))
        #expect(await eventually { run.news.contains { $0.asks == "git push" } })
        run.type("y")
        #expect(await run.prints("Ran git push."))
        #expect(await eventually { run.news.contains { $0.presence?.status == .busy } })
        #expect(await eventually { tab.hooks.all.contains { $0.contains(#""Stop""#) } })

        run.type("work")
        #expect(await run.prints("Working."))
        let ended = run.news.count
        run.type("\u{1B}")
        #expect(await run.prints("Interrupted."))
        #expect(await eventually { run.news.dropFirst(ended).contains { $0.presence?.status == .idle } })
        #expect(run.news.allSatisfy { $0.presence.map { $0.sessionID == session && $0.pid > 0 } ?? true })

        run.type("child ls")
        #expect(await run.prints("Allow ls? (y)"))
        run.type("y")
        #expect(await run.prints("Child ran ls."))
        #expect(!run.output.contains("Answered by a client"))

        run.type("/exit")
        #expect(await run.ends() == 0)
        #expect(await run.leavesNothing())
    }

    @Test("Codex trusts Drakkar's hooks by the hashes it tells, and refuses what they refuse")
    func trust() async throws {
        let tab = try await CodexTabStand(refusingEdits: "That file is another workspace's.")
        let first = try tab.start()
        _ = try #require(await first.session)
        first.type("patch /elsewhere/a.txt /elsewhere/b.txt")
        #expect(await first.prints("Edit refused: That file is another workspace's."))
        #expect(!first.news.contains { $0.event?.status == .error })
        first.type("/exit")
        _ = await first.ends()
    }

    @Test("Neither a killed window nor a killed tab leaves a process or a socket", arguments: ["window", "tab"])
    func killed(what: String) async throws {
        let tab = try await CodexTabStand()
        let run = try tab.start()
        _ = try #require(await run.session)
        let window = try #require(await run.windowProcess)
        kill(what == "tab" ? run.processID : window, SIGKILL)
        _ = await run.ends()
        #expect(await run.leavesNothing())
    }

    @Test("A server that died ends the tab with its reason, and a new start resumes the session")
    func crashed() async throws {
        let tab = try await CodexTabStand()
        let run = try tab.start()
        let session = try #require(await run.session)
        run.type("crash")
        #expect(await run.ends() == 1)
        #expect(run.output.contains("The Codex server of this tab stopped."))
        #expect(!run.output.contains("Terminated"))
        #expect(await run.leavesNothing())

        let again = try tab.start(.resume(sessionID: session))
        #expect(await again.session == session)
        again.type("hello")
        #expect(await again.prints("Fake codex: hello"))
        again.type("/exit")
        _ = await again.ends()
    }

    @Test("A text of Drakkar starts a turn of the session, and is not taken once the tab is gone")
    func courier() async throws {
        let tab = try await CodexTabStand()
        let run = try tab.start()
        let session = try #require(await run.session)
        run.type("work")
        #expect(await run.prints("Working."))
        let courier = try #require(tab.courier(to: session))
        #expect(await courier("--report: ws-1 is done"))
        run.type("done")
        #expect(await run.prints("Fake codex: --report: ws-1 is done"))
        #expect(tab.prompts.all == [.user, .wake])
        let notes = try #require(tab.courier(to: session, isFromUser: true))
        #expect(await notes("Two notes"))
        #expect(await run.prints("Fake codex: Two notes"))
        #expect(tab.prompts.all == [.user, .wake, .user])
        run.type("/exit")
        _ = await run.ends()
        #expect(await courier("late") == false)
    }

    @Test("The server gets the skills and the proxy, keeps the user's sandbox, and its settings hold no secret")
    func settings() async throws {
        let tab = try await CodexTabStand(proxy: ["HTTPS_PROXY": "http://me:pw@proxy.example:8080"])
        let skills = try tab.folder.folder("flow/skills")
        let run = try tab.start(flows: [skills.deletingLastPathComponent()])
        _ = try #require(await run.session)

        run.type("args \(tab.folder.url.path(percentEncoded: false))args")
        #expect(await run.prints("Arguments written."))
        let words = try String(contentsOf: tab.folder.url.appending(path: "args"), encoding: .utf8)
        #expect(!words.contains("t0k") && !words.contains("pw@"))
        #expect(!words.contains("sandbox_mode"))
        #expect(words.contains("features.default_mode_request_user_input=true"))
        run.type("env DRAKKAR_PLANS")
        #expect(await run.prints("DRAKKAR_PLANS="))
        let plans = try #require(run.output.split(separator: "DRAKKAR_PLANS=").last?.split(separator: "\n").first)
        #expect(words.contains(#"sandbox_workspace_write.writable_roots=["\#(plans)"]"#))
        #expect(plans.contains("/codex/plans/") && FileManager.default.fileExists(atPath: String(plans)))

        run.type("env HTTPS_PROXY")
        #expect(await run.prints("HTTPS_PROXY=http://me:pw@proxy.example:8080"))
        run.type("skills")
        #expect(await run.prints(skills.path(percentEncoded: false).trimmingCharacters(in: ["/"])))
        run.type("/exit")
        _ = await run.ends()
    }

    @Test("The hooks and subagents of the flow run beside Drakkar's, from the flow's own folder")
    func flow() async throws {
        let tab = try await CodexTabStand()
        let gate = Self.hook(
            "gate",
            ["PreToolUse": Self.command(#""$DRAKKAR_FLOW/hooks/gate/check.sh""#)],
            script: "#!/bin/sh\necho \"Not now, from ${DRAKKAR_FLOW##*/}.\" >&2\nexit 2\n"
        )
        let folder = try tab.build([gate, Self.subagent("reviewer", "developer_instructions = \"Review.\"")])
        let run = try tab.start(flows: [folder])
        _ = try #require(await run.session)
        run.type("patch a.txt")
        #expect(await run.prints("Edit refused: Not now, from flow."))
        #expect(await eventually { tab.hooks.all.contains { $0.contains(#""Stop""#) } })
        #expect(await eventually { run.cautions == [nil] })
        #expect(run.refusals == [[]])
        run.type("args \(tab.folder.url.path(percentEncoded: false))args")
        #expect(await run.prints("Arguments written."))
        let words = try String(contentsOf: tab.folder.url.appending(path: "args"), encoding: .utf8)
        #expect(words.contains("agents.reviewer={config_file="))
        run.type("/exit")
        _ = await run.ends()
    }

    @Test(
        "A hook Codex does not know leaves the tab without the flow's hooks, with Drakkar's, and its words",
        arguments: [
            (#""Notification": [{"hooks": [{"type": "command", "command": "true"}]}]"#, "`hooks.Notification`"),
            (
                #""Stop": [{"hooks": [{"type": "command", "command": "true", "brandNew": 1}]}]"#,
                "`hooks.Stop.hooks.brandNew`"
            ),
            (#""Stop": [{"hooks": [{"type": "dance"}]}]"#, "unknown variant `dance`"),
            (#""Stop": {"hooks": []}"#, "expected a sequence"),
        ]
    )
    func refusedFlow(events: String, words: String) async throws {
        let tab = try await CodexTabStand()
        let good = Self.hook("gate", ["PreToolUse": Self.command("exit 2")])
        let bad = FlowLine(FlowPlace(agent: .codex, kind: .hook, name: "new"), text: "{\"hooks\": {\(events)}}")
        let role = Self.subagent("reviewer", "brand_new = 1")
        let run = try tab.start(flows: [try tab.build([good, bad, role])])
        _ = try #require(await run.session)
        run.type("patch a.txt")
        #expect(await run.prints("Edit allowed."))
        #expect(await eventually { tab.hooks.all.contains { $0.contains(#""Stop""#) } })
        let refusals = try #require(run.refusals.first)
        #expect(refusals.map(\.line) == ["codex/hooks/new", "codex/agents/reviewer.toml"])
        #expect(refusals.first?.answer.contains(words) == true)
        #expect(refusals.last?.answer.hasSuffix("unknown field `brand_new`") == true)
        #expect(await eventually { run.cautions == [refusals.first.map { .flowRefused($0.answer) }] })
        run.type("/exit")
        _ = await run.ends()
        #expect(await run.leavesNothing())
    }

    @Test("A subagent its server does not start with is left out alone; an event without hooks harms none")
    func refusedSubagent() async throws {
        let tab = try await CodexTabStand()
        let gate = Self.hook("gate", ["PreToolUse": Self.command("echo no >&2; exit 2"), "Stop": "[]"])
        let quiet = Self.hook("quiet", ["Stop": Self.command("true"), "PreCompact": "[]"])
        let loud = Self.hook("loud", ["PreCompact": Self.command("true")])
        let roles = ["enabled", "reviewer"].map { Self.subagent($0, "") }
        let run = try tab.start(flows: [try tab.build([gate, quiet, loud] + roles)])
        _ = try #require(await run.session)
        run.type("patch a.txt")
        #expect(await run.prints("Edit refused: no"))
        #expect(run.refusals.first?.map(\.line) == ["codex/agents/enabled.toml"])
        #expect(await eventually { run.cautions == [nil] })
        run.type("args \(tab.folder.url.path(percentEncoded: false))args")
        #expect(await run.prints("Arguments written."))
        let words = try String(contentsOf: tab.folder.url.appending(path: "args"), encoding: .utf8)
        #expect(words.contains("agents.reviewer=") && !words.contains("agents.enabled="))
        let left = try FileManager.default.contentsOfDirectory(atPath: tab.folder.url.appending(path: "codex").path)
        #expect(!left.contains { $0.hasPrefix("ask.") })
        run.type("/exit")
        _ = await run.ends()
    }

    private static func command(_ command: String) -> String {
        #"[{"hooks": [{"type": "command", "command": \#(JSONText.quoted(command))}]}]"#
    }

    private static func hook(_ name: String, _ events: [String: String], script: String? = nil) -> FlowLine {
        let events = events.map { "\"\($0.key)\": \($0.value)" }.joined(separator: ",")
        return FlowLine(
            FlowPlace(agent: .codex, kind: .hook, name: name),
            text: "{\"hooks\": {\(events)}}",
            files: script.map { [FlowLineFile(path: "check.sh", data: Data($0.utf8), executable: true)] } ?? []
        )
    }

    private static func subagent(_ name: String, _ text: String) -> FlowLine {
        FlowLine(FlowPlace(agent: .codex, kind: .subagent, name: name), text: "name = \"\(name)\"\n\(text)\n")
    }
}

private final class CodexTabStand: Sendable {
    let folder: TempFolder
    let hooks = Collected<String>()
    let prompts = Collected<PromptAuthor>()
    private let server: LocalHookServer
    private let launcher: any AgentLauncher
    private let host: CodexHostAdapter
    let pane: String
    let sockets: CodexSockets

    init(proxy: [String: String] = [:], refusingEdits reason: String? = nil) async throws {
        let pane = UUID().uuidString
        self.pane = pane
        folder = try TempFolder()
        // The path of a socket has to be short, so the sockets of the tests are where the app's are.
        let sockets = CodexSockets(temporary: FileManager.default.temporaryDirectory, support: folder.url)
        self.sockets = sockets
        host = CodexHostAdapter(
            folders: CodexFolders(root: folder.url),
            sockets: sockets,
            dialer: TestDialer(),
            processes: SystemProcessRunner(),
            program: { nil }
        )
        let reader = Mutex(host.newHookReader())
        let receiver = RecordingHookReceiver { [hooks, prompts] body, agentID in
            guard let hook = try? CodexHookReader.parse(hook: [UInt8](body), agentID: agentID) else { return nil }
            hooks.add(body.lossyUTF8)
            let event = reader.withLock { $0.event(from: hook, at: Date()) }
            if case .promptSubmitted(let author, _, _) = event?.kind { prompts.add(author) }
            return (event, hook.reply)
        }
        if let reason {
            receiver.editAnswers.withLock { $0[pane] = Data(CodexHookReader.editRefusal(reason)) }
        }
        receiver.contextAnswers.withLock { $0[pane] = Data(CodexHookReader.contextOutput("Rule", at: .sessionStart)) }
        server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let files = try CodexAgentSupport.write(
            for: endpoint.address,
            in: folder.url,
            sockets: sockets,
            proxy: proxy
        )
        launcher = CodexLauncher(endpoint: endpoint, files: files)
    }

    func courier(to session: String, isFromUser: Bool = false) -> AgentCourier? {
        host.courier(to: AgentRecipient(seat: AgentSeat(pane: pane, session: session), isFromUser: isFromUser))
    }

    /// The folder a flow of `lines` is built into; its path has a space, as the data folder's does.
    func build(_ lines: [FlowLine]) throws -> URL {
        let built = folder.url.appending(path: "my data/flow", directoryHint: .isDirectory)
        for (path, file) in CodexFlowDialect().files(of: Flow(slug: "f", name: "F", lines: lines), log: nil) {
            let target = built.appending(path: path)
            try FileManager.default.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try file.data.write(to: target)
            if file.executable {
                try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: target.path)
            }
        }
        return built
    }

    func start(
        _ start: AgentStart = .new(),
        flows: [URL] = []
    ) throws -> CodexTabRun {
        let program = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../Scripts/fake-codex.sh").standardizedFileURL
        let launch = try launcher.launch(
            start,
            program: program,
            agentID: pane,
            in: AgentLaunchPlace(directory: folder.url, flowFolders: flows)
        )
        let address = try #require(launch.liveSourceAddress)
        let source = try #require(host.liveSource(at: address, ofPane: pane))
        return try CodexTabRun(
            launch,
            socket: address,
            window: sockets.path(of: .window, ofPane: pane),
            source: source
        )
    }
}

private final class CodexTabRun: Sendable {
    private let process = Process()
    private let input = Pipe()
    private let printed = Collected<String>()
    private let told = Collected<AgentLiveNews>()
    private let following: Task<Void, Never>
    private let socket: String
    private let window: String

    init(
        _ launch: AgentLaunch,
        socket: String,
        window: String,
        source: AsyncStream<AgentLiveNews>
    ) throws {
        self.socket = socket
        self.window = window
        let output = Pipe()
        process.executableURL = launch.executable
        process.arguments = launch.arguments
        process.currentDirectoryURL = launch.workingDirectory
        // A failed test prints what the tab printed: never the developer's own proxy with its password.
        process.environment = ProcessInfo.processInfo.environment
            .filter { !$0.key.uppercased().hasSuffix("_PROXY") }
            .merging(launch.environment) { _, own in own }
        process.standardInput = input
        process.standardOutput = output
        process.standardError = output
        following = Task { [told] in for await news in source { told.add(news) } }
        output.fileHandleForReading.readabilityHandler = { [printed] handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            printed.add(data.lossyUTF8)
        }
        try process.run()
    }

    deinit { following.cancel() }

    var output: String { printed.all.joined() }
    var news: [AgentLiveNews] { told.all }
    var cautions: [AgentCaution?] {
        news.compactMap { if case .notice(.caution(_, let caution)) = $0 { .some(caution) } else { nil } }
    }
    var refusals: [[FlowRefusal]] {
        news.compactMap { if case .notice(.flowRefusals(_, let refusals)) = $0 { refusals } else { nil } }
    }
    var processID: Int32 { process.processIdentifier }

    var session: String? {
        get async { await eventuallyRead { self.news.compactMap { $0.event?.sessionID }.first } }
    }

    var windowProcess: Int32? {
        get async {
            await eventuallyRead {
                (try? String(contentsOfFile: self.window, encoding: .utf8))
                    .flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
            }
        }
    }

    func type(_ line: String) { input.fileHandleForWriting.write(Data((line + "\n").utf8)) }

    func prints(_ text: String) async -> Bool {
        if await eventually({ self.output.contains(text) }) { return true }
        Issue.record("The tab printed: \(output)")
        return false
    }

    func ends() async -> Int32? {
        guard await eventually({ !self.process.isRunning }) else { return nil }
        return process.terminationStatus
    }

    /// Whether every process that names the tab's socket is gone, and its files with it.
    func leavesNothing() async -> Bool {
        await eventually {
            let isThere = [self.socket, self.window].contains { FileManager.default.fileExists(atPath: $0) }
            return !isThere && Self.commands(naming: self.socket).isEmpty
        }
    }

    private static func commands(naming socket: String) -> [String] {
        let list = Process()
        let output = Pipe()
        list.executableURL = URL(filePath: "/bin/ps")
        list.arguments = ["-wwAo", "command="]
        list.standardOutput = output
        guard (try? list.run()) != nil else { return [] }
        let text = output.fileHandleForReading.readDataToEndOfFile().lossyUTF8
        list.waitUntilExit()
        return text.split(separator: "\n").map(String.init).filter { $0.contains(socket) }
    }
}

private final class Collected<Item: Sendable>: Sendable {
    private let items = Mutex<[Item]>([])
    var all: [Item] { items.withLock { $0 } }
    func add(_ item: Item) { items.withLock { $0.append(item) } }
}

private struct TestDialer: CodexServerDialing {
    func connect(to path: String) async throws -> any CodexByteLink { try await UnixSocketDialer().link(to: path) }
}

extension UnixSocketLink: CodexByteLink {}

extension AgentLiveNews {
    fileprivate var event: AgentEvent? {
        if case .notice(.event(let event)) = self { event } else { nil }
    }
    fileprivate var presence: AgentPresence? {
        if case .running(let live) = self { live.first } else { nil }
    }
    /// The command a question asks leave for.
    fileprivate var asks: String? {
        guard case .needsUser(_, let ask?) = event?.kind, case .command(let command) = ask.subject else { return nil }
        return command
    }
}
