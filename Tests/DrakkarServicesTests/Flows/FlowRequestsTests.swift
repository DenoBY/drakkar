import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Flow requests")
struct FlowRequestsTests {
    private static let rule = FlowLine(id: "tabs", title: "Use tabs", kind: .rule(text: "Indent with tabs."))
    private static let spaces = FlowLine(id: "tabs", title: "Use tabs", kind: .rule(text: "Indent with spaces."))
    private static let flow = "default"
    private static let claude = AgentChangeAuthor(agent: .claude, place: "shop · main", savedAt: .now)

    private static func request(_ kind: FlowLineChange.Kind, of line: String = "tabs") -> FlowRequest {
        FlowRequest(by: claude, FlowLineChange(flow: flow, line: line, kind: kind))
    }

    private func store(in temp: TempFolder) -> FileFlowStore {
        FileFlowStore(folder: AppSupportFolder(url: temp.url), watcher: FakeFileWatcher())
    }

    @Test("A rule an agent adds waits, also after a new start, until Allow of what was shown")
    func addedRule() async throws {
        let temp = try TempFolder()
        let first = store(in: temp)
        try await first.ask(Self.request(.add(Self.rule)))
        let again = store(in: temp)
        let snapshot = await again.load()
        #expect(snapshot.isAwaitingApproval("tabs", in: Self.flow))
        #expect(snapshot.changedBy == [FlowLineRef(flow: Self.flow, line: "tabs"): "claude"])

        await #expect(throws: FlowStoreError.changedSince(flow: Self.flow, line: "tabs")) {
            try await again.approveLine("tabs", in: Self.flow, as: Self.spaces)
        }
        try await again.approveLine("tabs", in: Self.flow, as: Self.rule)
        #expect(await store(in: temp).load().awaitingApproval.isEmpty)
    }

    @Test("A new line whose next save fails keeps waiting under the request before")
    func failedSaveOfAnAddedLine() async throws {
        let temp = try TempFolder()
        let store = store(in: temp)
        let skill = FlowLine(
            id: "tabs",
            title: "Tabs",
            kind: .skill(FlowSkill(name: "tabs", when: "always", body: "Use tabs."))
        )
        let first = Self.request(.add(skill))
        try await store.ask(first)
        await #expect(throws: FlowStoreError.self) { try await store.ask(Self.request(.add(Self.rule))) }
        let snapshot = await store.load()
        #expect(snapshot.requests == [first.change.subject: first])
        #expect(snapshot.isAwaitingApproval("tabs", in: Self.flow))
    }

    @Test("A change of a line leaves its file until Allow, which writes it; one declined is forgotten")
    func change() async throws {
        let temp = try TempFolder()
        let first = store(in: temp)
        try await first.saveLine(Self.rule, in: Self.flow, approvedByUser: true)
        let request = Self.request(.save(Self.spaces))
        try await first.ask(request)

        let again = store(in: temp)
        let snapshot = await again.load()
        #expect(snapshot.flow(Self.flow)?.line("tabs") == Self.rule && snapshot.awaitingApproval.isEmpty)
        #expect(snapshot.requests == [request.change.subject: request])
        try await again.declineRequest(request)
        #expect(await store(in: temp).load().requests.isEmpty)

        let later = Self.request(.delete)
        try await again.ask(later)
        await #expect(throws: FlowStoreError.changedSince(flow: Self.flow, line: "tabs")) {
            try await again.declineRequest(request)
        }
        #expect(await again.load().requests == [later.change.subject: later])
        try await again.ask(request)
        try await again.allowRequest(request, over: Self.rule)
        let allowed = await store(in: temp).load()
        #expect(allowed.flow(Self.flow)?.line("tabs") == Self.spaces)
        #expect(allowed.requests.isEmpty && allowed.awaitingApproval.isEmpty)
    }

    @Test("A command allowed before keeps its Allow while a change waits, and runs the new one once allowed")
    func command() async throws {
        let temp = try TempFolder()
        let store = self.store(in: temp)
        let old = FlowLine(id: "lint", title: "Lint", kind: .messageCommand(FlowCommand(command: "make lint")))
        let new = FlowLine(id: "lint", title: "Lint", kind: .messageCommand(FlowCommand(command: "make fast")))
        try await store.saveLine(old, in: Self.flow, approvedByUser: true)
        let request = Self.request(.save(new), of: "lint")
        try await store.ask(request)
        #expect(await store.load().awaitingApproval.isEmpty)
        try await store.allowRequest(request, over: old)
        let snapshot = await store.load()
        #expect(snapshot.flow(Self.flow)?.line("lint") == new && snapshot.awaitingApproval.isEmpty)
    }

    @Test("Allow of a change does not allow a command that waited for another reason")
    func changeOfWaitingCommand() async throws {
        let temp = try TempFolder()
        let store = self.store(in: temp)
        var line = FlowLine(id: "lint", title: "Lint", kind: .messageCommand(FlowCommand(command: "make lint")))
        try await store.saveLine(line, in: Self.flow, approvedByUser: false, changedBy: .outside)
        let shown = line
        line.title = "Lint it"
        let request = Self.request(.save(line), of: "lint")
        try await store.ask(request)
        try await store.allowRequest(request, over: shown)
        let snapshot = await store.load()
        #expect(snapshot.flow(Self.flow)?.line("lint") == line)
        #expect(snapshot.isAwaitingApproval("lint", in: Self.flow))
    }

    @Test("A deletion waits; the line deleted and put back takes its request along, a deleted flow drops them")
    func deletion() async throws {
        let temp = try TempFolder()
        let store = self.store(in: temp)
        try await store.saveLine(Self.rule, in: Self.flow, approvedByUser: true)
        let request = Self.request(.delete)
        try await store.ask(request)
        let removed = try await store.deleteLine("tabs", in: Self.flow)
        #expect(await store.load().requests.isEmpty)
        try await store.restoreLine(removed, approvedByUser: true)
        #expect(await store.load().requests == [request.change.subject: request])
        try await store.allowRequest(request, over: Self.rule)
        #expect(await store.load().flow(Self.flow)?.lines.isEmpty == true)

        try await store.ask(Self.request(.add(Self.rule)))
        try await store.deleteFlow(Self.flow)
        #expect(await self.store(in: temp).load().requests.isEmpty)
    }

    @Test("A line an agent added waits in a copy of its flow too, and works once the user rewrites its command")
    func addedElsewhere() async throws {
        let temp = try TempFolder()
        let store = self.store(in: temp)
        try await store.ask(Self.request(.add(Self.rule)))
        let copy = try await store.duplicateFlow(Self.flow, named: "Copy", avoiding: [])
        #expect(await store.load().isAwaitingApproval("tabs", in: copy))
        try await store.saveLine(Self.spaces, in: copy, approvedByUser: true)
        #expect(await store.load().awaitingApproval == [FlowLineRef(flow: Self.flow, line: "tabs")])
    }
}
