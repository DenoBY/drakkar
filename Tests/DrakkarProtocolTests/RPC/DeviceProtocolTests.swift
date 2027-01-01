import DrakkarModel
import DrakkarProtocol
import Foundation
import Testing

struct DeviceProtocolTests {
    private static let rule: Comment = """
        A released phone and a released Mac speak what is recorded in Tests/DrakkarProtocolTests/Fixtures/DeviceProtocol, \
        so after the release the protocol of devices only grows: a new field is optional, another meaning is a new \
        field, call or topic, behind a capability. Put back what is lost. Record what is new, by hand, in the folder of \
        the version that brings it, with every optional field filled and no data of a person. Change a line of a \
        version only while it is not released.
        """

    private static let requests: [String: any (Codable & Sendable).Type] = [
        "agent.answerAsk": PendingAskAnswerParams.self, "agent.begin": AgentBeginParams.self,
        "agent.close": AgentCloseParams.self, "agent.file.read": AgentFileReadParams.self,
        "agent.file.upload": AgentFileParams.self, "agent.interrupt": AgentInterruptParams.self,
        "agent.models": AgentModelsParams.self, "agent.pendingAsk": PendingAskParams.self,
        "agent.queue.send": AgentQueueSendParams.self, "agent.returnAsk": PendingAskParams.self,
        "agent.say": AgentSayParams.self,
        "events.subscribe": EventsSubscribeParams.self, "events.unsubscribe": EventsUnsubscribeParams.self,
        "host.initialize": InitializeParams.self, "push.settings": PushSettings.self,
        "terminal.attach": TerminalAttachParams.self, "terminal.control.take": TerminalControlTakeParams.self,
        "terminal.detach": TerminalDetachParams.self, "terminal.list": Empty.self,
        "terminal.paste.upload": TerminalPasteParams.self, "terminal.resize": TerminalResizeParams.self,
        "terminal.signal": TerminalSignalParams.self, "terminal.snapshot": TerminalSnapshotParams.self,
    ]

    private static let groups: [(prefix: String, call: any (Codable & Sendable).Type)] = [
        ("agentSetup.", AgentSetupCall.self), ("automation.", AutomationCall.self), ("backlog.", BacklogCall.self),
        ("changes.", ChangesCall.self), ("conversations.", ConversationsCall.self), ("inbox.", InboxCall.self),
        ("notices.", NoticesCall.self), ("places.", PlaceCall.self), ("power.", PowerCall.self),
        ("projects.", ProjectsCall.self), ("review.notes.", ReviewNotesCall.self), ("workspace.", WorkspaceCall.self),
    ]

    private static let answers: [String: any (Codable & Sendable).Type] = [
        "agent.answerAsk": PendingAskOutcome.self, "agent.begin": AgentBeginAnswer.self, "agent.close": Empty.self,
        "agent.file.read": StreamedAnswer.self, "agent.file.upload": AgentFileAnswer.self,
        "agent.interrupt": AgentInterruptAnswer.self,
        "agent.models": AgentModelsAnswer.self,
        "agent.pendingAsk": PendingAsk.self, "agent.queue.send": AgentQueueSendAnswer.self,
        "agent.returnAsk": Empty.self, "agent.say": AgentHandAnswer.self,
        "agentSetup.auth.status": AgentAuthStatus.self,
        "automation.find": AutomationRun?.self, "automation.list": [AutomationEntry].self,
        "automation.output": Data.self, "automation.read": Data.self, "automation.request": AutomationRequest.self,
        "automation.result": String?.self, "automation.running": [AutomationRun].self,
        "automation.runs": [AutomationRun].self, "automation.stopFollowing": Empty.self,
        "backlog.change": BacklogChangeAnswer.self, "backlog.load": Backlog.self,
        "changes.content": ChangedFileContent.self, "changes.diff": ChangedFileDiff.self,
        "changes.list": ChangeList.self, "changes.summary": ChangeSummary.self,
        "conversations.earlier": Empty.self, "conversations.item": ConversationItem.self,
        "conversations.list": [Conversation].self, "conversations.rename": Empty.self,
        "conversations.stop": Empty.self,
        "events.subscribe": EventsSubscribeResult.self, "events.unsubscribe": Empty.self,
        "host.initialize": InitializeResult.self,
        "inbox.archive": Empty.self, "inbox.delete": InboxTrashedItem.self, "inbox.freePoint": Empty.self,
        "inbox.get": InboxItem?.self, "inbox.list": [InboxItem].self, "inbox.markSeen": Empty.self,
        "inbox.restore": Empty.self, "inbox.rows": InboxPage.self, "inbox.takePoint": Empty.self,
        "notices.dismiss": Empty.self, "notices.list": NoticesPage.self,
        "places.list": [HostPlace].self, "power.status": AwakeStatus.self,
        "projects.actOnSetup": Empty.self, "projects.agentWorktrees": [AgentWorktree].self,
        "projects.deleteFacts": WorkspaceDeleteFactsAnswer.self,
        "projects.deleteWorkspace": WorkspaceDeleteAnswer.self, "projects.list": HostProjectList.self,
        "projects.renameWorkspace": Empty.self, "projects.undoDelete": WorkspaceUndoAnswer.self,
        "projects.workspaces": [ProjectWorkspace].self,
        "push.settings": Empty.self,
        "review.notes.change": Empty.self, "review.notes.load": [String: CopyReviewNotes].self,
        "terminal.attach": TerminalAttachment.self, "terminal.control.take": TakenTerminalControl.self,
        "terminal.detach": Empty.self, "terminal.list": [TerminalSessionInfo].self,
        "terminal.paste.upload": TerminalPaste.self, "terminal.resize": Empty.self, "terminal.signal": Empty.self,
        "terminal.snapshot": Empty.self,
        "workspace.list": WorkspaceList.self,
    ]

    private static let lines: [String: any (Codable & Sendable).Type] = [
        "automation.follow": AutomationOutputPiece.self, "conversations.follow": ConversationLine.self,
    ]

    private static let snapshots: [EventTopic: (any (Codable & Sendable).Type)?] = [
        .agents: [AgentRecord].self, .limits: [AgentLimits].self, .machine: [String: AwakeStatus].self,
        .notices: NoticesPage.self, .openTabs: OpenTabs.self, .pendingAsks: [PendingAsk].self,
        .servers: [ServerOfMac].self, .setups: [SetupOfWorkspace].self, .terminals: [AgentTerminalState].self,
        .automations: nil, .backlog: nil, .git: nil, .inbox: nil, .reviewNotes: nil, .runs: nil, .workspaces: nil,
    ]

    private static func lost<Value: Codable>(_ recorded: JSONValue, as type: Value.Type) -> [String] {
        do {
            let value = try RPCCoding.decoder.decode(type, from: RPCCoding.encoder.encode(recorded))
            let again = try JSONDecoder().decode(JSONValue.self, from: RPCCoding.encoder.encode(value))
            return recorded.lost(in: again)
        } catch {
            return ["\(error)"]
        }
    }

    private static func lostInPayload<Value: Codable>(_ recorded: JSONValue, as type: Value.Type) -> [String] {
        do {
            return recorded.lost(in: try JSONValue(encoding: recorded.decode(type)))
        } catch {
            return ["\(error)"]
        }
    }

    @Test("What a released device asks a host is still read and open to it", arguments: RecordedProtocol.all)
    func requestsRead(_ recorded: RecordedProtocol) {
        for (method, requests) in recorded.requests {
            let type = Self.requests[method] ?? Self.groups.first { method.hasPrefix($0.prefix) }?.call
            guard let type, DeviceRights.calls.contains(method) else {
                Issue.record("\(method) is gone. \(Self.rule)")
                continue
            }
            let lost = requests.flatMap { Self.lost($0, as: type) }
            #expect(lost.isEmpty, "\(method) of \(recorded.version). \(Self.rule)")
        }
    }

    @Test("What a released host answers a device reads as it did", arguments: RecordedProtocol.all)
    func answersRead(_ recorded: RecordedProtocol) {
        for (method, answer) in recorded.answers {
            guard let type = Self.answers[method] else {
                Issue.record("\(method) is gone. \(Self.rule)")
                continue
            }
            let lost = Self.lost(answer, as: type)
            #expect(lost.isEmpty, "\(method) of \(recorded.version). \(Self.rule)")
        }
        for (method, lines) in recorded.lines {
            guard let type = Self.lines[method] else {
                Issue.record("\(method) is gone. \(Self.rule)")
                continue
            }
            let lost = lines.flatMap { Self.lost($0, as: type) }
            #expect(lost.isEmpty, "\(method) of \(recorded.version). \(Self.rule)")
        }
    }

    @Test("What a released host tells a device on its topics reads as it did", arguments: RecordedProtocol.all)
    func topicsRead(_ recorded: RecordedProtocol) throws {
        for (topic, payload) in recorded.snapshots {
            let type = Self.snapshots[EventTopic(rawValue: topic)] ?? nil
            let lost = type.map { Self.lostInPayload(payload, as: $0) } ?? (payload.isNull ? [] : [topic])
            #expect(lost.isEmpty, "The snapshot of \(topic) of \(recorded.version). \(Self.rule)")
        }
        for event in recorded.events {
            let body = HostEventBody(topic: event.topic, kind: event.kind, payload: event.payload)
            let lost = event.payload.lost(in: try body.payload())
            let name = "\(event.topic.rawValue) \(event.kind) of \(recorded.version)"
            #expect(lost.isEmpty && body.kind == event.kind, "\(name). \(Self.rule)")
            #expect(DeviceRights.mayHear(body), "\(name) is not told to devices any more. \(Self.rule)")
        }
    }

    @Test("A state of the lid or the power this build does not know leaves the rest of the status")
    func awakeStatusOfALaterHost() throws {
        let told: JSONValue = [
            "enabled": true, "canHold": true, "holding": true, "agents": 2, "runs": 1, "waiting": 1,
            "lid": "ajar", "power": "solar", "onBattery": true,
        ]
        let status = AwakeStatus(
            enabled: true,
            canHold: true,
            holding: true,
            agents: 2,
            runs: 1,
            waiting: 1,
            onBattery: true
        )
        #expect(try told.decode(AwakeStatus.self) == status)
    }

    @Test("The handshake keeps its version and every capability", arguments: RecordedProtocol.all)
    func handshakeKeepsWhatItAnnounced(_ recorded: RecordedProtocol) throws {
        guard let answer = try recorded.answers["host.initialize"]?.decode(InitializeResult.self) else { return }
        #expect(answer.protocolVersion == ProtocolVersion.current, Self.rule)
        #expect(answer.capabilities.subtracting(Capability.ofHost).isEmpty, Self.rule)
    }

    @Test("Every call, topic and kind of event a device may hear is recorded")
    func allIsRecorded() {
        let recorded = RecordedProtocol.all
        let requests = Set(recorded.flatMap(\.requests.keys))
        #expect(DeviceRights.calls.subtracting(requests).isEmpty, Self.rule)
        let calls = Set(recorded.flatMap { Array($0.answers.keys) + $0.lines.keys })
        #expect(DeviceRights.calls.subtracting(calls).isEmpty, Self.rule)
        let topics = Set(recorded.flatMap(\.snapshots.keys))
        #expect(Set(DeviceRights.topics.map(\.rawValue)).subtracting(topics).isEmpty, Self.rule)
        let events = Set(recorded.flatMap(\.events).map { "\($0.topic.rawValue) \($0.kind)" })
        let heard = HostEventBodyTests.samples.map(\.body).filter(DeviceRights.mayHear)
            .filter { if case .changed = $0 { false } else { DeviceRights.topics.contains($0.topic) } }
        #expect(Set(heard.map { "\($0.topic.rawValue) \($0.kind)" }).subtracting(events).isEmpty, Self.rule)
    }
}
