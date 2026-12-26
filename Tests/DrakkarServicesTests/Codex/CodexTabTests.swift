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

    @Test("Codex trusts Drakkar's hooks by the hashes it told once, and refuses what they refuse")
    func trust() async throws {
        let tab = try await CodexTabStand(refusingEdits: "That file is another workspace's.")
        let first = try tab.start()
        _ = try #require(await first.session)
        first.type("patch /elsewhere/a.txt /elsewhere/b.txt")
        #expect(await first.prints("Edit refused: That file is another workspace's."))
        #expect(!first.news.contains { $0.event?.status == .error })
        first.type("/exit")
        _ = await first.ends()

        let known = try String(contentsOf: tab.trustFile, encoding: .utf8)
        #expect(known.hasPrefix("codex-cli 0.180.0 "))
        let second = try tab.start()
        _ = try #require(await second.session)
        second.type("/exit")
        _ = await second.ends()
        #expect(try String(contentsOf: tab.trustFile, encoding: .utf8) == known)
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
        let courier = CodexCourier(processes: SystemProcessRunner(), socket: run.socket, session: session)
        #expect(await courier.hand("--report: ws-1 is done"))
        run.type("done")
        #expect(await run.prints("Fake codex: --report: ws-1 is done"))
        run.type("/exit")
        _ = await run.ends()
        #expect(await courier.hand("late") == false)
    }

    @Test("The server of a workspace may commit there, gets the skills and the proxy; its settings hold no secret")
    func settings() async throws {
        let tab = try await CodexTabStand(proxy: ["HTTPS_PROXY": "http://me:pw@proxy.example:8080"])
        let main = try tab.folder.folder("main/.git/worktrees/ws-1")
        let workspace = try tab.folder.folder("ws-1")
        try tab.folder.write("gitdir: \(main.path(percentEncoded: false).dropLast())\n", to: "ws-1/.git")
        let skills = try tab.folder.folder("flow/skills")
        let run = try tab.start(
            in: workspace,
            flows: [skills.deletingLastPathComponent()],
            environment: [WorkspaceEnvironment.workspace: "ws-1"]
        )
        _ = try #require(await run.session)

        run.type("args \(tab.folder.url.path(percentEncoded: false))args")
        #expect(await run.prints("Arguments written."))
        let words = try String(contentsOf: tab.folder.url.appending(path: "args"), encoding: .utf8)
        let git = tab.folder.url.path(percentEncoded: false) + "main/.git"
        let open = ["\(git)/worktrees/ws-1", "\(git)/objects", "\(git)/refs", "\(git)/logs"]
        #expect(
            words.contains(#"sandbox_workspace_write.writable_roots=["/caches",\#(CodexConfig.list(open).dropFirst())"#)
        )
        #expect(!words.contains("t0k") && !words.contains("pw@"))

        run.type("env HTTPS_PROXY")
        #expect(await run.prints("HTTPS_PROXY=http://me:pw@proxy.example:8080"))
        run.type("skills")
        #expect(await run.prints(skills.path(percentEncoded: false).trimmingCharacters(in: ["/"])))
        run.type("/exit")
        _ = await run.ends()
    }

    @Test("Outside a workspace Codex keeps the sandbox of the user's config")
    func outsideWorkspace() async throws {
        let tab = try await CodexTabStand()
        let run = try tab.start()
        _ = try #require(await run.session)
        run.type("args \(tab.folder.url.path(percentEncoded: false))args")
        #expect(await run.prints("Arguments written."))
        let words = try String(contentsOf: tab.folder.url.appending(path: "args"), encoding: .utf8)
        #expect(!words.contains("writable_roots") && !words.contains("sandbox_mode"))
        run.type("/exit")
        _ = await run.ends()
    }
}

private final class CodexTabStand: Sendable {
    let folder: TempFolder
    let hooks = Collected<String>()
    private let server: LocalHookServer
    private let launcher: any AgentLauncher
    private let host: CodexHostAdapter
    private let pane: String

    init(proxy: [String: String] = [:], refusingEdits reason: String? = nil) async throws {
        let pane = UUID().uuidString
        self.pane = pane
        folder = try TempFolder()
        // The path of a socket has to be short, so the sockets of the tests are where the app's are.
        let sockets = CodexSockets(temporary: FileManager.default.temporaryDirectory)
        host = CodexHostAdapter(
            folders: CodexFolders(root: folder.url),
            sockets: sockets,
            dialer: TestDialer()
        )
        let reader = Mutex(host.newHookReader())
        let receiver = RecordingHookReceiver { [hooks] body, agentID in
            guard let hook = try? CodexHookReader.parse(hook: [UInt8](body), agentID: agentID) else { return nil }
            hooks.add(body.lossyUTF8)
            return (reader.withLock { $0.event(from: hook, at: Date()) }, hook.reply)
        }
        if let reason {
            receiver.editAnswers.withLock { $0[pane] = Data(CodexHookReader.editRefusal(reason)) }
        }
        receiver.contextAnswers.withLock { $0[pane] = Data(CodexHookReader.contextOutput("Rule", at: .sessionStart)) }
        server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        var user = CodexUserConfig()
        user.writableRoots = ["/caches"]
        let files = try CodexAgentSupport.write(
            for: endpoint.address,
            in: folder.url,
            sockets: sockets,
            user: user,
            proxy: proxy
        )
        launcher = CodexLauncher(endpoint: endpoint, files: files)
    }

    var trustFile: URL { folder.url.appending(path: "codex/trust") }

    func start(
        _ start: AgentStart = .new(),
        in directory: URL? = nil,
        flows: [URL] = [],
        environment: [String: String] = [:]
    ) throws -> CodexTabRun {
        let program = URL(filePath: #filePath).deletingLastPathComponent()
            .appending(path: "../../../Scripts/fake-codex.sh").standardizedFileURL
        let launch = try launcher.launch(
            start,
            program: program,
            agentID: pane,
            in: AgentLaunchPlace(directory: directory ?? folder.url, flowFolders: flows)
        )
        let address = try #require(launch.liveSourceAddress)
        let source = try #require(host.liveSource(at: address, ofPane: pane))
        return try CodexTabRun(launch, environment: environment, socket: address, source: source)
    }
}

private final class CodexTabRun: Sendable {
    private let process = Process()
    private let input = Pipe()
    private let printed = Collected<String>()
    private let told = Collected<AgentLiveNews>()
    private let following: Task<Void, Never>
    let socket: String

    init(
        _ launch: AgentLaunch,
        environment: [String: String],
        socket: String,
        source: AsyncStream<AgentLiveNews>
    ) throws {
        self.socket = socket
        let output = Pipe()
        process.executableURL = launch.executable
        process.arguments = launch.arguments
        process.currentDirectoryURL = launch.workingDirectory
        // A failed test prints what the tab printed: never the developer's own proxy with its password.
        process.environment = ProcessInfo.processInfo.environment
            .filter { !$0.key.uppercased().hasSuffix("_PROXY") }
            .merging(launch.environment) { _, own in own }.merging(environment) { _, own in own }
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
    var processID: Int32 { process.processIdentifier }

    var session: String? {
        get async { await eventuallyRead { self.news.compactMap { $0.event?.sessionID }.first } }
    }

    var windowProcess: Int32? {
        get async {
            await eventuallyRead {
                (try? String(contentsOfFile: self.socket + ".window", encoding: .utf8))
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
            let folder = URL(filePath: self.socket).deletingLastPathComponent()
            let name = URL(filePath: self.socket).lastPathComponent
            let files = (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false))) ?? []
            return !files.contains { $0.hasPrefix(name) } && Self.commands(naming: self.socket).isEmpty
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
