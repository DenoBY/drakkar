import DrakkarLink
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

extension DeviceRegistry {
    func startCode(for window: String, on engine: isolated some DevicesEngine) -> Int {
        dropCode(on: engine)
        codeWindow = window
        codeEnd = nil
        codeTurn += 1
        tell(on: engine)
        return codeTurn
    }

    func makeCode(_ turn: Int, on engine: isolated some DevicesEngine) async throws(HostError) -> DeviceCode {
        guard book.pairs.count < DeviceLimits.devices else { throw .refused(.tooManyDevices) }
        let keys = try await keysForCode(on: engine)
        guard turn == codeTurn else { throw .cancelled }
        let start = seams.links.now()
        let used = Set((book.pairs + book.removed.map(\.pair)).map(\.room))
        let (pairing, link) = MacPairing.make(
            for: keys.identity,
            relay: seams.links.address.host,
            at: start,
            cryptography: cryptography
        ) { [cryptography] phone in
            let pair = keys.pair(with: phone.relay)
            return pair.areDistinct && !used.contains(pair.room(cryptography))
        }
        guard let entry = try? LinkIdentity.new(cryptography) else { throw .internal }
        let room = link.room(cryptography)
        let codeLink = DeviceCodeLink(
            room: room,
            address: seams.links.address.host,
            build: seams.links.build,
            identity: entry,
            line: RelayLine(
                to: .code(room),
                over: seams.network,
                proxy: seams.proxy,
                seams: seams.links,
                log: seams.log,
                engine: seams.engine
            )
        )
        let expires = Timestamp(seams.links.date().addingTimeInterval(MacPairing.lifetime / .seconds(1)))
        let code = Code(pairing: pairing, link: codeLink, expires: expires)
        self.code = code
        let reach = seams.engine
        let running = engine.background.follow {
            await codeLink.run { news in
                await (try? reach())?.isolated { $0.devices?.heard(news, ofCode: code.id, on: $0) }
            }
        }
        guard await codeLink.isLetIn() else {
            running?.cancel()
            guard self.code?.id == code.id else { throw .cancelled }
            self.code = nil
            throw .refused(isTooOldForRelay ? .drakkarTooOld : .relayNotReached)
        }
        guard self.code?.id == code.id else { throw .cancelled }
        self.code?.isShown = true
        tell(on: engine)
        let (now, pause) = (seams.links.now, seams.links.pause)
        engine.background.follow {
            await pause(start + MacPairing.lifetime - now())
            await (try? reach())?.isolated { $0.devices?.expire(code.id, on: $0) }
            running?.cancel()
        }
        return DeviceCode(link: SecretValue(link.revealed), expires: expires)
    }

    func cancelCode(on engine: isolated some DevicesEngine) {
        codeEnd = code?.isShown == true ? .cancelled : nil
        codeTurn += 1
        dropCode(on: engine)
        tell(on: engine)
    }

    func windowGone(_ window: String, on engine: isolated some DevicesEngine) {
        if codeWindow == window { cancelCode(on: engine) }
    }

    private subscript(code id: UUID) -> Code? {
        get { code?.id == id ? code : answering.first { $0.id == id } }
        set {
            if code?.id == id {
                code = newValue
            } else if let index = answering.firstIndex(where: { $0.id == id }) {
                if let newValue { answering[index] = newValue } else { answering.remove(at: index) }
            }
        }
    }

    private func dropCode(on engine: isolated some DevicesEngine) {
        if let id = code?.id { drop(id, on: engine) }
    }

    func drop(_ id: UUID, on engine: isolated some DevicesEngine) {
        guard let link = self[code: id]?.link else { return }
        self[code: id] = nil
        engine.background.follow { await link.burn() }
    }

    private func canPair(_ request: MacPairing.Request) -> Bool {
        guard let keys else { return false }
        let own = keys.identity.publicKeys
        let relays: [SigningPublicKey] = book.servers.map(\.relay) + [own.relay, keys.ownerPublic]
        let paired = book.pairs.flatMap { [$0.link, $0.push] }
        let links: [AgreementPublicKey] = paired + book.servers.map(\.link) + [own.link]
        let (link, push) = (request.link, request.phone.push)
        return link != push && !links.contains(link) && !links.contains(push) && !relays.contains(request.phone.relay)
    }

    func connect(_ request: UUID, on engine: isolated some DevicesEngine) throws(HostError) {
        guard var code, let asked = code.request, let keys, canPair(asked),
            code.pairing.connect(request, at: seams.links.now())
        else { throw .refused(.requestIsOver) }
        let pairKeys = keys.pair(with: asked.phone.relay)
        let pair = DeviceBook.Pair(
            name: asked.phone.model,
            kind: asked.phone.kind,
            room: pairKeys.room(cryptography),
            keys: pairKeys,
            link: asked.link,
            push: asked.phone.push,
            addedAt: Timestamp(seams.links.date())
        )
        // First of all: a device that got its answer must be known here after a crash too.
        try add(pair)
        code.device = pair.device
        self.code = nil
        answering.append(code)
        refresh(on: engine)
    }

    /// The device is answered only now: it would find no room before.
    func roomIsThere(for device: HostEngine.DeviceID, on engine: isolated some DevicesEngine) {
        guard var code = answering.first(where: { $0.device == device && !$0.hasRoom }), let keys,
            let phone = code.request?.phone.relay
        else { return }
        code.hasRoom = true
        let mac = PairedMac(
            name: PlainLine(machineName()),
            relay: keys.identity.publicKeys.relay,
            owner: keys.ownerPublic,
            servers: servers(of: keys.pair(with: phone)).map {
                PairedMac.Server(name: $0.name, link: $0.link, relay: $0.relay)
            }
        )
        let answer = code.pairing.answer(with: mac)
        self[code: code.id] = code
        if let answer { send(answer, over: code.link, on: engine) }
    }

    private func send(_ envelope: Envelope, over link: DeviceCodeLink, on engine: isolated some DevicesEngine) {
        engine.background.follow { await link.send(envelope) }
    }

    private func heard(_ news: DeviceCodeLink.News, ofCode id: UUID, on engine: isolated some DevicesEngine) {
        guard let known = self[code: id] else { return }
        guard case .arrived(let envelope) = news else { return expire(id, on: engine) }
        switch self[code: id]?.pairing.receive(envelope, at: seams.links.now()) {
        case .asked(let request):
            let isShown = canPair(request)
            if !isShown { seams.log.error("A device is not shown: its keys are in use here") }
            self[code: id]?.request = isShown ? request : nil
        case .send(let answer): send(answer, over: known.link, on: engine)
        case .saved: drop(id, on: engine)
        case .left:
            if known.device == nil { codeEnd = .cancelledOnDevice }
            drop(id, on: engine)
        case nil: break
        }
        tell(on: engine)
    }

    /// The relay ends the code by itself: burned, it would say to the device that the Mac cancelled.
    private func expire(_ id: UUID, on engine: isolated some DevicesEngine) {
        guard let known = self[code: id] else { return }
        if known.device == nil { codeEnd = .expired }
        self[code: id] = nil
        tell(on: engine)
    }
}
