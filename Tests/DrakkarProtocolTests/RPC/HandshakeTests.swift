import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

struct HandshakeTests {
    let params = InitializeParams(
        protocolVersion: ProtocolVersion.current,
        build: "100",
        client: ClientInfo(kind: .mac, id: "mac-1", name: "Mac"),
        capabilities: [Capability(rawValue: "a"), Capability(rawValue: "b")]
    )

    func result(build: String = "100", protocolVersion: Int = ProtocolVersion.current) -> InitializeResult {
        InitializeResult(
            hostId: HostID(rawValue: "h1"),
            build: build,
            protocolVersion: protocolVersion,
            capabilities: [Capability(rawValue: "b"), Capability(rawValue: "c")],
            os: "linux",
            arch: "aarch64",
            hostTime: Timestamp(rawValue: 1_700_000_000_000),
            runId: UUID(uuidString: "3F02CB54-DDE5-45BB-9DBB-6B860F019E83") ?? UUID()
        )
    }

    @Test func sameBuildUsesTheCapabilitiesBothAnnounced() {
        let compatibility = Compatibility.judge(result(), for: params, requiresExactBuild: true)
        #expect(compatibility == .compatible(capabilities: [Capability(rawValue: "b")]))
        #expect(compatibility.allows(group: "git"))
    }

    @Test func macWithAnotherBuildOnlyUpdatesTheHost() {
        let compatibility = Compatibility.judge(result(build: "99"), for: params, requiresExactBuild: true)
        #expect(compatibility == .hostUpdateNeeded)
        #expect(compatibility.allows(group: "host"))
        #expect(!compatibility.allows(group: "git"))
    }

    @Test func clientOnItsOwnScheduleGoesByProtocolVersion() {
        #expect(
            Compatibility.judge(result(build: "99"), for: params, requiresExactBuild: false)
                == .compatible(capabilities: [Capability(rawValue: "b")])
        )
        let other = Compatibility.judge(result(build: "99", protocolVersion: 2), for: params, requiresExactBuild: false)
        #expect(other == .protocolMismatch)
        #expect(!other.allows(group: "events"))
    }

    @Test func initializeRoundTripsAndIgnoresNewFields() throws {
        let json = try RPCCoding.encode(RPCSuccess(id: RequestID(rawValue: 1), result: result()))
        var text = String(bytes: json, encoding: .utf8) ?? ""
        text = text.replacingOccurrences(of: #""os":"#, with: #""gpu":"none","os":"#)
        let decoded = try RPCCoding.decode(RPCSuccess<InitializeResult>.self, from: Array(text.utf8))
        #expect(decoded.result == result())
    }

    @Test func timestampIsMillisecondsSince1970() throws {
        let stamp = Timestamp(Date(timeIntervalSince1970: 1.2346))
        #expect(stamp.rawValue == 1235)
        #expect((String(bytes: try RPCCoding.encode(stamp), encoding: .utf8) ?? "") == "1235")
    }

    @Test("The time of a date past every Timestamp is the last or first of them")
    func farDates() {
        #expect(Timestamp(Date(timeIntervalSince1970: 1e300)).rawValue == .max)
        #expect(Timestamp(Date(timeIntervalSince1970: -1e300)).rawValue == .min)
        #expect(Timestamp(Timestamp(rawValue: .max).date).rawValue == .max)
    }
}
