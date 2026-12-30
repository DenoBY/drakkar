import DrakkarLink
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

final class ServerDevices {
    struct Caller {
        let id: RequestID
        let peer: HostEngine.Peer
        let connection: FrameConnection
    }

    private let files: ServerDeviceFiles
    private let source: OwnDevicePairs
    private let log: DrakkarLog
    private let cryptography = SwiftCryptography()
    private var macs: [TrustedMac] = []
    /// Whatever the disk kept or a late list says: a removed pair never comes back.
    private var gone: Set<HostEngine.DeviceID> = []
    private var timesNamed: [SigningPublicKey: Int] = [:]
    private var failure: ServerDeviceFiles.Failure?

    init(files: ServerDeviceFiles, source: OwnDevicePairs, log: DrakkarLog) {
        self.files = files
        self.source = source
        self.log = log
    }

    func name(of device: HostEngine.DeviceID) -> PlainLine? {
        macs.lazy.flatMap { mac in mac.devices.filter { self.id(of: $0, of: mac) == device } }.first?.name
    }

    func isPaired(_ device: HostEngine.DeviceID) -> Bool {
        macs.contains { mac in mac.devices.contains { id(of: $0, of: mac) == device } }
    }

    private func room(of device: TrustedMac.Device, of mac: TrustedMac) -> RoomNumber {
        mac.keys(of: device).room(cryptography)
    }

    private func id(of device: TrustedMac.Device, of mac: TrustedMac) -> HostEngine.DeviceID {
        HostEngine.DeviceID(rawValue: room(of: device, of: mac).hex)
    }

    private func ids(in macs: [TrustedMac]) -> Set<HostEngine.DeviceID> {
        Set(macs.flatMap { mac in mac.devices.map { id(of: $0, of: mac) } })
    }

    private func withoutGone(_ mac: TrustedMac) -> TrustedMac {
        TrustedMac(owner: mac.owner, devices: mac.devices.filter { !gone.contains(id(of: $0, of: mac)) })
    }

    static func follow(_ files: ServerDeviceFiles, for engine: some DevicesEngine, watcher: (any FolderWatcher)?) {
        let changes = watcher?.changes(under: files.folder, latency: .milliseconds(50))
        engine.background.follow { [weak engine] in
            await engine?.isolated { $0.serverDevices?.reload(on: $0) }
            guard let changes else { return }
            for await events in changes
            where events.contains(where: { $0.touches(files.macsFile.url) || $0.touches(files.keysFile.url) }) {
                guard let engine else { return }
                await engine.isolated { $0.serverDevices?.reload(on: $0) }
            }
        }
    }

    private func reload(on engine: isolated some DevicesEngine) {
        do throws(ServerDeviceFiles.Failure) {
            take(try files.macs(), on: engine)
        } catch {
            tell(error)
            take([], on: engine)
        }
    }

    private func take(_ found: [TrustedMac], on engine: isolated some DevicesEngine) {
        let before = macs
        macs = found.map(withoutGone)
        source.set(connections)
        for device in ids(in: before).subtracting(ids(in: macs)) { engine.cut(device) }
        for owner in Set(before.map(\.owner)).subtracting(macs.map(\.owner)) { engine.cutWindows(provenBy: owner) }
    }

    private var connections: [DevicePair] {
        guard macs.contains(where: { !$0.devices.isEmpty }), let identity = identity() else { return [] }
        return macs.flatMap { mac in
            mac.devices.map { device in
                let room = room(of: device, of: mac)
                return DevicePair(
                    device: HostEngine.DeviceID(rawValue: room.hex),
                    room: room,
                    identity: identity,
                    peer: LinkPeer(link: device.link, relay: device.relay),
                    push: device.push,
                    machine: .server,
                    timesNamed: timesNamed[mac.owner, default: 0]
                )
            }
        }
    }

    private func identity() -> LinkIdentity? {
        do throws(ServerDeviceFiles.Failure) {
            return try files.identity()
        } catch {
            tell(error)
            return nil
        }
    }

    private func tell(_ failure: ServerDeviceFiles.Failure) {
        guard failure != self.failure else { return }
        self.failure = failure
        log.error("The devices' files are not read", error: failure)
    }

    func answer(
        _ method: String,
        _ message: [UInt8],
        for caller: Caller,
        on engine: isolated some DevicesEngine
    ) {
        let (id, connection) = (caller.id, caller.connection)
        do throws(RPCErrorObject) {
            let call = try EngineCall.decode(
                ServerDeviceCall.self,
                method,
                ServerDeviceCall.methods,
                named: \.method,
                from: message
            )
            switch (call, caller.peer) {
            case (.challenge, .socket):
                let challenge = Self.newChallenge(cryptography)
                guard let number = engine.keep(challenge, for: connection) else { return }
                engine.reply(id, DeviceChallenge(connection: number, challenge: challenge.hex), on: connection)
            case (.prove(let owner, let signature), .socket):
                try prove(owner, signature, over: connection, on: engine)
                engine.reply(id, Empty(), on: connection)
            case (.sync(let trust), .provenWindow(let owner)):
                engine.background.run { [weak engine] in
                    await engine?.isolated { await $0.serverDevices?.answer(trust, of: owner, for: caller, on: $0) }
                }
            default: throw RPCErrorObject(.unauthorized)
            }
        } catch {
            engine.send(RPCFailure(id: id, error: error), on: connection)
        }
    }

    private static func newChallenge(_ cryptography: SwiftCryptography) -> Challenge {
        guard let challenge = Challenge(cryptography.randomBytes(ChallengeUse.byteCount)) else {
            preconditionFailure("A challenge is as long as its bytes")
        }
        return challenge
    }

    private func prove(
        _ owner: String,
        _ signature: String,
        over connection: FrameConnection,
        on engine: isolated some DevicesEngine
    ) throws(RPCErrorObject) {
        // Taken before anything is checked: a challenge serves one try.
        guard let (number, challenge) = engine.takeChallenge(of: connection) else {
            throw RPCErrorObject(.unauthorized)
        }
        reload(on: engine)
        let proof = WindowProof(
            hostId: engine.identity.hostId.rawValue,
            run: engine.runId,
            connection: number,
            challenge: challenge
        )
        guard let owner = SigningPublicKey(hex: owner), let signature = Signature(hex: signature),
            macs.contains(where: { $0.owner == owner }),
            proof.isGenuine(signature, by: owner, cryptography: cryptography)
        else {
            log.error("A window did not prove itself")
            throw RPCErrorObject(.unauthorized)
        }
        engine.windowProved(by: owner, on: connection)
    }

    private func answer(
        _ trust: DeviceTrust,
        of owner: SigningPublicKey,
        for caller: Caller,
        on engine: isolated some DevicesEngine
    ) async {
        do throws(HostError) {
            let kept = try await sync(trust, of: owner, on: engine)
            engine.reply(caller.id, KeptDevices(devices: kept), on: caller.connection)
        } catch {
            engine.send(RPCFailure(id: caller.id, error: RPCErrorObject(error)), on: caller.connection)
        }
    }

    private func sync(
        _ trust: DeviceTrust,
        of owner: SigningPublicKey,
        on engine: isolated some DevicesEngine
    ) async throws(HostError) -> [String] {
        guard trust.owner == owner.hex else { throw .unauthorized }
        let given = TrustedMac(owner: owner, devices: try devices(in: trust, of: TrustedMac(owner: owner)))
        let lock = try? await files.lock()
        reload(on: engine)
        guard let index = macs.firstIndex(where: { $0.owner == owner }) else { throw .unauthorized }
        let mac = withoutGone(given)
        let removed = ids(in: [macs[index]]).subtracting(ids(in: [mac]))
        var changed = macs
        changed[index] = mac
        // Before anything is cut: a crash in between must not bring a device back.
        let isKept = write(changed, under: lock)
        gone.formUnion(removed)
        guard isKept else {
            take(macs, on: engine)
            throw .refused(.devicesNotSaved)
        }
        timesNamed[owner, default: 0] += 1
        take(changed, on: engine)
        return mac.devices.map { self.id(of: $0, of: mac).rawValue }
    }

    private func write(_ changed: [TrustedMac], under lock: borrowing ServerDeviceFiles.Lock?) -> Bool {
        do throws(ServerDeviceFiles.Failure) {
            switch lock {
            case .some(let held): try files.write(changed, under: held)
            case .none: throw .busy
            }
            return true
        } catch {
            log.error("The list of devices is not written", error: error)
            return false
        }
    }

    private func devices(in trust: DeviceTrust, of mac: TrustedMac) throws(HostError) -> [TrustedMac.Device] {
        // Unread keys leave no connection open, and must not keep a removed device in the list.
        let own = identity()?.publicKeys
        guard let macRelay = SigningPublicKey(hex: trust.relay), own?.relay != macRelay, own?.relay != mac.owner else {
            throw .refused(.devicesNotTaken)
        }
        var devices: [TrustedMac.Device] = []
        for given in trust.devices {
            guard devices.count < DeviceLimits.devices, let taken = device(given, pairedWith: macRelay, of: mac),
                taken.relay != own?.relay, taken.link != own?.link,
                !devices.contains(where: { $0.relay == taken.relay || $0.link == taken.link })
            else {
                log.error("A device of a Mac's list is not taken")
                continue
            }
            devices.append(taken)
        }
        return devices
    }

    private func device(
        _ given: DeviceTrust.Device,
        pairedWith macRelay: SigningPublicKey,
        of mac: TrustedMac
    ) -> TrustedMac.Device? {
        guard let relay = SigningPublicKey(hex: given.relay), let link = AgreementPublicKey(hex: given.link),
            let push = AgreementPublicKey(hex: given.push), link != push
        else { return nil }
        let device = TrustedMac.Device(
            name: PlainLine(given.name),
            link: link,
            relay: relay,
            push: push,
            mac: macRelay
        )
        guard mac.keys(of: device).areDistinct, id(of: device, of: mac).rawValue == given.id else { return nil }
        return device
    }

    func heard(_ news: RelayNews, of device: HostEngine.DeviceID, on engine: isolated some DevicesEngine) async {
        guard case .closed(let closure) = news else { return }
        let lock = try? await files.lock()
        reload(on: engine)
        guard let index = macs.firstIndex(where: { ids(in: [$0]).contains(device) }),
            let pair = macs[index].devices.first(where: { id(of: $0, of: macs[index]) == device })
        else { return }
        let owner = macs[index].owner
        guard
            closure.isGenuine(
                room: room(of: pair, of: macs[index]),
                phone: pair.relay,
                owner: owner,
                cryptography: cryptography
            )
        else {
            log.error("The relay closed a device's room without a true signature")
            return
        }
        var changed = macs
        changed[index].devices.removeAll { $0 == pair }
        _ = write(changed, under: lock)
        gone.insert(device)
        take(changed, on: engine)
    }
}
