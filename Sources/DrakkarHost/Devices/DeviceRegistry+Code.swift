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
            identity: entry,
            line: RelayLine(
                to: .code(room),
                over: seams.network,
                proxy: seams.proxy,
                seams: seams.links,
                log: seams.log
            )
        )
        let expires = Timestamp(Date().addingTimeInterval(MacPairing.lifetime / .seconds(1)))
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
            throw .refused(.relayNotReached)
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
        // Connected already: the device still waits for its answer.
        guard code?.device == nil else { return }
        codeEnd = code?.isShown == true ? .cancelled : nil
        codeTurn += 1
        dropCode(on: engine)
        tell(on: engine)
    }

    func windowGone(_ window: String, on engine: isolated some DevicesEngine) {
        if codeWindow == window { cancelCode(on: engine) }
    }

    func dropCode(on engine: isolated some DevicesEngine) {
        guard let link = code?.link else { return }
        code = nil
        engine.background.follow { await link.burn() }
    }

    func connect(_ request: UUID, on engine: isolated some DevicesEngine) throws(HostError) {
        guard var code, let asked = code.request, let keys, code.pairing.connect(request, at: seams.links.now()) else {
            throw .refused(.requestIsOver)
        }
        let pairKeys = keys.pair(with: asked.phone.relay)
        let pair = DeviceBook.Pair(
            name: asked.phone.model,
            kind: asked.phone.kind,
            room: pairKeys.room(cryptography),
            keys: pairKeys,
            link: asked.link,
            push: asked.phone.push,
            addedAt: Timestamp(Date())
        )
        // First of all: a device that got its answer must be known here after a crash too.
        try add(pair)
        code.device = pair.device
        self.code = code
        refresh(on: engine)
    }

    /// The device is answered only now: it would find no room before.
    func roomIsThere(for device: HostEngine.DeviceID, on engine: isolated some DevicesEngine) {
        guard var code, code.device == device, !code.hasRoom, let keys, let phone = code.request?.phone.relay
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
        self.code = code
        if let answer { send(answer, over: code.link, on: engine) }
    }

    private func send(_ envelope: Envelope, over link: DeviceCodeLink, on engine: isolated some DevicesEngine) {
        engine.background.follow { await link.send(envelope) }
    }

    private func heard(_ news: DeviceCodeLink.News, ofCode id: UUID, on engine: isolated some DevicesEngine) {
        guard code?.id == id else { return }
        guard case .arrived(let envelope) = news else { return expire(id, on: engine) }
        switch code?.pairing.receive(envelope, at: seams.links.now()) {
        case .asked(let request): code?.request = request
        case .send(let answer):
            if let link = code?.link { send(answer, over: link, on: engine) }
        case .saved: dropCode(on: engine)
        case .left:
            if code?.device == nil { codeEnd = .cancelledOnDevice }
            dropCode(on: engine)
        case nil: break
        }
        tell(on: engine)
    }

    /// The relay ends the code by itself: burned, it would say to the device that the Mac cancelled.
    private func expire(_ id: UUID, on engine: isolated some DevicesEngine) {
        guard code?.id == id else { return }
        if code?.device == nil { codeEnd = .expired }
        code = nil
        tell(on: engine)
    }
}
