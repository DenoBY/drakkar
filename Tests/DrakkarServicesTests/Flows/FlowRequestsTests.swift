import DrakkarModel
import DrakkarTestSupport
import Foundation
import Testing

@testable import DrakkarServices

@Suite("Flow requests")
struct FlowRequestsTests {
    private static let rule = FlowLine(tabs, title: "Use tabs", text: "Indent with tabs.")
    private static let spaces = FlowLine(tabs, title: "Use tabs", text: "Indent with spaces.")
    private static let tabs = FlowPlace(kind: .rule, name: "tabs")
    private static let flow = "default"
    private static let claude = AgentChangeAuthor(agent: .claude, place: "shop · main", savedAt: .now)

    private static func request(_ kind: FlowLineChange.Kind, of line: String = tabs.path) -> FlowRequest {
        FlowRequest(by: claude, FlowLineChange(flow: flow, line: line, kind: kind))
    }

    private func store(in temp: TempFolder) -> FileFlowStore {
        FileFlowStore(folder: AppSupportFolder(url: temp.url), watcher: FakeFileWatcher(), oldFlows: nil)
    }

    private static func hook(_ command: String, files: [FlowLineFile] = []) -> FlowLine {
        FlowLine(
            FlowPlace(agent: .claude, kind: .hook, name: "lint"),
            title: "Lint",
            text: #"{"hooks": {"Stop": [{"hooks": [{"type": "command", "command": "\#(command)"}]}]}}"#,
            files: files
        )
    }

    private static func file(_ path: String, _ text: String) -> FlowLineFile {
        FlowLineFile(path: path, data: Data(text.utf8))
    }

    @Test("A rule an agent adds waits, also after a new start, until Allow of what was shown")
    func addedRule() async throws {
        let temp = try TempFolder()
        let first = store(in: temp)
        try await first.ask(Self.request(.add(Self.rule)))
        let again = store(in: temp)
        let snapshot = await again.load()
        #expect(snapshot.isAwaitingApproval(Self.tabs.path, in: Self.flow))
        #expect(snapshot.changedBy == [FlowLineRef(flow: Self.flow, line: Self.tabs.path): "claude"])

        await #expect(throws: FlowStoreError.changedSince(flow: Self.flow, line: Self.tabs.path)) {
            try await again.approveLine(Self.tabs.path, in: Self.flow, as: Self.spaces)
        }
        try await again.approveLine(Self.tabs.path, in: Self.flow, as: Self.rule)
        #expect(await store(in: temp).load().awaitingApproval.isEmpty)
    }

    @Test("A new line whose next save fails keeps waiting under the request before")
    func failedSaveOfAnAddedLine() async throws {
        let temp = try TempFolder()
        let store = store(in: temp)
        let first = Self.request(.add(Self.rule))
        try await store.ask(first)
        try temp.write("{ broken", to: "flows/default/flow.json")
        await #expect(throws: FlowStoreError.brokenManifest(flow: Self.flow)) {
            try await store.ask(Self.request(.add(Self.spaces)))
        }
        let snapshot = await store.load()
        #expect(snapshot.requests == [first.change.subject: first])
        #expect(snapshot.isAwaitingApproval(Self.tabs.path, in: Self.flow))
        #expect(snapshot.flow(Self.flow)?.line(Self.tabs.path)?.text == Self.rule.text)
    }

    @Test("A change of a line leaves its file until Allow, which writes it; one declined is forgotten")
    func change() async throws {
        let temp = try TempFolder()
        let first = store(in: temp)
        try await first.saveLine(Self.rule, in: Self.flow, approvedByUser: true)
        let request = Self.request(.save(FlowLineEdit(from: Self.rule, to: Self.spaces)))
        try await first.ask(request)

        let again = store(in: temp)
        let snapshot = await again.load()
        #expect(snapshot.flow(Self.flow)?.line(Self.tabs.path) == Self.rule && snapshot.awaitingApproval.isEmpty)
        #expect(snapshot.requests == [request.change.subject: request])
        try await again.declineRequest(request)
        #expect(await store(in: temp).load().requests.isEmpty)

        let later = Self.request(.delete)
        try await again.ask(later)
        await #expect(throws: FlowStoreError.changedSince(flow: Self.flow, line: Self.tabs.path)) {
            try await again.declineRequest(request)
        }
        #expect(await again.load().requests == [later.change.subject: later])
        try await again.ask(request)
        try await again.allowRequest(request, over: Self.rule)
        let allowed = await store(in: temp).load()
        #expect(allowed.flow(Self.flow)?.line(Self.tabs.path) == Self.spaces)
        #expect(allowed.requests.isEmpty && allowed.awaitingApproval.isEmpty)
    }

    @Test("A command allowed before keeps its Allow while a change waits, and runs the new one once allowed")
    func command() async throws {
        let temp = try TempFolder()
        let store = self.store(in: temp)
        let old = Self.hook("make lint")
        let new = Self.hook("make fast")
        try await store.saveLine(old, in: Self.flow, approvedByUser: true)
        let request = Self.request(.save(FlowLineEdit(from: old, to: new)), of: old.id)
        try await store.ask(request)
        #expect(await store.load().awaitingApproval.isEmpty)
        try await store.allowRequest(request, over: old)
        let snapshot = await store.load()
        #expect(snapshot.flow(Self.flow)?.line(old.id) == new && snapshot.awaitingApproval.isEmpty)
    }

    @Test("Allow of a change of a hook's files writes them all, a script as a program, what they replace in history")
    func files() async throws {
        let temp = try TempFolder()
        let store = self.store(in: temp)
        let old = Self.hook("check.sh", files: [Self.file("check.sh", "exit 0\n"), Self.file("old.txt", "old\n")])
        let new = Self.hook("check.sh", files: [Self.file("check.sh", "#!/bin/sh\nmake lint\n")])
        try await store.saveLine(old, in: Self.flow, approvedByUser: true)
        let request = Self.request(.save(FlowLineEdit(from: old, to: new)), of: old.id)
        try await store.ask(request)
        let folder = temp.url.appending(path: "flows/default/claude/hooks/lint", directoryHint: .isDirectory)
        #expect(try String(contentsOf: folder.appending(path: "check.sh"), encoding: .utf8) == "exit 0\n")

        try await store.allowRequest(request, over: old)
        let snapshot = await store.load()
        #expect(snapshot.flow(Self.flow)?.line(old.id) == new)
        #expect(snapshot.awaitingApproval.isEmpty && snapshot.requests.isEmpty)
        let script = folder.appending(path: "check.sh").path(percentEncoded: false)
        #expect(try FileManager.default.attributesOfItem(atPath: script)[.posixPermissions] as? Int == 0o755)
        #expect(await store.history(ofFile: "check.sh", line: old.id, in: Self.flow).map(\.text) == ["exit 0\n"])
        #expect(await store.history(ofFile: "old.txt", line: old.id, in: Self.flow).map(\.text) == ["old\n"])
    }

    @Test("Requests of the format before flows were files read as none; the lines they added are still named")
    func oldRequests() async throws {
        let sample = URL(filePath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/DataFiles/v0.9.0/flow-requests.json")
        let temp = try TempFolder()
        let file = temp.url.appending(path: FileFlowStore.requestsFileName)
        try Data(contentsOf: sample).write(to: file)
        let store = self.store(in: temp)
        #expect(await store.load().requests.isEmpty)
        #expect(await store.unansweredOldLines(of: Self.flow) == ["tests"])

        try await store.ask(Self.request(.add(Self.rule)))
        let written = try JSONDecoder().decode(JSONValue.self, from: Data(contentsOf: file))
        #expect(written["version"] == 2 && written["requests"]?.arrayValue?.count == 1)
        #expect(await store.unansweredOldLines(of: Self.flow) == ["tests"])
        #expect(await store.unansweredOldLines(of: "other").isEmpty)

        try FileManager.default.setAttributes(
            [.modificationDate: Date.distantPast],
            ofItemAtPath: temp.url.appending(path: "flow-requests.v1.json").path(percentEncoded: false)
        )
        let later = self.store(in: temp)
        #expect(await later.load().requests.count == 1)
        #expect(await later.unansweredOldLines(of: Self.flow) == ["tests"])
    }

    @Test("Allow of a change does not allow a command that waited for another reason")
    func changeOfWaitingCommand() async throws {
        let temp = try TempFolder()
        let store = self.store(in: temp)
        var line = Self.hook("make lint")
        try await store.saveLine(line, in: Self.flow, approvedByUser: false, changedBy: .outside)
        let shown = line
        line.title = "Lint it"
        let request = Self.request(.save(FlowLineEdit(from: shown, to: line)), of: line.id)
        try await store.ask(request)
        try await store.allowRequest(request, over: shown)
        let snapshot = await store.load()
        #expect(snapshot.flow(Self.flow)?.line(line.id) == line)
        #expect(snapshot.isAwaitingApproval(line.id, in: Self.flow))
    }

    @Test("A deletion waits; the line deleted and put back takes its request along, a deleted flow drops them")
    func deletion() async throws {
        let temp = try TempFolder()
        let store = self.store(in: temp)
        try await store.saveLine(Self.rule, in: Self.flow, approvedByUser: true)
        let request = Self.request(.delete)
        try await store.ask(request)
        let removed = try await store.deleteLine(Self.tabs.path, in: Self.flow)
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
        #expect(await store.load().isAwaitingApproval(Self.tabs.path, in: copy))
        try await store.saveLine(Self.spaces, in: copy, approvedByUser: true)
        #expect(await store.load().awaitingApproval == [FlowLineRef(flow: Self.flow, line: Self.tabs.path)])
    }
}
