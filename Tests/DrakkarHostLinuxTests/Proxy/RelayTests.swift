import DrakkarTestSupport
import Testing

@testable import DrakkarHostLinux

#if canImport(Glibc)
    import Glibc
#endif

/// The bytes of `proxy --stdio` between the ssh channel and the daemon's socket: every byte both ways, the end of
/// the client's side passed on while the daemon still answers, and descriptors ssh leaves non-blocking.
///
/// The client's side is a pair of pipes, the daemon's the other end of a socket pair.
@Suite(.hangGuard)
struct RelayTests {
    /// A pipe's capacity, `F_GETPIPE_SZ` of `<fcntl.h>`, which Swift's Glibc does not bring.
    private static let getPipeSize: Int32 = 1032

    @Test func everyByteGoesBothWaysAndTheDaemonStillAnswersAfterTheClientsEnd() async throws {
        let input = try Descriptors.pipe()
        let output = try Descriptors.pipe()
        let (socket, daemon) = try Descriptors.socketPair()
        defer { [input.read, output.read, daemon].forEach { close($0) } }
        let asked = Descriptors.pattern(3 << 20, seed: 1)
        let answered = Descriptors.pattern(3 << 20, seed: 2)

        let relay = Task { await Relay.run(socket: socket, input: input.read, output: output.write) }
        // The daemon reads the client's end, and only then sends what it still has: the end must reach it while
        // the relay goes on the other way.
        let daemonSide = Task {
            let read = try await Descriptors.readToEnd(daemon)
            #expect(await Descriptors.sendAll(daemon, answered))
            shutdown(daemon, Int32(SHUT_WR))
            return read
        }
        let received = Task { try await Descriptors.readToEnd(output.read) }
        try await Descriptors.writeAll(input.write, asked)
        close(input.write)

        #expect(try await daemonSide.value == asked)
        await relay.value
        close(output.write)
        #expect(try await received.value == answered)
    }

    @Test func theRelayEndsWhenTheDaemonHangsUpThoughTheClientStaysConnected() async throws {
        let input = try Descriptors.pipe()
        let output = try Descriptors.pipe()
        let (socket, daemon) = try Descriptors.socketPair()
        #expect(await Descriptors.sendAll(daemon, Array("bye".utf8)))
        close(daemon)

        await Relay.run(socket: socket, input: input.read, output: output.write)
        close(output.write)
        #expect(try await Descriptors.readToEnd(output.read) == Array("bye".utf8))
        close(output.read)
        // The relay's reading of the client's side stays blocked on the pipe, which the test leaves open: closing
        // it would have that thread pass the end on to a descriptor number the relay already closed.
        _ = input
    }

    @Test func aClientSideLeftNonBlockingWaitsForMoreInsteadOfEnding() async throws {
        let input = try Descriptors.pipe()
        let output = try Descriptors.pipe()
        let (socket, daemon) = try Descriptors.socketPair()
        defer { [input.read, output.read, output.write, daemon].forEach { close($0) } }
        try Descriptors.makeNonBlocking(input.read)

        let relay = Task { await Relay.run(socket: socket, input: input.read, output: output.write) }
        try await Descriptors.writeAll(input.write, Array("first".utf8))
        let first = try await Self.read(5, from: daemon)
        #expect(first == Array("first".utf8))
        // The relay read all there was: its next read finds the pipe empty.
        try await Descriptors.writeAll(input.write, Array(" and last".utf8))
        close(input.write)

        #expect(try await Descriptors.readToEnd(daemon) == Array(" and last".utf8))
        shutdown(daemon, Int32(SHUT_WR))
        await relay.value
    }

    @Test func aClientSideLeftNonBlockingTakesAllOfALongAnswerAsItsReaderDrainsIt() async throws {
        let input = try Descriptors.pipe()
        let output = try Descriptors.pipe()
        let (socket, daemon) = try Descriptors.socketPair()
        defer { [input.read, output.read, daemon].forEach { close($0) } }
        try Descriptors.makeNonBlocking(output.write)
        let capacity = fcntl(output.write, Self.getPipeSize)
        try #require(capacity > 0)
        let answer = Descriptors.pattern(Int(capacity) * 16, seed: 3)

        let relay = Task { await Relay.run(socket: socket, input: input.read, output: output.write) }
        // While the relay's socket is open: the end of the client's side is passed on to it.
        close(input.write)
        let daemonSide = Task {
            let sent = await Descriptors.sendAll(daemon, answer)
            shutdown(daemon, Int32(SHUT_WR))
            return sent
        }
        // The pipe is full with nobody reading it: the relay's next write finds no room. Full counts the pipe's
        // pages, not its bytes: the relay writes what each read of the socket gives, and pages it filled in part
        // leave the full pipe holding less than its capacity.
        #expect(await eventually { !Self.hasRoom(output.write) })
        let received = Task { try await Descriptors.readToEnd(output.read) }
        #expect(await daemonSide.value)
        await relay.value
        close(output.write)
        #expect(try await received.value == answer)
    }

    @Test func onlyAPipeASocketOrATerminalCarriesTheProtocol() throws {
        let pipe = try Descriptors.pipe()
        let (one, other) = try Descriptors.socketPair()
        let folder = try TempFolder()
        let file = open(try folder.write("", to: "stdin").path, O_RDONLY | O_CLOEXEC)
        // A character device, as a terminal is.
        let device = open("/dev/null", O_RDONLY | O_CLOEXEC)
        defer { [pipe.read, pipe.write, one, other, file, device].forEach { close($0) } }

        #expect(Relay.isStream(pipe.read))
        #expect(Relay.isStream(one))
        #expect(Relay.isStream(device))
        #expect(!Relay.isStream(file))
        #expect(!Relay.isStream(-1))
    }

    /// Reads exactly `count` bytes from the blocking `descriptor`.
    private static func read(_ count: Int, from descriptor: Int32) async throws -> [UInt8] {
        let bytes = await BlockingThread.run {
            var bytes: [UInt8] = []
            var chunk = [UInt8](repeating: 0, count: count)
            while bytes.count < count {
                let read = chunk.withUnsafeMutableBytes { Glibc.read(descriptor, $0.baseAddress, count - bytes.count) }
                if read < 0, errno == EINTR { continue }
                guard read > 0 else { break }
                bytes += chunk[..<read]
            }
            return bytes
        }
        return try #require(bytes)
    }

    /// Whether the pipe `descriptor` writes takes a write without waiting.
    private static func hasRoom(_ descriptor: Int32) -> Bool {
        var entry = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
        return poll(&entry, 1, 0) != 0
    }
}
