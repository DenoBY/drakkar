import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Synchronization
import Testing

@testable import DrakkarState

/// Answers the questions of this Mac's host as a test scripts them, and keeps each request.
final class ScriptedAsker: AgentAskRunning {
    enum Reply: Sendable {
        case answer(String)
        case fail(reason: String, output: String)
        case missing
        /// Answers in part and runs, listed among the live sessions, until ``release`` opens or it is stopped.
        case hold
        case holdReading
        /// Holds as ``hold`` does, but a stop does not end it: its program outlives the stop.
        case outliveStop

        /// Whether the agent names its session: not when its program is missing.
        var startsSession: Bool {
            if case .missing = self { return false }
            return true
        }
    }

    /// The sessions the agent names itself, in order; none for one that takes the id of the question.
    private let ownSessions: Mutex<[String]>
    let requests = Mutex<[AgentAskRequest]>([])
    /// The replies of the next questions in order; a plain answer once they run out.
    let replies = Mutex<[Reply]>([])
    /// The registry a held question is listed in while it runs.
    let registry = Mutex<FakeSessions?>(nil)
    let release = Latch()

    init(ownSessions: [String] = []) { self.ownSessions = Mutex(ownSessions) }

    var asked: [AgentAskRequest] { requests.withLock { $0 } }

    func ask(_ request: AgentAskRequest) -> AsyncThrowingStream<AgentHeadlessEvent, any Error> {
        requests.withLock { $0.append(request) }
        let reply = replies.withLock { $0.isEmpty ? .answer("Because resume needs it.") : $0.removeFirst() }
        let named: String? = if case .new = request.session { nextOwnSession() } else { nil }
        let session = named ?? request.session.id
        let registry = registry.withLock { $0 }
        let release = release
        return AsyncThrowingStream { continuation in
            let task = Task {
                if reply.startsSession { continuation.yield(.started(sessionID: session)) }
                switch reply {
                case .answer(let text):
                    continuation.yield(.textDelta("Because "))
                    continuation.yield(.text(text))
                    continuation.yield(
                        .finished(AgentHeadlessResult(sessionID: session, isError: false, exitStatus: 0))
                    )
                    continuation.finish()
                case .fail(let reason, let output):
                    continuation.yield(.output(Data(output.utf8)))
                    continuation.yield(
                        .finished(AgentHeadlessResult(isError: true, failureReason: reason, exitStatus: 1))
                    )
                    continuation.finish()
                case .missing:
                    continuation.finish(
                        throwing: AgentHeadlessRefusal(cause: .programNotFound, description: "claude not found")
                    )
                case .hold, .holdReading, .outliveStop:
                    registry?.live.withLock { $0.append(AgentPresence(pid: 4242, sessionID: session)) }
                    continuation.yield(.textDelta("Because "))
                    if case .holdReading = reply { continuation.yield(.readingFiles) }
                    await release.wait()
                    continuation.yield(.readingEnded)
                    continuation.yield(.text("Because it is held."))
                    continuation.yield(.finished(AgentHeadlessResult(isError: false, exitStatus: 0)))
                    continuation.finish()
                }
            }
            if case .outliveStop = reply {} else { request.stop?.whenStopped { task.cancel() } }
            continuation.onTermination = { _ in
                task.cancel()
                registry?.live.withLock { $0.removeAll { $0.sessionID == session } }
            }
        }
    }
}

extension ScriptedAsker {
    private func nextOwnSession() -> String? { ownSessions.withLock { $0.isEmpty ? nil : $0.removeFirst() } }
}

@MainActor
@Suite("Ask store", .hangGuard)
struct AskStoreTests {
    private let asker = ScriptedAsker()

    private func harness(
        workspaces: [String] = [],
        killWait: Duration = .seconds(2),
        transport: (@Sendable (any HostTransport) -> any HostTransport)? = nil
    ) -> Harness {
        let harness = Harness(
            repository: FakeRepository(workspaces: workspaces),
            transport: transport,
            ask: AskParts(agents: [.claude: asker], environment: { [:] }, stopGrace: .zero, killWait: killWait)
        )
        asker.registry.withLock { $0 = harness.sessions }
        return harness
    }

    private func answered(_ store: AskStore, _ id: String) async -> Bool {
        await eventually { store.answerState(of: id) != .running }
    }

    private func kept(_ harness: Harness, _ project: ProjectStore) async throws -> [AskConversation] {
        await project.ask.kept()
        return try await HostAsk(client: harness.thisMac.client)
            .conversations(of: PathKey.normalized(project.project.root))
    }

    @Test("The first question starts a new session with its lines; a follow-up resumes it")
    func firstQuestionAndFollowUp() async throws {
        let harness = harness()
        let project = await harness.open()
        let store = project.ask
        await store.restored()
        let main = project.main.path
        let code = AskCode(path: "Sources/conn.py", lines: 43...44, text: "cache = {}\nreturn cache\n")
        store.select(code, in: main)
        #expect(store.liveCode(in: main) == code)
        #expect(store.send("  Why is there a\nsession cache?  ", in: main))

        let conversation = try #require(store.openConversation(of: main))
        #expect(await answered(store, conversation.sessionID))
        #expect(store.answerState(of: conversation.sessionID) == .done)
        let first = try #require(asker.asked.first)
        #expect(first.session == .new(conversation.sessionID))
        #expect(first.copy == main)
        #expect(
            first.question
                == "Sources/conn.py:43-44\n```\ncache = {}\nreturn cache\n```\n\nWhy is there a\nsession cache?"
        )
        let reply = try #require(store.openConversation(of: main))
        #expect(reply.title == "Why is there a session cache?")
        #expect(reply.places == ["Sources/conn.py"])
        #expect(
            reply.messages == [
                AskMessage(
                    question: "Why is there a\nsession cache?",
                    chips: [AskChip(path: "Sources/conn.py", lines: 43...44)],
                    answer: "Because resume needs it."
                )
            ]
        )
        #expect(store.liveCode(in: main) == nil)

        #expect(store.send("And when is it emptied?", in: main))
        #expect(await eventually { asker.asked.count == 2 })
        #expect(await answered(store, conversation.sessionID))
        #expect(asker.asked.last?.session == .resume(conversation.sessionID))
        #expect(asker.asked.last?.question == "And when is it emptied?")
        let followed = try #require(store.openConversation(of: main))
        #expect(followed.messages.count == 2)
        #expect(followed.places == ["Sources/conn.py"])
        #expect(try await kept(harness, project) == [followed])
    }

    @Test("A title drops the backticks of inline code")
    func titleWithoutBackticks() {
        let question = "Why `count()` and not\n``len(store.all())``?"
        #expect(AskStore.title(of: question) == "Why count() and not len(store.all())?")
    }

    @Test("A question takes the live chip: the same selection stays out, a new or different one brings it back")
    func sendTakesLiveCode() async throws {
        let harness = harness()
        let project = await harness.open()
        let store = project.ask
        await store.restored()
        let main = project.main.path
        let code = AskCode(path: "a.swift", lines: 3...4, text: "let a = 1\nlet b = 2")
        store.select(code, in: main)
        #expect(store.send("Why two?", in: main))
        #expect(store.liveCode(in: main) == nil)
        let id = try #require(store.openConversation(of: main)?.sessionID)
        #expect(await answered(store, id))

        store.select(code, in: main)
        #expect(store.liveCode(in: main) == nil)
        #expect(store.send("And then?", in: main))
        #expect(await eventually { asker.asked.count == 2 })
        #expect(await answered(store, id))
        #expect(asker.asked.last?.question == "And then?")
        #expect(store.openConversation(of: main)?.messages.last?.chips == [])

        let other = AskCode(path: "a.swift", lines: 4...4, text: "let b = 2")
        store.select(other, in: main)
        #expect(store.liveCode(in: main) == other)
        #expect(store.send("What is b?", in: main))
        #expect(store.liveCode(in: main) == nil)
        #expect(await eventually { asker.asked.count == 3 })
        #expect(await answered(store, id))

        store.select(nil, in: main)
        store.select(other, in: main)
        #expect(store.liveCode(in: main) == other)
    }

    @Test("Places hold only the code sent with a question")
    func placesFromSentCode() async throws {
        let harness = harness(workspaces: ["ws-1"])
        let project = await harness.open()
        let store = project.ask
        await store.restored()
        let main = project.main.path
        let workspace = try #require(project.workspaces.first).path

        store.select(AskCode(path: "a.swift", lines: 3...3, text: "let a = 1"), in: main)
        store.dismissLiveCode()
        #expect(store.liveCode(in: main) == nil)
        store.select(AskCode(path: "other.swift"), in: workspace)
        #expect(store.liveCode(in: main) == nil)
        #expect(store.send("What is this project?", in: main))
        let id = try #require(store.openConversation(of: main)?.sessionID)
        #expect(await answered(store, id))
        #expect(asker.asked.last?.question == "What is this project?")
        #expect(store.openConversation(of: main)?.places == [])
        #expect(store.openConversation(of: main)?.messages.first?.chips == [])

        store.select(AskCode(path: "b.swift"), in: main)
        #expect(store.send("What does it do?", in: main))
        #expect(await eventually { asker.asked.count == 2 })
        #expect(await answered(store, id))
        #expect(asker.asked.last?.question == "About file b.swift\n\nWhat does it do?")
        #expect(store.openConversation(of: main)?.places == ["b.swift"])
        #expect(store.conversations(of: workspace).isEmpty)
    }

    @Test("A question about lines fences them past any backticks in them")
    func promptFormat() {
        let one = AskCode(path: "a.md", lines: 7...7, text: "```swift")
        #expect(AskCode.prompt("Why?", about: one) == "a.md:7\n````\n```swift\n````\n\nWhy?")
        #expect(AskCode.prompt("Why?", about: AskCode(path: "a.md", lines: 2...5)) == "a.md:2-5\n\nWhy?")
        #expect(AskCode.prompt("Why?", about: nil) == "Why?")
    }

    @Test("A failed first question asks again in a new session; a failed follow-up resumes its own")
    func askAgain() async throws {
        let harness = harness()
        let project = await harness.open()
        let store = project.ask
        await store.restored()
        let main = project.main.path
        asker.replies.withLock { $0 = [.fail(reason: "API Error: 500", output: "boom\n"), .answer("Now it works.")] }
        #expect(store.send("Why?", in: main))
        let failed = try #require(store.openConversation(of: main)?.sessionID)
        #expect(await answered(store, failed))
        #expect(store.answerState(of: failed) == .failed(reason: "API Error: 500", output: "boom\n"))
        #expect(store.hasUnseenAnswer)

        #expect(store.askAgain(failed))
        let again = try #require(store.openConversation(of: main))
        #expect(again.sessionID != failed)
        #expect(await answered(store, again.sessionID))
        #expect(asker.asked.map(\.session) == [.new(failed), .new(again.sessionID)])
        #expect(store.openConversation(of: main)?.messages.map(\.answer) == ["Now it works."])
        #expect(try await kept(harness, project).map(\.sessionID) == [again.sessionID])

        asker.replies.withLock { $0 = [.missing] }
        #expect(store.send("And then?", in: main))
        #expect(await answered(store, again.sessionID))
        #expect(store.answerState(of: again.sessionID) == .programNotFound(reason: "claude not found"))
        #expect(store.askAgain(again.sessionID))
        #expect(await answered(store, again.sessionID))
        #expect(asker.asked.last?.session == .resume(again.sessionID))
        #expect(asker.asked.last?.question == "And then?")
        #expect(store.openConversation(of: main)?.messages.count == 2)
    }

    @Test("A question after a first one that found no agent's program starts a new session")
    func questionAfterProgramNotFound() async throws {
        let harness = harness()
        let project = await harness.open()
        let store = project.ask
        await store.restored()
        let main = project.main.path
        asker.replies.withLock { $0 = [.missing] }
        #expect(store.send("Why?", in: main))
        let missing = try #require(store.openConversation(of: main)?.sessionID)
        #expect(await answered(store, missing))
        #expect(store.answerState(of: missing) == .programNotFound(reason: "claude not found"))

        #expect(store.send("And now?", in: main))
        let renewed = try #require(store.openConversation(of: main))
        #expect(renewed.sessionID != missing)
        #expect(await answered(store, renewed.sessionID))
        #expect(asker.asked.map(\.session) == [.new(missing), .new(renewed.sessionID)])
        #expect(store.openConversation(of: main)?.messages.map(\.question) == ["Why?", "And now?"])
        #expect(store.conversations.map(\.sessionID) == [renewed.sessionID])
        #expect(try await kept(harness, project).map(\.sessionID) == [renewed.sessionID])

        #expect(store.send("And then?", in: main))
        #expect(await eventually { asker.asked.count == 3 })
        #expect(await answered(store, renewed.sessionID))
        #expect(asker.asked.last?.session == .resume(renewed.sessionID))
    }

    @Test("While an answer runs its conversation takes no question; a new one does, and the answer ends in its own")
    func runningAnswer() async throws {
        let harness = harness()
        let project = await harness.open()
        let store = project.ask
        await store.restored()
        let main = project.main.path
        store.show(main)
        asker.replies.withLock { $0 = [.hold] }
        #expect(store.send("Why?", in: main))
        let held = try #require(store.openConversation(of: main)?.sessionID)
        #expect(await eventually { store.openConversation(of: main)?.messages.first?.answer == "Because " })
        #expect(store.answerState(of: held) == .running)
        #expect(!store.canSend(in: main))
        #expect(!store.send("And?", in: main))

        store.startNew(in: main)
        #expect(store.openConversation(of: main) == nil)
        #expect(store.send("Another?", in: main))
        let other = try #require(store.openConversation(of: main)?.sessionID)
        #expect(await answered(store, other))
        asker.release.open()
        #expect(await answered(store, held))
        #expect(store.conversations(of: main).map(\.sessionID) == [held, other])
        #expect(store.conversations.first?.messages.first?.answer == "Because it is held.")
        #expect(store.unseen == [held])

        store.startNew(in: main)
        store.show(nil)
        #expect(store.hasUnseenAnswer)
        store.show(main)
        #expect(!store.hasUnseenAnswer && store.unseen.isEmpty)
        #expect(store.openConversation(of: main)?.sessionID == held)
    }

    @Test("An answer under way tells that it reads files; Stop ends it with what it wrote, and the next question goes")
    func readingAndStop() async throws {
        let harness = harness()
        let project = await harness.open()
        let store = project.ask
        await store.restored()
        let main = project.main.path
        asker.replies.withLock { $0 = [.holdReading] }
        #expect(store.send("Why?", in: main))
        let id = try #require(store.openConversation(of: main)?.sessionID)
        #expect(await eventually { store.activity(of: id) == .readingFiles })
        #expect(await eventually { store.openConversation(of: main)?.messages.first?.answer == "Because " })

        await store.stop(id)
        #expect(harness.sessions.live.withLock { $0.isEmpty })
        #expect(store.answerState(of: id) == .done)
        #expect(store.activity(of: id) == .thinking)
        #expect(store.openConversation(of: main)?.messages.first?.answer == "Because ")
        #expect(store.canSend(in: main))
        #expect(store.send("And?", in: main))
        #expect(await answered(store, id))
        #expect(asker.asked.last?.session == .resume(id))
    }

    @Test("A stop its program outlives fails the answer, and the next question starts a new session, not a resume")
    func stopOutlived() async throws {
        let harness = harness(killWait: .zero)
        let project = await harness.open()
        let store = project.ask
        await store.restored()
        let main = project.main.path
        #expect(store.send("Why?", in: main))
        let id = try #require(store.openConversation(of: main)?.sessionID)
        #expect(await answered(store, id))
        asker.replies.withLock { $0 = [.outliveStop] }
        #expect(store.send("And?", in: main))
        #expect(await eventually { store.openConversation(of: main)?.messages.last?.answer == "Because " })

        await store.stop(id)
        #expect(store.answerState(of: id) == .failed(reason: AskStore.outlivedStopReason, output: ""))
        #expect(store.openConversation(of: main)?.messages.last?.answer == "Because ")
        #expect(store.send("Then?", in: main))
        #expect(await eventually { asker.asked.count == 3 })
        let next = try #require(asker.asked.last?.session)
        #expect(next == .new(next.id))
        #expect(next.id != id)
        #expect(await answered(store, next.id))
        #expect(store.openConversation(of: main)?.sessionID == next.id)
    }

    @Test("An answer under way when the project closes keeps what it wrote, failed: Ask again sends it after a launch")
    func closeKeepsTheAnswer() async throws {
        let harness = harness()
        let project = await harness.open()
        let store = project.ask
        await store.restored()
        let main = project.main.path
        asker.replies.withLock { $0 = [.hold] }
        #expect(store.send("Why?", in: main))
        let id = try #require(store.openConversation(of: main)?.sessionID)
        #expect(await eventually { store.openConversation(of: main)?.messages.first?.answer == "Because " })

        store.close()
        let kept = try await kept(harness, project)
        #expect(kept.first?.messages.first?.answer == "Because ")
        #expect(kept.first?.messages.first?.failure == .failed(reason: AskStore.closedReason, output: ""))
        #expect(await eventually { harness.sessions.live.withLock { $0.isEmpty } })

        let again = AskStore(project: project, models: AgentModelsStore())
        await again.restored()
        #expect(again.answerState(of: id).canAskAgain)
        #expect(again.askAgain(id))
        #expect(await eventually { asker.asked.count == 2 })
        let retried = try #require(asker.asked.last?.session)
        #expect(await answered(again, retried.id))
        #expect(again.answerState(of: retried.id) == .done)
    }

    @Test("The conversations of a server that did not answer at first are read once it answers")
    func restoreOnceTheServerAnswers() async throws {
        let server = PlaceStoresTests.Server(
            workspaces: [],
            ask: AskParts(agents: [.claude: asker], environment: { [:] }, stopGrace: .zero)
        )
        let harness = Harness(servers: server.parts)
        let project = await harness.open()
        let result = try await server.add(to: harness, project: project)
        server.answers(harness, result)
        #expect(await eventually { project.places.stores.first?.places.isLive == true })
        let place = try #require(project.places.stores.first)
        let conversation = AskConversation(
            sessionID: "5b0c3c3e-8d1e-4f3b-9f0a-2c1b7a6f0d11",
            agent: .claude,
            copy: place.main.path.path(percentEncoded: false),
            title: "Why?",
            messages: [AskMessage(question: "Why?", answer: "Because.")]
        )
        try await HostAsk(client: server.client).save(conversation, project: PathKey.normalized(place.project.root))
        harness.store.machines.noteUnreached(server.name)
        await server.client.disconnect()

        let store = place.ask
        await store.restored()
        #expect(store.conversations.isEmpty)

        _ = try await server.client.connect(over: await server.host.connect())
        server.answers(harness, result)
        #expect(await eventually { store.conversations.map(\.sessionID) == [conversation.sessionID] })
        #expect(store.openConversation(of: place.main.path)?.messages.first?.answer == "Because.")
        await server.client.disconnect()
    }

    @Test("A change made just before quit is kept on the host once the quit returns")
    func quitWaitsForKeeping() async throws {
        let cut = CallCut()
        let harness = harness(transport: cut.wrap)
        let project = await harness.open()
        let store = project.ask
        await store.restored()
        #expect(store.send("Why?", in: project.main.path))
        let conversation = try #require(store.openConversation(of: project.main.path))
        #expect(await answered(store, conversation.sessionID))
        await store.kept()

        cut.hold("ask.save")
        store.finish(conversation.sessionID)
        let ended = Latch()
        let quit = Task {
            await harness.store.shutdown()
            ended.open()
        }
        #expect(await eventually { cut.stalledSends > 0 })
        #expect(!ended.isOpen)
        cut.heal()
        await quit.value

        // The app's own client of this Mac's host is gone with the quit.
        let client = HostClient(
            identity: HostClient.Identity(
                build: harness.thisMac.build,
                client: ClientInfo(kind: .mac, id: "next-launch", name: "Next launch"),
                requiresExactBuild: true
            )
        )
        _ = try await client.connect(over: await harness.thisMac.connect())
        let kept = try await HostAsk(client: client).conversations(of: PathKey.normalized(project.project.root))
        #expect(kept.map(\.isFinished) == [true])
        await client.disconnect()
    }

    @Test("Finish and a copy that goes end conversations; Sessions still has them")
    func finishAndRemovedCopy() async throws {
        let harness = harness(workspaces: ["ws-1"])
        let project = await harness.open()
        let store = project.ask
        await store.restored()
        let main = project.main.path
        let workspace = try #require(project.workspaces.first).path
        #expect(store.send("Why main?", in: main))
        #expect(store.send("Why the workspace?", in: workspace))
        let inMain = try #require(store.openConversation(of: main)?.sessionID)
        let inWorkspace = try #require(store.openConversation(of: workspace)?.sessionID)
        #expect(await answered(store, inMain))
        #expect(await answered(store, inWorkspace))

        store.finish(inMain)
        #expect(store.openConversation(of: main) == nil)
        #expect(store.conversations(of: main).isEmpty)

        harness.git.repository.withLock { $0.workspaces = [] }
        await project.refreshGit()
        #expect(project.workspaces.isEmpty)
        #expect(store.openConversation(of: workspace) == nil)
        #expect(store.conversations.map(\.isFinished) == [true, true])
        #expect(try await kept(harness, project).map(\.isFinished) == [true, true])
    }

    @Test("Conversations come back at launch, finished where their copy went meanwhile")
    func restore() async throws {
        let harness = harness()
        let project = await harness.open()
        let main = project.main.path
        #expect(project.ask.send("Why?", in: main))
        let id = try #require(project.ask.openConversation(of: main)?.sessionID)
        #expect(await answered(project.ask, id))
        let gone = AskConversation(
            sessionID: "5b0c3c3e-8d1e-4f3b-9f0a-2c1b7a6f0d11",
            agent: .claude,
            copy: project.project.root.appending(path: ".worktrees/ws-9").path(percentEncoded: false),
            title: "Why there?",
            messages: [AskMessage(question: "Why there?", answer: "Because.")]
        )
        try await HostAsk(client: harness.thisMac.client)
            .save(gone, project: PathKey.normalized(project.project.root))
        let kept = try await kept(harness, project)

        let again = AskStore(project: project, models: AgentModelsStore())
        await again.restored()
        #expect(again.conversations.map(\.sessionID) == kept.map(\.sessionID))
        #expect(again.openConversation(of: main)?.messages.first?.answer == "Because resume needs it.")
        #expect(again.conversations.last?.isFinished == true)
    }

    @Test("A failed answer and a session never begun come back at launch: Ask again and the next question start anew")
    func restoreFailed() async throws {
        let harness = harness()
        let project = await harness.open()
        let store = project.ask
        await store.restored()
        let main = project.main.path
        asker.replies.withLock { $0 = [.missing, .fail(reason: "API Error: 500", output: "boom\n")] }
        #expect(store.send("Why?", in: main))
        let missing = try #require(store.openConversation(of: main)?.sessionID)
        #expect(await answered(store, missing))
        store.startNew(in: main)
        #expect(store.send("How?", in: main))
        let failed = try #require(store.openConversation(of: main)?.sessionID)
        #expect(await answered(store, failed))
        let kept = try await kept(harness, project)
        #expect(kept.map(\.isStarted) == [false, true])

        let again = AskStore(project: project, models: AgentModelsStore())
        await again.restored()
        #expect(again.answerState(of: missing) == .programNotFound(reason: "claude not found"))
        #expect(again.answerState(of: failed) == .failed(reason: "API Error: 500", output: "boom\n"))

        again.open(missing)
        #expect(again.send("And now?", in: main))
        let renewed = try #require(again.openConversation(of: main)?.sessionID)
        #expect(renewed != missing)
        #expect(await answered(again, renewed))
        #expect(asker.asked.last?.session == .new(renewed))

        #expect(again.askAgain(failed))
        #expect(await eventually { asker.asked.count == 4 })
        let retried = try #require(asker.asked.last?.session)
        #expect(retried != .new(failed) && retried != .resume(failed))
        #expect(await answered(again, retried.id))
        #expect(again.answerState(of: retried.id) == .done)
        await again.kept()
        #expect(try await self.kept(harness, project).allSatisfy { $0.messages.last?.failure == nil })
    }

    @Test("A conversation kept before Drakkar noted whether its session began resumes it")
    func restoreKeptBeforeStartNoted() throws {
        let conversation = AskConversation(sessionID: "s1", agent: .claude, copy: "/copy", title: "", isStarted: false)
        var record = try #require(
            JSONSerialization.jsonObject(with: JSONEncoder().encode(conversation)) as? [String: Any]
        )
        record["isStarted"] = nil
        let old = try JSONDecoder().decode(AskConversation.self, from: JSONSerialization.data(withJSONObject: record))
        #expect(old.isStarted)
    }

    @Test("Open in terminal stops the answer, then resumes its session in a tab of its copy, not a fork")
    func openInTerminal() async throws {
        let harness = harness()
        let project = await harness.open()
        let store = project.ask
        await store.restored()
        let main = project.main.path
        asker.replies.withLock { $0 = [.hold] }
        #expect(store.send("Why?", in: main))
        let id = try #require(store.openConversation(of: main)?.sessionID)
        #expect(await eventually { harness.sessions.live.withLock { $0.contains { $0.sessionID == id } } })
        let tabs = project.tabs.count

        await store.openInTerminal(id)
        #expect(harness.sessions.live.withLock { $0.isEmpty })
        #expect(store.answerState(of: id) == .done)
        #expect(store.openConversation(of: main) == nil)
        #expect(store.conversations.first?.isFinished == true)
        #expect(project.tabs.count == tabs + 1)
        let pane = try #require(project.activeTab?.agentPane)
        #expect(await eventually { pane.command != nil })
        #expect(pane.command?.command?.contains("--resume \(id)") == true)
        #expect(pane.command?.command?.contains("--fork-session") == false)
        #expect(pane.sessionID == id)
        #expect(pane.directory == main)
    }

    @Test("A copy's agent tab does not take up a conversation's session")
    func latestResumableSkipsAsk() async throws {
        let harness = harness()
        let project = await harness.open()
        let store = project.ask
        await store.restored()
        let main = project.main.path
        #expect(store.send("Why?", in: main))
        let asked = try #require(store.openConversation(of: main)?.sessionID)
        #expect(await answered(store, asked))
        func summary(_ id: String, updated: TimeInterval) -> SessionSummary {
            SessionSummary(
                id: id,
                agent: .claude,
                cwd: main,
                title: id,
                titleSource: .firstPrompt,
                branch: "main",
                messageCount: 2,
                startedAt: nil,
                updatedAt: Date(timeIntervalSince1970: updated),
                isHeadless: false,
                transcript: URL(filePath: "/t/\(id).jsonl")
            )
        }
        let older = UUID().uuidString.lowercased()
        harness.sessions.summaries.withLock { $0 = [summary(older, updated: 100), summary(asked, updated: 200)] }
        #expect(await project.panePrograms.latestSession(in: main)?.id == older)
    }
}
