import DrakkarCore
import Foundation
import Synchronization
import Testing

@testable import DrakkarServices

/// A store on a temporary Application Support folder with a hand-driven watcher and a clock that
/// moves one second per reading.
private struct Fixture {
    let temp: TempFolder
    let watcher = FakeFileWatcher()
    let store: FileFlowStore

    init() throws {
        temp = try TempFolder()
        let ticks = Mutex(0)
        store = FileFlowStore(folder: AppSupportFolder(url: temp.url), watcher: watcher) {
            let tick = ticks.withLock { value in
                value += 1
                return value
            }
            return Date(timeIntervalSince1970: 1_800_000_000 + Double(tick))
        }
    }

    var flows: URL { temp.url.appending(path: "flows", directoryHint: .isDirectory) }

    func file(_ path: String) -> URL {
        flows.appending(path: path, directoryHint: .notDirectory)
    }

    func text(_ path: String) -> String? {
        (try? Data(contentsOf: file(path))).flatMap { String(bytes: $0, encoding: .utf8) }
    }

    func historyCount(flow: String, line: String) -> Int {
        let folder = temp.url.appending(path: "flow-history/\(flow)/\(line)", directoryHint: .isDirectory)
        return (try? FileManager.default.contentsOfDirectory(atPath: folder.path(percentEncoded: false)).count) ?? 0
    }

    /// Tells the store that `path` inside `flows/` changed.
    func touch(_ path: String) {
        watcher.send([FileEvent(path: file(path).path(percentEncoded: false), flags: .modified)])
    }
}

/// Snapshots a store sent, in order.
private actor Recorder {
    private(set) var snapshots: [FlowSnapshot] = []
    private var task: Task<Void, Never>?

    func record(_ stream: AsyncStream<FlowSnapshot>) {
        task = Task {
            for await snapshot in stream {
                snapshots.append(snapshot)
            }
        }
    }

    func stop() {
        task?.cancel()
    }

    var last: FlowSnapshot? { snapshots.last }
}

private func rule(_ id: String, _ text: String) -> FlowLine {
    FlowLine(id: id, title: id.capitalized, kind: .rule(text: text))
}

private let reviewer = FlowLine(
    id: "reviewer",
    title: "Reviewer",
    kind: .role(FlowRole(callItFor: "Reviewing", instructions: "Read the diff.", model: .sonnet))
)

@Suite("Flow store")
struct FlowStoreTests {
    @Test("First launch creates the empty Default flow")
    func firstLaunch() async throws {
        let fixture = try Fixture()
        let snapshot = await fixture.store.load()
        #expect(snapshot == FlowSnapshot(flows: [Flow(slug: "default", name: "Default")]))
        #expect(fixture.text("default/flow.json") == "{\n  \"lines\" : [\n\n  ],\n  \"name\" : \"Default\"\n}\n")
    }

    @Test("Existing flows are read as they are, without a Default")
    func existingFlows() async throws {
        let fixture = try Fixture()
        try fixture.temp.write(#"{"name": "Work", "lines": ["b"]}"#, to: "flows/work/flow.json")
        try fixture.temp.write(FlowFile.serialize(rule("a", "A")), to: "flows/work/a.md")
        try fixture.temp.write(FlowFile.serialize(rule("b", "B")), to: "flows/work/b.md")
        try fixture.temp.write("notes", to: "flows/work/README.txt")
        try fixture.temp.write("x", to: "flows/.git/HEAD")
        let snapshot = await fixture.store.load()
        #expect(snapshot.flows.map(\.slug) == ["work"])
        #expect(snapshot.flow("work")?.lines.map(\.id) == ["b", "a"])
        #expect(snapshot.issues.isEmpty)
    }

    @Test("Saving a line writes its file atomically and adds it to the order once")
    func saveLine() async throws {
        let fixture = try Fixture()
        _ = await fixture.store.load()
        try await fixture.store.saveLine(reviewer, in: "default")
        var edited = reviewer
        edited.title = "Strict reviewer"
        try await fixture.store.saveLine(edited, in: "default")

        #expect(fixture.text("default/reviewer.md") == FlowFile.serialize(edited))
        let flow = try #require(await fixture.store.load().flow("default"))
        #expect(flow.lines == [edited])
        #expect(
            try FlowFile.parseManifest(Data(fixture.text("default/flow.json")?.utf8 ?? "".utf8)).lines == ["reviewer"]
        )
        let names = try FileManager.default.contentsOfDirectory(
            atPath: fixture.flows.appending(path: "default").path(percentEncoded: false)
        )
        #expect(names.sorted() == ["flow.json", "reviewer.md"])
        #expect(
            await fixture.store.history(of: "reviewer", in: "default").map(\.text) == [FlowFile.serialize(reviewer)]
        )
    }

    @Test("History keeps the last 20 versions of a line, newest first")
    func historyLimit() async throws {
        let fixture = try Fixture()
        for number in 0..<25 {
            try await fixture.store.saveLine(rule("notes", "Version \(number)"), in: "default")
        }
        #expect(fixture.historyCount(flow: "default", line: "notes") == 20)
        let history = await fixture.store.history(of: "notes", in: "default")
        #expect(history.first?.text == FlowFile.serialize(rule("notes", "Version 23")))
        #expect(history.last?.text == FlowFile.serialize(rule("notes", "Version 4")))
        #expect(history.first?.stamp.count == "yyyyMMdd-HHmmss-SSS".count)
    }

    @Test("Saving into a missing flow or with a bad id fails")
    func saveErrors() async throws {
        let fixture = try Fixture()
        await #expect(throws: FlowStoreError.noSuchFlow("work")) {
            try await fixture.store.saveLine(reviewer, in: "work")
        }
        var bad = reviewer
        bad.id = "Reviewer"
        await #expect(throws: FlowStoreError.invalidLineID("Reviewer")) {
            try await fixture.store.saveLine(bad, in: "default")
        }
    }

    @Test("Deleting a line removes its file and order entry and keeps its text in history")
    func deleteLine() async throws {
        let fixture = try Fixture()
        try await fixture.store.saveLine(reviewer, in: "default")
        try await fixture.store.deleteLine("reviewer", in: "default")
        #expect(fixture.text("default/reviewer.md") == nil)
        #expect(await fixture.store.load().flow("default")?.lines.isEmpty == true)
        #expect(
            await fixture.store.history(of: "reviewer", in: "default").map(\.text) == [FlowFile.serialize(reviewer)]
        )
        await #expect(throws: FlowStoreError.noSuchLine(flow: "default", line: "reviewer")) {
            try await fixture.store.deleteLine("reviewer", in: "default")
        }
    }

    @Test("Flows are created, renamed in place, duplicated with their lines and deleted")
    func flows() async throws {
        let fixture = try Fixture()
        let work = try await fixture.store.createFlow(named: " Work ")
        #expect(work == "work")
        #expect(try await fixture.store.createFlow(named: "work") == "work-2")
        try await fixture.store.saveLine(reviewer, in: work)

        try await fixture.store.renameFlow(work, to: "Day job")
        #expect(await fixture.store.load().flow(work)?.name == "Day job")

        let copy = try await fixture.store.duplicateFlow(work, named: "Claude experiments")
        #expect(copy == "experiments")
        #expect(
            await fixture.store.load().flow(copy) == Flow(slug: copy, name: "Claude experiments", lines: [reviewer])
        )

        try await fixture.store.deleteFlow(work)
        let snapshot = await fixture.store.load()
        #expect(snapshot.flows.map(\.name) == ["Claude experiments", "Default", "work"])
        #expect(!FileManager.default.fileExists(atPath: fixture.file("work").path(percentEncoded: false)))
        #expect(fixture.historyCount(flow: "work", line: "reviewer") == 1)
        await #expect(throws: FlowStoreError.emptyName) {
            try await fixture.store.createFlow(named: "  ")
        }
    }

    @Test("An edit made by hand reaches the stream; the store's own write does not come back")
    func watchesOutsideEdits() async throws {
        let fixture = try Fixture()
        let recorder = Recorder()
        await recorder.record(await fixture.store.snapshots())
        #expect(await eventually { await recorder.snapshots.count == 1 })
        #expect(fixture.watcher.watchedRoots.withLock { $0 } == [fixture.flows])

        try await fixture.store.saveLine(reviewer, in: "default")
        #expect(await eventually { await recorder.snapshots.count == 2 })
        fixture.touch("default/reviewer.md")
        fixture.touch("default/.reviewer.md.1234.tmp")

        try fixture.temp.write(
            FlowFile.serialize(rule("by-hand", "Typed in an editor")),
            to: "flows/default/by-hand.md"
        )
        fixture.touch("default/by-hand.md")
        #expect(await eventually { await recorder.last?.flow("default")?.line("by-hand") != nil })
        #expect(await recorder.snapshots.count == 3)
        await recorder.stop()
    }

    @Test("A broken file keeps the last good line and reports an issue until it is fixed")
    func brokenFile() async throws {
        let fixture = try Fixture()
        let recorder = Recorder()
        await recorder.record(await fixture.store.snapshots())
        try await fixture.store.saveLine(reviewer, in: "default")

        try fixture.temp.write("---\nkind: role\ncall-it-for: x\nmodel: opuss\n---\n", to: "flows/default/reviewer.md")
        fixture.touch("default/reviewer.md")
        #expect(await eventually { await recorder.last?.issues.isEmpty == false })
        let broken = try #require(await recorder.last)
        #expect(broken.issues == [FlowIssue(file: "default/reviewer.md", message: #"unknown model "opuss""#)])
        #expect(broken.flow("default")?.lines == [reviewer])

        var fixed = reviewer
        fixed.title = "Fixed"
        try fixture.temp.write(FlowFile.serialize(fixed), to: "flows/default/reviewer.md")
        fixture.touch("default/reviewer.md")
        #expect(await eventually { await recorder.last?.issues.isEmpty == true })
        #expect(await recorder.last?.flow("default")?.lines == [fixed])
        await recorder.stop()
    }

    @Test("A file name that is not kebab-case is reported, not loaded")
    func badFileName() async throws {
        let fixture = try Fixture()
        _ = await fixture.store.load()
        try fixture.temp.write(FlowFile.serialize(rule("x", "X")), to: "flows/default/My Rule.md")
        let recorder = Recorder()
        await recorder.record(await fixture.store.snapshots())
        fixture.touch("default/My Rule.md")
        #expect(
            await eventually {
                await recorder.last?.issues == [
                    FlowIssue(
                        file: "default/My Rule.md",
                        message: "the file name is not kebab-case; rename it to my-rule.md"
                    )
                ]
            }
        )
        await recorder.stop()
    }
}
