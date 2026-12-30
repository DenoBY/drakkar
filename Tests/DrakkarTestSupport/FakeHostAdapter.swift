#if DEBUG
    import DrakkarHost
    import DrakkarModel
    import DrakkarProtocol
    import Foundation
    import Synchronization

    package struct FakeHostAdapter: HostAgentAdapter {
        package let agent: any AgentDefinition = FakeAgent()
        package let setup: (any HostAgentSetup)?
        private let live: AsyncStream<AgentLiveNews>?
        private let liveStart: @Sendable (_ address: String, _ agentID: String) -> AsyncStream<AgentLiveNews>?
        private let typedAddress: @Sendable (_ agentID: String) -> String?
        private let summaries: [SessionSummary]
        private let inbox: FakeInbox?
        private let chats: FakeChatMoving
        private let toldModels: ToldAgentModels?
        private let asks: FakeAskSource?
        private let askHooks: FakeAskHookReader?

        package init(
            setup: (any HostAgentSetup)? = nil,
            live: AsyncStream<AgentLiveNews>? = nil,
            liveStart: @escaping @Sendable (String, String) -> AsyncStream<AgentLiveNews>? = { _, _ in nil },
            typedAddress: @escaping @Sendable (String) -> String? = { _ in nil },
            summaries: [SessionSummary] = [],
            inbox: FakeInbox? = nil,
            chats: FakeChatMoving = FakeChatMoving(folder: URL(filePath: "/no-fake-chats")),
            toldModels: ToldAgentModels? = nil,
            asks: FakeAskSource? = nil,
            askHooks: FakeAskHookReader? = nil
        ) {
            self.asks = asks
            self.askHooks = askHooks
            self.toldModels = toldModels
            self.chats = chats
            self.inbox = inbox
            self.setup = setup
            self.live = live
            self.liveStart = liveStart
            self.typedAddress = typedAddress
            self.summaries = summaries
        }

        package func pendingAskSource() -> (any PendingAskSource)? { asks }

        package func pendingAskHookReader() -> (any PendingAskHookReader)? { askHooks }

        package func modelsToldByProgram() async -> ToldAgentModels? { toldModels }

        package func liveSource(over sessions: AgentSessions) -> AsyncStream<AgentLiveNews>? { live }

        package func courier(to recipient: AgentRecipient) -> AgentCourier? {
            guard let inbox else { return nil }
            return { inbox.take($0, for: recipient.seat) }
        }

        package func modelSetter(for seat: AgentSeat) -> AgentModelSetter? {
            guard let inbox else { return nil }
            return { model async throws(HostError) in _ = inbox.take("model \(model)", for: seat) }
        }

        package func queueSender(for seat: AgentSeat) -> AgentQueueSender? {
            guard let inbox else { return nil }
            return { () async throws(HostError) in inbox.take("now", for: seat) }
        }

        package func liveSource(at address: String, ofPane agentID: String) -> AsyncStream<AgentLiveNews>? {
            liveStart(address, agentID)
        }

        package func liveSourceAddress(ofPane agentID: String) -> String? { typedAddress(agentID) }

        package var hookReader: any AgentHookReader.Type { FakeHookReader.self }
        package var alwaysWritable: [URL] { [] }

        package func sessions(on machine: AgentSessionsMachine) -> AgentSessions { listedSessions }

        package var listedSessions: AgentSessions {
            AgentSessions(store: ListedSessions(summaries: summaries), folders: { [] }, mover: chats)
        }

        package func writeAutomationSessionFiles(_ session: AgentSessionRequest)
            async throws(AgentHeadlessRefusal) -> AgentOwnValue
        {
            throw AgentHeadlessRefusal(cause: .filesNotWritten, description: "Fake Agent runs no automations")
        }

        package func writeServerFiles(
            hookURL: String,
            token: String,
            in folders: ServerAgentFolders,
            env: [String: String]
        ) throws(AgentFileFailure) -> (files: AgentLaunchFiles, leftOut: [AgentFileFailure]) {
            let hooks = folders.support.appending(path: "fake-hooks.json", directoryHint: .notDirectory)
            let files = AgentOwnValue(FakeLaunchFiles(hooks: hooks.path(percentEncoded: false)))
            return (AgentLaunchFiles(hookURL: hookURL, token: token, files: files, allowCleanStart: false), [])
        }
    }

    /// The queue of Fake Agent's own server, which takes a text without a hook that waits for it.
    package final class FakeInbox: Sendable {
        private let state = Mutex<(texts: [String: [String]], refuses: Bool)>(([:], false))

        package init() {}

        package func refuse(_ refuses: Bool) { state.withLock { $0.refuses = refuses } }

        package func texts(of pane: String) -> [String] { state.withLock { $0.texts[pane] ?? [] } }

        package func take(_ text: String, for seat: AgentSeat) -> Bool {
            state.withLock { state in
                guard !state.refuses else { return false }
                state.texts[seat.pane, default: []].append(text)
                return true
            }
        }
    }

    private struct FakeHookReader: AgentHookReader {
        static func parse(hook body: [UInt8], agentID: String?) throws -> ParsedHook {
            let hook = try JSONDecoder().decode(FakeHook.self, from: Data(body))
            let reply: AgentHookReply =
                switch hook.moment {
                case .opened: .context
                case .changing: .editCheck
                case .asked, .blocked, .finished, .spent, .closed: .empty
                }
            return ParsedHook(
                reply: reply,
                input: Told(hook: hook, pane: agentID),
                edits: (hook.files ?? []).map { EditedFile(path: $0, cwd: hook.folder) }
            )
        }

        static func editRefusal(_ reason: String) -> [UInt8] {
            Array(#"{"refused":\#(JSONText.quoted(reason))}"#.utf8)
        }

        static func contextOutput(_ context: String, at moment: AgentContextMoment) -> [UInt8] {
            Array(#"{"note":\#(JSONText.quoted(context))}"#.utf8)
        }

        func event(from hook: ParsedHook, at now: Date) -> AgentEvent? {
            guard let told = hook.input as? Told else { return nil }
            let text = told.hook.text
            let kind: AgentEvent.Kind =
                switch told.hook.moment {
                case .opened: .sessionStarted(reason: .startup, title: nil)
                case .asked: .promptSubmitted(by: .user, title: nil, line: text)
                case .changing: .working(activity: text)
                case .blocked: .needsUser(activity: text, ask: nil)
                case .finished: .turnEnded(lastMessage: text, work: nil)
                case .spent: .limitReached(lastMessage: text, work: nil)
                case .closed: .sessionEnded(reason: .exit)
                }
            return AgentEvent(
                agent: .fake,
                paneID: told.pane,
                sessionID: told.hook.chat,
                receivedAt: now,
                cwd: told.hook.folder.map { URL(filePath: $0, directoryHint: .isDirectory) },
                kind: kind
            )
        }

        func forget(session: String) {}
        func takeLog() -> AgentHookLog? { nil }

        private struct Told: Sendable {
            var hook: FakeHook
            var pane: String?
        }
    }

    private struct ListedSessions: SessionStore {
        let summaries: [SessionSummary]
        func sessions(in scope: SessionScope) async -> [SessionSummary] { summaries }
        func sessionUpdates(in scope: SessionScope) -> AsyncStream<[SessionSummary]> {
            AsyncStream { $0.yield(summaries) }
        }
        func transcript(at file: URL, of agent: AgentKind) async throws(SessionStoreError) -> [TranscriptItem] {
            throw Self.nothing(at: file)
        }
        func followTranscript(at file: URL, of agent: AgentKind) -> AsyncThrowingStream<[TranscriptItem], any Error> {
            AsyncThrowingStream { $0.finish(throwing: Self.nothing(at: file)) }
        }
        func liveSessions() async -> [AgentPresence] { [] }
        func liveSessionUpdates() -> AsyncStream<[AgentPresence]> { AsyncStream { $0.yield([]) } }
        func rename(_ session: SessionSummary, to title: String) async throws(SessionStoreError) {
            throw Self.nothing(at: session.transcript)
        }
        func hasTranscript(ofSession sessionID: String) async -> Bool? { summaries.contains { $0.id == sessionID } }
        func title(of session: AgentSession, in directory: URL) async -> SessionTitle? {
            summaries.first { $0.id == session.id }.map { SessionTitle(text: $0.title, source: $0.titleSource) }
        }

        private static func nothing(at file: URL) -> SessionStoreError {
            .readFailed(path: file.path(percentEncoded: false), reason: "Fake Agent keeps no transcripts")
        }
    }
#endif
