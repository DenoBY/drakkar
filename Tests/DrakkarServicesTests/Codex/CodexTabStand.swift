import Darwin
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarHost
@testable import DrakkarServices

final class CodexTabStand: Sendable {
    let folder: TempFolder
    let hooks = Collected<String>()
    let prompts = Collected<PromptAuthor>()
    let hookEvents = Collected<AgentEvent>()
    private let server: LocalHookServer
    private let launcher: any AgentLauncher
    private let host: CodexHostAdapter
    let pane: String
    let sockets: CodexSockets

    init(proxy: [String: String] = [:], refusingEdits reason: String? = nil, rules: String = "Rule") async throws {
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
        let receiver = RecordingHookReceiver { [hooks, prompts, hookEvents] body, agentID in
            guard let hook = try? CodexHookReader.parse(hook: [UInt8](body), agentID: agentID) else { return nil }
            hooks.add(body.lossyUTF8)
            let event = reader.withLock { $0.event(from: hook, at: Date()) }
            if case .promptSubmitted(let author, _, _) = event?.kind { prompts.add(author) }
            if let event { hookEvents.add(event) }
            return (event, hook.reply)
        }
        if let reason {
            receiver.editAnswers.withLock { $0[pane] = Data(CodexHookReader.editRefusal(reason)) }
        }
        receiver.contextAnswers.withLock { $0[pane] = Data(CodexHookReader.contextOutput(rules, at: .sessionStart)) }
        server = LocalHookServer(receiver: receiver, token: "t0k")
        let endpoint = try await server.start()
        let files = try CodexAgentSupport.write(
            for: endpoint.address,
            in: folder.url,
            sockets: sockets,
            proxy: proxy
        )
        launcher = CodexLauncher(endpoint: endpoint, files: files, question: { _, _, _, _ in nil })
    }

    var asks: (any PendingAskSource)? { host.pendingAskSource() }

    func courier(to session: String, isFromUser: Bool = false) -> AgentCourier? {
        host.courier(to: AgentRecipient(seat: AgentSeat(pane: pane, session: session), isFromUser: isFromUser))
    }

    func queueSender(of session: String) -> AgentQueueSender? {
        host.queueSender(for: AgentSeat(pane: pane, session: session))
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

    private static let fake = URL(filePath: #filePath).deletingLastPathComponent()
        .appending(path: "../../../Scripts/fake-codex.sh").standardizedFileURL

    func fakeWithShortServerSlowToDieOfSIGTERM() throws -> URL {
        let program = folder.url.appending(path: "slow-codex.sh")
        let script = """
            #!/bin/sh
            fake=\(ShellQuote.word(Self.fake.path(percentEncoded: false)))
            case " $* " in
              *" --listen "* | *" --remote "*) exec "$fake" "$@" ;;
              *" app-server "*) ;;
              *) exec "$fake" "$@" ;;
            esac
            trap 'sleep 0.3; kill "$answering" 2>/dev/null; trap - TERM; kill -TERM $$' TERM
            "$fake" "$@" <&0 &
            answering=$!
            while :; do sleep 0.05; done

            """
        try Data(script.utf8).write(to: program)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: program.path)
        return program
    }

    func start(
        _ start: AgentStart = .new(),
        flows: [URL] = [],
        in directory: URL? = nil,
        asksTrust: Bool = false,
        profile: AgentLaunchProfile = .regular,
        environment: [String: String] = [:],
        inTerminal: Bool = false,
        program: URL? = nil
    ) async throws -> CodexTabRun {
        var launch = try await launcher.launch(
            start,
            program: program ?? Self.fake,
            agentID: pane,
            in: AgentLaunchPlace(
                directory: directory ?? folder.url,
                flowFolders: flows,
                profile: profile,
                asksTrust: asksTrust
            )
        )
        launch.environment.merge(environment) { _, given in given }
        if inTerminal {
            // `script` gives its terminal the size of its own input, which is a pipe here.
            launch.arguments =
                ["-q", "/dev/null", "/bin/sh", "-c", #"stty rows 40 cols 120; exec "$@""#, "sh"]
                + [launch.executable.path(percentEncoded: false)] + launch.arguments
            launch.executable = URL(filePath: "/usr/bin/script")
        }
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

final class CodexTabRun: Sendable {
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
    var questionsAndNilOnceAnswered: [String?] {
        news.compactMap {
            if case .notice(.turn(_, .startAsks(let question), _)) = $0 { .some(question) } else { nil }
        }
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

    func replacesWindow(_ last: Int32) async -> Bool {
        await eventually { await self.windowProcess.map { $0 != last && kill($0, 0) == 0 } ?? false }
    }

    func type(_ line: String) { press(line + "\n") }

    func press(_ keys: String) { input.fileHandleForWriting.write(Data(keys.utf8)) }

    func prints(_ text: String) async -> Bool {
        if await eventually({ self.output.contains(text) }) { return true }
        Issue.record("The tab printed: \(output)")
        return false
    }

    /// Whether the tab opened its window so many times; one opened again tells the same conversation.
    func opens(_ times: Int) async -> Bool {
        let isOpened = await eventually { self.openings == times }
        if !isOpened { Issue.record("Opened \(openings) times, printed: \(output)") }
        return isOpened
    }

    var openings: Int {
        // The end of a line depends on who set the terminal last.
        String(output.unicodeScalars.filter { $0 != "\r" }).components(separatedBy: "Fake codex\n").count - 1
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

final class Collected<Item: Sendable>: Sendable {
    private let items = Mutex<[Item]>([])
    var all: [Item] { items.withLock { $0 } }
    func add(_ item: Item) { items.withLock { $0.append(item) } }
}

private struct TestDialer: CodexServerDialing {
    func connect(to path: String) async throws -> any CodexByteLink { try await UnixSocketDialer().link(to: path) }
}

extension UnixSocketLink: CodexByteLink {}

extension AgentLiveNews {
    var event: AgentEvent? {
        if case .notice(.event(let event)) = self { event } else { nil }
    }
    var presence: AgentPresence? {
        if case .running(let live) = self { live.first } else { nil }
    }
    /// The command a question asks leave for.
    var asks: String? {
        guard case .needsUser(_, let ask?) = event?.kind, case .command(let command) = ask.subject else { return nil }
        return command
    }
}
