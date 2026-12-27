import DrakkarHost
import DrakkarModel
import DrakkarProtocol
import DrakkarServices
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarState

/// Ask with two agents: Claude, and one that names its sessions itself.
@MainActor
@Suite("Ask with two agents", .hangGuard)
struct AskAgentsTests {
    private static let named = "01a2b15d-0663-7171-9758-3be6cbe5f27d"

    /// `project` where `askChoices` may answer.
    private final class Place: AskProject {
        let project: ProjectStore
        let askChoices: [AgentKind]
        let askMachine: HostID? = nil
        private(set) var lastModels: [AgentKind: String] = [:]
        private(set) var opened: (start: AgentStart, agent: AgentKind)?

        init(_ project: ProjectStore, _ choices: [AgentKind]) {
            self.project = project
            askChoices = choices
        }

        var model: ProjectModel { project.model }
        var placeClient: HostClient? { project.placeClient }
        var isShowingTabs: Bool { project.isShowingTabs }
        var copiesWereListed: Bool { project.copiesWereListed }
        var fileInFront: (code: AskCode, copy: URL)? { nil }
        func lastAskModel(of agent: AgentKind) -> String? { lastModels[agent] }
        func keepAskModel(_ id: String?, of agent: AgentKind) { lastModels[agent] = id }
        func workspace(of tab: TabModel) -> WorkspaceModel { project.workspace(of: tab) }
        func openSession(_ start: AgentStart, of agent: AgentKind, in copy: WorkspaceModel, directory: URL) {
            opened = (start, agent)
        }
    }

    private struct Bench {
        let harness: Harness
        let place: Place
        let store: AskStore
        let models: AgentModelsStore
        let copy: URL

        func kept() async throws -> [AskConversation] {
            await store.kept()
            return try await HostAsk(client: harness.thisMac.client)
                .conversations(of: PathKey.normalized(place.project.project.root))
        }

        func answered() async throws -> AskConversation {
            let isDone = await eventually {
                store.openConversation(of: copy).map { store.answerState(of: $0.sessionID) != .running } ?? false
            }
            #expect(isDone)
            return try #require(store.openConversation(of: copy))
        }
    }

    private let claude = ScriptedAsker()
    private let other = ScriptedAsker(ownSessions: [named])

    private func bench(_ choices: [AgentKind] = [.claude, .codex]) async -> Bench {
        let harness = Harness(
            ask: AskParts(
                agents: [.claude: claude, .codex: other],
                environment: { [:] },
                stopGrace: .zero,
                killWait: .seconds(2)
            )
        )
        let project = await harness.open()
        let place = Place(project, choices)
        let models = AgentModelsStore()
        let store = AskStore(project: place, models: models)
        await store.restored()
        return Bench(harness: harness, place: place, store: store, models: models, copy: project.main.path)
    }

    @Test("The agent picked answers, under the session it names; the next question resumes that one")
    func ownSession() async throws {
        let bench = await bench()
        let (store, copy) = (bench.store, bench.copy)
        #expect(store.changeableAgent(in: copy) == .claude)
        store.change(agentIn: copy, to: .codex)
        #expect(store.changeableAgent(in: copy) == .codex)
        store.send("Who clears it?", in: copy)
        #expect(store.changeableAgent(in: copy) == nil)

        let first = try await bench.answered()
        #expect(first.sessionID == Self.named && first.agent == .codex && first.isStarted)
        #expect(first.messages.map(\.answer) == ["Because resume needs it."])
        #expect(store.conversations.count == 1)
        #expect(try await bench.kept().map(\.sessionID) == [Self.named])

        store.send("And then?", in: copy)
        _ = try await bench.answered()
        #expect(other.asked.last?.session == .resume(Self.named))
        #expect(claude.asked.isEmpty)
        await store.openInTerminal(Self.named)
        #expect(bench.place.opened?.agent == .codex)
        #expect(bench.place.opened?.start == .resume(sessionID: Self.named))
    }

    @Test("Stop ends an answer whose session took another name while it ran")
    func stopRenamed() async throws {
        let bench = await bench([.codex, .claude])
        other.replies.withLock { $0 = [.hold] }
        bench.store.send("Why?", in: bench.copy)
        #expect(await eventually { bench.store.conversations.first?.messages.first?.answer == "Because " })
        #expect(bench.store.answerState(of: Self.named) == .running)
        await bench.store.stop(Self.named)
        #expect(bench.store.answerState(of: Self.named) == .done)
        #expect(bench.store.canSend(in: bench.copy))
    }

    @Test("A pick lasts for one new conversation")
    func pickOnce() async throws {
        let bench = await bench()
        let (store, copy) = (bench.store, bench.copy)
        store.change(agentIn: copy, to: .codex)
        store.startNew(in: copy)
        #expect(store.agentOfNew(in: copy) == .claude)
    }

    @Test("One agent leaves nothing to pick and no marks in the list")
    func oneAgent() async throws {
        let bench = await bench([.claude])
        #expect(bench.store.changeableAgent(in: bench.copy) == nil)
        #expect(!bench.store.tellsAgents)
        bench.store.change(agentIn: bench.copy, to: .codex)
        #expect(bench.store.agentOfNew(in: bench.copy) == .claude)
    }

    @Test("Where the main agent is not found, the other takes the question over; once one answered, none does")
    func askInstead() async throws {
        let bench = await bench([.codex, .claude])
        let (store, copy) = (bench.store, bench.copy)
        other.replies.withLock { $0 = [.missing] }
        store.send("Why?", in: copy)
        let failed = try await bench.answered()
        #expect(store.answerState(of: failed.sessionID) == .programNotFound(reason: "claude not found"))
        #expect(store.changeableAgent(in: copy) == .codex)
        await store.openInTerminal(failed.sessionID)
        #expect(bench.place.opened == nil)

        store.change(agentIn: copy, to: .claude)
        let answered = try await bench.answered()
        #expect(answered.agent == .claude && answered.messages.map(\.question) == ["Why?"])
        #expect(answered.messages.map(\.answer) == ["Because resume needs it."])
        #expect(claude.asked.map(\.question) == ["Why?"])
        #expect(store.changeableAgent(in: copy) == nil)
        store.change(agentIn: copy, to: .codex)
        #expect(store.openConversation(of: copy)?.agent == .claude)
        #expect(try await bench.kept().map(\.agent) == [.claude])
    }

    // MARK: - Models

    private static let offered = [
        AgentModel(id: "opus", label: "Opus 5.6"), AgentModel(id: "haiku", label: "Haiku 5.5"),
    ]
    private static let standard = AgentModel(id: "claude-opus-5-6", label: "Opus 5.6")

    @Test("A question goes to the agent's default until the user picks a model; the pick is kept and goes with it")
    func pickedModel() async throws {
        let bench = await bench()
        let (store, copy) = (bench.store, bench.copy)
        #expect(store.model(in: copy) == nil && store.pickedModel(in: copy) == nil)
        bench.models.note(ToldAgentModels(models: Self.offered, defaultModel: Self.standard), of: .claude, on: nil)
        #expect(store.model(in: copy) == Self.standard && store.modelChoices(in: copy) == Self.offered)
        store.send("Why?", in: copy)
        _ = try await bench.answered()
        #expect(claude.asked.map(\.model) == [Self.standard.id])

        store.startNew(in: copy)
        store.change(modelIn: copy, to: "haiku")
        #expect(store.model(in: copy)?.label == "Haiku 5.5")
        store.send("And here?", in: copy)
        #expect(try await bench.answered().model == "haiku")
        #expect(claude.asked.map(\.model) == [Self.standard.id, "haiku"])
        #expect(try await bench.kept().map(\.model) == [nil, "haiku"])
    }

    @Test("The next new conversation begins with the model last picked for its agent, not for another")
    func lastModel() async throws {
        let bench = await bench()
        let (store, copy) = (bench.store, bench.copy)
        store.change(modelIn: copy, to: "haiku")
        store.startNew(in: copy)
        #expect(store.pickedModel(in: copy) == "haiku")

        store.change(agentIn: copy, to: .codex)
        #expect(store.pickedModel(in: copy) == nil)
        store.change(modelIn: copy, to: "gpt-6-luna")
        #expect(bench.place.lastModels == [.claude: "haiku", .codex: "gpt-6-luna"])
        store.change(agentIn: copy, to: .codex)
        #expect(store.pickedModel(in: copy) == "gpt-6-luna")
        store.change(agentIn: copy, to: .claude)
        #expect(store.pickedModel(in: copy) == nil)
        store.startNew(in: copy)
        #expect(store.pickedModel(in: copy) == "haiku")
    }

    @Test("A conversation takes another model from its next question on; back to Default names the agent's default")
    func modelOfBegunConversation() async throws {
        let bench = await bench()
        let (store, copy) = (bench.store, bench.copy)
        bench.models.note(ToldAgentModels(models: Self.offered, defaultModel: Self.standard), of: .claude, on: nil)
        store.send("Why?", in: copy)
        _ = try await bench.answered()
        for id in ["haiku", nil] {
            store.change(modelIn: copy, to: id)
            #expect(try await bench.kept().map(\.model) == [id])
            store.send("And then?", in: copy)
            _ = try await bench.answered()
        }
        #expect(claude.asked.map(\.model) == [Self.standard.id, "haiku", Self.standard.id])
        #expect(bench.place.lastModels.isEmpty)
    }

    @Test("A picked model its agent offers no more stays picked and listed")
    func modelGone() async throws {
        let bench = await bench()
        let (store, copy) = (bench.store, bench.copy)
        store.change(modelIn: copy, to: "claude-opus-4")
        bench.models.note(ToldAgentModels(models: Self.offered), of: .claude, on: nil)
        let gone = AgentModel(id: "claude-opus-4", label: "claude-opus-4")
        #expect(store.model(in: copy) == gone && store.modelChoices(in: copy) == Self.offered + [gone])
        store.send("Why?", in: copy)
        _ = try await bench.answered()
        #expect(claude.asked.map(\.model) == ["claude-opus-4"])
    }

    @Test("An agent that takes a question over goes to its own default")
    func modelOfAgentInstead() async throws {
        let bench = await bench([.codex, .claude])
        let (store, copy) = (bench.store, bench.copy)
        other.replies.withLock { $0 = [.missing] }
        store.change(modelIn: copy, to: "gpt-6-luna")
        store.send("Why?", in: copy)
        _ = try await bench.answered()
        store.change(agentIn: copy, to: .claude)
        #expect(try await bench.answered().model == nil)
        #expect(claude.asked.map(\.model) == [nil])
    }

    @Test("A conversation kept before Drakkar offered models reads as one on the default")
    func keptWithoutModel() throws {
        let kept = #"{"sessionID":"s","agent":"claude","copy":"/work","title":"Why?","messages":[]}"#
        #expect(try JSONDecoder().decode(AskConversation.self, from: Data(kept.utf8)).model == nil)
    }
}
