import DrakkarModel
import Foundation
import Testing

@testable import DrakkarLink

private struct Stand {
    let mac: LinkIdentity
    let owner = cryptography.newSigningKey()
    let link: PairingLink
    var pairing: MacPairing
    var now = ContinuousClock.now
    let phoneIdentity: LinkIdentity
    var phone: PhonePairing

    init(model: String = "iPhone 17") throws {
        mac = try newIdentity()
        (pairing, link) = MacPairing.make(for: mac, relay: "relay.test", at: now) { _ in true }
        phoneIdentity = try newIdentity()
        phone = try Self.phone(phoneIdentity, link, model: model)
    }

    static func phone(
        _ identity: LinkIdentity,
        _ link: PairingLink,
        model: String = "iPhone 17"
    ) throws -> PhonePairing {
        let push = try newIdentity().publicKeys.link
        return try PhonePairing(link: link, identity: identity, push: push, kind: .iPhone, model: model)
    }

    var answer: PairedMac {
        get throws {
            let server = try newIdentity().publicKeys
            return PairedMac(
                name: PlainLine("MacBook Pro"),
                relay: mac.publicKeys.relay,
                owner: try cryptography.publicKey(of: owner),
                servers: [PairedMac.Server(name: PlainLine("dev-1"), link: server.link, relay: server.relay)]
            )
        }
    }

    mutating func greet(_ phone: PhonePairing? = nil) -> MacPairing.Event? {
        pairing.receive((phone ?? self.phone).hello, at: now)
    }

    mutating func asked(_ phone: PhonePairing? = nil) throws -> MacPairing.Request {
        guard case .asked(let request) = greet(phone) else { throw NoiseError.misused }
        return request
    }

    mutating func connect() throws -> (envelope: Envelope, mac: PairedMac) {
        let request = try asked()
        let mac = try answer
        #expect(pairing.connect(request.id, at: now) == true)
        let envelope = pairing.answer(with: mac)
        return (try required(envelope), mac)
    }
}

struct PairingTests {
    @Test func bothShowOneCodeAndGetEachOthersKeys() throws {
        var stand = try Stand()
        let request = try stand.asked()
        #expect(request.code == stand.phone.code)
        #expect(request.link == stand.phoneIdentity.publicKeys.link)
        #expect(request.phone.relay == stand.phoneIdentity.publicKeys.relay)
        #expect(request.phone.model.text == "iPhone 17")
        let mac = try stand.answer
        #expect(stand.pairing.answer(with: mac) == nil)
        #expect(stand.pairing.connect(request.id, at: stand.now) == true)
        let answer = try required(stand.pairing.answer(with: mac))
        #expect(stand.phone.saved() == nil)
        #expect(stand.phone.receive(answer) == mac)
        let saved = try required(stand.phone.saved())
        #expect(stand.pairing.receive(saved, at: stand.now) == .saved)
        #expect(stand.greet() == nil)
    }

    @Test func codeIsFourDigitsOfTheHashInAContextOfItsOwn() {
        let codes = (0..<2000).map { number in
            PairingMessage.code(of: cryptography.sha256(Array("\(number)".utf8)), cryptography)
        }
        #expect(codes.allSatisfy { $0.utf8.count == 4 && $0.allSatisfy(\.isNumber) })
        #expect(codes.contains { $0.hasPrefix("0") } && codes.contains { !$0.hasPrefix("0") })
        #expect(Set(codes).count > 1500)
        let hash = Array(repeating: UInt8(3), count: 32)
        let bytes = cryptography.hkdf(salt: Array("drakkar-link/1/pair-code".utf8), secret: hash, byteCount: 8)
        let number = bytes.reduce(UInt64(0)) { $0 * 256 + UInt64($1) } % 10_000
        #expect(PairingMessage.code(of: hash, cryptography) == String(format: "%04d", Int(number)))
    }

    @Test func roomAndPrologueAreOfThisCode() throws {
        let stand = try Stand()
        let secret = stand.link.secret.revealed
        let expected = cryptography.hkdf(salt: Array("drakkar-link/1/pair-room".utf8), secret: secret, byteCount: 16)
        #expect(stand.phone.room.bytes == expected)
        #expect(PairingMessage.prologue(room) == Array("drakkar-link/1/pair".utf8) + room.bytes)
        #expect(stand.phone.entry.publicKeys.relay != stand.phoneIdentity.publicKeys.relay)
    }

    @Test func strangerIsNotAnswered() throws {
        var stand = try Stand()
        let identity = try newIdentity()
        let otherMac = PairingLink(mac: try newIdentity().publicKeys.link, secret: stand.link.secret, relay: "r")
        let otherSecret = PairingLink(
            mac: stand.link.mac,
            secret: PreSharedKey(leading: cryptography.randomBytes(32)),
            relay: "r"
        )
        #expect(try stand.greet(Stand.phone(identity, otherMac)) == nil)
        #expect(try stand.greet(Stand.phone(identity, otherSecret)) == nil)
        #expect(try stand.asked().code == stand.phone.code)
    }

    @Test func floodOfHellosCostsLittleAndLeavesTheCodeShown() throws {
        let counting = TestCryptography()
        var stand = try Stand()
        let link: PairingLink
        (stand.pairing, link) = MacPairing.make(
            for: stand.mac,
            relay: "relay.test",
            at: stand.now,
            cryptography: counting
        ) { _ in true }
        stand.phone = try Stand.phone(stand.phoneIdentity, link)
        let request = try stand.asked()
        let hello = stand.phone.hello
        let garbage = Envelope(
            .handshake,
            machine: hello.machine,
            channel: hello.channel,
            body: Array(repeating: 7, count: hello.body.count)
        )
        func cost(of count: Int) -> Int {
            let before = counting.agreementCount
            for _ in 0..<count {
                let event = stand.pairing.receive(garbage, at: stand.now)
                #expect(event == nil)
            }
            return counting.agreementCount - before
        }
        stand.now += .seconds(60)
        let flood = cost(of: 1000)
        stand.now += .seconds(1)
        let one = cost(of: 1)
        #expect(one > 0 && flood == HandshakeAllowance.atOnce * one)

        #expect(request.code == stand.phone.code)
        #expect(stand.pairing.connect(request.id, at: stand.now) == true)
        let mac = try stand.answer
        let answer = try required(stand.pairing.answer(with: mac))
        #expect(stand.phone.receive(answer) == mac)
    }

    @Test func firstPhoneKeepsTheCode() throws {
        var stand = try Stand()
        let request = try stand.asked()
        let second = try Stand.phone(try newIdentity(), stand.link)
        #expect(stand.greet(second) == nil)
        #expect(stand.pairing.receive(second.goodbye, at: stand.now) == nil)
        #expect(stand.pairing.connect(request.id, at: stand.now) == true)
        #expect(stand.greet(second) == nil)
        let mac = try stand.answer
        let answer = try required(stand.pairing.answer(with: mac))
        #expect(stand.greet(second) == nil)
        #expect(stand.phone.receive(answer) == mac)
    }

    @Test func phoneWithKeysNoPairCanHaveDoesNotTakeTheCode() throws {
        var stand = try Stand()
        let (bad, good) = (try newIdentity(), try newIdentity())
        let link: PairingLink
        (stand.pairing, link) = MacPairing.make(for: stand.mac, relay: "r", at: stand.now) {
            $0.relay != bad.publicKeys.relay
        }
        #expect(try stand.greet(Stand.phone(bad, link)) == nil)
        #expect(try stand.asked(try Stand.phone(good, link)).link == good.publicKeys.link)
    }

    @Test func phoneTheNetworkCutAsksAgain() throws {
        var stand = try Stand()
        let first = try stand.asked()
        #expect(stand.greet() == nil)
        let again = try Stand.phone(stand.phoneIdentity, stand.link)
        let second = try stand.asked(again)
        #expect(second.code == again.code && second.id != first.id)
        #expect(stand.pairing.connect(first.id, at: stand.now) == false)
        #expect(stand.pairing.connect(second.id, at: stand.now) == true)
        #expect(stand.pairing.connect(second.id, at: stand.now) == false)
    }

    @Test func connectedPhoneGetsItsAnswerAgainWithoutAQuestion() throws {
        var stand = try Stand()
        let push = try newIdentity().publicKeys.link
        func phone() throws -> PhonePairing {
            let identity = stand.phoneIdentity
            return try PhonePairing(link: stand.link, identity: identity, push: push, kind: .iPhone, model: "iPhone 17")
        }
        stand.phone = try phone()
        let (answer, mac) = try stand.connect()
        #expect(stand.greet() == .send(answer))
        var again = try phone()
        guard case .send(let other) = stand.greet(again) else {
            Issue.record("no answer")
            return
        }
        #expect(again.receive(other) == mac)
        let saved = try required(again.saved())
        #expect(stand.pairing.receive(saved, at: stand.now) == .saved)
    }

    @Test func connectedPhoneCannotChangeWhatWasConnected() throws {
        var stand = try Stand()
        _ = try stand.connect()
        // The same phone's key, but with another key for its notifications.
        #expect(try stand.greet(Stand.phone(stand.phoneIdentity, stand.link)) == nil)
        let otherRelay = try LinkIdentity(
            link: stand.phoneIdentity.link,
            relay: cryptography.newSigningKey(),
            cryptography: cryptography
        )
        #expect(try stand.greet(Stand.phone(otherRelay, stand.link)) == nil)
    }

    @Test func endedCodeAnswersNobody() throws {
        for step in 0..<3 {
            var stand = try Stand()
            var request: UUID?
            if step > 0 { request = try stand.asked().id }
            if step > 1 { #expect(try stand.pairing.connect(#require(request), at: stand.now) == true) }
            stand.pairing.end()
            #expect(stand.greet() == nil)
            #expect(try stand.greet(Stand.phone(stand.phoneIdentity, stand.link)) == nil)
            #expect(stand.pairing.connect(request ?? UUID(), at: stand.now) == false)
            #expect(try stand.pairing.answer(with: stand.answer) == nil)
        }
    }

    @Test func codeLastsFiveMinutes() throws {
        var stand = try Stand()
        let start = stand.now
        stand.now = start + .seconds(299)
        let request = try stand.asked()
        #expect(stand.pairing.connect(request.id, at: start + .seconds(300)) == false)
        #expect(stand.pairing.receive(stand.phone.hello, at: start + .seconds(300)) == nil)
        #expect(stand.pairing.connect(request.id, at: stand.now) == false)
    }

    @Test func phoneThatCancelsEndsTheCode() throws {
        var stand = try Stand()
        #expect(stand.pairing.receive(stand.phone.goodbye, at: stand.now) == nil)
        _ = try stand.asked()
        #expect(stand.pairing.receive(stand.phone.goodbye, at: stand.now) == .left)
        #expect(stand.greet() == nil)
    }

    @Test func everyChangedByteIsRefused() throws {
        var stand = try Stand()
        func changed(_ envelope: Envelope) -> [Envelope] {
            envelope.body.indices.map { index in
                var body = envelope.body
                body[index] ^= 1
                return Envelope(envelope.kind, machine: envelope.machine, channel: envelope.channel, body: body)
            } + [
                Envelope(
                    envelope.kind,
                    machine: envelope.machine,
                    channel: envelope.channel,
                    body: envelope.body.dropLast()
                ),
                Envelope(
                    envelope.kind,
                    machine: envelope.machine,
                    channel: envelope.channel,
                    body: envelope.body + [0]
                ),
            ]
        }
        for (index, hello) in changed(stand.phone.hello).enumerated() {
            var pairing = stand.pairing
            #expect(pairing.receive(hello, at: stand.now) == nil)
            if index < 5 { stand.pairing = pairing }
        }
        let (answer, mac) = try stand.connect()
        for answer in changed(answer) { #expect(stand.phone.receive(answer) == nil) }
        #expect(stand.phone.receive(answer) == mac)
        let saved = try required(stand.phone.saved())
        for saved in changed(saved) { #expect(stand.pairing.receive(saved, at: stand.now) == nil) }
        #expect(stand.pairing.receive(saved, at: stand.now) == .saved)
    }

    @Test func answerOfAnotherMacIsRefused() throws {
        var (stand, other) = (try Stand(), try Stand())
        let (_, answer) = (try stand.connect(), try other.connect().envelope)
        let moved = Envelope(
            .handshake,
            machine: answer.machine,
            channel: stand.phone.hello.channel,
            body: answer.body
        )
        #expect(stand.phone.receive(moved) == nil)
    }

    @Test func answerWithKeysThatRepeatIsRefused() throws {
        for repeated in 0..<3 {
            var stand = try Stand()
            let good = try stand.answer
            let own = stand.phoneIdentity.publicKeys.relay
            let bad = PairedMac(
                name: good.name,
                relay: repeated == 0 ? own : good.relay,
                owner: repeated == 1 ? good.relay : good.owner,
                servers: repeated == 2 ? good.servers + good.servers : good.servers
            )
            let request = try stand.asked()
            #expect(stand.pairing.connect(request.id, at: stand.now) == true)
            let answer = try required(stand.pairing.answer(with: bad))
            #expect(stand.phone.receive(answer) == nil)
        }
    }

    @Test func namesOfTheOtherSideAreMadePlain() throws {
        var stand = try Stand(model: "iPhone\n\u{1B}[2J\u{202E}" + String(repeating: "x", count: 300))
        let name = try stand.asked().phone.model.text
        #expect(name.count == 64 && name.hasPrefix("iPhone \u{241B}[2J\u{FFFD}x"))
    }

    @Test func phoneTellsWhyTheCodeEnded() throws {
        var phone = try Stand().phone
        #expect(phone.next(after: .refused(.alreadyUsed)) == .over(.usedByAnother))
        #expect(phone.next(after: .refused(.unknownRoom)) == .over(.expired))
        #expect(phone.next(after: .refused(.updateRequired)) == .over(.updateRequired))
        phone.entered()
        #expect(phone.next(after: .refused(.closed)) == .enterNow)
        #expect(phone.next(after: .refused(.alreadyUsed)) == .over(.cancelledOnMac))
        #expect(phone.next(after: .refused(.unknownRoom)) == .over(.expired))
        #expect(phone.next(after: .lost) == .enterLater)
    }
}

struct WindowProofTests {
    private let owner = SigningKey(leading: Array(repeating: 5, count: 32))

    private func proof(
        host: String = "host",
        run: UInt8 = 1,
        connection: UInt8 = 2,
        challenge: UInt8 = 3
    ) throws -> WindowProof {
        func id(_ byte: UInt8) throws -> UUID {
            let digits = String(repeating: String(format: "%02x", byte), count: 4)
            return try #require(UUID(uuidString: "\(digits)-0000-0000-0000-000000000000"))
        }
        return WindowProof(
            hostId: host,
            run: try id(run),
            connection: try id(connection),
            challenge: Challenge(leading: Array(repeating: challenge, count: 32))
        )
    }

    @Test func proofIsSignedOverTheseBytes() throws {
        let proof = try proof()
        let bytes = SignedStatement.windowProof(proof, cryptography: cryptography)
        #expect(bytes.count == 118)
        #expect(
            bytes == Array("drakkar-window-proof/1".utf8) + cryptography.sha256(Array("host".utf8))
                + [1, 1, 1, 1] + Array(repeating: 0, count: 12) + [2, 2, 2, 2] + Array(repeating: 0, count: 12)
                + Array(repeating: 3, count: 32)
        )
    }

    @Test func proofIsGoodOnlyForItsConnectionAndOwner() throws {
        let known = try cryptography.publicKey(of: owner)
        let signature = try proof().signature(by: owner, cryptography: cryptography)
        #expect(try proof().isGenuine(signature, by: known, cryptography: cryptography))
        for other in [
            try proof(host: "other"), try proof(run: 9), try proof(connection: 9), try proof(challenge: 9),
        ] { #expect(!other.isGenuine(signature, by: known, cryptography: cryptography)) }
        let stranger = try newIdentity().publicKeys.relay
        #expect(try !proof().isGenuine(signature, by: stranger, cryptography: cryptography))
    }
}
