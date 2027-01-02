import DrakkarModel
import DrakkarProtocol
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct StrangerRightsTests {
    private static let stranger = HostEngine.Peer.stranger(pid: 42)
    private static let handover = RPCMethod<HandoverParams, Empty>.handover.name

    @Test func aStrangerMayDoNothingButIntroduceItself() async throws {
        let calls = try ProtocolNames.calls()
        #expect(calls.isSuperset(of: ["terminal.open", "workspace.create", "devices.challenge", Self.handover]))
        let host = InProcessHost(role: .server)
        let client = try await host.client(as: Self.stranger)
        let unknown = ["nobody.knows", "", "host", "host.", "host.handover.", "Host.handover", "host.initialize "]
        for name in calls.subtracting([Self.handover, RPCMethod.initialize.name]).sorted() + unknown {
            await #expect(throws: HostError.unauthorized, "\(name)") {
                _ = try await client.call(RPCMethod<Empty, Empty>(name, changesState: false), Empty())
            }
        }
        #expect(!Self.stranger.mayAnswerAsks && !Self.stranger.appliesWindowActions && !Self.stranger.holdsAsks)
        let window = UUID()
        #expect(Self.stranger.origin(of: window) != HostEngine.Peer.socket.origin(of: window))
        #expect(!Self.stranger.mayFollow([]) && !Self.stranger.mayFollow([.workspaces]))
    }

    @Test func aRefusedStrangerIsToldInTheLogOnceAConnection() async throws {
        let platform = RecordingPlatform()
        let host = InProcessHost(role: .server, platform: platform)
        for _ in 0..<2 {
            let client = try await host.client(as: Self.stranger)
            for _ in 0..<3 {
                await #expect(throws: HostError.unauthorized) { _ = try await HostPower(client: client).status() }
            }
        }
        #expect(platform.errors.filter { $0.contains("process 42") }.count == 2)
    }

    @Test func onlyADaemonThatTakesOverIsHandedTheWorkOfAStranger() async throws {
        let host = InProcessHost(role: .server)
        let client = try await host.client(as: Self.stranger)
        await #expect(throws: HostError.unauthorized) {
            _ = try await client.call(.handover, HandoverParams(build: "newer"))
        }
        let daemon = try await host.client(as: .stranger(pid: StayingDaemon.newerDaemon))
        await #expect(throws: HostError.unauthorized) {
            _ = try await daemon.call(.shutdown, HostShutdownParams(endingSessions: true))
        }
        _ = try await daemon.call(.handover, HandoverParams(build: "newer"))
    }

    @Test func aMacOverSSHDoesWhatItDidBefore() async throws {
        let host = InProcessHost(role: .server)
        let window = try await host.client(as: .socket)
        _ = try await HostPower(client: window).status()
        _ = try await window.call(.handover, HandoverParams(build: "newer"))
    }
}
