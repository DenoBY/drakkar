import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// An image or files pasted on the pane of a server's session: they go up to the session's folder there, and the
/// notices say why when they do not.
@MainActor
@Suite(.hangGuard)
struct ServerPasteTests {
    @Test("A pasted image goes up named by the time it was pasted")
    func imageName() throws {
        let utc = try #require(TimeZone(identifier: "UTC"))
        let date = Date(timeIntervalSince1970: 1_794_752_730)  // 2026-11-15 14:25:30 UTC
        #expect(ServerPaste.imageName(at: date, in: utc) == "paste-20261115-142530.png")
    }

    @Test("Notices name the image, the one file or how many")
    func subjects() {
        #expect(ServerPaste.subject(files: nil) == "the image")
        #expect(ServerPaste.subject(files: ["notes.txt"]) == "notes.txt")
        #expect(ServerPaste.subject(files: ["a.png", "b.png", "c.png"]) == "3 files")
        #expect(ServerPaste.uploadingTitle("the image") == "Uploading the image…")
        #expect(ServerPaste.failureTitle("3 files") == "Couldn’t paste 3 files")
    }

    @Test("A folder and a file over the host's limit stay on this Mac")
    func refusals() {
        #expect(ServerPaste.refusal(of: "a.png", size: ServerPaste.limit, isFolder: false) == nil)
        #expect(
            ServerPaste.refusal(of: "big.iso", size: ServerPaste.limit + 1, isFolder: false)
                == "big.iso is larger than 64 MB."
        )
        #expect(
            ServerPaste.refusal(of: "assets", size: 0, isFolder: true)
                == "assets is a folder; only files can be pasted."
        )
    }

    @Test("The file goes up into the pane's session, and its path there comes back")
    func uploads() async throws {
        let (host, client) = try await Self.connected()
        defer { _ = host }
        let session = ServerSession(id: PasteTerminals.session, client: client)
        let bytes: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 1, 2, 3]
        let path = try await session.upload(ServerPasteFile(name: "shot.png", bytes: bytes), subject: "the image")
        #expect(path == "/home/dev/.drakkar-host/sessions/s-1/1/shot.png")
        #expect(host.terminals.pasted.withLock { $0 } == [PasteTerminals.Paste(name: "shot.png", bytes: bytes)])
    }

    @Test("A session gone or a server not connected says why")
    func failures() async throws {
        let (host, client) = try await Self.connected()
        defer { _ = host }
        let file = ServerPasteFile(name: "notes.txt", bytes: Array("notes".utf8))
        let gone = ServerSession(id: TerminalSessionID(rawValue: "s-9"), client: client)
        await #expect(
            throws: ServerPasteFailure(title: "Couldn’t paste notes.txt", reason: "The terminal’s session has ended.")
        ) {
            try await gone.upload(file, subject: "notes.txt")
        }
        await client.disconnect()
        let session = ServerSession(id: PasteTerminals.session, client: client)
        await #expect(
            throws: ServerPasteFailure(title: "Couldn’t paste notes.txt", reason: "Not connected to the server.")
        ) {
            try await session.upload(file, subject: "notes.txt")
        }
        #expect(host.terminals.pasted.withLock { $0 }.isEmpty)
    }

    @Test("A refusal of the host's says why in words")
    func reasons() {
        #expect(ServerPaste.reason(.refused(.tooLarge), name: "big.iso") == "big.iso is larger than 64 MB.")
        #expect(
            ServerPaste.reason(.outcomeUnknown, name: "a.png") == "The connection dropped while a.png was uploading."
        )
        #expect(ServerPaste.reason(.internal, name: "a.png") == "Something went wrong.")
    }

    /// A server's host in this process, whose terminals keep what is pasted, and a client connected to it.
    private static func connected() async throws -> (PasteHost, HostClient) {
        let host = PasteHost()
        let client = HostClient(
            identity: HostClient.Identity(
                build: "test",
                client: ClientInfo(kind: .mac, id: "mac", name: "Mac"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await host.host.connect())
        return (host, client)
    }
}

/// A server's host in this process with ``PasteTerminals``.
@MainActor
private final class PasteHost {
    let terminals = PasteTerminals()
    let host: LocalHost

    init() {
        host = LocalHost.inProcess(terminals: terminals)
    }
}

/// A server's terminals with one session, `s-1`, which keeps what is pasted into it.
private final class PasteTerminals: HostTerminals, Sendable {
    struct Paste: Hashable, Sendable {
        var name: String
        var bytes: [UInt8]
    }

    static let session = TerminalSessionID(rawValue: "s-1")
    let pasted = Mutex<[Paste]>([])

    func open(_ params: TerminalOpenParams) async throws(HostError) -> TerminalLaunch { .session(Self.session) }

    func attach(_ params: TerminalAttachParams, input: InboundStream) async throws(HostError) -> any TerminalFeed {
        throw .notFound
    }

    func resize(_ params: TerminalResizeParams) async throws(HostError) {}

    func close(_ session: TerminalSessionID) async throws(HostError) {}

    func list() async -> [TerminalSessionInfo] { [] }

    func signal(_ params: TerminalSignalParams) async throws(HostError) {}

    func foreground(of session: TerminalSessionID) async throws(HostError) -> TerminalForeground { .prompt }

    func paste(_ bytes: [UInt8], named name: String, into session: TerminalSessionID) async throws(HostError)
        -> String
    {
        guard session == Self.session else { throw .notFound }
        let count = pasted.withLock { pasted in
            pasted.append(Paste(name: name, bytes: bytes))
            return pasted.count
        }
        return "/home/dev/.drakkar-host/sessions/\(session.rawValue)/\(count)/\(name)"
    }
}
