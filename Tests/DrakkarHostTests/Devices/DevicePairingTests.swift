import DrakkarLink
import DrakkarModel
import DrakkarProtocol
import DrakkarRelayStandIns
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarHost

@Suite(.hangGuard)
struct DevicePairingTests {
    @Test func macWithoutADeviceAsksNoKeychainAndOpensNoSocket() async throws {
        let mac = try await MacWithDevices()
        try await mac.call(.unlock)
        let claim = DeviceWindowClaim(
            hostId: HostID(rawValue: "h"),
            run: UUID(),
            connection: UUID(),
            challenge: String(repeating: "0", count: 64)
        )
        await #expect(throws: HostError.refused(.noDeviceKeys)) {
            let _: DeviceSignature = try await mac.window.devices(.proveWindow(claim))
        }
        #expect(try await mac.state == DevicesState())
        await mac.host.engine.stop()
        #expect(mac.keys.reads.isEmpty && mac.network.dials.isEmpty)
    }

    @Test func deviceIsPairedAndCallsTheMac() async throws {
        let folder = try TempFolder()
        let mac = try await MacWithDevices(folder: folder.url)
        try await mac.call(.setServers([try .new("dev-1")]))
        let phone = try mac.phone()
        let paired = try await mac.pair(phone)
        #expect(paired.mac.name.text == "MacBook Pro" && paired.mac.servers.map(\.name.text) == ["dev-1"])
        #expect(mac.keys.writes == 1 && mac.keys.reads == [true])
        let device = try #require(try await mac.state.devices.first)
        #expect(device.id == paired.id && device.name == "iPhone 17" && !device.isConnected && device.lastSeen == nil)
        #expect(try mac.codeRelay(paired.link).isBurned)
        #expect(await eventually { try mac.relay(of: paired).servers == paired.mac.servers.map(\.relay) })

        let (connection, client) = try await mac.client(of: paired)
        _ = try await HostPower(client: client).status()
        #expect(await mac.isState { $0.devices.first?.isConnected == true && $0.devices.first?.lastSeen != nil })
        await connection.close()
        #expect(await mac.isState { $0.devices.first?.isConnected == false })

        let file = folder.url.appending(path: "devices.json")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path(percentEncoded: false))[.posixPermissions]
        #expect(mode as? Int == 0o600)
        let again = try await mac.pair(try mac.phone())
        #expect(mac.keys.writes == 1 && again.mac.owner == paired.mac.owner && again.id != paired.id)
    }

    @Test(arguments: [(DeviceKind.iPad, "iPad"), (DeviceKind(rawValue: "Vision\nPro\u{7}"), "device")])
    func kindOfTheDeviceStaysWithItsPair(kind: DeviceKind, word: String) async throws {
        let folder = try TempFolder()
        let mac = try await MacWithDevices(folder: folder.url)
        let phone = try mac.phone("Tablet", kind: kind)
        let link = try await mac.begin()
        async let answer = phone.pair(with: link)
        let request = try await mac.request(of: phone)
        guard case .asking(_, _, kind, "Tablet", _) = try await mac.state.pairing else {
            Issue.record("The Mac does not show the device")
            return
        }
        try await mac.call(.connect(request: request))
        _ = try await answer.get()
        await mac.host.engine.stop()
        let again = try await mac.restarted(in: folder.url)
        let device = try #require(try await again.state.devices.first)
        #expect(device.kind == kind && device.kind.word == word && !kind.rawValue.contains("\n"))
        try await again.call(.remove(device: device.id))
        #expect(try await again.state.leaving.first?.kind == kind)
    }

    @Test func nothingIsSaidBeforeConnect() async throws {
        let mac = try await MacWithDevices()
        let link = try await mac.begin()
        let relay = try mac.codeRelay(link)
        let phone = try mac.phone()
        let pairing = Task { try await phone.pair(with: link) }
        _ = try await mac.request(of: phone)
        #expect(relay.requests.isEmpty && relay.bytesToPhone == 0)
        #expect(mac.network.rooms.count == 1)
        try await mac.call(.cancel)
        #expect(try await pairing.value == .failure(.cancelledOnMac))
        #expect(relay.bytesToPhone == 0 && mac.network.rooms.count == 1)
    }

    @Test func secondPhoneHearsThatTheCodeIsUsed() async throws {
        let mac = try await MacWithDevices()
        let link = try await mac.begin()
        let (first, second) = (try mac.phone(), try mac.phone("Other"))
        async let answer = first.pair(with: link)
        let request = try await mac.request(of: first)
        #expect(try await second.pair(with: link) == .failure(.usedByAnother))
        try await mac.call(.connect(request: request))
        _ = try await answer.get()
        #expect(try await mac.state.devices.map(\.name) == ["iPhone 17"])
    }

    private struct Asked {
        let phone: PhoneStandIn
        let link: String
        let request: UUID
        let pairing: Task<Result<PairedMac, PhonePairing.End>, any Error>
    }

    private func ask(_ mac: MacWithDevices, at window: HostClient) async throws -> Asked {
        let code: DeviceCode = try await window.devices(.begin)
        let phone = try mac.phone()
        let pairing = Task { try await phone.pair(with: code.link.revealed) }
        let request = try await mac.request(of: phone)
        return Asked(phone: phone, link: code.link.revealed, request: request, pairing: pairing)
    }

    private func expectNobody(_ asked: Asked, on mac: MacWithDevices, _ end: PhonePairing.End) async throws {
        #expect(try await asked.pairing.value == .failure(end))
        await #expect(throws: HostError.refused(.requestIsOver)) {
            try await mac.call(.connect(request: asked.request))
        }
        #expect(try await mac.state.devices.isEmpty)
    }

    enum Burning: CaseIterable, Sendable {
        case cancel, newCode, windowGone, phoneCancels
    }

    @Test(arguments: Burning.allCases)
    func codeBurns(by burning: Burning) async throws {
        let mac = try await MacWithDevices()
        let window = try await MacWithDevices.client(of: mac.host, as: .window)
        let asked = try await ask(mac, at: window)
        switch burning {
        case .cancel: try await mac.call(.cancel)
        case .newCode: _ = try await mac.begin()
        case .windowGone: await window.disconnect()
        case .phoneCancels: await asked.phone.cancel()
        }
        #expect(
            await mac.isState { state in
                switch (burning, state.pairing) {
                case (.newCode, .waiting), (.phoneCancels, .over(.cancelledOnDevice)): true
                case (.cancel, .over(.cancelled)), (.windowGone, .over(.cancelled)): true
                default: false
                }
            }
        )
        #expect(await eventually { try mac.codeRelay(asked.link).isBurned })
        try await expectNobody(asked, on: mac, .cancelledOnMac)
    }

    enum Clock: CaseIterable, Sendable {
        case ofTheMac, ofTheRelay, ofTheRelayWhileTheMacIsAway
    }

    @Test(arguments: Clock.allCases)
    func codeIsOver(by clock: Clock) async throws {
        let mac = try await MacWithDevices()
        let asked = try await ask(mac, at: mac.window)
        let relay = try mac.codeRelay(asked.link)
        switch clock {
        case .ofTheMac:
            mac.clock.advance(by: MacPairing.lifetime)
            #expect(await eventually { mac.pauses.durations.contains(MacPairing.lifetime) })
            mac.pauses.endLast()
        case .ofTheRelay: relay.expire()
        case .ofTheRelayWhileTheMacIsAway:
            mac.network.goDown()
            relay.expire()
        }
        #expect(
            await mac.isState { state in
                mac.network.comeBack()
                return state.pairing == .over(.expired)
            }
        )
        // The Mac left without a word: burned, the code would look cancelled to the phone.
        #expect(await eventually { relay.memberCount == (clock == .ofTheMac ? 1 : 0) })
        // A Mac that asked for the room again would have made it anew.
        #expect(!relay.isBurned && relay.isMade == (clock == .ofTheMac))
        relay.expire()
        try await expectNobody(asked, on: mac, .expired)
    }

    @Test func onlyTheRequestOnTheScreenIsConnected() async throws {
        let mac = try await MacWithDevices()
        await #expect(throws: HostError.refused(.requestIsOver)) { try await mac.call(.connect(request: UUID())) }
        let link = try await mac.begin()
        await #expect(throws: HostError.refused(.requestIsOver)) { try await mac.call(.connect(request: UUID())) }
        let phone = try mac.phone()
        async let answer = phone.pair(with: link)
        let request = try await mac.request(of: phone)
        await #expect(throws: HostError.refused(.requestIsOver)) { try await mac.call(.connect(request: UUID())) }
        try await mac.call(.connect(request: request))
        await #expect(throws: HostError.refused(.requestIsOver)) { try await mac.call(.connect(request: request)) }
        _ = try await answer.get()
        #expect(try await mac.state.devices.count == 1)
    }

    @Test func codeForTheNextDeviceLeavesTheOneJustConnected() async throws {
        let gate = Latch(isOpen: true)
        let mac = try await MacWithDevices(network: FakeRelayNetwork(gate: gate))
        let link = try await mac.begin()
        let (one, two) = (try mac.phone("One"), try mac.phone("Two"))
        async let first = one.pair(with: link)
        let request = try await mac.request(of: one)
        gate.close()
        try await mac.call(.connect(request: request))
        let beginning = Task { try await mac.begin() }
        #expect(await eventually { Set(mac.network.dials.map(\.room)).count == 3 })
        #expect(one.answer == nil)
        gate.open()
        _ = try await first.get()
        let next = try await beginning.value
        async let second = two.pair(with: next)
        try await mac.call(.connect(request: try await mac.request(of: two)))
        _ = try await second.get()
        #expect(try await mac.state.devices.map(\.name) == ["One", "Two"])
    }

    enum Spoiling: CaseIterable, Sendable {
        case ownLink, linkOfAnother, pushOfAnother, linkOfTheMac, linkOfAServer, relayOfAServer
    }

    @Test(arguments: Spoiling.allCases)
    func phoneThatWouldSpoilTheListIsNotShown(_ spoiling: Spoiling) async throws {
        let cryptography = SwiftCryptography()
        let mac = try await MacWithDevices()
        let (server, own) = (try LinkIdentity.new(cryptography), try LinkIdentity.new(cryptography))
        let keys = server.publicKeys
        try await mac.call(
            .setServers([DeviceServer(id: "s", name: "dev-1", link: keys.link.hex, relay: keys.relay.hex)])
        )
        let paired = try await mac.pair(try mac.phone())
        func phone(link: AgreementKey? = nil, relay: SigningKey? = nil, push: AgreementPublicKey? = nil) throws
            -> PhoneStandIn
        {
            let identity = try LinkIdentity(
                link: link ?? own.link,
                relay: relay ?? own.relay,
                cryptography: cryptography
            )
            return try mac.phone("Other", identity: identity, push: push)
        }
        let other =
            switch spoiling {
            case .ownLink: try phone(push: own.publicKeys.link)
            case .linkOfAnother: try phone(link: paired.phone.identity.link)
            case .pushOfAnother: try phone(push: paired.phone.push)
            case .linkOfTheMac: try phone(push: try PairingLink(paired.link, relays: [FakeRelay.address]).mac)
            case .linkOfAServer: try phone(push: keys.link)
            case .relayOfAServer: try phone(relay: server.relay)
            }
        let link = try await mac.begin()
        let pairing = Task { try await other.pair(with: link) }
        #expect(await eventually { mac.platform.errors.contains { $0.contains("is not shown") } })
        guard case .waiting = try await mac.state.pairing else {
            Issue.record("The Mac shows the device")
            return
        }
        pairing.cancel()
        let next = try await mac.pair(try mac.phone())
        #expect(try await mac.state.devices.map(\.id) == [paired.id, next.id])
    }

    @Test func macPairsNoMoreDevicesThanItsServersKeep() async throws {
        let cryptography = SwiftCryptography()
        func key() throws -> SigningPublicKey { try LinkIdentity.new(cryptography).publicKeys.relay }
        let folder = try TempFolder()
        var book = DeviceBook()
        for _ in 0..<DeviceLimits.devices {
            let keys = PairKeys(phone: try key(), mac: try key(), owner: try key())
            book.pairs.append(
                DeviceBook.Pair(
                    name: PlainLine("iPhone"),
                    kind: .iPhone,
                    room: keys.room(cryptography),
                    keys: keys,
                    link: try LinkIdentity.new(cryptography).publicKeys.link,
                    push: try LinkIdentity.new(cryptography).publicKeys.link,
                    addedAt: Timestamp(rawValue: 1)
                )
            )
        }
        #expect(DeviceBookFile(folder: folder.url, log: .silent).write(book))
        let mac = try await MacWithDevices(folder: folder.url)
        await #expect(throws: HostError.refused(.tooManyDevices)) { _ = try await mac.begin() }
        try await mac.call(.remove(device: try #require(book.pairs.first).device.rawValue))
        await #expect(throws: HostError.refused(.deviceKeysLost)) { _ = try await mac.begin() }
    }

    enum Meanwhile: CaseIterable, Sendable {
        case nothing, cancel, newCode, windowGone
    }

    @Test(arguments: Meanwhile.allCases)
    func phoneThatLostItsAnswerGetsItAgain(_ meanwhile: Meanwhile) async throws {
        let mac = try await MacWithDevices()
        let window = try await MacWithDevices.client(of: mac.host, as: .window)
        let code: DeviceCode = try await window.devices(.begin)
        let link = code.link.revealed
        let phone = try mac.phone()
        async let lost = phone.pair(with: link, keepsAnswer: false)
        try await mac.call(.connect(request: try await mac.request(of: phone)))
        let first = try await lost.get()
        switch meanwhile {
        case .nothing: break
        case .cancel: try await mac.call(.cancel)
        case .newCode: _ = try await mac.begin()
        case .windowGone:
            let connections = await mac.host.engine.connectionCount
            await window.disconnect()
            #expect(await eventually { await mac.host.engine.connectionCount < connections })
        }
        #expect(try !mac.codeRelay(link).isBurned)
        // As the same app does it: the relay knows it by the key of its entry.
        #expect(try await phone.pairAgain().get() == first)
        #expect(await eventually { try mac.codeRelay(link).isBurned })
        #expect(try await mac.state.devices.count == 1)
    }

    @Test(arguments: [false, true])
    func removedDeviceGetsNoAnswerByItsCode(afterTheNextCode: Bool) async throws {
        let mac = try await MacWithDevices()
        let link = try await mac.begin()
        let phone = try mac.phone()
        async let lost = phone.pair(with: link, keepsAnswer: false)
        try await mac.call(.connect(request: try await mac.request(of: phone)))
        _ = try await lost.get()
        let next = afterTheNextCode ? try await mac.begin() : nil
        let id = try #require(try await mac.state.devices.first?.id)
        try await mac.call(.remove(device: id))
        #expect(await eventually { try mac.codeRelay(link).isBurned })
        #expect(try await phone.pairAgain() == .failure(.cancelledOnMac))
        guard let next else { return }
        let second = try mac.phone("Second")
        async let answer = second.pair(with: next)
        try await mac.call(.connect(request: try await mac.request(of: second)))
        _ = try await answer.get()
        #expect(try await mac.state.devices.map(\.name) == ["Second"])
    }

    @Test func codeIsNotShownWithoutTheRelay() async throws {
        let mac = try await MacWithDevices()
        mac.network.goDown()
        await #expect(throws: HostError.refused(.relayNotReached)) { _ = try await mac.begin() }
        #expect(try await mac.state.pairing == nil)
        mac.network.comeBack()
        _ = try await mac.pair(try mac.phone())
    }

    @Test func aMacTooOldForTheRelaySaysSoAndComesBackByItself() async throws {
        let mac = try await MacWithDevices()
        let paired = try await mac.pair(try mac.phone())
        mac.network.require(build: "0.17.0")
        try mac.relay(of: paired).dropMembers()
        let hour = Duration.seconds(3600)
        #expect(
            await eventually {
                if let last = mac.pauses.durations.last, last < hour { mac.pauses.endLast() }
                return try await mac.state.trouble == .updateRequired
            }
        )
        #expect(await eventually { mac.pauses.durations.last.map { $0 >= hour } == true })
        await #expect(throws: HostError.refused(.drakkarTooOld)) { _ = try await mac.begin() }
        #expect(try await mac.state.devices.count == 1)

        mac.network.require(build: nil)
        mac.pauses.endLast()
        #expect(await mac.isState { $0.trouble == nil })
        _ = try await mac.client(of: paired)
    }

    @Test func aMacTooOldForTheRelayCannotPairItsFirstDevice() async throws {
        let mac = try await MacWithDevices()
        mac.network.require(build: "0.17.0")
        await #expect(throws: HostError.refused(.drakkarTooOld)) { _ = try await mac.begin() }
        #expect(try await mac.state.trouble == .updateRequired)
        mac.network.require(build: nil)
        _ = try await mac.pair(try mac.phone())
        #expect(try await mac.state.trouble == nil)
    }

    @Test func codeSurvivesACutNetwork() async throws {
        let mac = try await MacWithDevices()
        let link = try await mac.begin()
        let phone = try mac.phone()
        let relay = try mac.codeRelay(link)
        mac.network.goDown()
        #expect(relay.memberCount == 0)
        #expect(
            await eventually {
                mac.network.comeBack()
                return relay.memberCount == 1
            }
        )
        async let answer = phone.pair(with: link)
        let request = try await mac.request(of: phone)
        relay.dropMembers()
        #expect(
            await eventually {
                mac.network.change()
                return relay.memberCount == 2
            }
        )
        guard case .asking(request, phone.code, _, _, _) = try await mac.state.pairing else {
            Issue.record("another request")
            return
        }
        try await mac.call(.connect(request: request))
        _ = try await answer.get()
    }

    @Test func beginningTwiceLeavesOneCodeAndMakesKeysOnce() async throws {
        let gate = Latch()
        let mac = try await MacWithDevices(keys: FakeDeviceKeys(gate: gate))
        let first = Task { try await mac.begin() }
        #expect(await eventually { mac.keys.reads.count == 1 })
        let second = Task { try await mac.begin() }
        for _ in 0..<50 { await Task.yield() }
        gate.open()
        await #expect(throws: HostError.cancelled) { _ = try await first.value }
        let link = try await second.value
        #expect(mac.keys.writes == 1 && mac.network.rooms.count == 1)
        #expect(try !mac.codeRelay(link).isBurned)
    }

    @Test func windowThatLeavesWhileKeychainAsksGetsNoCode() async throws {
        let gate = Latch()
        let mac = try await MacWithDevices(keys: FakeDeviceKeys(gate: gate))
        let window = try await MacWithDevices.client(of: mac.host, as: .window)
        let beginning = Task { let _: DeviceCode = try await window.devices(.begin) }
        #expect(await eventually { mac.keys.reads.count == 1 })
        let connections = await mac.host.engine.connectionCount
        await window.disconnect()
        // Its client would wait for a new connection to ask again.
        beginning.cancel()
        #expect(await eventually { await mac.host.engine.connectionCount < connections })
        gate.open()
        await #expect(throws: (any Error).self) { try await beginning.value }
        #expect(await eventually { mac.keys.writes == 1 })
        for _ in 0..<50 { await Task.yield() }
        #expect(try await mac.state == DevicesState())
        #expect(mac.network.dials.isEmpty)
    }

    @Test func linkIsNeitherInTheTopicNorInTheLog() async throws {
        let mac = try await MacWithDevices()
        var heard = await mac.window.events([.devices]).makeAsyncIterator()
        _ = try await heard.next()
        let paired = try await mac.pair(try mac.phone())
        try await mac.call(.remove(device: paired.id))
        #expect(await mac.isState { $0.leaving.isEmpty })
        var told: [HostEventBody] = []
        while case .event(let event) = try await heard.next() {
            told.append(event.body)
            if case .devices(let state) = event.body, state == DevicesState(), told.count > 4 { break }
        }
        let all =
            try told.map { try String(bytes: JSONEncoder().encode($0.payload()), encoding: .utf8) ?? "" }
            + mac.platform.records.map { "\($0.message) \($0.detail ?? "")" }
        let kept = try #require(mac.keys.kept).revealed.split(separator: ".")
        let secret = try #require(Data(base64Encoded: String(kept[0])).map(Array.init))
        let body = String(paired.link.dropFirst("https://drakkar.run/pair#".count))
        let bytes = try #require(Self.bytes(ofLink: body))
        try #require(bytes.count == 65 + FakeRelay.address.utf8.count && secret.count == 96)
        let hidden =
            [body, "drakkar.run/pair"]
            + ([bytes[33..<65]] + [secret[0..<32], secret[32..<64], secret[64..<96]]).flatMap { part in
                [part.map { String(format: "%02x", $0) }.joined(), Data(part).base64EncodedString()]
            }
        for line in all { for part in hidden { #expect(!line.contains(part)) } }
    }

    private static func bytes(ofLink body: String) -> [UInt8]? {
        let plain = body.replacing("-", with: "+").replacing("_", with: "/")
        let padding = String(repeating: "=", count: (4 - plain.utf8.count % 4) % 4)
        return Data(base64Encoded: plain + padding).map(Array.init)
    }
}

@Suite(.hangGuard)
struct DeviceKeysTests {
    @Test func keychainThatRefusesLeavesAReasonAndNoCode() async throws {
        let mac = try await MacWithDevices()
        mac.keys.refuse("Keychain access was refused.")
        await #expect(throws: HostError.refused(.deviceKeysRefused)) { _ = try await mac.begin() }
        #expect(try await mac.state.trouble == .keysRefused(reason: "Keychain access was refused."))
        #expect(mac.network.dials.isEmpty && mac.keys.writes == 0)
        mac.keys.refuse(nil)
        _ = try await mac.pair(try mac.phone())
        #expect(try await mac.state.trouble == nil)
    }

    @Test func keychainThatRefusesAtTheStartConnectsNobodyUntilItGivesTheKeys() async throws {
        let folder = try TempFolder()
        let first = try await MacWithDevices(folder: folder.url)
        let paired = try await first.pair(try first.phone())
        await first.host.engine.stop()
        first.keys.refuse("No.")
        let (reads, dials) = (first.keys.reads.count, first.network.dials.count)
        let mac = try await first.restarted(in: folder.url)
        #expect(await mac.isState { $0.trouble == .keysRefused(reason: "No.") && $0.devices.count == 1 })
        // Nobody may be there at the start.
        #expect(mac.keys.reads.dropFirst(reads).allSatisfy { !$0 })
        #expect(mac.network.dials.count == dials)
        try await mac.call(.unlock)
        #expect(mac.keys.reads.last == true)
        mac.keys.refuse(nil)
        #expect(try await mac.call(.unlock).trouble == nil)
        let (_, client) = try await mac.client(of: paired)
        _ = try await HostPower(client: client).status()
        #expect(mac.keys.writes == 1)
    }

    @Test func lostKeysAreNotMadeAnewWhileADeviceKnowsTheOldOnes() async throws {
        let folder = try TempFolder()
        let first = try await MacWithDevices(folder: folder.url)
        let paired = try await first.pair(try first.phone())
        await first.host.engine.stop()
        first.keys.lose()
        let mac = try await first.restarted(in: folder.url)
        #expect(await mac.isState { $0.trouble == .keysLost })
        await #expect(throws: HostError.refused(.deviceKeysLost)) { _ = try await mac.begin() }
        #expect(mac.keys.writes == 1)
        #expect(try await mac.call(.remove(device: paired.id)).trouble == nil)
        #expect(try await mac.state == DevicesState())
        await mac.host.engine.stop()
        let reads = mac.keys.reads.count
        let quiet = try await mac.restarted(in: folder.url)
        #expect(try await quiet.state == DevicesState())
        await quiet.host.engine.stop()
        #expect(quiet.keys.reads.count == reads)
        let again = try await quiet.restarted(in: folder.url)
        let new = try await again.pair(try again.phone())
        #expect(again.keys.writes == 2 && new.mac.owner != paired.mac.owner)
    }

    @Test func removalOnAnUnknownMacOrdersNothing() async throws {
        let folder = try TempFolder()
        let first = try await MacWithDevices(folder: folder.url)
        try await first.call(.setServers([try .new("dev-1")]))
        let paired = try await first.pair(try first.phone())
        await first.host.engine.stop()
        first.keys.hardware = nil
        let mac = try await first.restarted(in: folder.url)
        #expect(await mac.isState { $0.trouble != nil })
        try await mac.call(.remove(device: paired.id))
        #expect(try await mac.state.leaving.map(\.isRelayTold) == [false])
        mac.keys.hardware = "this Mac"
        mac.keys.lose()
        let state = try await mac.call(.unlock)
        #expect(state.delivery == nil && state.leaving.map(\.untoldServers) == [["dev-1"]])
    }

    @Test func copyOfTheMacNeitherUsesItsKeysNorReplacesThem() async throws {
        let folder = try TempFolder()
        let first = try await MacWithDevices(folder: folder.url)
        let paired = try await first.pair(try first.phone())
        await first.host.engine.stop()
        let dials = first.network.dials.count

        let copied = FakeDeviceKeys(copiedFrom: first.keys, to: "another Mac")
        let copy = try await first.restarted(in: folder.url, keys: copied)
        #expect(await copy.isState { $0.trouble == .keysLost && $0.devices.count == 1 && $0.delivery == nil })
        await #expect(throws: HostError.refused(.deviceKeysLost)) { _ = try await copy.begin() }
        #expect(copied.writes == 0 && copied.kept?.revealed == first.keys.kept?.revealed)
        #expect(copy.network.dials.count == dials)
        await copy.host.engine.stop()

        let again = try await first.restarted(in: folder.url)
        let (_, client) = try await again.client(of: paired)
        _ = try await HostPower(client: client).status()
        #expect(try await again.state.trouble == nil && again.keys.writes == 1)
    }

    @Test func copyOfAMacWithoutDevicesMakesKeysOfItsOwn() async throws {
        let first = try await MacWithDevices()
        _ = try await first.begin()
        try await first.call(.cancel)
        let copied = FakeDeviceKeys(copiedFrom: first.keys, to: "another Mac")
        let copy = try await MacWithDevices(keys: copied)
        let paired = try await copy.pair(try copy.phone())
        #expect(copied.writes == 1 && copied.kept?.revealed != first.keys.kept?.revealed)
        let own = try await first.pair(try first.phone())
        #expect(first.keys.writes == 1)
        #expect(own.mac.owner != paired.mac.owner && own.mac.relay != paired.mac.relay)
    }

    @Test func macThatCannotBeToldFromOthersWaitsAndReplacesNothing() async throws {
        let folder = try TempFolder()
        let first = try await MacWithDevices(folder: folder.url)
        first.keys.hardware = nil
        await #expect(throws: HostError.refused(.deviceKeysRefused)) { _ = try await first.begin() }
        #expect(first.keys.writes == 0 && first.keys.kept == nil)
        first.keys.hardware = "this Mac"
        let paired = try await first.pair(try first.phone())
        await first.host.engine.stop()

        first.keys.hardware = nil
        let kept = first.keys.kept?.revealed
        let dials = first.network.dials.count
        let mac = try await first.restarted(in: folder.url)
        #expect(await mac.isState { $0.trouble == .keysRefused(reason: "Which Mac?") })
        await #expect(throws: HostError.refused(.deviceKeysRefused)) { _ = try await mac.begin() }
        #expect(mac.keys.kept?.revealed == kept && mac.network.dials.count == dials)
        mac.keys.hardware = "this Mac"
        #expect(await eventually { !mac.pauses.durations.isEmpty })
        mac.pauses.endLast()
        #expect(await mac.isState { $0.trouble == nil })
        let (_, client) = try await mac.client(of: paired)
        _ = try await HostPower(client: client).status()
        #expect(mac.keys.writes == 1)
    }

    @Test func keysAndTheListHoldNoNumberOfTheHardware() async throws {
        let folder = try TempFolder()
        let mac = try await MacWithDevices(folder: folder.url)
        let paired = try await mac.pair(try mac.phone())
        try await mac.call(.remove(device: paired.id))
        let fingerprint = MachineFingerprint(ofHardware: "this Mac").rawValue
        let kept = try #require(mac.keys.kept).revealed
        let list = try String(contentsOf: folder.url.appending(path: "devices.json"), encoding: .utf8)
        for text in [kept, list] { #expect(text.contains(fingerprint) && !text.contains("this Mac")) }
    }

    @Test func removalWithoutKeysIsSignedOnceTheyCome() async throws {
        let folder = try TempFolder()
        let first = try await MacWithDevices(folder: folder.url)
        let paired = try await first.pair(try first.phone())
        await first.host.engine.stop()
        first.keys.refuse("No.")
        let mac = try await first.restarted(in: folder.url)
        #expect(await mac.isState { $0.trouble != nil })
        try await mac.call(.remove(device: paired.id))
        #expect(try await mac.state.leaving.count == 1)
        mac.keys.refuse(nil)
        try await mac.call(.unlock)
        #expect(await mac.isState { $0.leaving.isEmpty })
        #expect(try mac.relay(of: paired).closure?.way == .removed)
    }

    @Test(arguments: [true, false])
    func brokenListIsToldOfUntilADeviceIsPaired(hasKeys: Bool) async throws {
        let folder = try TempFolder()
        let first = try await MacWithDevices(folder: folder.url)
        let paired = try await first.pair(try first.phone())
        await first.host.engine.stop()
        if !hasKeys { first.keys.lose() }
        try folder.write("{", to: "devices.json")
        let owner = hasKeys ? paired.keys.owner.hex : nil

        let mac = try await first.restarted(in: folder.url)
        #expect(await mac.isState { $0.trouble == .listLost && $0.delivery?.owner == owner })
        #expect(try String(contentsOf: folder.url.appending(path: "devices.broken.json"), encoding: .utf8) == "{")
        await mac.host.engine.stop()
        let again = try await mac.restarted(in: folder.url)
        #expect(await again.isState { $0.trouble == .listLost && $0.delivery?.owner == owner })
        let next = try await again.pair(try again.phone())
        #expect(again.keys.writes == (hasKeys ? 1 : 2) && (next.keys.owner == paired.keys.owner) == hasKeys)
        await again.host.engine.stop()
        let last = try await again.restarted(in: folder.url)
        #expect(await last.isState { $0.trouble == nil && $0.devices.map(\.id) == [next.id] })
    }

    @Test func fileThisMacCannotReadIsLeftAsItIs() async throws {
        let folder = try TempFolder()
        let text = #"{"version":2,"pairs":[{"of":"a newer Drakkar"}]}"#
        try folder.write(text, to: "devices.json")
        let mac = try await MacWithDevices(folder: folder.url)
        #expect(try await mac.state.trouble == .fileUnreadable)
        await #expect(throws: HostError.refused(.devicesFileUnreadable)) { _ = try await mac.begin() }
        #expect(try String(contentsOf: folder.url.appending(path: "devices.json"), encoding: .utf8) == text)
        #expect(mac.keys.reads.isEmpty)
    }
}

extension DeviceServer {
    static func new(_ name: String) throws -> DeviceServer {
        let keys = try LinkIdentity.new(SwiftCryptography()).publicKeys
        return DeviceServer(id: "id-\(name)", name: name, link: keys.link.hex, relay: keys.relay.hex)
    }
}
