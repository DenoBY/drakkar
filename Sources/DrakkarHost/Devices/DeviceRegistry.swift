import DrakkarLink
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

/// It lives on its engine's actor: what reads or changes it takes that engine.
final class DeviceRegistry {
    struct Code {
        let id = UUID()
        var pairing: MacPairing
        let link: DeviceCodeLink
        let expires: Timestamp
        var isShown = false
        var request: MacPairing.Request?
        var device: HostEngine.DeviceID?
        var hasRoom = false
    }

    struct Seams {
        let network: any RelayNetwork
        let proxy: ConnectionProxySource
        let links: DeviceLinkSeams
        let log: DrakkarLog
        let engine: EngineReach<any DevicesEngine>
    }

    static let seenWriteInterval: Duration = .seconds(60)
    private static let keysRetryInterval: Duration = .seconds(5 * 60)

    let seams: Seams
    let cryptography = SwiftCryptography()
    let machineName: @Sendable () -> String
    private let source: OwnDevicePairs
    private let file: DeviceBookFile
    private let keyring: DeviceKeyring
    private let fingerprint: MachineFingerprintSource
    private let isUnreadable: Bool
    private(set) var book: DeviceBook
    private(set) var keys: DeviceKeys?
    private var machine: MachineFingerprint?
    private var letIn: [HostEngine.DeviceID: Set<SigningPublicKey>] = [:]
    private var trouble: DevicesTrouble?
    private(set) var isTooOldForRelay = false
    private var told: DevicesState?
    private var writtenAt: ContinuousClock.Instant?
    private var seenWaits = false
    var code: Code?
    /// Connected already: each waits only for its device to say that it kept the answer.
    var answering: [Code] = []
    var codeTurn = 0
    var codeWindow: String?
    var codeEnd: DevicePairing.End?

    init(_ own: OwnDevices, source: OwnDevicePairs, folder: URL?, seams: Seams) {
        self.seams = seams
        machineName = own.machineName
        self.source = source
        file = DeviceBookFile(folder: folder, log: seams.log)
        fingerprint = own.machine
        keyring = DeviceKeyring(own.keys, machine: own.machine, cryptography: cryptography)
        let found = file.read()
        isUnreadable = found == nil
        book = found ?? DeviceBook()
    }

    var hasPairs: Bool { !book.pairs.isEmpty }

    func name(of device: HostEngine.DeviceID) -> PlainLine? {
        book.pairs.first { $0.device == device }?.name
    }

    func isPaired(_ device: HostEngine.DeviceID) -> Bool {
        book.pairs.contains { $0.device == device }
    }

    // MARK: - Keys

    private var needsKeys: Bool { hasPairs || book.isListLost || book.removed.contains { !$0.isFinished } }

    static func follow(for engine: some DevicesEngine) {
        engine.background.follow { [weak engine] in
            while !Task.isCancelled,
                let pause = await engine?.isolated({ await $0.devices?.start(on: $0) ?? nil })
            { await pause() }
        }
    }

    private func start(on engine: isolated some DevicesEngine) async -> (@Sendable () async -> Void)? {
        refresh(on: engine)
        guard await !readKeys(mayAsk: false, on: engine) else { return nil }
        let pause = seams.links.pause
        return { await pause(Self.keysRetryInterval) }
    }

    @discardableResult
    func readKeys(mayAsk: Bool, on engine: isolated some DevicesEngine) async -> Bool {
        guard keys == nil, needsKeys else { return true }
        do throws(DeviceKeyFailure) {
            take(try await keyring.read(mayAsk: mayAsk), on: engine)
            return true
        } catch {
            refused(error, on: engine)
            return false
        }
    }

    func keysForCode(on engine: isolated some DevicesEngine) async throws(HostError) -> DeviceKeys {
        guard !isUnreadable else { throw .refused(.devicesFileUnreadable) }
        if let keys { return keys }
        do throws(DeviceKeyFailure) {
            // New keys would cut off the devices paired with the old ones.
            take(hasPairs ? try await keyring.read(mayAsk: true) : try await keyring.readOrMake(), on: engine)
        } catch {
            refused(error, on: engine)
            throw .refused(.deviceKeysRefused)
        }
        guard let keys else { throw .refused(.deviceKeysLost) }
        return keys
    }

    private func refused(_ failure: DeviceKeyFailure, on engine: isolated some DevicesEngine) {
        guard keys == nil else { return }
        let refusal = DevicesTrouble.keysRefused(reason: ErrorText.of(failure))
        if trouble != refusal { seams.log.error("The keys for devices are not read", error: failure) }
        trouble = refusal
        refresh(on: engine)
    }

    private func take(_ found: DeviceKeyring.Found, on engine: isolated some DevicesEngine) {
        guard keys == nil else { return }
        (keys, machine) = (found.keys, found.machine)
        let areLost = book.pairs.contains { !isOurs($0) }
        trouble = areLost ? .keysLost : nil
        if areLost { seams.log.error("The keys for devices are not those the devices were paired with") }
        settleRemovals()
        refresh(on: engine)
    }

    private func isOurs(_ pair: DeviceBook.Pair) -> Bool {
        keys.map { $0.pair(with: pair.keys.phone) == pair.keys } ?? false
    }

    private func settleRemovals() {
        var changed = book
        for index in changed.removed.indices {
            let removed = changed.removed[index]
            changed.removed[index].signature = removed.signature ?? removal(of: removed.pair)
            changed.removed[index].areKeysLost = !isOurs(removed.pair)
            let isOfAnotherMac = removed.machine != nil && removed.machine != machine
            if isOfAnotherMac, !isOurs(removed.pair) { changed.removed[index].untold = [] }
        }
        guard changed.removed != book.removed else { return }
        keep(changed)
    }

    private func removal(of pair: DeviceBook.Pair) -> Signature? {
        guard isOurs(pair), let keys else { return nil }
        return try? pair.keys.removal(by: keys.owner, cryptography: cryptography)
    }

    // MARK: - The book

    @discardableResult
    private func write(_ changed: DeviceBook) -> Bool {
        let now = seams.links.now()
        guard !isUnreadable, file.write(changed) else { return false }
        writtenAt = now
        return true
    }

    /// Takes the change even when the disk does not: what it cuts off stays cut off while the app runs.
    @discardableResult
    private func keep(_ changed: DeviceBook) -> Bool {
        book = changed
        // The next device must not meet a server that left this Mac while there was nobody to tell of it.
        if !hasPairs, book.removed.allSatisfy(\.untold.isEmpty) { book.servers = [] }
        return write(book)
    }

    // MARK: - Pairs come and go

    func add(_ pair: DeviceBook.Pair) throws(HostError) {
        var changed = book
        changed.pairs.append(pair)
        changed.isListLost = false
        guard write(changed) else { throw .refused(.devicesNotSaved) }
        book = changed
    }

    func remove(_ device: HostEngine.DeviceID, on engine: isolated some DevicesEngine) throws(HostError) {
        guard let index = book.pairs.firstIndex(where: { $0.device == device }) else { throw .notFound }
        var changed = book
        let pair = changed.pairs.remove(at: index)
        changed.removed.append(removed(pair))
        // Before anything is cut: a crash in between must not bring the device back.
        let isKept = keep(changed)
        gone(device, on: engine)
        engine.cut(device)
        guard isKept else { throw .refused(.devicesNotSaved) }
    }

    private func removed(
        _ pair: DeviceBook.Pair,
        signature: Signature? = nil,
        isRelayTold: Bool = false
    ) -> DeviceBook.Removed {
        DeviceBook.Removed(
            pair: pair,
            at: Timestamp(seams.links.date()),
            machine: machine ?? (try? fingerprint()),
            signature: signature ?? removal(of: pair),
            servers: servers(of: pair.keys).map(\.relay),
            isRelayTold: isRelayTold,
            areKeysLost: machine != nil && !isOurs(pair),
            untold: book.servers.map(\.id)
        )
    }

    private func gone(_ device: HostEngine.DeviceID, on engine: isolated some DevicesEngine) {
        letIn[device] = nil
        if let connected = answering.first(where: { $0.device == device }) { drop(connected.id, on: engine) }
        if !hasPairs, trouble == .keysLost { trouble = nil }
        refresh(on: engine)
    }

    func setServers(_ servers: [DeviceServer], on engine: isolated some DevicesEngine) throws(HostError) {
        let taken = servers.compactMap { server -> DeviceBook.Server? in
            guard let link = AgreementPublicKey(hex: server.link), let relay = SigningPublicKey(hex: server.relay)
            else { return nil }
            return DeviceBook.Server(id: server.id, name: PlainLine(server.name), link: link, relay: relay)
        }
        guard taken.count == servers.count, taken.count <= DeviceLimits.servers,
            Set(taken.map(\.id)).count == taken.count, Set(taken.map(\.relay)).count == taken.count,
            Set(taken.map(\.link)).count == taken.count
        else { throw .refused(.serversNotTaken) }
        guard taken != book.servers else { return }
        var changed = book
        changed.servers = taken
        let ids = Set(taken.map(\.id))
        for index in changed.removed.indices { changed.removed[index].untold.removeAll { !ids.contains($0) } }
        guard write(changed) else { throw .refused(.devicesNotSaved) }
        book = changed
        refresh(on: engine)
        engine.publish(.servers(serversOfMac), key: "")
    }

    func serverKeeps(_ server: String, _ devices: [String], on engine: isolated some DevicesEngine) {
        var changed = book
        for index in changed.removed.indices where !devices.contains(changed.removed[index].pair.device.rawValue) {
            changed.removed[index].untold.removeAll { $0 == server }
        }
        guard changed.removed.map(\.untold) != book.removed.map(\.untold) else { return }
        keep(changed)
        refresh(on: engine)
    }

    func trust(of server: String) throws(HostError) -> DeviceTrust {
        guard book.servers.contains(where: { $0.id == server }) else { throw .notFound }
        guard let keys, hasPairs || book.isListLost || !book.removed.isEmpty else { throw .refused(.noDeviceKeys) }
        return DeviceTrust(
            relay: keys.identity.publicKeys.relay.hex,
            owner: keys.ownerPublic.hex,
            devices: book.pairs.filter(isOurs).map {
                DeviceTrust.Device(
                    id: $0.device.rawValue,
                    name: $0.name.text,
                    link: $0.link.hex,
                    relay: $0.keys.phone.hex,
                    push: $0.push.hex
                )
            }
        )
    }

    /// A server may name a key of the room as its own, and the relay then refuses the whole list.
    func servers(of pair: PairKeys) -> [DeviceBook.Server] {
        book.servers.filter { ![pair.phone, pair.mac, pair.owner].contains($0.relay) }
    }

    // MARK: - The relay

    func heard(_ news: RelayNews, of device: HostEngine.DeviceID, on engine: isolated some DevicesEngine) {
        switch news {
        case .entered(let welcome): entered(device, isNew: welcome.created, on: engine)
        case .closed(let closure): closed(device, by: closure, on: engine)
        case .servers(let servers):
            letIn[device] = Set(servers)
            tell(on: engine)
        case .presence, .push, .tokenKept, .arrived: break
        }
    }

    func relayFinds(tooOld isTooOld: Bool, on engine: isolated some DevicesEngine) {
        isTooOldForRelay = isTooOld
        tell(on: engine)
    }

    private func entered(_ device: HostEngine.DeviceID, isNew: Bool, on engine: isolated some DevicesEngine) {
        guard let index = book.pairs.firstIndex(where: { $0.device == device }) else { return }
        if isNew { letIn[device] = nil }
        var changed = book
        if isNew, changed.pairs[index].hadRoom {
            // The relay lost its data, the removals too: servers that were away would never hear of them.
            for index in changed.removed.indices { changed.removed[index].isRelayTold = false }
        }
        let isFirst = !changed.pairs[index].hadRoom
        changed.pairs[index].hadRoom = true
        if isNew || isFirst {
            keep(changed)
            settleRemovals()
            refresh(on: engine)
        }
        roomIsThere(for: device, on: engine)
    }

    private func closed(
        _ device: HostEngine.DeviceID,
        by closure: PairClosure,
        on engine: isolated some DevicesEngine
    ) {
        var changed = book
        let live = changed.pairs.firstIndex { $0.device == device }
        let leaving = changed.removed.firstIndex { $0.pair.device == device }
        guard let pair = live.map({ changed.pairs[$0] }) ?? leaving.map({ changed.removed[$0].pair }) else { return }
        guard
            closure.isGenuine(
                room: pair.room,
                phone: pair.keys.phone,
                owner: pair.keys.owner,
                cryptography: cryptography
            )
        else {
            seams.log.error("The relay closed a device's room without a true signature")
            return
        }
        if let leaving {
            changed.removed[leaving].isRelayTold = true
        } else if let live {
            changed.pairs.remove(at: live)
            let signature = closure.way == .removed ? closure.signature : nil
            changed.removed.append(removed(pair, signature: signature, isRelayTold: true))
        }
        keep(changed)
        gone(device, on: engine)
    }

    // MARK: - Seen

    func channelChanged(of device: HostEngine.DeviceID, on engine: isolated some DevicesEngine) {
        guard let index = book.pairs.firstIndex(where: { $0.device == device }) else { return }
        book.pairs[index].lastSeen = Timestamp(seams.links.date())
        tell(on: engine)
        guard !seenWaits else { return }
        let since = writtenAt.map { seams.links.now() - $0 } ?? Self.seenWriteInterval
        guard since < Self.seenWriteInterval else {
            write(book)
            return
        }
        seenWaits = true
        let pause = seams.links.pause
        engine.background.follow { [weak engine] in
            await pause(Self.seenWriteInterval - since)
            await engine?.isolated { $0.devices?.writeSeen() }
        }
    }

    private func writeSeen() {
        seenWaits = false
        write(book)
    }

    // MARK: - What it tells

    func refresh(on engine: isolated some DevicesEngine) {
        source.set(connections)
        engine.pairedDevicesChanged(hasPairs)
        tell(on: engine)
    }

    private var connections: [DevicePair] {
        guard let identity = keys?.identity else { return [] }
        func connection(_ pair: DeviceBook.Pair, _ servers: [SigningPublicKey], removal: Signature?) -> DevicePair {
            DevicePair(
                device: pair.device,
                room: pair.room,
                identity: identity,
                peer: LinkPeer(link: pair.link, relay: pair.keys.phone),
                push: pair.push,
                machine: .mac(creating: .pair(phone: pair.keys.phone, owner: pair.keys.owner)),
                servers: servers,
                removal: removal
            )
        }
        let live = book.pairs.filter(isOurs).map { connection($0, servers(of: $0.keys).map(\.relay), removal: nil) }
        let leaving = book.removed.filter { !$0.isRelayTold && isOurs($0.pair) }.compactMap { removed in
            removed.signature.map { connection(removed.pair, removed.servers, removal: $0) }
        }
        return live + leaving
    }

    func tell(on engine: isolated some DevicesEngine) {
        let state = state(on: engine)
        guard state != told else { return }
        told = state
        engine.publish(.devices(state), key: "")
    }

    func state(on engine: isolated some DevicesEngine) -> DevicesState {
        let connected = engine.connectedDevices
        let serverNames = Dictionary(book.servers.map { ($0.id, $0.name.text) }) { first, _ in first }
        return DevicesState(
            devices: book.pairs.map { pair in
                PairedDevice(
                    id: pair.device.rawValue,
                    name: pair.name.text,
                    kind: pair.kind,
                    addedAt: pair.addedAt,
                    isConnected: connected.contains(pair.device),
                    lastSeen: pair.lastSeen
                )
            },
            leaving: book.removed.filter { !$0.isFinished }.map { removed in
                LeavingDevice(
                    id: removed.pair.device.rawValue,
                    name: removed.pair.name.text,
                    kind: removed.pair.kind,
                    removedAt: removed.at,
                    isRelayTold: !removed.waitsForRelay,
                    untoldServers: removed.untold.compactMap { serverNames[$0] }
                )
            },
            pairing: pairingState,
            trouble: allTrouble,
            delivery: delivery
        )
    }

    private var allTrouble: DevicesTrouble? {
        if isUnreadable { return .fileUnreadable }
        if let trouble { return trouble }
        if isTooOldForRelay { return .updateRequired }
        return book.isListLost ? .listLost : nil
    }

    private var delivery: DeviceDelivery? {
        let untold = book.removed.filter { !$0.untold.isEmpty }.map(\.pair)
        let owner = book.isListLost || (book.pairs + untold).contains(where: isOurs) ? keys?.ownerPublic : nil
        // This Mac can sign no removal of theirs: without this the servers would let them in for ever.
        let removedHere = book.removed.filter { !$0.untold.isEmpty && $0.machine != nil && $0.machine == machine }
        let lost = Set(removedHere.map(\.pair.keys.owner)).filter { $0 != keys?.ownerPublic }
        guard owner != nil || !lost.isEmpty else { return nil }
        return DeviceDelivery(
            owner: owner?.hex,
            lostOwners: lost.map(\.hex).sorted(),
            servers: book.servers.map { server in
                let rooms = book.pairs.map(\.device).filter { letIn[$0]?.contains(server.relay) == true }
                return DeviceDelivery.Server(
                    server: DeviceServer(
                        id: server.id,
                        name: server.name.text,
                        link: server.link.hex,
                        relay: server.relay.hex
                    ),
                    rooms: Set(rooms.map(\.rawValue))
                )
            }
        )
    }

    private var pairingState: DevicePairing? {
        guard let code else { return codeEnd.map(DevicePairing.over) }
        guard code.isShown else { return nil }
        guard let request = code.request else { return .waiting(expires: code.expires) }
        return .asking(
            request: request.id,
            code: request.code,
            kind: request.phone.kind,
            model: request.phone.model.text,
            expires: code.expires
        )
    }

    func snapshot(of topic: EventTopic, on engine: isolated some DevicesEngine) -> JSONValue? {
        switch topic {
        case .devices: try? JSONValue(encoding: state(on: engine))
        case .servers: try? JSONValue(encoding: serversOfMac)
        default: nil
        }
    }

    private var serversOfMac: [ServerOfMac] {
        book.servers.map { ServerOfMac(name: $0.name.text, link: $0.link.hex, relay: $0.relay.hex) }
    }
}

final class PairedDevices {
    let registry: DeviceRegistry?
    let ofServer: ServerDevices?
    var areThere = false

    init(registry: DeviceRegistry? = nil, ofServer: ServerDevices? = nil) {
        self.registry = registry
        self.ofServer = ofServer
    }

    func isPaired(_ device: HostEngine.DeviceID) -> Bool? {
        registry?.isPaired(device) ?? ofServer?.isPaired(device)
    }
}

final class OwnDevicePairs: DevicePairSource {
    private let engine: EngineReach<any DevicesEngine>
    private let changes = AsyncStream.makeStream(of: [DevicePair].self, bufferingPolicy: .bufferingNewest(1))

    init(engine: EngineReach<any DevicesEngine>) {
        self.engine = engine
    }

    deinit {
        changes.continuation.finish()
    }

    func set(_ pairs: [DevicePair]) {
        changes.continuation.yield(pairs)
    }

    func pairs() -> AsyncStream<[DevicePair]> { changes.stream }

    func heard(_ news: RelayNews, of pair: DevicePair) async {
        await (try? engine())?.isolated {
            $0.devices?.heard(news, of: pair.device, on: $0)
            await $0.serverDevices?.heard(news, of: pair.device, on: $0)
        }
    }
}
