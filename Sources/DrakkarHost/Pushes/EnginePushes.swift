import DrakkarLink
import DrakkarModel
import DrakkarProtocol

#if canImport(FoundationEssentials)
    import FoundationEssentials
#else
    import Foundation
#endif

struct PushLine: Sendable {
    let id: UUID
    let push: @Sendable (_ act: PushBody.Act, _ text: [UInt8], _ number: ChannelNumber) async -> Void
}

/// It lives on its engine's actor: what reads or changes it takes that engine.
final class EnginePushes {
    private let role: HostEngine.Role
    private let files: StateFiles
    private let projects: EngineProjects
    private let seams: DeviceLinkSeams
    private let cryptography = SwiftCryptography()
    private(set) var desk: PushDesk
    private var kept: [HostEngine.DeviceID: PushDesk.Device]
    private var lines: [HostEngine.DeviceID: PushLine] = [:]
    private var timer: (moment: ContinuousClock.Instant, task: Task<Void, Never>)?
    private var hasForgottenRemoved = false

    init(_ given: HostEngine.Given, projects: EngineProjects, standing: [HostNotice]) {
        role = given.role
        self.projects = projects
        seams = given.seams.devices
        var files = StateFiles(folder: given.storage.folder, log: given.platform.log)
        let file = files.read(PushesFile.self, from: PushesFile.name) ?? PushesFile()
        self.files = files
        kept = Dictionary(
            uniqueKeysWithValues: file.devices.map { (HostEngine.DeviceID(rawValue: $0.key), $0.value) }
        )
        let now = seams.now()
        desk = PushDesk(devices: kept, startedAt: now) { [cryptography] in
            ChannelNumber.random(cryptography)
        }
        for notice in standing {
            guard let item = PushDesk.Item(notice, of: role, date: notice.at, at: nil) else { continue }
            desk.open(item, at: now)
        }
    }

    // MARK: - What there is to tell

    func take(_ body: HostEventBody, key: String, on engine: isolated some PushesEngine) {
        let now = seams.now()
        switch body {
        case .askAppeared(let ask): desk.open(PushDesk.Item(ask, date: date, at: now), at: now)
        case .askClosed: UUID(uuidString: key).map { askClosed($0, at: now) }
        case .notice(let change): take(change, at: now)
        case .setup(let setup): take(setup, at: now)
        case .setupGone: UUID(uuidString: key).map { desk.close(PushNews.key(ofSetup: $0), at: now) }
        default: return
        }
        look(on: engine)
    }

    private var date: Timestamp { Timestamp(seams.date()) }

    private func askClosed(_ id: PendingAsk.ID, at now: ContinuousClock.Instant) {
        let key = PushNews.key(ofAsk: id)
        // The answer reaches the agent's turn only later: until then its notice stands as if nobody had answered.
        if let agentID = desk.items[key]?.agentID {
            desk.settleAgain(HostNotice.subject(ofAgent: agentID), at: now)
        }
        desk.close(key, at: now)
    }

    private func take(_ change: NoticeChange, at now: ContinuousClock.Instant) {
        switch change {
        case .posted(let notice):
            PushDesk.Item(notice, of: role, date: date, at: now).map { desk.open($0, at: now) }
        case .dismissed(let ids, _):
            let over = desk.items.values.filter { $0.notice.map { ids.contains($0.id) } == true }
            for item in over { desk.close(item.key, at: now) }
        }
    }

    private func take(_ setup: SetupOfWorkspace, at now: ContinuousClock.Instant) {
        let item = PushDesk.Item(setup, date: date, at: now)
        let waits = setup.setup.state == .waitsForApproval
        guard (desk.items[item.key] != nil) != waits else { return }
        if waits { desk.open(item, at: now) } else { desk.close(item.key, at: now) }
    }

    // MARK: - Devices

    func lineOpened(_ line: PushLine, to device: HostEngine.DeviceID, on engine: isolated some PushesEngine) {
        lines[device] = line
        desk.connected(device)
        look(on: engine)
    }

    func lineClosed(_ id: UUID, to device: HostEngine.DeviceID) {
        guard lines[device]?.id == id else { return }
        lines[device] = nil
        desk.disconnected(device, at: seams.now())
    }

    func forget(_ device: HostEngine.DeviceID) {
        if desk.forget(device) { save() }
    }

    func replied(_ reply: PushReply, from device: HostEngine.DeviceID, on engine: isolated some PushesEngine) {
        switch desk.replied(reply, to: device, at: seams.now()) {
        case .nothing: return
        case .sent: break
        case .shown(let item): tellShown(item, on: engine)
        case .failed: engine.log.notice("A push did not go", detail: reply.result.rawValue)
        }
        look(on: engine)
    }

    private func tellShown(_ item: PushDesk.Item, on engine: isolated some PushesEngine) {
        // One that came since under the same key is news the device has not shown yet.
        guard desk.items[item.key]?.at == item.at else { return }
        let agentsNotice = item.agentID.flatMap { desk.items[HostNotice.subject(ofAgent: $0)]?.notice }
        guard let notice = item.notice ?? agentsNotice.flatMap({ $0.kind == .needsYou ? $0 : nil }) else { return }
        let shown = NoticeShown(id: notice.id, inboxItem: notice.inboxItem)
        engine.publish(.noticeShown(shown), key: notice.id.uuidString.lowercased())
    }

    // MARK: - What goes now

    private func look(on engine: isolated some PushesEngine) {
        let (now, date) = (seams.now(), date)
        let signIns = desk.items.values.compactMap(\.notice).filter { $0.trouble == .agentLogin }
        let pushes = desk.due(at: now, date: date) { judge($0, besides: signIns, on: engine) }
        for push in pushes { send(push, date: date, on: engine) }
        save()
        schedule(on: engine)
    }

    private func judge(
        _ item: PushDesk.Item,
        besides signIns: [HostNotice],
        on engine: isolated some PushesEngine
    ) -> PushDesk.Judgement {
        guard let notice = item.notice, let agentID = notice.agentID else { return .tell }
        switch notice.kind {
        case .needsYou:
            // A server's agents outlive its host, which knows their turns only once they go on.
            let status = engine.turnEntry(of: agentID)?.turn.displayStatus ?? (role == .server ? .needsYou : nil)
            return status == .needsYou && !engine.pendingAsks.hasAsk(of: agentID) ? .tell : .notNow
        case .failed: return signIns.contains { $0.agent == notice.agent } ? .never : .tell
        default: return .tell
        }
    }

    private func send(_ push: PushDesk.Push, date: Timestamp, on engine: isolated some PushesEngine) {
        let host = engine.identity.hostId
        let act: PushBody.Act
        let content: PushMessage.Content
        switch push.act {
        case .show(let item):
            let collapse = CollapseID(of: item.key, host: host, cryptography: cryptography)
            act = .show(lifetime: PushDesk.lifetime, collapse: collapse)
            let reset = item.agentID.flatMap { engine.turnEntry(of: $0)?.turn.status.limitResetsAt }
            content = .news(
                PushNews(
                    item,
                    named: names(of: item, on: engine),
                    limitReset: reset.map { UsageText.resetPhrase($0, now: date.date) }
                )
            )
        case .withdraw(let keys): (act, content) = (.withdraw, .over(keys))
        }
        let message = PushMessage(host: host, at: date, content)
        guard let line = lines[push.device], let text = message.json(within: PushSeal.mostBytes) else {
            engine.log.error("A push does not fit")
            _ = desk.replied(PushReply(channel: push.number, result: .refused), to: push.device, at: seams.now())
            return
        }
        engine.background.run { await line.push(act, text, push.number) }
    }

    private func names(of item: PushDesk.Item, on engine: isolated some PushesEngine) -> PushNews.Names {
        if case .setup(let setup) = item.source {
            return PushNews.Names(
                place: engine.placeName(of: setup),
                project: engine.setups.projectNames[setup.project]
            )
        }
        if let id = item.agentID {
            return PushNews.Names(
                place: engine.placeName(ofAgent: id),
                project: engine.projectName(ofAgent: id, in: projects)
            )
        }
        return PushNews.Names(project: item.notice?.folder.map(projects.shownName))
    }

    private func save() {
        guard desk.devices != kept else { return }
        kept = desk.devices
        let devices = Dictionary(uniqueKeysWithValues: kept.map { ($0.key.rawValue, $0.value) })
        files.write(PushesFile(devices: devices), to: PushesFile.name)
    }

    private func schedule(on engine: isolated some PushesEngine) {
        guard timer?.moment != desk.next else { return }
        timer?.task.cancel()
        timer = nil
        guard let next = desk.next else { return }
        let task = engine.background.follow { [weak engine, seams] in
            await seams.pause(next - seams.now())
            guard !Task.isCancelled else { return }
            await engine?.isolated { $0.pushes.woke(for: next, on: $0) }
        }
        timer = task.map { (next, $0) }
    }

    private func woke(for moment: ContinuousClock.Instant, on engine: isolated some PushesEngine) {
        guard timer?.moment == moment else { return }
        timer = nil
        forgetRemoved(on: engine)
        look(on: engine)
    }

    // Not at the start: a server has not read its list of devices yet.
    private func forgetRemoved(on engine: isolated some PushesEngine) {
        guard !hasForgottenRemoved else { return }
        hasForgottenRemoved = true
        for device in desk.devices.keys where engine.isRemoved(device) { forget(device) }
    }

    // MARK: - Calls

    struct Caller {
        let id: RequestID
        let peer: HostEngine.Peer
        let connection: FrameConnection
    }

    func answer(_ method: String, _ message: [UInt8], for caller: Caller, on engine: isolated some PushesEngine) {
        do throws(RPCErrorObject) {
            switch method {
            case RPCMethod.pushSettings.name:
                guard let device = caller.peer.device else { throw RPCErrorObject(.unauthorized) }
                let settings = try RPCCoding.decode(RPCRequest<PushSettings>.self, from: message).params
                if desk.set(settings, of: device, at: date) { look(on: engine) }
            case RPCMethod.pushUserSeen.name:
                guard caller.peer.appliesWindowActions else { throw RPCErrorObject(.unauthorized) }
                let seen = try RPCCoding.decode(RPCRequest<UserSeenParams>.self, from: message).params
                desk.userSeen(at: seams.now() - seen.ago)
                look(on: engine)
            default: throw RPCErrorObject(code: RPCErrorObject.methodNotFound, message: method)
            }
            engine.reply(caller.id, Empty(), on: caller.connection)
        } catch {
            engine.send(RPCFailure(id: caller.id, error: error), on: caller.connection)
        }
    }
}
