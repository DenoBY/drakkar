import DrakkarLink
import DrakkarModel
import DrakkarTestSupport
import Foundation
import NIOCore
import Synchronization
import Testing

@testable import DrakkarHostLinux

@Suite(.hangGuard)
struct RelayDialTests {
    private let certificates: TestCertificates
    private let check: RelaySocketCheck

    init() async throws {
        let certificates = try await TestCertificates()
        self.certificates = certificates
        let ends = Ends()
        check = RelaySocketCheck { host, port in
            let end = try TLSEnd(to: port, certificates: certificates)
            ends.kept.withLock { $0.append(end) }
            return RelayAddress(host: host, port: end.port)
        } open: { request async throws(RelayDialFailure) in
            try await Self.dial(request, trusting: certificates.root)
        }
    }

    private final class Ends: Sendable {
        let kept = Mutex<[TLSEnd]>([])
    }

    private static func dial(
        _ request: RelaySocketCheck.Request,
        trusting roots: String?
    ) async throws(RelayDialFailure) -> any RelaySocket {
        try await RelayDial(
            address: request.address,
            room: RelaySocketCheck.room,
            proxy: request.proxy?.taking(request.address.url(of: RelaySocketCheck.room)),
            roots: roots,
            limit: .nanoseconds(Int64(request.limit / .nanoseconds(1))),
            pulse: request.pulse
        ).open()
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
    @Test func proxyThatRefuses() async throws {
        try await check.proxyThatRefuses(tells: .proxyRefused(status: 502))
    }
    @Test(arguments: [false, true]) func cutNetworkEndsTheSocket(byCheck: Bool) async throws {
        try await check.cutNetworkEndsTheSocket(byCheck: byCheck)
    }

    @Test func tunnelGoesThroughAProxyThatSpeaksTLS() async throws {
        let server = try LocalServer { connection in
            LocalWebSocket(over: connection)?.send(.bytes, [1])
            connection.waitForEnd()
        }
        let end = try TLSEnd(to: server.port, certificates: certificates)
        let proxy = try LocalProxy(to: end.port)
        let secured = try TLSEnd(to: proxy.port, certificates: certificates)
        var request = RelaySocketCheck.Request(address: RelayAddress(host: RelaySocketCheck.farHost, port: end.port))
        request.proxy = AgentProxy(address: "https://localhost:\(secured.port)")
        let socket = try await Self.dial(request, trusting: certificates.root)
        var events = socket.incoming.makeAsyncIterator()
        #expect(await events.next() == .message(.bytes([1])))
        await socket.close()
        #expect(proxy.heads.count == 1)
    }

    @Test(arguments: TestCertificates.Leaf.allCases.filter { $0 != .good })
    func certificateThatDoesNotFitIsRefused(leaf: TestCertificates.Leaf) async throws {
        let server = try LocalServer { $0.waitForEnd() }
        let end = try TLSEnd(to: server.port, certificates: certificates, leaf: leaf)
        try await refuses(end, with: .notTrusted)
    }

    @Test func oldTLSIsRefused() async throws {
        let server = try LocalServer { $0.waitForEnd() }
        let end = try TLSEnd(to: server.port, certificates: certificates, newest: .tlsv11)
        try await refuses(end, with: .notTrusted)
    }

    @Test func serverSilentInsteadOfTLSIsGivenUp() async throws {
        let server = try LocalServer { $0.waitForEnd() }
        let address = RelayAddress(host: "localhost", port: server.port)
        await #expect(throws: RelayDialFailure.timedOut) {
            _ = try await Self.dial(.init(address: address, limit: .seconds(1)), trusting: certificates.root)
        }
    }

    @Test func nothingIsTrustedWithoutRoots() async throws {
        let empty = certificates.path("empty.crt")
        try Data().write(to: URL(filePath: empty))
        for roots in [nil, empty] {
            await #expect(throws: RelayDialFailure.noRootCertificates) {
                _ = try await Self.dial(.init(address: .drakkar), trusting: roots)
            }
        }
    }

    @Test func rootsAreThoseOfTheEnvironmentAndThenOfTheSystem() throws {
        let (root, missing) = (certificates.root, certificates.path("missing"))
        let empty = certificates.path("empty")
        try Data().write(to: URL(filePath: empty))
        func file(_ named: String?, _ known: String...) -> String? {
            RootCertificates.file(environment: named.map { ["SSL_CERT_FILE": $0] } ?? [:], among: known)
        }
        #expect(file(root, "/etc/passwd") == root)
        #expect(file(missing, empty, root) == root)
        #expect(file(nil, missing, empty) == nil)
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["DRAKKAR_LIVE_RELAY"] != nil))
    func relayItselfSpeaksFirst() async throws {
        let socket = try await LinuxRelayNetwork().open(
            .drakkar,
            room: RelaySocketCheck.room,
            through: AgentProxy.inEnvironment(ProcessInfo.processInfo.environment)
        )
        var events = socket.incoming.makeAsyncIterator()
        guard case .message(.text(let challenge)) = await events.next() else {
            Issue.record("No challenge")
            return
        }
        #expect(challenge.contains("challenge"))
        await socket.close()
        #expect(await events.next() == nil)
    }

    private func refuses(_ end: TLSEnd, with failure: RelayDialFailure) async throws {
        let address = RelayAddress(host: "localhost", port: end.port)
        await #expect(throws: failure) {
            _ = try await Self.dial(.init(address: address), trusting: certificates.root)
        }
    }
}
