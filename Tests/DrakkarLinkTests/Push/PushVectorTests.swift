import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

@testable import DrakkarLink

private struct PushVectors: Decodable {
    struct Key: Decodable {
        var `private`: HexBytes
        var `public`: AgreementPublicKey
    }

    struct Keys: Decodable {
        var machineLink: Key
        var devicePush: Key
        var ephemeral: Key
    }

    struct Seal: Decodable {
        var message: String
        var sealed: HexBytes
    }

    struct Collapse: Decodable {
        var key: String
        var collapse: CollapseID
    }

    struct Body: Decodable {
        var act: String
        var lifetime: Int
        var collapse: CollapseID
        var sealed: HexBytes
        var body: HexBytes
    }

    struct EnvelopeVector: Decodable {
        var machine: MachineID
        var channel: ChannelNumber
        var bytes: HexBytes
    }

    struct Reply: Decodable {
        var text: String
        var channel: ChannelNumber
        var result: String
    }

    struct Token: Decodable {
        var token: HexBytes?
        var environment: String?
        var text: String
    }

    var keys: Keys
    var room: RoomNumber
    var host: HostID
    var messages: [String: String]
    var seals: [Seal]
    var collapses: [Collapse]
    var bodies: [Body]
    var envelope: EnvelopeVector
    var replies: [Reply]
    var tokens: [Token]
    var tokenKept: String
}

struct PushVectorTests {
    private let vectors: PushVectors
    private let machine: AgreementKey
    private let device: AgreementKey

    init() throws {
        vectors = try fixture("push-vectors.json", as: PushVectors.self)
        machine = try #require(AgreementKey(vectors.keys.machineLink.private.bytes))
        device = try #require(AgreementKey(vectors.keys.devicePush.private.bytes))
    }

    @Test func sealsAreThoseOfTheVectors() throws {
        #expect(vectors.seals.count == 2)
        for vector in vectors.seals {
            let text = Array(try #require(vectors.messages[vector.message]).utf8)
            let ephemeral = try #require(AgreementKey(vectors.keys.ephemeral.private.bytes))
            let sealing = PushSeal(room: vectors.room, cryptography: TestCryptography(ephemerals: [ephemeral]))
            #expect(try sealing.seal(text, from: machine, to: vectors.keys.devicePush.public) == vector.sealed.bytes)
            let seal = PushSeal(room: vectors.room)
            #expect(try seal.open(vector.sealed.bytes, from: vectors.keys.machineLink.public, with: device) == text)
            #expect(vector.sealed.bytes.count == text.count + PushSeal.overhead)
        }
    }

    @Test func aSealOpensOnlyWholeInItsRoomFromItsMachine() throws {
        let sealed = vectors.seals[0].sealed.bytes
        let sender = vectors.keys.machineLink.public
        let seal = PushSeal(room: vectors.room)
        func refused(_ body: () throws(CryptographyFailure) -> [UInt8]) {
            #expect(throws: CryptographyFailure.self) { try body() }
        }
        for index in [0, 31, 32, sealed.count - 1] {
            var broken = sealed
            broken[index] ^= 1
            refused { () throws(CryptographyFailure) in try seal.open(broken, from: sender, with: device) }
        }
        refused { () throws(CryptographyFailure) in try seal.open([], from: sender, with: device) }
        refused { () throws(CryptographyFailure) in
            try seal.open(sealed.dropLast(), from: sender, with: device)
        }
        refused { () throws(CryptographyFailure) in
            try seal.open(sealed, from: vectors.keys.devicePush.public, with: device)
        }
        refused { () throws(CryptographyFailure) in try seal.open(sealed, from: sender, with: machine) }
        refused { () throws(CryptographyFailure) in
            try PushSeal(room: room).open(sealed, from: sender, with: device)
        }
    }

    @Test func messagesAreReadAndWrittenAsInTheVectors() throws {
        #expect(vectors.messages.count == 10)
        for (name, text) in vectors.messages {
            let message = try JSONDecoder().decode(PushMessage.self, from: Data(text.utf8))
            #expect(message.host == vectors.host)
            #expect(message.json(within: PushSeal.mostBytes) == Array(text.utf8), "\(name)")
        }
    }

    @Test func collapsesAreThoseOfTheVectors() {
        for vector in vectors.collapses {
            #expect(CollapseID(of: vector.key, host: vectors.host, cryptography: cryptography) == vector.collapse)
            let other = HostID(rawValue: "another")
            #expect(CollapseID(of: vector.key, host: other, cryptography: cryptography) != vector.collapse)
        }
    }

    @Test func bodiesAndTheEnvelopeAreThoseOfTheVectors() throws {
        for vector in vectors.bodies {
            let act: PushBody.Act =
                vector.act == "show"
                ? .show(lifetime: .seconds(vector.lifetime), collapse: vector.collapse) : .withdraw
            let body = try #require(PushBody(act, sealed: vector.sealed.bytes))
            #expect(body.bytes == vector.body.bytes)
            #expect(PushBody(vector.body.bytes) == body)
        }
        let vector = vectors.envelope
        let body = try #require(PushBody(vectors.bodies[1].body.bytes))
        let envelope = Envelope(.push, machine: vector.machine, channel: vector.channel, body: body.bytes)
        #expect(envelope.bytes == vector.bytes.bytes)
        #expect(Envelope(vector.bytes.bytes) == envelope)
    }

    @Test func repliesAndTokensAreThoseOfTheVectors() throws {
        for vector in vectors.replies {
            let reply = PushReply(channel: vector.channel, result: PushReply.Result(rawValue: vector.result))
            #expect(try RelayReply(vector.text) == .push(reply))
        }
        #expect(try RelayReply(vectors.tokenKept) == .tokenKept(true))
        for vector in vectors.tokens {
            let environment = vector.environment.flatMap(PushToken.Environment.init(rawValue:))
            let token = vector.token.flatMap { bytes in
                environment.map { PushToken(bytes.bytes, environment: $0) }
            }
            #expect(RelayRequest.pushToken(token).text == vector.text)
        }
    }
}

struct PushBodyTests {
    private let collapse = CollapseID(leading: pattern(16))

    @Test func anotherVersionActOrLengthIsNotRead() throws {
        let body = try #require(PushBody(.show(lifetime: .seconds(60), collapse: collapse), sealed: [1, 2, 3]))
        #expect(PushBody(body.bytes) == body)
        for (index, value) in [(0, UInt8(0)), (0, 2), (1, 2)] {
            var bytes = body.bytes
            bytes[index] = value
            #expect(PushBody(bytes) == nil)
        }
        #expect(PushBody(Array(body.bytes.prefix(21))) == nil)
    }

    @Test func theLongestSealFitsAndNoMore() throws {
        #expect(PushBody(.withdraw, sealed: pattern(2800)) != nil)
        #expect(PushBody(.withdraw, sealed: pattern(2801)) == nil)
        #expect(PushSeal.mostBytes == 2752)
        let sealed = try PushSeal(room: room).seal(
            pattern(PushSeal.mostBytes),
            from: cryptography.newAgreementKey(),
            to: newIdentity().publicKeys.link
        )
        #expect(sealed.count == PushBody.mostSealedBytes)
    }

    @Test func aResultOfANewerRelayIsRead() throws {
        let text = #"{"type":"push","channel":"0102030405060708","result":"held","extra":1}"#
        guard case .push(let reply) = try RelayReply(text) else {
            Issue.record("not read as a push")
            return
        }
        #expect(reply.result.rawValue == "held")
    }
}
