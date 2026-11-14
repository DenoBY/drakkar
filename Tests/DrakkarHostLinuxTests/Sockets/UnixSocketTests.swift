import DrakkarProtocol
import DrakkarTestSupport
import Testing

@testable import DrakkarHostLinux

#if canImport(Glibc)
    import Glibc
#endif

/// The unix sockets between the host's own processes: who may listen and dial, what a socket nobody answers on
/// reads as, which file goes when, and the end of each side passed on.
@Suite(.hangGuard)
struct UnixSocketTests {
    @Test func theSocketIsTheUsersOwnWhateverTheUmask() async throws {
        let folder = try TempFolder()
        let path = folder.url.path + "/d.sock"
        let server = try await UnixSocketServer.listen(at: path)

        var status = stat()
        #expect(lstat(path, &status) == 0)
        #expect(status.st_mode & S_IFMT == S_IFSOCK)
        #expect(status.st_mode & 0o777 == 0o600)
        await server.close()
    }

    @Test func aPathTooLongForASocketIsRefusedBeforeAnythingIsMade() async throws {
        let folder = try TempFolder()
        let name = String(repeating: "s", count: HostFolder.socketPathLimit - folder.url.path.utf8.count)
        let path = folder.url.path + "/" + name
        try #require(path.utf8.count == HostFolder.socketPathLimit + 1)

        await #expect(throws: UnixSocketError.tooLong) { try await UnixSocketServer.listen(at: path) }
        #expect(access(path, F_OK) != 0)
        let unaddressable = folder.url.path + "/" + String(repeating: "s", count: 108)
        #expect(throws: UnixSocketError.tooLong) { try UnixSocket.dial(unaddressable) }
    }

    @Test func aSocketNobodyListensOnIsAbsentAsNoSocketIs() async throws {
        let folder = try TempFolder()
        let path = folder.url.path + "/d.sock"
        #expect(throws: UnixSocketError.absent) { try UnixSocket.dial(path) }

        // A listener that ended without removing its file, as a killed one does.
        close(try Descriptors.listener(at: path, backlog: 1))
        #expect(access(path, F_OK) == 0)
        #expect(throws: UnixSocketError.absent) { try UnixSocket.dial(path) }
        await #expect(throws: UnixSocketError.absent) { try await SocketTransport.connect(to: path) }
    }

    @Test func aListenerThatTakesNoMoreConnectionsIsUnansweredNotAbsent() throws {
        let folder = try TempFolder()
        let path = folder.url.path + "/d.sock"
        let held = try Descriptors.fullListener(at: path)
        defer { held.forEach { close($0) } }

        #expect(throws: UnixSocketError.unanswered) { try UnixSocket.dial(path) }
    }

    @Test func theListenerIsThisProcessOfThisUser() async throws {
        let folder = try TempFolder()
        let path = folder.url.path + "/d.sock"
        let server = try await UnixSocketServer.listen(at: path)

        let (descriptor, peer) = try UnixSocket.dial(path)
        #expect(peer.pid == getpid())
        #expect(peer.uid == geteuid())
        #expect(peer.gid == getegid())
        #expect(fcntl(descriptor, F_GETFD) & FD_CLOEXEC != 0)
        close(descriptor)
        await server.close()
    }

    @Test func aSocketIsRemovedOnlyWhileItIsTheOneThatWasBound() async throws {
        let folder = try TempFolder()
        let path = folder.url.path + "/d.sock"
        let first = try await UnixSocketServer.listen(at: path)
        // A newer listener puts its own in place, as a daemon that takes over does.
        let second = try await UnixSocketServer.listen(at: path + ".new")
        #expect(rename(path + ".new", path) == 0)

        removeSocket(path, ifStill: first.identity)
        #expect(access(path, F_OK) == 0)
        removeSocket(path, ifStill: nil)
        #expect(access(path, F_OK) == 0)
        removeSocket(path, ifStill: second.identity)
        #expect(access(path, F_OK) != 0)
        await first.close()
        await second.close()
    }

    @Test func aSocketRenamedIntoPlaceOutlivesItsServer() async throws {
        let folder = try TempFolder()
        let path = folder.url.path + "/d.sock"
        let server = try await UnixSocketServer.listen(at: path + ".new")
        #expect(rename(path + ".new", path) == 0)

        await server.close()
        #expect(access(path, F_OK) == 0)
        removeSocket(path, ifStill: server.identity)
        #expect(access(path, F_OK) != 0)
    }

    @Test func theClientsEndReachesTheListenerWhichStillAnswers() async throws {
        let folder = try TempFolder()
        let path = folder.url.path + "/d.sock"
        let server = try await UnixSocketServer.listen(at: path)
        let asked = Descriptors.pattern(1 << 20, seed: 4)

        let (client, _) = try UnixSocket.dial(path)
        defer { close(client) }
        UnixSocket.makeBlocking(client)
        var connections = server.connections.makeAsyncIterator()
        let accepted = try #require(await connections.next())
        #expect(await Descriptors.sendAll(client, asked))
        shutdown(client, Int32(SHUT_WR))

        var received: [UInt8] = []
        for await chunk in accepted.incoming {
            received += chunk
        }
        #expect(received == asked)
        // The proxy's stdin ended, and the daemon still sends what it has.
        try await accepted.send(Array("last".utf8))
        await accepted.close()
        #expect(try await Descriptors.readToEnd(client) == Array("last".utf8))
        await server.close()
    }

    @Test func theListenersEndFinishesWhatTheClientReads() async throws {
        let folder = try TempFolder()
        let path = folder.url.path + "/d.sock"
        let server = try await UnixSocketServer.listen(at: path)

        let (client, peer) = try await SocketTransport.connect(to: path)
        #expect(peer.pid == getpid())
        var connections = server.connections.makeAsyncIterator()
        let accepted = try #require(await connections.next())
        try await accepted.send(Array("hello".utf8))
        await accepted.close()

        var received: [UInt8] = []
        for await chunk in client.incoming {
            received += chunk
        }
        #expect(received == Array("hello".utf8))
        await client.close()
        await server.close()
    }

    @Test func aClosedServerTakesNoMoreConnections() async throws {
        let folder = try TempFolder()
        let server = try await UnixSocketServer.listen(at: folder.url.path + "/d.sock")
        await server.close()

        var connections = server.connections.makeAsyncIterator()
        #expect(await connections.next() == nil)
    }
}
