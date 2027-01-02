import DrakkarTestSupport
import Testing

@testable import DrakkarHostLinux

#if canImport(Glibc)
    import Glibc
#endif

@Suite(.hangGuard)
struct OwnProcessesTests {
    private let temp: TempFolder
    private let files: String
    private let run: String
    private let own: OwnProcesses

    init() throws {
        temp = try TempFolder()
        files = try temp.folder("p").path
        run = try temp.folder("r").path
        own = OwnProcesses(folder: files, run: run)
    }

    @Test func aProcessIsOneOfThemFromItsFileToItsLeave() throws {
        #expect(!own.includes(getpid()))
        try own.enroll()
        try own.enroll()
        #expect(own.includes(getpid()) && own.mayReachSessions(getpid()))
        #expect(!own.includes(getppid()) && !own.mayReachSessions(getppid()))
        #expect(!own.includes(0) && !own.includes(-1) && !own.includes(Int32.max))
        own.leave()
        #expect(!own.includes(getpid()))
        #expect(POSIX.names(in: files).isEmpty)
    }

    @Test func aFileOfAnEarlierProcessWithThePidIsNotItsAndGoesWithTheNext() throws {
        try temp.write("", to: "p/\(getpid())-1")
        try temp.write("", to: "p/\(Int32.max)-1")
        #expect(!own.includes(getpid()))
        try own.enroll()
        #expect(own.includes(getpid()))
        #expect(POSIX.names(in: files).count == 1)
    }

    @Test func aLinkInPlaceOfTheFileProvesNothing() throws {
        try own.enroll()
        let file = files + "/" + (try #require(POSIX.names(in: files).first))
        unlink(file)
        symlink("/etc/hostname", file)
        #expect(!own.includes(getpid()))
    }

    @Test func aFolderThatTakesNoFileIsAnErrorThatNamesIt() {
        let away = OwnProcesses(folder: temp.url.path + "/none", run: run)
        #expect(throws: HostFolderError.self) { try away.enroll() }
    }

    @Test func aDaemonOfAnOlderBuildIsKnownByTheSocketItListensOn() async throws {
        #expect(!own.mayReachSessions(getpid()))
        let server = try await UnixSocketServer.listen(at: OwnProcesses.daemonSocket(in: run))
        #expect(own.mayReachSessions(getpid()))
        #expect(!own.mayReachSessions(getppid()))
        await server.close()
    }

    @Test func aDaemonTakesOverOnlyWhileItListensOnASocketOfItsOwn() async throws {
        #expect(!own.isTakingOver(getpid()))
        let path = OwnProcesses.draftSocket(of: getpid(), in: run)
        let server = try await UnixSocketServer.listen(at: path)
        #expect(own.isTakingOver(getpid()))
        #expect(rename(path, OwnProcesses.draftSocket(of: getppid(), in: run)) == 0)
        #expect(!own.isTakingOver(getppid()))
        await server.close()
        let isLeftByAKilledDaemon = { close(try Descriptors.listener(at: path, backlog: 1)) == 0 }
        unlink(path)
        #expect(try isLeftByAKilledDaemon())
        #expect(await eventually { !own.isTakingOver(getpid()) })
    }

    @Test func aServerKnowsEachProcessAsItConnects() async throws {
        let path = run + "/s.sock"
        let server = try await UnixSocketServer.listen(at: path, knowing: own.includes)
        var connections = server.connections.makeAsyncIterator()
        let (stranger, _) = try await SocketTransport.connect(to: path)
        let first = try #require(await connections.next())
        #expect(first.peer == getpid() && !first.isKnown)
        try own.enroll()
        let (known, _) = try await SocketTransport.connect(to: path)
        let second = try #require(await connections.next())
        own.leave()
        #expect(second.isKnown && !first.isKnown)
        await stranger.close()
        await known.close()
        await server.close()
    }
}
