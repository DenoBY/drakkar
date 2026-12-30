import Foundation
import Testing

@testable import DrakkarLink

let usualLimits = RelayLimits(
    messageBytes: 65536,
    bytesPerSecond: 1_048_576,
    burstBytes: 8_388_608,
    messagesPerSecond: 200,
    burstMessages: 1600
)

func welcomeText(online: String = "", limits: RelayLimits = usualLimits) -> String {
    """
    {"type":"welcome","id":"phone","created":true,"online":[\(online)],"minApp":"0.0.0","later":{"a":[1]},"limits":{\
    "messageBytes":\(limits.messageBytes),"bytesPerSecond":\(limits.bytesPerSecond),\
    "burstBytes":\(limits.burstBytes),"messagesPerSecond":\(limits.messagesPerSecond),\
    "burstMessages":\(limits.burstMessages),"later":1}}
    """
}

struct RelayEntryTests {
    private let vectors: RelayVectors
    private let identity: LinkIdentity
    private let challenge: String

    init() throws {
        vectors = try .load()
        identity = try LinkIdentity(
            link: cryptography.newAgreementKey(),
            relay: #require(SigningKey(vectors.keys.phone.seed.bytes)),
            cryptography: cryptography
        )
        challenge = #"{"type":"challenge","nonce":"\#(vectors.nonce.hex)"}"#
    }

    private func entry(_ entrant: RelayEntrant = .phone(version: "1.2.0"), build: String? = nil) -> RelayEntry {
        RelayEntry(
            address: vectors.address,
            room: vectors.room,
            entrant: entrant,
            build: build,
            identity: identity,
            cryptography: cryptography,
            at: .zero
        )
    }

    private func answer(_ entry: inout RelayEntry) throws -> [String: Any] {
        guard case .say(let text) = try entry.receive(challenge) else { return [:] }
        return try #require(try JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any])
    }

    @Test
    func challengeIsSignedAndTheWelcomeLetsIn() throws {
        var entry = entry()
        let auth = try answer(&entry)
        #expect(auth["type"] as? String == "auth")
        #expect(auth["role"] as? String == "phone")
        #expect(auth["app"] as? String == "1.2.0")
        #expect(auth["key"] as? String == vectors.keys.phone.public.hex)
        #expect(auth["create"] == nil)
        let signature = try #require((auth["signature"] as? String).flatMap { Signature(hex: $0) })
        let message = try #require(vectors.auth.first { $0.role == .phone }).message.bytes
        #expect(cryptography.isValid(signature, of: message, by: vectors.keys.phone.public))

        let machine = vectors.machineIds.mac
        guard case .entered(let welcome) = try entry.receive(welcomeText(online: "\"\(machine.hex)\"")) else {
            Issue.record("not let in")
            return
        }
        #expect(welcome.online == [.machine(machine)])
        #expect(welcome.created)
        #expect(welcome.limits == usualLimits)
    }

    @Test
    func macSaysWhichRoomToMake() throws {
        let pair = RoomCreation.pair(phone: vectors.keys.phone.public, owner: vectors.keys.owner.public)
        var forPair = entry(.machine(.mac(creating: pair)))
        let auth = try answer(&forPair)
        #expect(auth["role"] as? String == "mac")
        #expect(
            auth["create"] as? [String: String]
                == ["phone": vectors.keys.phone.public.hex, "owner": vectors.keys.owner.public.hex]
        )
        #expect(auth["app"] == nil)
        var forCode = entry(.machine(.mac(creating: .code)))
        #expect(try answer(&forCode)["create"] as? Bool == true)
        var server = entry(.machine(.server))
        #expect(try answer(&server)["role"] as? String == "server")
    }

    @Test(arguments: [
        ("0.16.0", "0.16.0"), ("0.16.1+4f2a91c", "0.16.1"), ("1", "1"), ("0.0.0", "0.0.0"), (nil, nil), ("", nil),
        ("dev", nil), ("1.2.3.4", nil), ("1..2", nil), ("123456", nil), ("1.2-beta", nil), ("\u{661}.0", nil),
    ])
    func machineNamesItsBuildAsTheRelayTakesIt(build: String?, named: String?) throws {
        for machine in [RelayMachine.mac(creating: nil), .server] {
            var entry = entry(.machine(machine), build: build)
            #expect(try answer(&entry)["build"] as? String == named)
        }
        var phone = entry(build: build)
        #expect(try answer(&phone)["build"] == nil)
    }

    @Test
    func unknownTypeIsSkipped() throws {
        var entry = entry()
        #expect(try entry.receive(#"{"type":"weather","value":[1,2]}"#) == .nothing)
        #expect(try !answer(&entry).isEmpty)
        #expect(try entry.receive(#"{"type":"unknown"}"#) == .nothing)
    }

    @Test
    func messageOutOfItsTurnIsAViolation() throws {
        var early = entry()
        #expect(throws: RelayEnd.violation) { try early.receive(welcomeText()) }
        var twice = entry()
        _ = try answer(&twice)
        #expect(throws: RelayEnd.violation) { try twice.receive(challenge) }
    }

    @Test(arguments: [
        "", "[]", "{}", #"{"type":1}"#, #"{"type":"challenge"}"#,
        #"{"type":"challenge","nonce":"\#(String(repeating: "A5", count: 32))"}"#,
        #"{"type":"challenge","nonce":"\#(String(repeating: "a5", count: 31))"}"#,
    ])
    func brokenChallengeIsAViolation(text: String) {
        var entry = entry()
        #expect(throws: RelayEnd.violation) { try entry.receive(text) }
    }

    @Test
    func limitsNothingCanPassAreAViolation() throws {
        var short = usualLimits
        short.messageBytes = 65535
        var still = usualLimits
        still.messagesPerSecond = 0
        for limits in [short, still] {
            var entry = entry()
            _ = try answer(&entry)
            #expect(throws: RelayEnd.violation) { try entry.receive(welcomeText(limits: limits)) }
        }
    }

    @Test
    func endOfThePairComesInsteadOfTheWelcome() throws {
        var entry = entry()
        _ = try answer(&entry)
        let text = """
            {"type":"closed","how":"removed","signature":"\(vectors.remove.signature)","phone":"\(vectors.pair.phone)",\
            "mac":"\(vectors.pair.mac)","owner":"\(vectors.pair.owner)"}
            """
        let closure = PairClosure(way: .removed, signature: vectors.remove.signature, keys: vectors.pair)
        #expect(try entry.receive(text) == .closed(closure))
    }

    @Test
    func requestsAreWhatTheRelayReads() throws {
        let key = vectors.keys.server.public
        let signature = vectors.remove.signature
        #expect(RelayRequest.servers([key]).text == #"{"keys":["\#(key)"],"type":"servers"}"#)
        #expect(RelayRequest.servers([]).text == #"{"keys":[],"type":"servers"}"#)
        #expect(RelayRequest.remove(signature).text == #"{"signature":"\#(signature)","type":"remove"}"#)
        #expect(RelayRequest.close(signature).text == #"{"signature":"\#(signature)","type":"close"}"#)
        #expect(RelayRequest.burn.text == #"{"type":"burn"}"#)
    }
}
