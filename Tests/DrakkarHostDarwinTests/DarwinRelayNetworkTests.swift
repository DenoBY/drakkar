import DrakkarLink
import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHostDarwin
@testable import DrakkarLinkDarwin

/// Over plain `ws`: a certificate of the test's own would have to be trusted by the whole system.
@Suite(.hangGuard)
struct DarwinRelayNetworkTests {
    private let check = RelaySocketCheck { host, port in
        RelayAddress(host: host, port: port, isSecure: false)
    } open: { request async throws(RelayDialFailure) in
        try await URLSessionRelaySocket.open(
            request.address,
            room: RelaySocketCheck.room,
            by: DarwinRelayNetwork.route(to: request.address.url(of: RelaySocketCheck.room), request.proxy),
            within: request.limit,
            pulse: request.pulse
        )
    }

    @Test func messagesPassBothWays() async throws { try await check.messagesPassBothWays() }
    @Test func piecesMakeOneMessage() async throws {
        try await check.piecesMakeOneMessageAndControlFramesComeBetweenThem()
    }
    @Test(arguments: [false, true]) func messageOverTheLimitEndsTheSocket(inPieces: Bool) async throws {
        try await check.messageOverTheLimitEndsTheSocket(inPieces: inPieces)
    }
    @Test(arguments: [4401, 4410, 4508]) func codeOfTheRelayComesAfterItsMessages(code: UInt16) async throws {
        try await check.codeOfTheRelayComesAfterItsMessages(code)
    }
    @Test func droppedConnectionEndsWithoutACode() async throws {
        try await check.droppedConnectionEndsWithoutACode()
    }
    @Test func closeLetsAWaitingSenderGo() async throws { try await check.closeLetsAWaitingSenderGo() }
    @Test func refusedUpgradeTellsItsStatus() async throws { try await check.refusedUpgradeTellsItsStatus() }
    @Test func answerToAnotherRequestIsRefused() async throws { try await check.answerToAnotherRequestIsRefused() }
    @Test func silentServerIsGivenUp() async throws { try await check.silentServerIsGivenUp() }
    @Test func cancelledDialEndsAtOnce() async throws { try await check.cancelledDialEndsAtOnce() }
    @Test func dialCancelledBeforeItBeganEnds() async throws { try await check.dialCancelledBeforeItBeganEnds() }
    @Test func messagesNobodyReadsEndTheSocket() async throws { try await check.messagesNobodyReadsEndTheSocket() }
    @Test func nobodyListening() async throws { try await check.nobodyListening() }
    @Test func proxyOpensTheTunnel() async throws { try await check.proxyOpensTheTunnel() }
    // URLSession says only that the connection was lost.
    @Test func proxyThatRefuses() async throws { try await check.proxyThatRefuses(tells: .unreachable) }
    @Test(arguments: [false, true]) func cutNetworkEndsTheSocket(byCheck: Bool) async throws {
        try await check.cutNetworkEndsTheSocket(byCheck: byCheck)
    }

    @Test func dialThatEndedBeforeItWasAwaitedEnds() async throws {
        let socket = URLSessionRelaySocket()
        let session = URLSession(configuration: .ephemeral)
        defer { session.invalidateAndCancel() }
        let task = session.webSocketTask(with: try #require(URL(string: "ws://localhost:1")))
        socket.urlSession(session, task: task, didCompleteWithError: URLError(.timedOut))
        #expect(await socket.start(task) == .timedOut)
    }

    @Test func certificateNobodyVouchesForIsRefused() async throws {
        let folder = try TempFolder()
        let (key, certificate) = (PathKey.plain(folder.url) + "/key.pem", PathKey.plain(folder.url) + "/cert.pem")
        func openssl(_ arguments: String...) -> Process {
            let process = Process()
            process.executableURL = URL(filePath: "/usr/bin/openssl")
            process.arguments = arguments
            process.standardOutput = FileHandle.nullDevice
            process.standardError = FileHandle.nullDevice
            return process
        }
        try await runToEnd(
            openssl(
                "req",
                "-x509",
                "-newkey",
                "rsa:2048",
                "-nodes",
                "-keyout",
                key,
                "-out",
                certificate,
                "-days",
                "2",
                "-subj",
                "/CN=localhost"
            )
        )
        let port = try LocalServer { _ in }.port
        let server = openssl("s_server", "-accept", String(port), "-cert", certificate, "-key", key, "-quiet")
        try server.run()
        defer { server.terminate() }
        let address = RelayAddress(host: "localhost", port: port)
        #expect(
            await eventually {
                do {
                    _ = try await URLSessionRelaySocket.open(address, room: RelaySocketCheck.room)
                    return false
                } catch { return (error as? RelayDialFailure) == .notTrusted }
            }
        )
    }

    @Test func proxyLeadsOnlyWhereItIsAsked() throws {
        let far = "wss://relay.test:443/v1/pair/0"
        func route(_ proxy: AgentProxy?, to url: String = far) -> String {
            switch DarwinRelayNetwork.route(to: url, proxy) {
            case .ofTheSystem: "system"
            case .direct: "direct"
            case .through(let proxy): "\(proxy.allowFailover)"
            }
        }
        #expect(route(nil) == "system")
        #expect(route(AgentProxy(address: "http://proxy:3128")) == "false")
        #expect(route(AgentProxy(address: "https://[::1]:3128", user: "u", password: "p")) == "false")
        #expect(route(AgentProxy(address: "http://proxy:3128", bypass: ".test")) == "direct")
    }
}
