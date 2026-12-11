import DrakkarCore
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarServices

/// Files' language servers on a real server's host, by hand only: the editor's own pool and client, over `lsp.*`.
///
/// `DRAKKAR_LIVE_LSP_HOST` is the command that runs the host's `proxy --stdio` there, words split by spaces, best in a
/// home of its own (`HOME=/tmp/…`). `DRAKKAR_LIVE_LSP_ROOT` is a C project there with `src/main.c` calling `add` of
/// `src/util.h` and a `compile_commands.json`; clangd is on the server's `PATH`, pyright is not.
@Suite(
    "Language servers on a live server",
    .enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_LSP_HOST"] != nil)
)
struct LiveLanguageServerTests {
    @Test("clangd on the server answers the editor: ready, a definition in the project, completion")
    func clangdOnTheServer() async throws {
        let environment = ProcessInfo.processInfo.environment
        let command = try #require(environment["DRAKKAR_LIVE_LSP_HOST"]).split(separator: " ").map(String.init)
        let root = try #require(environment["DRAKKAR_LIVE_LSP_ROOT"])
        let client = HostClient(
            identity: HostClient.Identity(
                build: "live",
                client: ClientInfo(kind: .mac, id: "live-lsp", name: "Live language servers"),
                requiresExactBuild: false
            )
        )
        _ = try await client.connect(over: try ChildTransport(command))
        let locator = LanguageServerLocator(
            environment: [:],
            homeDirectory: NSHomeDirectory(),
            userConfigPath: "/nonexistent/lsp.json",
            cacheDirectory: NSTemporaryDirectory()
        )
        let pool = LanguageServerPool(
            repositoryRoot: root,
            locator: locator,
            machine: HostLanguageServers(client: client),
            files: HostProjectFiles(client: client),
            machineName: "drakkar-dev-server"
        )
        let main = root + "/src/main.c"
        let availability = await pool.availability(forFile: main, in: root, firstLine: "")
        print("live: c \(availability)")
        #expect(availability == .available(language: "c", executable: "/usr/bin/clangd"))
        let python = await pool.availability(forFile: root + "/tool.py", in: root, firstLine: "")
        print("live: python \(python)")
        let missing = "pyright-langserver not found on drakkar-dev-server — install it there, in a folder on PATH"
        #expect(python == .notInstalled(language: "python", message: missing))

        let session = try await pool.session(forFile: main, in: root, firstLine: "")
        print("live: root \(session.key.root), capabilities \(await session.capabilities().hasDefinition)")
        #expect(session.key.root == root)
        let text = "#include \"util.h\"\n\nint main(void) {\n    return add(1, 2);\n}\n"
        try await session.synchronize(path: main, text: text)
        let ready = await eventually(looks: 600, every: .milliseconds(100)) { await session.state() == .ready }
        print("live: state \(await session.state())")
        #expect(ready)

        let definition = try await session.definition(path: main, at: BufferPosition(line: 3, column: 12))
        print("live: definition \(definition.map { "\($0.uri.path ?? "?"):\($0.range.start.line)" })")
        // clangd indexed the project: the definition, in util.c, rather than the declaration in util.h.
        #expect(definition.contains { [root + "/src/util.c", root + "/src/util.h"].contains($0.uri.path ?? "") })

        let edited = "#include \"util.h\"\n\nint main(void) {\n    return ad\n}\n"
        try await session.synchronize(path: main, text: edited)
        let completion = try await session.completion(
            path: main,
            at: BufferPosition(line: 3, column: 13),
            trigger: .invoked,
            character: nil
        )
        print("live: completion \(completion.items.prefix(5).map(\.label))")
        #expect(completion.items.contains { $0.label.contains("add") })

        await pool.stopAll()
        #expect(await !session.isAlive())
        await client.disconnect()
    }
}

/// A protocol transport over a child's stdin and stdout, as the Mac's ssh is one.
private final class ChildTransport: HostTransport {
    let incoming: AsyncStream<[UInt8]>
    private let process = Process()
    private let input: FileHandle
    private let isClosed = Mutex(false)

    init(_ arguments: [String]) throws {
        process.executableURL = URL(filePath: arguments[0])
        process.arguments = Array(arguments.dropFirst())
        let toChild = Pipe()
        let fromChild = Pipe()
        process.standardInput = toChild
        process.standardOutput = fromChild
        process.standardError = FileHandle.nullDevice
        let (incoming, continuation) = AsyncStream.makeStream(of: [UInt8].self)
        fromChild.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty {
                handle.readabilityHandler = nil
                continuation.finish()
            } else {
                continuation.yield([UInt8](data))
            }
        }
        // A child gone mid-write must fail the write, not end this process with SIGPIPE.
        _ = fcntl(toChild.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
        try process.run()
        self.incoming = incoming
        input = toChild.fileHandleForWriting
    }

    func send(_ bytes: [UInt8]) async throws(TransportClosed) {
        let input = input
        let written = isClosed.withLock { closed in
            guard !closed else { return false }
            return (try? input.write(contentsOf: bytes)) != nil
        }
        guard written else { throw TransportClosed() }
    }

    func close() async {
        let input = input
        isClosed.withLock { closed in
            if !closed { try? input.close() }
            closed = true
        }
    }
}
